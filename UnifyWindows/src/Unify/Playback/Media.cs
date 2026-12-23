using System.Runtime.InteropServices;
using FFmpeg.AutoGen;

namespace Unify;

public class MediaFailure(string message) : Failure(message);

/// The FFmpeg libraries, found beside the app (on a development Mac: Homebrew's).
public static class FFmpegLibraries
{
    private static readonly Lazy<bool> Loaded = new(() =>
    {
        ffmpeg.RootPath = Environment.GetEnvironmentVariable("UNIFY_FFMPEG")
            ?? (OperatingSystem.IsMacOS() ? "/opt/homebrew/opt/ffmpeg/lib" : AppContext.BaseDirectory);
        ffmpeg.av_log_set_level(ffmpeg.AV_LOG_FATAL);
        ffmpeg.avformat_network_init();
        return true;
    });

    public static void Load() => _ = Loaded.Value;
}

/// What a song or a video is decoded from: a byte source, a file or an address FFmpeg reads itself (HLS).
public sealed unsafe class MediaInput : IDisposable
{
    private AVFormatContext* format;
    private AVIOContext* io;
    private readonly ByteSource? source;
    private readonly CancellationToken cancel;
    private long position;
    // Kept as long as FFmpeg may call them.
    private avio_alloc_context_read_packet? read;
    private avio_alloc_context_seek? seek;
    private AVIOInterruptCB_callback? interrupt;

    /// Why the source could not be read, when it could not.
    public Exception? Error { get; private set; }
    internal AVFormatContext* Format => format;

    public MediaInput(ByteSource source, CancellationToken cancel = default)
    {
        FFmpegLibraries.Load();
        (this.source, this.cancel) = (source, cancel);
        const int size = 65_536;
        read = Read;
        seek = Seek;
        io = ffmpeg.avio_alloc_context((byte*)ffmpeg.av_malloc(size), size, 0, null, read, null, seek);
        Open(null, null);
    }

    public MediaInput(string address, CancellationToken cancel = default)
    {
        FFmpegLibraries.Load();
        this.cancel = cancel;
        AVDictionary* options = null;
        if (address.StartsWith("http"))
        {
            ffmpeg.av_dict_set(&options, "reconnect", "1", 0);
            ffmpeg.av_dict_set(&options, "reconnect_streamed", "1", 0);
            ffmpeg.av_dict_set(&options, "reconnect_delay_max", "5", 0);
            ffmpeg.av_dict_set(&options, "rw_timeout", "20000000", 0);
        }
        Open(address, options);
    }

    private void Open(string? address, AVDictionary* options)
    {
        format = ffmpeg.avformat_alloc_context();
        interrupt = _ => cancel.IsCancellationRequested ? 1 : 0;
        format->interrupt_callback.callback = interrupt;
        if (io != null) format->pb = io;
        fixed (AVFormatContext** target = &format)
        {
            var result = ffmpeg.avformat_open_input(target, address, null, &options);
            ffmpeg.av_dict_free(&options);
            if (result >= 0) result = ffmpeg.avformat_find_stream_info(format, null);
            if (result >= 0) return;
            var error = Error;
            Dispose();
            cancel.ThrowIfCancellationRequested();
            throw error ?? new MediaFailure(Message(result));
        }
    }

    private int Read(void* opaque, byte* buffer, int size)
    {
        try
        {
            var count = source!.Read(position, new Span<byte>(buffer, size), cancel);
            position += count;
            return count == 0 ? ffmpeg.AVERROR_EOF : count;
        }
        catch (Exception error)
        {
            Error = error;
            return -5 /* EIO */;
        }
    }

    private long Seek(void* opaque, long offset, int whence)
    {
        if (whence == ffmpeg.AVSEEK_SIZE) return source!.Length;
        position = (whence & ~ffmpeg.AVSEEK_FORCE) switch { 1 => position + offset, 2 => source!.Length + offset, _ => offset };
        return position;
    }

    public static string Message(int error)
    {
        var buffer = stackalloc byte[256];
        ffmpeg.av_strerror(error, buffer, 256);
        return Marshal.PtrToStringUTF8((nint)buffer) ?? $"error {error}";
    }

    /// The length FFmpeg knows, in seconds; 0 when it knows none.
    public double Duration => format->duration > 0 ? format->duration / (double)ffmpeg.AV_TIME_BASE : 0;

    /// The length and whether there is audio in the file at [path]; null for a file that cannot be read.
    public static (double Duration, bool Audio)? Probe(string path)
    {
        try
        {
            using var input = new MediaInput(path);
            using var decoder = new AudioDecoder(input);
            return (input.Duration, true);
        }
        catch { return null; }
    }

    public void Dispose()
    {
        if (format != null) fixed (AVFormatContext** target = &format) ffmpeg.avformat_close_input(target);
        if (io != null)
        {
            ffmpeg.av_freep(&io->buffer);
            fixed (AVIOContext** target = &io) ffmpeg.avio_context_free(target);
        }
    }
}

/// Decodes one stream of an input, frame by frame.
public abstract unsafe class StreamDecoder : IDisposable
{
    protected readonly MediaInput Input;
    protected AVCodecContext* Codec;
    protected AVStream* Stream;
    protected AVFrame* Frame = ffmpeg.av_frame_alloc();
    private AVPacket* packet = ffmpeg.av_packet_alloc();
    private bool draining;

    protected StreamDecoder(MediaInput input, AVMediaType type, int threads)
    {
        Input = input;
        AVCodec* decoder = null;
        var index = ffmpeg.av_find_best_stream(input.Format, type, -1, -1, &decoder, 0);
        if (index < 0 || decoder == null)
        {
            Dispose();
            throw new MediaFailure(type == AVMediaType.AVMEDIA_TYPE_AUDIO ? "There is no audio in it that can be played." : "There is no picture in it.");
        }
        Stream = input.Format->streams[index];
        // The other streams (a cover, subtitles) are not read.
        for (var other = 0; other < input.Format->nb_streams; other++)
            input.Format->streams[other]->discard = other == index ? AVDiscard.AVDISCARD_DEFAULT : AVDiscard.AVDISCARD_ALL;
        Codec = ffmpeg.avcodec_alloc_context3(decoder);
        ffmpeg.avcodec_parameters_to_context(Codec, Stream->codecpar);
        Codec->pkt_timebase = Stream->time_base;
        Codec->thread_count = threads;
        var result = ffmpeg.avcodec_open2(Codec, decoder, null);
        if (result >= 0) return;
        Dispose();
        throw new MediaFailure(MediaInput.Message(result));
    }

    private long Start => Stream->start_time != ffmpeg.AV_NOPTS_VALUE ? Stream->start_time : 0;

    /// The time of the frame decoded last, in seconds from the start.
    protected double FrameTime => Frame->best_effort_timestamp == ffmpeg.AV_NOPTS_VALUE ? double.NaN
        : (Frame->best_effort_timestamp - Start) * ffmpeg.av_q2d(Stream->time_base);

    /// Decodes the next frame into `Frame`; false at the end.
    protected bool Decode()
    {
        while (true)
        {
            var result = ffmpeg.avcodec_receive_frame(Codec, Frame);
            if (result >= 0) return true;
            if (result == ffmpeg.AVERROR_EOF) return false;
            if (result != ffmpeg.AVERROR(ffmpeg.EAGAIN)) throw new MediaFailure(MediaInput.Message(result));
            if (draining) return false;
            result = ffmpeg.av_read_frame(Input.Format, packet);
            if (result < 0)
            {
                if (Input.Error is { } error) throw error;
                if (result != ffmpeg.AVERROR_EOF) throw new MediaFailure(MediaInput.Message(result));
                draining = true;
                ffmpeg.avcodec_send_packet(Codec, null);
                continue;
            }
            // A packet that cannot be decoded is left out: the ones after it may well be.
            if (packet->stream_index == Stream->index) ffmpeg.avcodec_send_packet(Codec, packet);
            ffmpeg.av_packet_unref(packet);
        }
    }

    /// Moves to the last place decoding can start at or before [seconds].
    public void SeekTo(double seconds)
    {
        var target = (long)(seconds / ffmpeg.av_q2d(Stream->time_base)) + Start;
        var result = ffmpeg.av_seek_frame(Input.Format, Stream->index, target, ffmpeg.AVSEEK_FLAG_BACKWARD);
        if (result < 0) result = ffmpeg.av_seek_frame(Input.Format, Stream->index, target, ffmpeg.AVSEEK_FLAG_ANY);
        if (result < 0) throw Input.Error ?? new MediaFailure(MediaInput.Message(result));
        ffmpeg.avcodec_flush_buffers(Codec);
        draining = false;
    }

    public virtual void Dispose()
    {
        fixed (AVFrame** target = &Frame) ffmpeg.av_frame_free(target);
        fixed (AVPacket** target = &packet) ffmpeg.av_packet_free(target);
        if (Codec != null) fixed (AVCodecContext** target = &Codec) ffmpeg.avcodec_free_context(target);
    }
}

/// Decodes audio to interleaved stereo at 48 kHz.
public sealed unsafe class AudioDecoder(MediaInput input) : StreamDecoder(input, AVMediaType.AVMEDIA_TYPE_AUDIO, 1)
{
    public const int Rate = 48_000, Channels = 2;

    private SwrContext* resampler;
    private (int Rate, int Format, int Channels) configured;
    private float[] samples = new float[16_384];
    private double expected;

    /// The next samples and the time of the first; empty at the end.
    public ReadOnlySpan<float> Next(out double time)
    {
        while (Decode())
        {
            time = double.IsNaN(FrameTime) ? expected : FrameTime;
            var channels = Frame->ch_layout.nb_channels;
            var kind = (Frame->sample_rate, Frame->format, channels);
            if (resampler == null || kind != configured) Configure(kind);
            var room = ffmpeg.swr_get_out_samples(resampler, Frame->nb_samples);
            if (samples.Length < room * Channels) samples = new float[room * Channels];
            // One channel is resampled alone, then given to both sides at full level.
            int count;
            fixed (float* target = samples)
            {
                var output = (byte*)target;
                count = ffmpeg.swr_convert(resampler, &output, room, Frame->extended_data, Frame->nb_samples);
            }
            if (count < 0) throw new MediaFailure(MediaInput.Message(count));
            expected = time + (double)Frame->nb_samples / Frame->sample_rate;
            if (count == 0) continue;
            if (channels == 1)
                for (var index = count - 1; index >= 0; index--) samples[index * 2] = samples[index * 2 + 1] = samples[index];
            return samples.AsSpan(0, count * Channels);
        }
        time = expected;
        return default;
    }

    private void Configure((int Rate, int Format, int Channels) kind)
    {
        fixed (SwrContext** target = &resampler)
        {
            ffmpeg.swr_free(target);
            AVChannelLayout output;
            ffmpeg.av_channel_layout_default(&output, kind.Channels == 1 ? 1 : Channels);
            ffmpeg.swr_alloc_set_opts2(target, &output, AVSampleFormat.AV_SAMPLE_FMT_FLT, Rate, &Frame->ch_layout, (AVSampleFormat)kind.Format, kind.Rate, 0, null);
        }
        var result = ffmpeg.swr_init(resampler);
        if (result < 0) throw new MediaFailure(MediaInput.Message(result));
        configured = kind;
    }

    public override void Dispose()
    {
        fixed (SwrContext** target = &resampler) ffmpeg.swr_free(target);
        base.Dispose();
    }
}
