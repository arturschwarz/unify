import AVFoundation
import Foundation
import Observation
import UniformTypeIdentifiers

/// An audio file on this Mac that was added to Unify. The file stays where it is: Unify keeps its
/// path and a bookmark, which finds it again after it was moved or renamed on the same disk.
struct LocalFile: Codable, Identifiable, Equatable {
    /// The track as lists show it: title, artist, album and length from the file's tags.
    var music: Music
    var path: String
    var bookmark: Data?
    var addedAt: Date
    /// The added folder the file was found in; nil for a file added on its own ("Added Files").
    var folder: String?

    var id: String { music.id }
}

/// A folder on this Mac whose audio files Unify lists, its subfolders included. It is searched again
/// whenever its page opens, so files put in it later appear and deleted ones drop out.
struct LocalFolder: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var path: String
    var bookmark: Data?
    var addedAt: Date
}

/// Why a local file cannot play.
struct LocalFileFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// The audio files added to Unify, by folder. Files chosen on their own go to "Added Files"; a chosen
/// folder is searched for audio files and listed as a folder of its own. Files play from where they
/// are, always without the network, and count as downloaded wherever they are listed.
@MainActor
@Observable
final class LocalFiles {
    /// Under tests: a library and artwork folder of their own.
    static let shared = NSClassFromString("XCTestCase") != nil
        ? LocalFiles(folder: FileManager.default.temporaryDirectory.appendingPathComponent("unify-local-files-\(UUID().uuidString)", isDirectory: true))
        : LocalFiles(folder: AppFiles.url("Local Files"))

    static let addedFilesName = "Added Files"

    private(set) var folders: [LocalFolder]
    private(set) var all: [LocalFile]
    @ObservationIgnored private let file: URL
    /// The cover art found in the files' tags, one picture per file.
    @ObservationIgnored private let artwork: URL

    private struct Library: Codable {
        var folders: [LocalFolder]
        var files: [LocalFile]
    }

    init(folder: URL) {
        file = folder.appendingPathComponent("local-files.json")
        artwork = folder.appendingPathComponent("Artwork", isDirectory: true)
        try? FileManager.default.createDirectory(at: artwork, withIntermediateDirectories: true)
        // Read here rather than with `AppFiles.read`, which moves a file it cannot decode aside: the
        // library kept before folders (a plain list, every file added on its own) must still be read.
        let data = try? Data(contentsOf: file)
        if let data, let library = try? JSONDecoder().decode(Library.self, from: data) {
            folders = library.folders
            all = library.files
        } else if let data, let files = try? JSONDecoder().decode([LocalFile].self, from: data) {
            folders = []
            all = files
        } else {
            folders = []
            all = AppFiles.read(Library.self, from: file)?.files ?? []
        }
    }

    var tracks: [Music] { all.map(\.music) }

    func file(_ id: String) -> LocalFile? { all.first { $0.id == id } }

    func folder(_ id: String) -> LocalFolder? { folders.first { $0.id == id } }

    /// The files of a folder in the order found, or of Added Files in the order added.
    func files(in folderID: String) -> [LocalFile] {
        let folder = folderID == LocalFileIDs.addedFiles ? nil : folderID
        return all.filter { $0.folder == folder }
    }

    /// The name a folder is listed under.
    func name(of folderID: String) -> String {
        folderID == LocalFileIDs.addedFiles ? Self.addedFilesName : folder(folderID)?.name ?? "Folder"
    }

    /// A folder as the sidebar, the player and the listening history name it.
    func music(of folderID: String) -> Music {
        Music(id: folderID, title: name(of: folderID), subtitle: formatSongCount(files(in: folderID).count), kind: .playlist)
    }

    /// Where the file of [trackID] is now, or nil when it is gone. A file that was moved is found
    /// through its bookmark, and its new place is kept.
    func url(for trackID: String) -> URL? {
        guard let index = all.firstIndex(where: { $0.id == trackID }) else { return nil }
        let entry = all[index]
        if FileManager.default.fileExists(atPath: entry.path) { return URL(fileURLWithPath: entry.path) }
        if let moved = Self.relocated(entry.path), FileManager.default.fileExists(atPath: moved) {
            all[index].path = moved
            save()
            return URL(fileURLWithPath: moved)
        }
        guard let found = Self.resolve(entry.bookmark) else { return nil }
        all[index].path = found.url.path
        if found.stale { all[index].bookmark = try? found.url.bookmarkData() }
        save()
        return found.url
    }

    /// Where a folder is now, or nil when it cannot be found (deleted, or on a disk not connected).
    func url(ofFolder id: String) -> URL? {
        guard let index = folders.firstIndex(where: { $0.id == id }) else { return nil }
        let entry = folders[index]
        var isDirectory: ObjCBool = false
        if FileManager.default.fileExists(atPath: entry.path, isDirectory: &isDirectory), isDirectory.boolValue {
            return URL(fileURLWithPath: entry.path, isDirectory: true)
        }
        if let moved = Self.relocated(entry.path), FileManager.default.fileExists(atPath: moved, isDirectory: &isDirectory),
           isDirectory.boolValue {
            folders[index].path = moved
            save()
            return URL(fileURLWithPath: moved, isDirectory: true)
        }
        guard let found = Self.resolve(entry.bookmark) else { return nil }
        folders[index].path = found.url.path
        if found.stale { folders[index].bookmark = try? found.url.bookmarkData() }
        save()
        return found.url
    }

    // MARK: Adding

    /// What adding gave: the tracks of every audio file found (new or known, in order, for a playlist
    /// they go to), the folders added, and the names of the files that cannot play.
    struct Addition {
        var tracks: [Music] = []
        var folders: [String] = []
        var skipped: [String] = []
    }

    /// Adds [urls]: each folder among them as a folder of its own, searched for audio files; each
    /// audio file to Added Files. Nothing already added is added twice.
    func add(_ urls: [URL]) async -> Addition {
        var result = Addition()
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                let (id, found) = await add(folder: url)
                result.folders.append(id)
                result.tracks += found.tracks
                result.skipped += found.skipped
            } else if Self.isAudio(url) {
                let path = url.standardizedFileURL.path
                if let known = all.first(where: { $0.path == path }) {
                    result.tracks.append(known.music)
                } else if let entry = await read(url, folder: nil) {
                    all.append(entry)
                    result.tracks.append(entry.music)
                } else {
                    result.skipped.append(url.lastPathComponent)
                }
            }
        }
        save()
        return result
    }

    /// Adds [url] as a folder (or searches it again when it is one already) and returns its id.
    private func add(folder url: URL) async -> (String, Addition) {
        let path = url.standardizedFileURL.path
        let id: String
        if let known = folders.first(where: { $0.path == path }) {
            id = known.id
        } else {
            id = LocalFileIDs.folder + UUID().uuidString.lowercased()
            folders.append(LocalFolder(id: id, name: url.lastPathComponent, path: path, bookmark: try? url.bookmarkData(), addedAt: Date()))
        }
        return (id, await scan(id, at: url).found)
    }

    /// Searches a folder again: audio files new in it are added, files no longer in it are taken out.
    /// A folder that cannot be found is left as it is. Returns the ids of the files taken out.
    @discardableResult
    func rescan(_ folderID: String) async -> [String] {
        guard let url = url(ofFolder: folderID) else { return [] }
        let gone = await scan(folderID, at: url).gone
        save()
        return gone
    }

    private func scan(_ folderID: String, at url: URL) async -> (found: Addition, gone: [String]) {
        var found = Addition()
        let files = await Task.detached { Self.audioFiles(in: url) }.value
        var present = Set<String>()
        for file in files {
            let path = file.standardizedFileURL.path
            present.insert(path)
            if let index = all.firstIndex(where: { $0.path == path }) {
                // A file added on its own moves into the folder it turns out to be in; one already in
                // another added folder stays there.
                if all[index].folder == nil { all[index].folder = folderID }
                found.tracks.append(all[index].music)
            } else if let entry = await read(file, folder: folderID) {
                all.append(entry)
                found.tracks.append(entry.music)
            } else {
                found.skipped.append(file.lastPathComponent)
            }
        }
        let gone = all.filter { $0.folder == folderID && !present.contains($0.path) }.map(\.id)
        removeEntries(Set(gone))
        return (found, gone)
    }

    // MARK: Removing

    /// Takes files out of the library; the files themselves are not touched.
    func remove(_ ids: Set<String>) {
        removeEntries(ids)
        save()
    }

    /// Stops listing a folder; its files leave the library, and stay on disk. Returns their ids.
    @discardableResult
    func removeFolder(_ id: String) -> [String] {
        let ids = all.filter { $0.folder == id }.map(\.id)
        removeEntries(Set(ids))
        folders.removeAll { $0.id == id }
        save()
        return ids
    }

    private func removeEntries(_ ids: Set<String>) {
        let gone = all.filter { ids.contains($0.id) }
        guard !gone.isEmpty else { return }
        all.removeAll { ids.contains($0.id) }
        for entry in gone {
            if let cover = entry.music.imageURL, cover.isFileURL, cover.path.hasPrefix(artwork.path) {
                try? FileManager.default.removeItem(at: cover)
            }
        }
    }

    // MARK: Files

    /// The audio files in [folder] and its subfolders, in name order.
    nonisolated static func audioFiles(in folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentTypeKey]
        let inside = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])?
            .compactMap { $0 as? URL } ?? []
        return inside.filter(isAudio).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    nonisolated static func isAudio(_ url: URL) -> Bool {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType ?? UTType(filenameExtension: url.pathExtension)
        return type?.conforms(to: .audio) == true
    }

    /// On the iPhone the app's own folder moves with each update: a path inside its Documents folder,
    /// at the same place in the Documents folder it has now. Nil on the Mac, where nothing moves so.
    nonisolated static func relocated(_ path: String) -> String? {
        #if os(iOS)
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first,
              let range = path.range(of: "/Documents/") else { return nil }
        let moved = documents.appendingPathComponent(String(path[range.upperBound...])).path
        return moved == path ? nil : moved
        #else
        return nil
        #endif
    }

    private nonisolated static func resolve(_ bookmark: Data?) -> (url: URL, stale: Bool)? {
        guard let bookmark else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil,
                                 bookmarkDataIsStale: &stale),
              FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, stale)
    }

    /// The library entry of [url] from its tags, or nil when AVFoundation cannot play it.
    private func read(_ url: URL, folder: String?) async -> LocalFile? {
        let asset = AVURLAsset(url: url)
        guard let (playable, duration, metadata) = try? await asset.load(.isPlayable, .duration, .commonMetadata), playable,
              let audio = try? await asset.loadTracks(withMediaType: .audio), !audio.isEmpty else { return nil }
        func text(_ identifier: AVMetadataIdentifier) async -> String? {
            let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: identifier).first
            let value = try? await item?.load(.stringValue)
            return value?.trimmed.isEmpty == false ? value?.trimmed : nil
        }
        let id = LocalFileIDs.track + UUID().uuidString.lowercased()
        var cover: URL?
        if let item = AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork).first,
           let data = try? await item.load(.dataValue), !data.isEmpty {
            let target = artwork.appendingPathComponent(String(id.dropFirst(LocalFileIDs.track.count)))
            if (try? data.write(to: target)) != nil { cover = target }
        }
        let seconds = duration.seconds
        let music = Music(id: id, title: await text(.commonIdentifierTitle) ?? url.deletingPathExtension().lastPathComponent,
                          subtitle: await text(.commonIdentifierArtist) ?? "", kind: .track, imageURL: cover,
                          durationMs: seconds.isFinite ? Int(seconds * 1000) : 0, album: await text(.commonIdentifierAlbumName) ?? "")
        return LocalFile(music: music, path: url.standardizedFileURL.path, bookmark: try? url.bookmarkData(), addedAt: Date(), folder: folder)
    }

    private func save() {
        AppFiles.write(Library(folders: folders, files: all), to: file)
    }
}
