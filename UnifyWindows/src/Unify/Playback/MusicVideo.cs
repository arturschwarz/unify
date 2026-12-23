using Avalonia;
using Avalonia.Media.Imaging;
using Avalonia.Platform;
using FFmpeg.AutoGen;

namespace Unify;

/// Whether the current track's music video is shown and loaded. The setting makes the video the
/// default for YouTube Music tracks; the button on the large player overrides it for one track.
public sealed record VideoPreference(bool ByDefault, MusicSource? Source, bool? Choice)
{
    /// Loaded as the track plays, so the large player opens on it.
    public bool Preloads => ByDefault && Source == MusicSource.YoutubeMusic;
    public bool Shows => Choice ?? Preloads;
    /// The tray player plays any track's video behind its controls, unless the cover was chosen
    /// for this track.
    public bool ShowsInTray => Choice ?? true;

    /// Without the setting the picture is read only while the large player or the tray player shows it.
    public bool Loads(bool playerOnScreen, bool trayShown = false) => Preloads || playerOnScreen && Shows || trayShown && ShowsInTray;
}

/// A decoded picture and when it is shown.
public sealed record VideoFrame(WriteableBitmap Bitmap, double Time);

/// Decodes a video's picture a little ahead of a clock: on a thread of its own, dropping what is late.
public sealed class VideoReader : IDisposable
{
    private const int Ahead = 6;
    /// Further from the clock than this, decoding starts over from there.
    public const double FarOff = 0.75;

    private readonly ByteSource source;
    private readonly Func<double> clock;
    private readonly CancellationTokenSource disposed = new();
    private readonly object gate = new();
    private readonly LinkedList<VideoFrame> frames = [];
    private readonly Queue<WriteableBitmap> spare = [];
    private VideoFrame? shown;
    private bool awake = true;

    /// The first frame is there. Called on the reader's thread, as the others are.
    public event Action? Ready;
    public event Action<Exception>? Failed;
    /// What the frame just measured has lit (null when it is black throughout), about once a second.
    public event Action<Rect?>? Measured;
    /// The picture's width over its height.
    public double Aspect { get; private set; } = 16.0 / 9;

    public VideoReader(ByteSource source, Func<double> clock)
    {
        (this.source, this.clock) = (source, clock);
        new Thread(Run) { IsBackground = true, Name = "Unify picture", Priority = ThreadPriority.BelowNormal }.Start();
    }

    /// Unseen, nothing is decoded.
    public bool Awake { set { lock (gate) { awake = value; Monitor.PulseAll(gate); } } }

    /// The frame to show now: the latest whose time has come.
    public VideoFrame? Current()
    {
        lock (gate)
        {
            var now = clock();
            // The clock was moved back: what is shown is of a later time, and so is what waits.
            while (frames.First is { } first && (first.Value.Time <= now + 0.01 || shown is null))
            {
                if (shown is not null) spare.Enqueue(shown.Bitmap);
                shown = first.Value;
                frames.RemoveFirst();
            }
            Monitor.PulseAll(gate);
            return shown;
        }
    }

    private void Run()
    {
        try
        {
            using var input = new MediaInput(source, disposed.Token);
            using var decoder = new PictureDecoder(input);
            Aspect = decoder.Aspect;
            double? last = null, wanted = null;
            var measured = DateTime.MinValue;
            var announced = false;
            while (true)
            {
                double now;
                lock (gate)
                {
                    while (true)
                    {
                        if (disposed.IsCancellationRequested) return;
                        now = clock();
                        var waiting = frames.Last?.Value.Time;
                        // Moved elsewhere: what is ready is of another place.
                        if (waiting is { } end && (frames.First!.Value.Time > now + FarOff || end < now - FarOff)) { Clear(); last = null; }
                        if (frames.Count < Ahead && (awake || !announced)) break;
                        Monitor.Wait(gate, 200);
                    }
                }
                if (last is null || last < now - FarOff || last > now + 2 + FarOff)
                {
                    decoder.SeekTo(Math.Max(0, now));
                    wanted = now;
                }
                if (!decoder.Next(out var time))
                {
                    // The picture ended; the audio may be moved back into it.
                    last = double.MaxValue;
                    lock (gate) while (!disposed.IsCancellationRequested && !(clock() < decoder.End - FarOff)) Monitor.Wait(gate, 200);
                    last = null;
                    continue;
                }
                last = time;
                // Before the place sought, or late: decoded for the frames after it, but not shown.
                if (wanted is { } from && time < from - 0.02) { last = Math.Max(time, now); continue; }
                wanted = null;
                if (announced && time < clock() - 0.05) continue;
                WriteableBitmap? bitmap;
                // The last two let go of may still be on their way to the screen.
                lock (gate) bitmap = spare.Count > 2 ? spare.Dequeue() : null;
                bitmap ??= new WriteableBitmap(decoder.Size, new Vector(96, 96), PixelFormat.Bgra8888, AlphaFormat.Opaque);
                decoder.Write(bitmap);
                if (DateTime.UtcNow - measured >= TimeSpan.FromSeconds(1))
                {
                    measured = DateTime.UtcNow;
                    Measured?.Invoke(decoder.Lit());
                }
                lock (gate) frames.AddLast(new VideoFrame(bitmap, time));
                if (announced) continue;
                announced = true;
                Ready?.Invoke();
            }
        }
        catch (Exception error)
        {
            if (!disposed.IsCancellationRequested) Failed?.Invoke(error);
        }
        finally { source.Dispose(); }
    }

    private void Clear()
    {
        foreach (var frame in frames) spare.Enqueue(frame.Bitmap);
        frames.Clear();
    }

    public void Dispose()
    {
        disposed.Cancel();
        lock (gate) Monitor.PulseAll(gate);
    }
}

/// Decodes a video's frames and draws them into bitmaps.
public sealed unsafe class PictureDecoder(MediaInput input) : StreamDecoder(input, AVMediaType.AVMEDIA_TYPE_VIDEO, Math.Clamp(Environment.ProcessorCount / 2, 1, 8))
{
    private SwsContext* scaler;

    public PixelSize Size => new(Codec->width, Codec->height);
    /// When the last frame decoded is shown.
    public double End { get; private set; }

    public double Aspect
    {
        get
        {
            var pixel = Stream->sample_aspect_ratio is { num: > 0, den: > 0 } ratio ? ffmpeg.av_q2d(ratio) : 1;
            return Codec->height > 0 ? Codec->width * pixel / Codec->height : 16.0 / 9;
        }
    }

    public bool Next(out double time)
    {
        time = 0;
        if (!Decode()) return false;
        time = double.IsNaN(FrameTime) ? End : FrameTime;
        End = time;
        return true;
    }

    public void Write(WriteableBitmap bitmap)
    {
        using var target = bitmap.Lock();
        scaler = ffmpeg.sws_getCachedContext(scaler, Frame->width, Frame->height, (AVPixelFormat)Frame->format,
            target.Size.Width, target.Size.Height, AVPixelFormat.AV_PIX_FMT_BGRA, 2 /* bilinear */, null, null, null);
        // HD video is encoded with the colours of BT.709.
        var colours = ffmpeg.sws_getCoefficients(Frame->colorspace == AVColorSpace.AVCOL_SPC_SMPTE170M || Frame->height < 600 && Frame->colorspace != AVColorSpace.AVCOL_SPC_BT709 ? 5 : 1);
        var table = *(int_array4*)colours;
        ffmpeg.sws_setColorspaceDetails(scaler, table, Frame->color_range == AVColorRange.AVCOL_RANGE_JPEG ? 1 : 0, table, 1, 0, 1 << 16, 1 << 16);
        byte*[] planes = [(byte*)target.Address, null, null, null];
        int[] strides = [target.RowBytes, 0, 0, 0];
        ffmpeg.sws_scale(scaler, Frame->data, Frame->linesize, 0, Frame->height, planes, strides);
    }

    /// The lit part of the frame; null when it is black throughout.
    public Rect? Lit() => VideoBars.Lit(new ReadOnlySpan<byte>(Frame->data[0], Frame->linesize[0] * Frame->height), Frame->width, Frame->height, Frame->linesize[0]);

    public override void Dispose()
    {
        ffmpeg.sws_freeContext(scaler);
        scaler = null;
        base.Dispose();
    }
}

/// The music video of the track playing: a silent picture that follows the audio. The audio is left as it
/// is, so a picture that fails only brings the cover back. It can load before the audio has: a frame is
/// then ready the moment the large player opens. On the UI thread.
public sealed class MusicVideo
{
    public const int MaxHeight = 1080;

    private readonly State<bool> ready = new(false), failed = new(false);
    private readonly State<double> aspect = new(16.0 / 9);
    private readonly State<Rect> content = new(VideoBars.WholeFrame);

    /// Whether the picture is loaded and can be shown.
    public bool Ready => ready.Value;
    /// Whether the video asked for could not be opened, so the cover takes its place.
    public bool Failed => failed.Value;
    /// The picture's width over its height.
    public double Aspect => aspect.Value;
    /// The part of the frame that is picture and not black bars baked into the video, as fractions
    /// of the frame with the origin at the top left. The whole frame until measured.
    public Rect Content => content.Value;
    public VideoReader? Reader { get; private set; }

    private string? followed;
    private int generation;
    private bool visible = true;
    /// Everything found lit in the frames measured so far; null until a frame has been read.
    private Rect? lit;
    /// Videos that could not be opened: not tried again, so their cover is there from the start.
    private readonly HashSet<string> unavailable = [];

    /// Whether anything shows the picture; unseen, it is not decoded.
    public bool Visible { set { visible = value; if (Reader is not null) Reader.Awake = value; } }

    /// Keeps the picture of [videoId] (null for none) with the audio's [clock], in place of whatever was
    /// followed before. Asking again for the same video changes nothing.
    public async void Follow(string? videoId, Func<double> clock)
    {
        if (videoId == followed) return;
        followed = videoId;
        var attempt = ++generation;
        Stop();
        if (videoId is null) return;
        if (unavailable.Contains(videoId)) { failed.Value = true; return; }
        void Fail(Exception error)
        {
            if (attempt != generation) return;
            Log.Note("music video could not be opened: " + error.Message);
            Stop();
            unavailable.Add(videoId);
            failed.Value = true;
        }
        try
        {
            if (!await YouTubeMusic.Shared.HasMusicVideo(videoId) || attempt != generation) return;
            var source = await YouTubeSource.Open(videoId, YouTubeMedia.Video(MaxHeight));
            if (attempt != generation) { source.Dispose(); return; }
            var reader = Reader = new VideoReader(source, clock) { Awake = visible };
            reader.Ready += () => Reaction.Post(() =>
            {
                if (attempt != generation) return;
                aspect.Value = reader.Aspect;
                ready.Value = true;
            });
            reader.Failed += error => Reaction.Post(() => Fail(error));
            // Each frame can only widen what counts as picture, so a dark scene does not crop into the picture.
            reader.Measured += found => Reaction.Post(() =>
            {
                if (attempt != generation || found is not { } part) return;
                lit = lit?.Union(part) ?? part;
                content.Value = VideoBars.Content(lit.Value);
            });
        }
        catch (Exception error) { Fail(error); }
    }

    private void Stop()
    {
        Reader?.Dispose();
        Reader = null;
        ready.Value = failed.Value = false;
        lit = null;
        content.Value = VideoBars.WholeFrame;
    }
}

/// Black bars baked into a video's frames (a wide film letterboxed in a 16:9 file), and how to lay
/// the frame out so the picture inside them fills a view.
public static class VideoBars
{
    public static readonly Rect WholeFrame = new(0, 0, 1, 1);
    /// Brighter than this (on the 16–235 video range) is picture.
    public const byte Threshold = 40;
    /// A row or column with at least this share of its pixels lit is picture: an edge of noise or a
    /// small logo in a bar is not.
    private const double LitShare = 0.02;
    /// Bars thinner than this share of the frame are left: cropping them gains nothing.
    private const double MinimumBar = 0.01;
    /// Picture smaller than this share of the frame, either way, is more likely a dark scene.
    private const double MinimumPicture = 0.3;

    /// The lit part of a plane of luma, as fractions of the plane with the origin at the top left; null for
    /// one that is black throughout.
    public static Rect? Lit(ReadOnlySpan<byte> luma, int width, int height, int stride)
    {
        if (width <= 0 || height <= 0) return null;
        const int step = 2;
        static bool RowLit(ReadOnlySpan<byte> row)
        {
            var count = 0;
            for (var x = 0; x < row.Length; x += step) if (row[x] > Threshold) count++;
            return count >= (row.Length + step - 1) / step * LitShare;
        }
        int top = 0, bottom = height - 1;
        while (top < height && !RowLit(luma.Slice(top * stride, width))) top++;
        if (top == height) return null;
        while (!RowLit(luma.Slice(bottom * stride, width))) bottom--;
        static bool ColumnLit(ReadOnlySpan<byte> luma, int x, int top, int bottom, int stride)
        {
            var count = 0;
            for (var y = top; y <= bottom; y += step) if (luma[y * stride + x] > Threshold) count++;
            return count >= ((bottom - top) / step + 1) * LitShare;
        }
        int left = 0, right = width - 1;
        while (left < width && !ColumnLit(luma, left, top, bottom, stride)) left++;
        if (left == width) return null;
        while (!ColumnLit(luma, right, top, bottom, stride)) right--;
        return new((double)left / width, (double)top / height, (double)(right - left + 1) / width, (double)(bottom - top + 1) / height);
    }

    /// The picture to fill a view with, from what the frames measured so far lit. Bars come in even
    /// pairs, so only what both sides leave dark is cut: one dark side is a dark scene. Thin bars are
    /// kept, and an implausibly small picture leaves the whole frame.
    public static Rect Content(Rect lit)
    {
        static double Bar(double near, double far) => Math.Min(near, far) is var bar && bar < MinimumBar ? 0 : bar;
        double x = Bar(lit.X, 1 - lit.Right), y = Bar(lit.Y, 1 - lit.Bottom);
        return 1 - 2 * x < MinimumPicture || 1 - 2 * y < MinimumPicture ? WholeFrame : new(x, y, 1 - 2 * x, 1 - 2 * y);
    }

    /// Where to put the whole frame, of width over height [aspect], so that its [content] covers a view
    /// of [size] and is centred in it. The rest is cut off by the view's edges.
    public static Rect Covering(Size size, double aspect, Rect content)
    {
        if (aspect <= 0 || content.Width <= 0 || content.Height <= 0) return new(size);
        // A point more than needed, so no hairline of bar shows at an edge.
        var width = Math.Max((size.Width + 1) / content.Width, (size.Height + 1) * aspect / content.Height);
        var height = width / aspect;
        return new(size.Width / 2 - content.Center.X * width, size.Height / 2 - content.Center.Y * height, width, height);
    }
}
