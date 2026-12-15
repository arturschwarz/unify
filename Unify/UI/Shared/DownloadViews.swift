import SwiftUI

/// The playlist page's download button on the Mac: keeps the list on this Mac and shows how far that
/// has got with a ring. Once kept, a click opens the download in a popover below it (`DownloadPanel`),
/// which a click anywhere else closes.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    let title: String
    @State private var showingPanel = false

    var body: some View {
        let downloads = Downloads.shared
        let key = model.cacheKey(item) ?? ""
        Group {
            if let progress = downloads.progress(of: key) {
                let finished = downloads.isFinished(key)
                let problems = finished ? downloads.problems(in: key).count : 0
                Button { showingPanel.toggle() } label: {
                    if finished {
                        DownloadedMark(problems: problems, size: 14)
                    } else {
                        ProgressRing(fraction: downloads.fraction(of: key), stalled: !downloads.isDownloading(key) || downloads.isPaused(key))
                    }
                }
                .help(finished
                    ? (problems == 0 ? "Downloaded: plays without a connection" : "Downloaded; \(problems) could not be downloaded")
                    : downloads.isPaused(key) ? "Download paused" : "Downloading \(progress.done) of \(progress.total) songs")
                .accessibilityLabel(finished ? "Downloaded" : downloads.isPaused(key) ? "Download paused" : "Downloading")
                .accessibilityValue(problems > 0
                    ? "\(progress.done) of \(progress.total) songs, \(problems) could not be downloaded"
                    : "\(progress.done) of \(progress.total) songs")
                .popover(isPresented: $showingPanel, arrowEdge: .bottom) {
                    DownloadPanel(key: key, title: title) { showingPanel = false }
                        .frame(width: 340)
                }
            } else {
                Button { Task { await model.download(item) } } label: {
                    Image(systemName: "arrow.down.circle")
                }
                .help("Download, to play without a connection")
                .accessibilityLabel("Download")
            }
        }
        .buttonStyle(CircleIconButtonStyle())
    }
}

/// A finished download's mark: filled, with a warning badge when some songs could not be downloaded.
struct DownloadedMark: View {
    let problems: Int
    let size: CGFloat

    var body: some View {
        Image(systemName: "arrow.down.circle.fill")
            .font(.system(size: size, weight: .regular))
            .foregroundStyle(Theme.ink)
            .overlay(alignment: .bottomTrailing) {
                if problems > 0 {
                    // Some songs could not be downloaded: the download's panel says which.
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: max(size * 0.46, 7), weight: .bold))
                        .foregroundStyle(.white, .orange)
                        .background(Circle().fill(Theme.background).padding(-1.5))
                        .offset(x: size * 0.12, y: size * 0.12)
                }
            }
    }
}

/// A list's download, as the iPhone's sheet and the Mac's popover show it. While it runs: how many songs
/// are here, the songs being read now and how far each has got, with pause, resume and cancel. Once
/// finished (every song downloaded, skipped or failed): the songs that could not be downloaded and why,
/// a way to try them again, and removing the download. It follows the download live, and closes
/// ([close]) once the download is removed.
struct DownloadPanel: View {
    let key: String
    let title: String
    let close: () -> Void
    /// Told the height the panel needs, so the iPhone's sheet can be just that tall.
    var reportHeight: ((CGFloat) -> Void)? = nil
    @State private var confirmingRemoval = false
    @State private var detailsHeight: CGFloat = 0
    @State private var actionsHeight: CGFloat = 0

    #if os(macOS)
    private static let padding = EdgeInsets(top: 16, leading: 16, bottom: 14, trailing: 16)
    private static let spacing: CGFloat = 14
    #else
    private static let padding = EdgeInsets(top: 28, leading: 20, bottom: 12, trailing: 20)
    private static let spacing: CGFloat = 20
    #endif

    var body: some View {
        let downloads = Downloads.shared
        let finished = downloads.isFinished(key)
        VStack(spacing: 16) {
            #if os(macOS)
            details(finished: finished)
            #else
            // Scrolls only when the sheet cannot be as tall as its contents.
            ScrollView {
                details(finished: finished)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { detailsHeight = $0; report() }
            }
            .scrollBounceBehavior(.basedOnSize)
            #endif
            Group {
                if confirmingRemoval {
                    removal(finished: finished)
                } else {
                    actions(finished: finished)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { actionsHeight = $0; report() }
        }
        .padding(.bottom, Self.padding.bottom)
        // Removed elsewhere (Settings, the playlist deleted): nothing is left to show.
        .onChange(of: downloads.isKept(key)) { _, kept in
            if !kept { close() }
        }
        .animation(.easeOut(duration: 0.15), value: confirmingRemoval)
    }

    private func report() {
        reportHeight?(detailsHeight + 16 + actionsHeight + Self.padding.bottom)
    }

    // MARK: Parts

    private func details(finished: Bool) -> some View {
        let downloads = Downloads.shared
        let progress = downloads.progress(of: key) ?? (0, 0)
        let problems = downloads.problems(in: key)
        // Every song of the list, those with nothing to download included.
        let songs = progress.total + downloads.skipped(in: key)
        let fraction = finished ? Double(progress.done) / Double(max(songs, 1)) : downloads.fraction(of: key)
        let reading = downloads.reading(in: key)
        return VStack(alignment: .leading, spacing: Self.spacing) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Self.titleFont).lineLimit(2)
                Text(status(finished: finished, problems: problems.count))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 6) {
                ProgressView(value: fraction)
                    .tint(Theme.ink)
                    .animation(.easeOut(duration: 0.3), value: fraction)
                HStack {
                    Text("\(progress.done) of \(songs) songs downloaded")
                    Spacer()
                    Text(fraction, format: .percent.precision(.fractionLength(0)))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
            }

            if !reading.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(reading, id: \.music.id) { row in
                        HStack(spacing: 12) {
                            ProgressRing(fraction: row.share, size: 18)
                            songLabel(row.music)
                        }
                    }
                }
            }

            if !problems.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Not Downloaded").font(.subheadline.weight(.semibold))
                    #if os(macOS)
                    // A long list scrolls inside the popover rather than making it taller than the screen.
                    if problems.count > 5 {
                        ScrollView { problemRows(problems) }.frame(height: 230)
                    } else {
                        problemRows(problems)
                    }
                    #else
                    problemRows(problems)
                    #endif
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, Self.padding.leading)
        .padding(.top, Self.padding.top)
    }

    private func problemRows(_ problems: [Downloads.Problem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(problems, id: \.music.id) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Image(systemName: problem.skipped ? "minus.circle" : "exclamationmark.triangle")
                        .font(.subheadline)
                        .foregroundStyle(problem.skipped ? Color.secondary : Color.orange)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        songLabel(problem.music)
                        Text(problem.reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func actions(finished: Bool) -> some View {
        let downloads = Downloads.shared
        let problems = downloads.problems(in: key).count
        return VStack(spacing: 8) {
            if !finished {
                if downloads.isPaused(key) || downloads.paused != nil {
                    action("Resume", symbol: "play.fill") { downloads.resume(key) }
                } else {
                    action("Pause", symbol: "pause.fill") { downloads.pause(key) }
                }
            }
            if problems > 0 {
                action(problems == 1 ? "Try the Song Again" : "Try \(problems) Songs Again", symbol: "arrow.clockwise") {
                    downloads.retry(key)
                }
            }
            action(finished ? "Remove Download" : "Cancel Download", symbol: finished ? "trash" : "xmark", destructive: true) {
                confirmingRemoval = true
            }
        }
        .padding(.horizontal, Self.padding.leading)
    }

    /// Asks before deleting the songs, in place of the buttons: an alert would close the Mac's popover.
    private func removal(finished: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(finished ? "Remove the download of “\(title)”?" : "Cancel the download of “\(title)”?")
                .font(.subheadline.weight(.semibold))
            Text(finished ? "The songs stay in the playlist; only their copies on this \(deviceName) are deleted."
                : "The songs downloaded so far are deleted from this \(deviceName). They stay in the playlist.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button(finished ? "Keep Download" : "Keep Downloading") { confirmingRemoval = false }
                    .buttonStyle(PanelActionStyle(centered: true))
                    .keyboardShortcut(.cancelAction)
                Button(finished ? "Remove" : "Cancel Download", role: .destructive) {
                    Downloads.shared.remove(key)
                    close()
                }
                .buttonStyle(PanelActionStyle(destructive: true, centered: true))
            }
        }
        .padding(12)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: PanelActionStyle.radius + 2))
        .padding(.horizontal, Self.padding.leading)
    }

    private func status(finished: Bool, problems: Int) -> String {
        let downloads = Downloads.shared
        if finished {
            if problems == 0 { return "Downloaded: plays without a connection." }
            return problems == 1 ? "Finished. 1 song could not be downloaded; the others play without a connection."
                : "Finished. \(problems) songs could not be downloaded; the others play without a connection."
        }
        if downloads.isPaused(key) { return "Paused. The songs downloaded so far stay on this \(deviceName)." }
        if let paused = downloads.paused { return paused }
        if downloads.isDownloading(key) { return "Downloading…" }
        return "Waiting for other downloads to finish…"
    }

    private func songLabel(_ music: Music) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(music.title).font(.subheadline).lineLimit(1)
            if !music.subtitle.isEmpty {
                Text(music.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func action(_ label: String, symbol: String, destructive: Bool = false, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 12) {
                Image(systemName: symbol).frame(width: 22).accessibilityHidden(true)
                Text(label)
                Spacer(minLength: 0)
            }
        }
        .buttonStyle(PanelActionStyle(destructive: destructive))
    }

    #if os(macOS)
    private static let titleFont = Font.headline
    #else
    private static let titleFont = Font.title3.bold()
    #endif
}

/// A row button of the download panel: a card that tints under the pointer and deepens while pressed.
struct PanelActionStyle: ButtonStyle {
    var destructive = false
    var centered = false

    #if os(macOS)
    static let radius: CGFloat = 8
    private static let insets = EdgeInsets(top: 7, leading: 12, bottom: 7, trailing: 12)
    #else
    static let radius: CGFloat = 14
    private static let insets = EdgeInsets(top: 13, leading: 16, bottom: 13, trailing: 16)
    #endif

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, destructive: destructive, centered: centered)
    }

    private struct Row: View {
        let configuration: ButtonStyleConfiguration
        let destructive: Bool
        let centered: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.body.weight(.medium))
                .foregroundStyle(destructive ? Color.red : Theme.text)
                .padding(PanelActionStyle.insets)
                .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
                .background(Theme.text.opacity(configuration.isPressed ? 0.14 : hovered ? 0.1 : 0.06),
                            in: RoundedRectangle(cornerRadius: PanelActionStyle.radius))
                .contentShape(RoundedRectangle(cornerRadius: PanelActionStyle.radius))
                .onHover { hovered = $0 }
                .animation(.easeOut(duration: 0.12), value: hovered)
        }
    }
}

/// A ring filling in the theme's lime; dimmed while nothing is being read.
struct ProgressRing: View {
    let fraction: Double
    var stalled = false
    /// The ring's width; its line and arrow grow with it.
    var size: CGFloat = 15

    var body: some View {
        let line = size / 6
        ZStack {
            Circle().stroke(Theme.text.opacity(0.15), lineWidth: line)
            Circle()
                .trim(from: 0, to: max(fraction, 0.02))
                .stroke(Theme.ink, style: StrokeStyle(lineWidth: line, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: fraction)
            Image(systemName: "arrow.down").font(.system(size: size * 0.53, weight: .bold))
        }
        .frame(width: size, height: size)
        .opacity(stalled ? 0.5 : 1)
    }
}

/// The small mark by a downloaded list in the sidebar: filled once the download is finished, songs
/// that could not be downloaded aside.
struct DownloadMark: View {
    let key: String

    var body: some View {
        let downloads = Downloads.shared
        if let progress = downloads.progress(of: key) {
            Group {
                if !downloads.isFinished(key) {
                    ProgressRing(fraction: downloads.fraction(of: key), stalled: !downloads.isDownloading(key))
                        .scaleEffect(0.8)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.ink)
                }
            }
            .help(downloads.isFinished(key) ? "Downloaded" : "Downloading \(progress.done) of \(progress.total) songs")
        }
    }
}

/// The Downloads rows in Settings: what is kept and how much room it takes, and a way to remove it all.
struct DownloadSettingsRows: View {
    @State private var confirming = false

    var body: some View {
        let downloads = Downloads.shared
        let manifest = downloads.manifest
        SettingsRow("Songs on this \(deviceName)", value: manifest.tracks.isEmpty ? "None"
            : "\(manifest.tracks.count) · \(ByteCountFormatter.string(fromByteCount: manifest.bytes, countStyle: .file))")
        if let paused = downloads.paused {
            SettingsRow(label: paused) {
                Button("Go On") { downloads.retry() }
            }
        }
        SettingsRow(label: manifest.collections.count == 1 ? "1 downloaded playlist" : "\(manifest.collections.count) downloaded playlists") {
            Button("Remove All…", role: .destructive) { confirming = true }
                .disabled(manifest.collections.isEmpty)
        }
        .confirmationDialog("Remove all downloads?", isPresented: $confirming) {
            Button("Remove All Downloads", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("Every downloaded song is deleted from this \(deviceName). The playlists themselves stay.")
        }
    }
}
