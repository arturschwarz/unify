import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// The library: the playlists of each account signed in, the local playlists and the audio files
/// on this iPhone, in the order of the Mac's sidebar.
struct LibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var addingFiles = false
    @State private var importing = false

    var body: some View {
        List {
            ForEach(model.sidebarSections.filter(model.shownSidebarSections.contains)) { section in
                Section {
                    rows(of: section)
                } header: {
                    Text(section.title)
                } footer: {
                    if let error = error(of: section) { Text(error).foregroundStyle(.red) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Library")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("New Playlist", systemImage: "music.note.list") { model.creatingPlaylist = true }
                    Button("Import Playlist from CSV…", systemImage: "doc.text") { model.importingPlaylist = true }
                    Button("Add Songs from Files…", systemImage: "folder.badge.plus") { addingFiles = true }
                } label: {
                    Label("Add", systemImage: "plus")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: SidebarItem.settings) {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }
        .overlay {
            if model.loadingLibraries && model.spotifyPlaylists.isEmpty && model.youtubePlaylists.isEmpty && model.soundCloudPlaylists.isEmpty
                && model.hasAccount {
                ProgressView()
            }
        }
        .overlay(alignment: .bottom) {
            if importing {
                Label("Copying songs…", systemImage: "arrow.down.doc")
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .background(.regularMaterial, in: Capsule())
                    .padding(.bottom, 12)
            }
        }
        .refreshable { await model.refreshLibraries() }
        .fileImporter(isPresented: $addingFiles, allowedContentTypes: [.audio, .folder], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            importing = true
            Task {
                await PhoneMusicFolder.importFiles(urls, into: model)
                importing = false
            }
        }
    }

    @ViewBuilder
    private func rows(of section: SidebarSection) -> some View {
        switch section {
        case .spotify:
            row(.spotifyLiked)
            playlists(model.spotifyPlaylists)
        case .youtubeMusic:
            playlists(model.youtubePlaylists)
        case .soundCloud:
            row(.soundCloudLikes)
            playlists(model.soundCloudPlaylists)
        case .local:
            playlists(model.local.all.map(\.music))
            Button {
                model.creatingPlaylist = true
            } label: {
                Label("New Playlist", systemImage: "plus")
            }
        case .files:
            let files = LocalFiles.shared
            // Added Files once it has songs, or while there is nothing else to show.
            if !files.files(in: LocalFileIDs.addedFiles).isEmpty || files.folders.isEmpty {
                row(.localFolder(LocalFileIDs.addedFiles), detail: formatSongCount(files.files(in: LocalFileIDs.addedFiles).count))
            }
            ForEach(files.folders) { folder in
                row(.localFolder(folder.id), detail: formatSongCount(files.files(in: folder.id).count))
            }
            Button {
                addingFiles = true
            } label: {
                Label("Add Songs from Files…", systemImage: "plus")
            }
        }
    }

    private func playlists(_ items: [Music]) -> some View {
        ForEach(items) { playlist in
            row(.playlist(playlist), detail: model.listDetail(of: playlist))
        }
    }

    private func row(_ item: SidebarItem, detail: String? = nil) -> some View {
        NavigationLink(value: item) {
            PageRow(item: item, detail: detail)
        }
        .contextMenu {
            Button("Play", systemImage: "play.fill") { model.play(item) }
            Button("Shuffle", systemImage: "shuffle") { model.play(item, shuffled: true) }
            if case .playlist(let playlist) = item, playlist.source == .local {
                Divider()
                Button("Rename…", systemImage: "pencil") { model.playlistToRename = playlist }
                if let csv = model.playlistCSV(playlist.id) {
                    ShareLink(item: CSVFile(name: csv.fileName, text: csv.text), preview: SharePreview(csv.name)) {
                        Label("Export as CSV…", systemImage: "square.and.arrow.up")
                    }
                }
                Button("Delete Playlist…", systemImage: "trash", role: .destructive) { model.playlistToRemove = playlist }
            }
            if case .localFolder(let id) = item, id != LocalFileIDs.addedFiles {
                Divider()
                Button("Remove Folder…", systemImage: "trash", role: .destructive) { model.localFolderToRemove = model.context(for: item) }
            }
        }
        .swipeActions {
            if case .playlist(let playlist) = item, playlist.source == .local {
                Button("Delete", systemImage: "trash", role: .destructive) { model.playlistToRemove = playlist }
            }
        }
    }

    private func error(of section: SidebarSection) -> String? {
        switch section {
        case .spotify: model.libraryErrors[.spotify]
        case .youtubeMusic: model.libraryErrors[.youtubeMusic]
        case .soundCloud: model.libraryErrors[.soundCloud]
        case .local, .files: nil
        }
    }
}

/// A local playlist as a CSV file, written when it is shared.
struct CSVFile: Transferable {
    let name: String
    let text: String

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { file in
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appendingPathComponent(file.name)
            try Data(file.text.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
        .suggestedFileName { $0.name }
    }
}

/// The Music folder in Unify's Documents, shown in the Files app under On My iPhone › Unify. Songs
/// chosen elsewhere in Files are copied there, as Unify may not read them where they are once
/// it is closed.
enum PhoneMusicFolder {
    static var url: URL {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        return documents.appendingPathComponent("Music", isDirectory: true)
    }

    /// Copies [urls] into the Music folder (each folder as a folder of its own, songs into Songs) and
    /// adds the copies to Local Audio Files.
    @MainActor
    static func importFiles(_ urls: [URL], into model: AppModel) async {
        let base = url
        let copies = await Task.detached { copy(urls, into: base) }.value
        guard !copies.isEmpty else {
            model.notice = Notice(title: "Nothing Added", message: "The items chosen could not be copied to this iPhone.")
            return
        }
        await model.importLocalFiles(copies)
    }

    /// The copies: one per folder, and each song file on its own. Something already inside the Music
    /// folder is used where it is.
    nonisolated static func copy(_ urls: [URL], into base: URL) -> [URL] {
        let manager = FileManager.default
        try? manager.createDirectory(at: base, withIntermediateDirectories: true)
        let songs = base.appendingPathComponent("Songs", isDirectory: true)
        var copies = [URL]()
        for source in urls {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            if source.standardizedFileURL.path.hasPrefix(base.standardizedFileURL.path) {
                copies.append(source)
                continue
            }
            var isDirectory: ObjCBool = false
            guard manager.fileExists(atPath: source.path, isDirectory: &isDirectory) else { continue }
            let folder = isDirectory.boolValue ? base : songs
            try? manager.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = free(folder.appendingPathComponent(source.lastPathComponent))
            do {
                try manager.copyItem(at: source, to: target)
                copies.append(target)
            } catch {
                continue
            }
        }
        return copies
    }

    /// [url], or the same name with a number when it is taken.
    private nonisolated static func free(_ url: URL) -> URL {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return url }
        let name = url.deletingPathExtension().lastPathComponent
        let suffix = url.pathExtension
        for number in 2... {
            let candidate = url.deletingLastPathComponent()
                .appendingPathComponent(suffix.isEmpty ? "\(name) \(number)" : "\(name) \(number).\(suffix)")
            if !manager.fileExists(atPath: candidate.path) { return candidate }
        }
        return url
    }
}
