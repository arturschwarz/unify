import SwiftUI

/// The playlist page's download button: keeps the list on this Mac, shows how far that has got with
/// a ring, and offers to remove the download (or try failed songs again) once it is there.
struct DownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    let title: String
    @State private var confirming = false

    var body: some View {
        let downloads = Downloads.shared
        let key = model.cacheKey(item) ?? ""
        let progress = downloads.progress(of: key)
        let failed = downloads.failed(in: key)
        let skipped = downloads.skipped(in: key)
        Group {
            if let progress {
                Button { confirming = true } label: {
                    if progress.done < progress.total {
                        ProgressRing(fraction: downloads.fraction(of: key), stalled: !downloads.isDownloading(key))
                    } else {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(Theme.ink)
                    }
                }
                .help(help(progress, failed: failed, skipped: skipped, paused: downloads.paused))
                .accessibilityLabel(progress.done < progress.total ? "Downloading" : "Downloaded")
                .accessibilityValue("\(progress.done) of \(progress.total) songs")
            } else {
                Button { Task { await model.download(item) } } label: {
                    Image(systemName: "arrow.down.circle")
                }
                .help("Download, to play without a connection")
                .accessibilityLabel("Download")
            }
        }
        .buttonStyle(CircleIconButtonStyle())
        .confirmationDialog("Remove the download of “\(title)”?", isPresented: $confirming) {
            if failed > 0 || skipped > 0 || downloads.paused != nil {
                Button("Try Failed Songs Again") { downloads.retry() }
            }
            Button("Remove Download", role: .destructive) { model.removeDownload(item) }
        } message: {
            Text("The songs stay in the playlist; only their copies on this \(deviceName) are deleted.")
        }
    }

    private func help(_ progress: (done: Int, total: Int), failed: Int, skipped: Int, paused: String?) -> String {
        var parts = [progress.done < progress.total
            ? "Downloaded \(progress.done) of \(progress.total) songs."
            : "Downloaded: plays without a connection."]
        if failed > 0 { parts.append(failed == 1 ? "1 song could not be downloaded." : "\(failed) songs could not be downloaded.") }
        if skipped > 0 {
            parts.append(skipped == 1 ? "1 song is skipped: YouTube Music has no recording of it."
                : "\(skipped) songs are skipped: YouTube Music has no recording of them.")
        }
        if let paused { parts.append(paused) }
        parts.append("Click to remove the download.")
        return parts.joined(separator: " ")
    }
}

/// A ring filling in the theme's lime; dimmed while nothing is being read.
struct ProgressRing: View {
    let fraction: Double
    var stalled = false

    var body: some View {
        ZStack {
            Circle().stroke(Theme.text.opacity(0.15), lineWidth: 2.5)
            Circle()
                .trim(from: 0, to: max(fraction, 0.02))
                .stroke(Theme.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.3), value: fraction)
            Image(systemName: "arrow.down").font(.system(size: 8, weight: .bold))
        }
        .frame(width: 15, height: 15)
        .opacity(stalled ? 0.5 : 1)
    }
}

/// The small mark by a downloaded list in the sidebar: filled once all its songs are on this Mac.
struct DownloadMark: View {
    let key: String

    var body: some View {
        let downloads = Downloads.shared
        if let progress = downloads.progress(of: key) {
            Group {
                if progress.done < progress.total {
                    ProgressRing(fraction: downloads.fraction(of: key), stalled: !downloads.isDownloading(key))
                        .scaleEffect(0.8)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.caption)
                        .foregroundStyle(Theme.ink)
                }
            }
            .help(progress.done < progress.total ? "Downloading \(progress.done) of \(progress.total) songs" : "Downloaded")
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
