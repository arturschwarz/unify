import SwiftUI

/// The playlist page's download button on the iPhone, as large as the buttons beside it. It keeps the
/// list on this iPhone; once it is kept, a tap opens the download in a sheet (`DownloadPanel`): its
/// progress while it runs, and once finished, the songs that could not be downloaded and why.
struct PhoneDownloadButton: View {
    @Environment(AppModel.self) private var model
    let item: SidebarItem
    @State private var showingSheet = false

    private static let size: CGFloat = 44
    private static let symbol: CGFloat = 26

    var body: some View {
        let downloads = Downloads.shared
        let key = model.cacheKey(item) ?? ""
        Group {
            if let progress = downloads.progress(of: key) {
                let finished = downloads.isFinished(key)
                let problems = finished ? downloads.problems(in: key).count : 0
                Button { showingSheet = true } label: {
                    if finished {
                        DownloadedMark(problems: problems, size: Self.symbol)
                    } else {
                        ProgressRing(fraction: downloads.fraction(of: key),
                                     stalled: !downloads.isDownloading(key) || downloads.isPaused(key), size: 23)
                    }
                }
                .accessibilityLabel(finished ? "Downloaded" : downloads.isPaused(key) ? "Download paused" : "Downloading")
                .accessibilityValue(problems > 0
                    ? "\(progress.done) of \(progress.total) songs, \(problems) could not be downloaded"
                    : "\(progress.done) of \(progress.total) songs")
            } else {
                Button { Task { await model.download(item) } } label: {
                    Image(systemName: "arrow.down.circle").font(.system(size: Self.symbol, weight: .regular))
                }
                .accessibilityLabel("Download")
            }
        }
        .buttonStyle(CircleIconButtonStyle(size: Self.size))
        .sheet(isPresented: $showingSheet) {
            DownloadSheet(key: key, title: model.title(of: item)) { showingSheet = false }
        }
    }
}

/// The download panel in a sheet just as tall as its contents, growing and shrinking with them (songs
/// being read come and go, a finished download lists what could not be downloaded). Taller contents
/// than the screen allows get the full height, and scroll.
private struct DownloadSheet: View {
    let key: String
    let title: String
    let close: () -> Void
    @State private var height: CGFloat = 300
    @State private var bottomInset: CGFloat = 0

    var body: some View {
        DownloadPanel(key: key, title: title, close: close, reportHeight: { height = $0 })
            .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { bottomInset = $0 }
            .presentationDetents([.height(height + bottomInset)])
            .presentationDragIndicator(.visible)
            .animation(.easeOut(duration: 0.2), value: height)
    }
}

/// The model's toast: a capsule above the mini player that leaves by itself after a moment, or at a tap.
struct ToastView: View {
    let toast: Toast

    var body: some View {
        HStack(spacing: 10) {
            if let symbol = toast.systemImage {
                Image(systemName: symbol).foregroundStyle(Theme.ink)
            }
            Text(toast.message).lineLimit(2)
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
        .padding(.horizontal, 16)
        .accessibilityElement(children: .combine)
    }
}
