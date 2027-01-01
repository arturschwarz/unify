import CryptoKit
import XCTest

/// Contracts checked with hand-built messages (doubles). Nothing here talks to Spotify.
final class SpotifyTests: XCTestCase {
    func testProtoRoundTrip() throws {
        let data = proto { message in
            message.int(1, 3)
            message.int(2, -2)
            message.string(3, "hello")
            message.message(4) { $0.string(1, "inner") }
            message.message(4) { $0.string(1, "second") }
            message.bool(5, true)
        }
        let decoded = try Proto(data)
        XCTAssertEqual(decoded.number(1), 3)
        XCTAssertEqual(decoded.number(2), -2)
        XCTAssertEqual(decoded.text(3), "hello")
        XCTAssertEqual(decoded.messages(4).compactMap { $0.text(1) }, ["inner", "second"])
        XCTAssertEqual(decoded.number(5), 1)
    }

    func testZigZag() {
        XCTAssertEqual(unZigZag(0), 0)
        XCTAssertEqual(unZigZag(1), -1)
        XCTAssertEqual(unZigZag(2), 1)
        XCTAssertEqual(unZigZag(808), 404)
        XCTAssertEqual(unZigZag(807), -404)
    }

    func testTruncatedProtoThrows() {
        XCTAssertThrowsError(try Proto(Data([0x0a, 0x05, 0x61])))
    }

    func testGIDBase62RoundTrip() throws {
        var one = Data(repeating: 0, count: 16)
        one[15] = 1
        XCTAssertEqual(SpotifyIDs.uri(kind: "track", gid: one), "spotify:track:0000000000000000000001")
        XCTAssertNil(SpotifyIDs.uri(kind: "track", gid: Data(repeating: 1, count: 15)))
        for _ in 0..<50 {
            let gid = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
            let uri = try XCTUnwrap(SpotifyIDs.uri(kind: "track", gid: gid))
            let id = String(uri.split(separator: ":")[2])
            XCTAssertEqual(id.count, 22)
            XCTAssertEqual(decodeBase62(id), gid)
        }
    }

    /// The change that adds songs, read back field by field as Playlist4 reads it.
    func testAddingSongsIsOneDeltaOnTheRevisionRead() throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000.5)
        let revision = Data([0, 0, 0, 7, 0xAB, 0xCD])
        let uris = ["spotify:track:4uLU6hMCjMI75M1A2tKUQC", "spotify:track:0eGsygTp906u18L0Oimnem", "spotify:track:4uLU6hMCjMI75M1A2tKUQC"]
        let data = SpotifyPlaylistChanges.listChanges(revision: revision, ops: [SpotifyPlaylistChanges.add(uris, now: now)],
                                                       username: "listener", now: now)
        let changes = try Proto(data)
        XCTAssertEqual(changes.bytes(1), revision)
        let deltas = changes.messages(2)
        XCTAssertEqual(deltas.count, 1)
        let delta = try XCTUnwrap(deltas.first)
        XCTAssertEqual(delta.bytes(1), revision)
        XCTAssertEqual(delta.message(4)?.text(1), "listener")
        XCTAssertEqual(delta.message(4)?.number(2), 1_765_000_000_500)
        let ops = delta.messages(2)
        XCTAssertEqual(ops.count, 1)
        XCTAssertEqual(ops.first?.number(1), SpotifyPlaylistChanges.addKind)
        let add = try XCTUnwrap(ops.first?.message(2))
        XCTAssertEqual(add.number(4), 1, "added at the end")
        XCTAssertNil(add.number(5))
        let items = add.messages(2)
        XCTAssertEqual(items.compactMap { $0.text(1) }, uris, "in order, duplicates kept")
        XCTAssertEqual(items.first?.message(2)?.number(2), 1_765_000_000_500)
    }

    /// Liking and unliking are one Collection v2 item each, the unlike marked removed.
    func testALikeIsOneItemOfTheCollection() throws {
        let now = Date(timeIntervalSince1970: 1_765_000_000.9)
        let like = try Proto(SpotifyCollectionWrite.body(username: "listener", uri: "spotify:track:4uLU6hMCjMI75M1A2tKUQC", liked: true, now: now))
        XCTAssertEqual(like.text(1), "listener")
        XCTAssertEqual(like.text(2), "collection")
        let items = like.messages(3)
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.text(1), "spotify:track:4uLU6hMCjMI75M1A2tKUQC")
        XCTAssertEqual(items.first?.number(2), 1_765_000_000, "seconds")
        XCTAssertNil(items.first?.number(3))

        let unlike = try Proto(SpotifyCollectionWrite.body(username: "listener", uri: "spotify:track:4uLU6hMCjMI75M1A2tKUQC", liked: false, now: now))
        XCTAssertEqual(unlike.messages(3).first?.number(3), 1, "removed")
    }

    func testAChangeWithoutARevisionLeavesItOut() throws {
        let data = SpotifyPlaylistChanges.listChanges(revision: nil, ops: [], username: "listener", now: Date())
        let changes = try Proto(data)
        XCTAssertNil(changes.bytes(1))
        XCTAssertNil(changes.messages(2).first?.bytes(1))
    }

    func testCanonicalURI() {
        XCTAssertEqual(SpotifyIDs.canonical("spotify:user:someone:playlist:37i9dQZF1DXcBWIGoYBM5M"), "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M")
        XCTAssertNil(SpotifyIDs.canonical("spotify:episode:37i9dQZF1DXcBWIGoYBM5M"))
        XCTAssertNil(SpotifyIDs.canonical("spotify:track:short"))
    }

    func testLargestImage() {
        let small = "https://i.scdn.co/image/ab67616d00004851" + String(repeating: "a", count: 24)
        XCTAssertEqual(SpotifyIDs.largestImage(small)?.absoluteString, "https://i.scdn.co/image/ab67616d0000b273" + String(repeating: "a", count: 24))
    }

    func testHashcashSolutionMeetsTheCondition() async throws {
        let prefix = Data((0..<16).map { _ in UInt8.random(in: 0...255) })
        let context = Data("login-context".utf8)
        let suffix = try await Hashcash.solve(context: context, prefix: prefix, bits: 10)
        XCTAssertEqual(suffix.count, 16)
        // Independent check of the condition: trailing zero bits of the digest's last 8 bytes.
        let digest = Array(Insecure.SHA1.hash(data: prefix + suffix))
        let last = digest[12..<20].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        XCTAssertGreaterThanOrEqual(last.trailingZeroBitCount, 10)
        // The suffix starts with seed + counter and ends with the counter.
        let seed = Array(Insecure.SHA1.hash(data: context))[12..<20].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let first = suffix.prefix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        let counter = suffix.suffix(8).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
        XCTAssertEqual(first, seed &+ counter)
    }

    func testRootlistSkipsFoldersAndRemovedPlaylists() throws {
        let kept = "spotify:playlist:37i9dQZF1DXcBWIGoYBM5M"
        let removed = "spotify:playlist:1111111111111111111111"
        let data = proto { list in
            list.int(2, 3)
            list.message(5) { contents in
                contents.int(1, 0)
                contents.message(3) { $0.string(1, "spotify:start-group:abc:Folder") }
                contents.message(3) { $0.string(1, kept) }
                contents.message(3) { $0.string(1, removed) }
                contents.message(4) { _ in }
                contents.message(4) { meta in
                    meta.message(2) { $0.string(1, "Road trip") }
                    meta.int(3, 42)
                    meta.string(5, "owner")
                }
                contents.message(4) { meta in meta.int(9, 808) }
            }
        }
        let page = try SpotifyDecoding.rootlistPage(data)
        XCTAssertEqual(page.items.map(\.id), [kept])
        XCTAssertEqual(page.items.first?.title, "Road trip")
        XCTAssertEqual(page.items.first?.subtitle, "42 songs")
        XCTAssertEqual(page.items.first?.owner, "owner")
        XCTAssertEqual(page.rawCount, 3)
        XCTAssertFalse(page.hasMore)
    }

    func testTrackMetadataDecodesZigZagDurationAndAlbum() throws {
        var gid = Data(repeating: 0, count: 16)
        gid[15] = 7
        var albumGID = Data(repeating: 0, count: 16)
        albumGID[15] = 9
        let cover = Data(repeating: 0xab, count: 20)
        let track = try Proto(proto { track in
            track.bytes(1, gid)
            track.string(2, "Song")
            track.message(3) { album in
                album.bytes(1, albumGID)
                album.string(2, "Record")
                album.message(17) { group in group.message(1) { image in image.bytes(1, cover); image.int(3, 1280) } }
            }
            track.message(4) { $0.string(2, "Artist A") }
            track.message(4) { $0.string(2, "Artist B") }
            track.int(7, 2 * 215_000)
        })
        let music = try XCTUnwrap(SpotifyDecoding.track(track))
        XCTAssertEqual(music.id, "spotify:track:0000000000000000000007")
        XCTAssertEqual(music.subtitle, "Artist A, Artist B")
        XCTAssertEqual(music.album, "Record")
        XCTAssertEqual(music.durationMs, 215_000)
        XCTAssertEqual(music.imageURL?.absoluteString, "https://i.scdn.co/image/" + cover.hex)
    }

    private func gid(_ last: UInt8) -> Data {
        var gid = Data(repeating: 0, count: 16)
        gid[15] = last
        return gid
    }

    func testTrackCreditsLinkEachArtist() throws {
        let track = try Proto(proto { track in
            track.bytes(1, gid(7))
            track.message(4) { $0.bytes(1, self.gid(1)); $0.string(2, "Tyler, The Creator") }
            track.message(4) { $0.string(2, "Without an ID") }
            track.message(4) { $0.bytes(1, self.gid(2)); $0.string(2, "Kali Uchis") }
        })
        let credits = SpotifyDecoding.trackArtists(track)
        XCTAssertEqual(credits.map(\.name), ["Tyler, The Creator", "Kali Uchis"])
        XCTAssertEqual(credits.map(\.uri), ["spotify:artist:0000000000000000000001", "spotify:artist:0000000000000000000002"])
    }

    func testArtistSectionsTakeTheRegionsTopTracksAndTheReleaseGroups() throws {
        let artist = try Proto(proto { artist in
            artist.bytes(1, gid(1))
            artist.string(2, "Artist")
            artist.message(4) { top in top.string(1, "US"); top.message(2) { $0.bytes(1, self.gid(10)) } }
            artist.message(4) { top in top.string(1, "DE"); top.message(2) { $0.bytes(1, self.gid(11)) }; top.message(2) { $0.bytes(1, self.gid(12)) } }
            artist.message(5) { group in group.message(1) { $0.bytes(1, self.gid(20)) }; group.message(1) { $0.bytes(1, self.gid(21)) } }
            artist.message(5) { group in group.message(1) { $0.bytes(1, self.gid(22)) } }
            artist.message(6) { group in group.message(1) { $0.bytes(1, self.gid(30)) } }
        })
        let german = SpotifyDecoding.artistSections(artist, region: "de")
        XCTAssertEqual(german.topTracks, ["spotify:track:000000000000000000000b", "spotify:track:000000000000000000000c"])
        XCTAssertEqual(german.albums, ["spotify:album:000000000000000000000k", "spotify:album:000000000000000000000l",
                                       "spotify:album:000000000000000000000m"])
        XCTAssertEqual(german.singles, ["spotify:album:000000000000000000000u"])
        XCTAssertEqual(SpotifyDecoding.artistSections(artist, region: "FR").topTracks, ["spotify:track:000000000000000000000a"],
                       "another region: the first list")
        XCTAssertEqual(SpotifyDecoding.artistSections(artist, region: nil).topTracks, ["spotify:track:000000000000000000000a"])
    }

    func testArtistPageExtensionsListTracksAndReleases() throws {
        let track = "spotify:track:0000000000000000000007"
        let album = "spotify:album:0000000000000000000009"
        let top = try Proto(proto { section in
            section.message(1) { list in
                list.message(1) { $0.string(1, track) }
                list.message(1) { $0.string(1, "spotify:episode:0000000000000000000008") }
                list.message(1) { $0.string(1, "not a uri") }
            }
        })
        XCTAssertEqual(SpotifyDecoding.topPlayables(top), [track], "tracks only")
        let releases = try Proto(proto { section in
            section.message(1) { $0.string(1, album) }
            section.message(1) { $0.string(1, track) }
        })
        XCTAssertEqual(SpotifyDecoding.popularReleases(releases), [album], "albums only")
    }

    func testAlbumTracksFollowItsDiscs() throws {
        let album = try Proto(proto { album in
            album.bytes(1, gid(9))
            album.message(11) { disc in disc.int(1, 1); disc.message(3) { $0.bytes(1, self.gid(1)) }; disc.message(3) { $0.bytes(1, self.gid(2)) } }
            album.message(11) { disc in disc.int(1, 2); disc.message(3) { $0.bytes(1, self.gid(3)) } }
        })
        XCTAssertEqual(SpotifyDecoding.albumTrackURIs(album).map { String($0.suffix(1)) }, ["1", "2", "3"])
    }

    func testMonthlyListenersAndReleaseYears() {
        XCTAssertEqual(SpotifyDecoding.monthlyListeners(["monthlyListeners": 27_382]), 27_382)
        XCTAssertNil(SpotifyDecoding.monthlyListeners(["monthlyListeners": 0]))
        XCTAssertNil(SpotifyDecoding.monthlyListeners(["artistGid": "abc"]))

        func album(_ id: String, _ year: String) -> Music {
            Music(id: "spotify:album:\(id)", title: id, subtitle: "Artist", kind: .album, note: year)
        }
        let albums = [album("a", "2019"), album("b", ""), album("c", "2023"), album("d", "2019")]
        XCTAssertEqual(SpotifyDecoding.newestFirst(albums).map(\.title), ["c", "a", "d", "b"], "a year's keep their order, none last")
        XCTAssertEqual(SpotifyDecoding.release(albums[0]).subtitle, "2019", "a release shows its year")
        XCTAssertEqual(SpotifyDecoding.release(albums[1]).subtitle, "Artist", "or who made it without one")
    }

    func testArtistNamesAreComparedWithoutCaseOrAccents() {
        XCTAssertEqual(SpotifyDecoding.nameKey(" Beyoncé "), SpotifyDecoding.nameKey("BEYONCE"))
        XCTAssertNotEqual(SpotifyDecoding.nameKey("Adele"), SpotifyDecoding.nameKey("Adeles"))
    }

    func testEachSpotifyCreditIsALinkOtherServicesKeepTheirCreditWhole() {
        let spotify = Music(id: "spotify:track:1", title: "Song", subtitle: "sadance, N!GHT", kind: .track)
        XCTAssertEqual(spotify.artistNames, ["sadance", "N!GHT"])
        let youtube = Music(id: "ytm:track:1", title: "Song", subtitle: "Simon & Garfunkel, Live", kind: .track)
        XCTAssertEqual(youtube.artistNames, ["Simon & Garfunkel, Live"])
        XCTAssertEqual(Music(id: "file:track:1", title: "Song", subtitle: " ", kind: .track).artistNames, [], "no artist, no link")
        XCTAssertEqual(Music(id: "spotify:album:1", title: "Album", subtitle: "A, B", kind: .album).artistNames, [], "tracks only")
    }

    func testMetadataExtensionsSkipRefusedEntities() throws {
        let good = "spotify:track:0000000000000000000007"
        let refused = "spotify:track:0000000000000000000008"
        let data = proto { response in
            response.message(2) { array in
                array.message(1) { $0.int(1, 200) }
                array.message(3) { entity in
                    entity.message(1) { $0.int(1, 200) }
                    entity.string(2, good)
                    entity.message(3) { $0.bytes(2, Data([1, 2, 3])) }
                }
                array.message(3) { entity in
                    entity.message(1) { $0.int(1, 404) }
                    entity.string(2, refused)
                    entity.message(3) { $0.bytes(2, Data([4])) }
                }
            }
        }
        XCTAssertEqual(try SpotifyDecoding.metadataExtensions(data), [good: Data([1, 2, 3])])
    }

    func testProfileReadsDisplayNameAndPicture() {
        let wrapped: JSONObject = ["profile": ["name": "Alex", "image_url": "https://i.scdn.co/image/ab6775700000ee85aa"]]
        let profile = SpotifyDecoding.profile(wrapped, username: "examplelistener")
        XCTAssertEqual(profile.displayName, "Alex")
        XCTAssertEqual(profile.imageURL?.host, "i.scdn.co")

        let listed: JSONObject = ["display_name": "  ", "name": "Julia", "images": [["url": "https://evil.example/a.jpg"], ["url": "https://i.scdn.co/image/b"]]]
        let other = SpotifyDecoding.profile(listed, username: "julia")
        XCTAssertEqual(other.displayName, "Julia", "a blank name is skipped")
        XCTAssertEqual(other.imageURL?.lastPathComponent, "b", "only Spotify's image hosts are used")

        XCTAssertNil(SpotifyDecoding.profile([:], username: "x").displayName)
    }

    func testPlaylistCoverIsAGridOfFourAlbumsOrTheFirstOne() {
        func track(_ n: Int, image: String?) -> Music {
            Music(id: "spotify:track:\(n)", title: "\(n)", subtitle: "", kind: .track, imageURL: image.flatMap { URL(string: "https://i.scdn.co/image/\($0)") })
        }
        let sameAlbum = [track(1, image: "a"), track(2, image: "a"), track(3, image: nil), track(4, image: "b"), track(5, image: "c")]
        XCTAssertEqual(playlistCover(from: sameAlbum).map(\.lastPathComponent), ["a"], "three albums are not enough for a grid")
        let four = sameAlbum + [track(6, image: "b"), track(7, image: "d"), track(8, image: "e")]
        XCTAssertEqual(playlistCover(from: four).map(\.lastPathComponent), ["a", "b", "c", "d"], "the first four different albums, in order")
        XCTAssertEqual(playlistCover(from: []), [])
    }

    func testSearchFindsPublicPlaylists() throws {
        let albums = ["a", "b", "c", "d"].map { String(repeating: $0, count: 40) }
        let data = proto { response in
            response.message(1) { hit in
                hit.string(1, "spotify:playlist:37i9dQZF1DXbTxeAdrVG2l")
                hit.string(2, "90s Party")
                hit.string(3, "spotify:mosaic:" + albums.joined(separator: ":"))
                hit.message(7) { $0.int(3, 150) }
            }
        }
        let found = try XCTUnwrap(SpotifyDecoding.search(data).first)
        XCTAssertEqual(found.kind, .playlist)
        XCTAssertEqual(found.title, "90s Party")
        XCTAssertEqual(found.subtitle, "150 songs")
        XCTAssertEqual(found.imageURL?.absoluteString, "https://mosaic.scdn.co/640/" + albums.joined())
    }

    func testSearchLeavesOutVideoEntries() throws {
        let data = proto { response in
            response.message(1) { hit in
                hit.string(1, "spotify:track:0000000000000000000007")
                hit.string(2, "Audio")
                hit.message(5) { track in
                    track.message(4) { $0.string(2, "Singer") }
                    track.message(18) { $0.int(1, 200) }
                }
            }
            response.message(1) { hit in
                hit.string(1, "spotify:track:0000000000000000000008")
                hit.string(2, "Video")
                hit.message(5) { $0.int(14, 3) }
            }
        }
        let results = try SpotifyDecoding.search(data)
        XCTAssertEqual(results.map(\.title), ["Audio"])
        XCTAssertEqual(results.first?.durationMs, 200_000)
        XCTAssertEqual(results.first?.subtitle, "Singer")
    }

    private func decodeBase62(_ text: String) -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        for character in text {
            var carry = SpotifyIDs.base62.firstIndex(of: character)!
            for index in stride(from: 15, through: 0, by: -1) {
                let value = Int(bytes[index]) * 62 + carry
                bytes[index] = UInt8(value & 0xff)
                carry = value >> 8
            }
        }
        return Data(bytes)
    }
}
