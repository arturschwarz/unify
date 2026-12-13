import Foundation

/// The CSV files the Android app writes with "Export as CSV" (the Android app's `PlaylistCsv`): a header
/// row, then one row per track with its playlist, source, id, title, artists, album, duration,
/// picture and link. The id is the track's reference in its source. Unify reads them and writes them
/// the same way, so either app opens the other's.
enum PlaylistCSV {
    static let header = ["playlist", "source", "id", "title", "artists", "album", "duration_ms", "image_url", "url"]

    /// [tracks] as the playlist [name], as the Android app writes it: rows end in CRLF, and a field is
    /// quoted where it holds a comma, a quote or a line break, or begins or ends with a space.
    /// [fileURL] gives where an audio file on this Mac is, for its row's link.
    static func write(name: String, tracks: [Music], fileURL: (Music) -> URL? = { _ in nil }) -> String {
        var text = row(header)
        for track in tracks {
            text += row([name, sourceName(track.source), track.id, track.title, track.subtitle, track.album,
                         track.durationMs > 0 ? "\(track.durationMs)" : "", track.imageURL?.absoluteString ?? "",
                         link(track, fileURL: fileURL)])
        }
        return text
    }

    /// The source column's names, the Android app's.
    static func sourceName(_ source: MusicSource) -> String {
        switch source {
        case .spotify: "spotify"
        case .youtubeMusic: "youtube_music"
        case .soundCloud: "soundcloud"
        case .local, .file: "local"
        }
    }

    private static func link(_ track: Music, fileURL: (Music) -> URL?) -> String {
        if track.id.hasPrefix("spotify:track:") { return "https://open.spotify.com/track/" + track.id.dropFirst("spotify:track:".count) }
        if track.id.hasPrefix(YouTubeIDs.track) { return "https://music.youtube.com/watch?v=" + track.id.dropFirst(YouTubeIDs.track.count) }
        if track.isLocalFile { return fileURL(track)?.absoluteString ?? "" }
        return ""
    }

    private static func row(_ values: [String]) -> String {
        values.map { value in
            let quoted = value.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" } || value != value.trimmingCharacters(in: .whitespaces)
            return quoted ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
        }.joined(separator: ",") + "\r\n"
    }

    struct Imported: Equatable {
        let name: String
        let tracks: [Music]
        /// Rows left out: files on the phone, add-on tracks and rows without a usable id.
        let skipped: Int
    }

    struct Failure: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    static func read(_ data: Data, fallbackName: String) throws -> Imported {
        guard let text = String(data: data, encoding: .utf8) else { throw Failure(message: "The file is not UTF-8 text.") }
        return try read(text, fallbackName: fallbackName)
    }

    static func read(_ text: String, fallbackName: String) throws -> Imported {
        let rows = parse(text.hasPrefix("\u{FEFF}") ? String(text.dropFirst()) : text)
            .filter { row in row.contains { !$0.trimmed.isEmpty } }
        guard let header = rows.first?.map({ $0.trimmed.lowercased() }) else { throw Failure(message: "The file is empty.") }
        guard header.contains("id") else { throw Failure(message: "This file is not an exported playlist.") }

        func value(_ row: [String], _ column: String) -> String {
            guard let index = header.firstIndex(of: column), index < row.count else { return "" }
            return row[index].trimmed
        }

        let body = rows.dropFirst()
        let tracks = body.compactMap { row -> Music? in
            let id = value(row, "id")
            guard isPlayable(id) else { return nil }
            let title = value(row, "title")
            let image = value(row, "image_url")
            return Music(
                id: id, title: title.isEmpty ? String(id.split(separator: ":").last ?? "") : title,
                subtitle: value(row, "artists"), kind: .track,
                imageURL: image.hasPrefix("https://") ? URL(string: image) : nil,
                durationMs: max(0, Int(value(row, "duration_ms")) ?? 0), album: value(row, "album")
            )
        }
        guard !tracks.isEmpty else { throw Failure(message: "None of the songs in this file can be played on the \(deviceName).") }
        let name = body.lazy.map { value($0, "playlist") }.first { !$0.isEmpty } ?? fallbackName
        return Imported(name: name, tracks: tracks, skipped: body.count - tracks.count)
    }

    /// Whether the Mac can play the track an id names.
    private static func isPlayable(_ id: String) -> Bool {
        for prefix in ["spotify:track:", YouTubeIDs.track] where id.hasPrefix(prefix) { return id.count > prefix.count }
        if id.hasPrefix(SoundCloudIDs.track) { return Int64(id.dropFirst(SoundCloudIDs.track.count)) != nil }
        return false
    }

    /// RFC 4180: quoted fields may hold commas, quotes and line breaks. Read by code point, since
    /// Swift treats "\r\n" as one character.
    static func parse(_ text: String) -> [[String]] {
        var rows = [[String]]()
        var row = [String]()
        var field = String.UnicodeScalarView()
        var quoted = false
        let scalars = Array(text.unicodeScalars)
        var index = 0

        func endField() {
            row.append(String(field))
            field = String.UnicodeScalarView()
        }

        while index < scalars.count {
            let scalar = scalars[index]
            if quoted {
                if scalar != "\"" {
                    field.append(scalar)
                } else if index + 1 < scalars.count, scalars[index + 1] == "\"" {
                    field.append(scalar)
                    index += 1
                } else {
                    quoted = false
                }
            } else {
                switch scalar {
                case "\"": quoted = true
                case ",": endField()
                case "\r": break
                case "\n":
                    endField()
                    rows.append(row)
                    row = []
                default: field.append(scalar)
                }
            }
            index += 1
        }
        if !field.isEmpty || !row.isEmpty {
            endField()
            rows.append(row)
        }
        return rows
    }
}
