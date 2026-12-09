import Foundation

/// Reads the CSV files the Android app writes with "Export as CSV" (the Android app's `PlaylistCsv`): a header
/// row, then one row per track with its playlist, source, id, title, artists, album, duration and
/// picture. The id is the track's reference in its source.
enum PlaylistCSV {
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
        guard !tracks.isEmpty else { throw Failure(message: "None of the songs in this file can be played on the Mac.") }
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
