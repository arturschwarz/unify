import XCTest

/// What follows a track in the queue under each repeat mode. Pure values: no playback.
final class QueueTests: XCTestCase {
    func testWithoutRepeatTheQueueEnds() {
        XCTAssertEqual(RepeatMode.off.following(0, count: 3, automatic: true), 1)
        XCTAssertNil(RepeatMode.off.following(2, count: 3, automatic: true))
        XCTAssertNil(RepeatMode.off.following(2, count: 3, automatic: false), "Next does nothing at the end")
    }

    func testRepeatAllGoesBackToTheFirstTrack() {
        XCTAssertEqual(RepeatMode.all.following(1, count: 3, automatic: true), 2)
        XCTAssertEqual(RepeatMode.all.following(2, count: 3, automatic: true), 0)
        XCTAssertEqual(RepeatMode.all.following(2, count: 3, automatic: false), 0)
        XCTAssertEqual(RepeatMode.all.following(0, count: 1, automatic: true), 0, "a single track plays again")
    }

    func testRepeatOneHoldsATrackOnlyAsItEnds() {
        XCTAssertEqual(RepeatMode.one.following(1, count: 3, automatic: true), 1)
        XCTAssertEqual(RepeatMode.one.following(1, count: 3, automatic: false), 2, "Next still moves on")
        XCTAssertNil(RepeatMode.one.following(2, count: 3, automatic: false))
    }

    func testTheButtonCyclesThroughTheModes() {
        XCTAssertEqual(RepeatMode.off.cycled, .all)
        XCTAssertEqual(RepeatMode.all.cycled, .one)
        XCTAssertEqual(RepeatMode.one.cycled, .off)
        XCTAssertNil(RepeatMode.off.following(0, count: 0, automatic: true))
    }

    func testAShuffledOrderStartsWithTheCurrentSongAndHoldsEachOnce() {
        for first in 0..<5 {
            let order = QueueShuffle.order(count: 5, first: first)
            XCTAssertEqual(order.first, first)
            XCTAssertTrue(QueueShuffle.isValid(order, count: 5))
        }
        XCTAssertEqual(QueueShuffle.order(count: 1, first: 0), [0])
    }

    func testUnshufflingBringsTheOrderBack() {
        let songs = ["a", "b", "c", "b", "d"]
        let order = [3, 0, 4, 1, 2]
        let shuffled = QueueShuffle.apply(order, to: songs)
        XCTAssertEqual(shuffled, ["b", "a", "d", "b", "c"])
        XCTAssertEqual(QueueShuffle.unshuffle(shuffled ?? [], order: order), songs, "a song queued twice keeps both places")
        XCTAssertNil(QueueShuffle.unshuffle(songs, order: [0, 1, 2]), "an order for another queue is no order")
        XCTAssertNil(QueueShuffle.apply([0, 0, 1, 2, 3], to: songs))
    }

    /// Only the order changes: the restored song stays the current one, paused and not loaded.
    @MainActor
    func testShuffleKeepsTheCurrentSongAndTurningItOffRestoresTheOrder() {
        let songs = (0..<6).map { Music(id: "ytm:track:shuffle-\($0)", title: "\($0)", subtitle: "", kind: .track, durationMs: 1000) }
        let player = Player.shared
        player.restore(PlaybackResume(queue: songs, index: 2, position: 0, context: nil))
        XCTAssertFalse(player.isShuffled)

        player.toggleShuffle()
        XCTAssertTrue(player.isShuffled)
        XCTAssertEqual(player.index, 0)
        XCTAssertEqual(player.current, songs[2])
        XCTAssertEqual(Set(player.queue.map(\.id)), Set(songs.map(\.id)))
        XCTAssertEqual(player.resumeState?.shuffleOrder, player.shuffleOrder, "kept for the next launch")
        XCTAssertNil(player.engine.currentItem, "nothing is loaded by shuffling")

        player.toggleShuffle()
        XCTAssertFalse(player.isShuffled)
        XCTAssertEqual(player.queue, songs)
        XCTAssertEqual(player.index, 2)
        XCTAssertEqual(player.current, songs[2])

        player.restore(PlaybackResume(queue: Array(songs.prefix(1)), index: 0, position: 0, context: nil))
        player.toggleShuffle()
        XCTAssertFalse(player.isShuffled, "a single song has no order to shuffle")
    }

    @MainActor
    func testARestoredShuffleIsKeptOnlyWhenItFitsTheQueue() {
        let songs = (0..<3).map { Music(id: "ytm:track:restore-\($0)", title: "\($0)", subtitle: "", kind: .track, durationMs: 1000) }
        let player = Player.shared
        player.restore(PlaybackResume(queue: songs, index: 1, position: 0, context: nil, shuffleOrder: [2, 0, 1]))
        XCTAssertTrue(player.isShuffled)
        player.toggleShuffle()
        XCTAssertEqual(player.queue, [songs[1], songs[2], songs[0]])
        XCTAssertEqual(player.current, songs[1], "the same song plays on")
        XCTAssertEqual(player.index, 0)

        player.restore(PlaybackResume(queue: songs, index: 0, position: 0, context: nil, shuffleOrder: [0, 1]))
        XCTAssertFalse(player.isShuffled)
    }

    func testTheListsOrderArrangesTheQueue() {
        let songs = ["a", "b", "c", "d"].map { Music(id: $0, title: $0, subtitle: "", kind: .track) }
        let listed = [songs[3], songs[1], songs[0], songs[2]]
        XCTAssertEqual(QueueShuffle.arrangement(of: songs, listed: listed), [3, 1, 0, 2])
        // Only the songs queued: a list searched when it was played keeps just those.
        XCTAssertEqual(QueueShuffle.arrangement(of: [songs[0], songs[2], songs[3]], listed: listed), [2, 0, 1])
        let gone = Music(id: "gone", title: "gone", subtitle: "", kind: .track)
        XCTAssertEqual(QueueShuffle.arrangement(of: [gone, songs[1], songs[1], songs[3]], listed: listed), [3, 1, 2, 0],
                       "a song no longer listed goes last; one queued twice keeps its order")
    }

    /// Off again, a shuffle plays the list in the order its page shows now, at the same song.
    @MainActor
    func testTurningShuffleOffFollowsTheListsOrderNow() {
        let list = Music(id: "local:playlist:shuffle", title: "List", subtitle: "", kind: .playlist)
        let songs = (0..<5).map { Music(id: "ytm:track:order-\($0)", title: "\($0)", subtitle: "", kind: .track, durationMs: 1000) }
        let player = Player.shared
        defer { player.listedOrder = nil }
        player.restore(PlaybackResume(queue: songs, index: 1, position: 0, context: list))
        player.toggleShuffle()
        XCTAssertEqual(player.current, songs[1])

        // The page was sorted the other way round meanwhile.
        player.listedOrder = { context in context == list ? songs.reversed() : nil }
        player.toggleShuffle()
        XCTAssertFalse(player.isShuffled)
        XCTAssertEqual(player.queue, songs.reversed())
        XCTAssertEqual(player.current, songs[1])
        XCTAssertEqual(player.index, 3)

        // A list not known without a request: back to the order it was started in.
        player.listedOrder = { _ in nil }
        player.toggleShuffle()
        player.toggleShuffle()
        XCTAssertEqual(player.queue, songs.reversed())
        XCTAssertEqual(player.current, songs[1])
    }

    private func songs(_ count: Int, _ name: String) -> [Music] {
        (0..<count).map { Music(id: "ytm:track:\(name)-\($0)", title: "\(name) \($0)", subtitle: "", kind: .track, durationMs: 1000) }
    }

    /// Queued songs play next, each after those queued before it, and the rest of the list after them all.
    @MainActor
    func testQueuedSongsPlayNextInTheOrderTheyWereAdded() {
        let list = songs(4, "list"), first = songs(2, "first"), second = songs(1, "second")
        let player = Player.shared
        player.restore(PlaybackResume(queue: list, index: 1, position: 0, context: nil))
        player.addToQueue(first)
        player.addToQueue(second)
        XCTAssertEqual(player.queue, [list[0], list[1]] + first + second + [list[2], list[3]])
        XCTAssertEqual(player.current, list[1], "the current song plays on")
        XCTAssertEqual(player.queued, 3)
        XCTAssertEqual(player.resumeState?.queued, 3, "kept for the next launch")

        player.restore(PlaybackResume(queue: list, index: 3, position: 0, context: nil))
        player.addToQueue(first)
        XCTAssertEqual(player.queue, list + first, "after the last song they are what follows")
        XCTAssertTrue(player.hasNext)
    }

    @MainActor
    func testWithNothingPlayingQueuedSongsWaitForPlay() {
        let added = songs(2, "alone")
        let fresh = Player(resumeFile: nil)
        XCTAssertNil(fresh.current)
        fresh.addToQueue(added + [Music(id: "list", title: "List", subtitle: "", kind: .playlist)])
        XCTAssertEqual(fresh.queue, added, "only songs are queued")
        XCTAssertEqual(fresh.current, added[0])
        XCTAssertNil(fresh.engine.currentItem, "nor loaded")
    }

    @MainActor
    func testQueuedSongsStayNextThroughShuffleOnAndOff() {
        let listPage = Music(id: "local:playlist:queue", title: "Queue", subtitle: "", kind: .playlist)
        let list = songs(6, "page"), added = songs(2, "added")
        let player = Player.shared
        defer { player.listedOrder = nil }
        player.listedOrder = { context in context == listPage ? list : nil }
        player.restore(PlaybackResume(queue: list, index: 2, position: 0, context: listPage))
        player.addToQueue(added)

        player.toggleShuffle()
        XCTAssertEqual(Array(player.queue.prefix(3)), [list[2]] + added, "shuffled, the queued songs still come next")
        XCTAssertEqual(player.queued, 2)
        let more = songs(1, "more")
        player.addToQueue(more)
        XCTAssertEqual(Array(player.queue.prefix(4)), [list[2]] + added + more)

        player.toggleShuffle()
        XCTAssertEqual(player.queue, [list[0], list[1], list[2]] + added + more + [list[3], list[4], list[5]])
        XCTAssertEqual(player.current, list[2])
        XCTAssertEqual(player.queued, 3)
    }

    func testQueuedSongsCountDownAsTheyPlay() {
        XCTAssertEqual(Player.queued(3, movingFrom: 4, to: 5), 2, "on to the first queued song")
        XCTAssertEqual(Player.queued(0, movingFrom: 4, to: 5), 0)
        XCTAssertEqual(Player.queued(3, movingFrom: 4, to: 4), 3, "the same song again")
        XCTAssertEqual(Player.queued(3, movingFrom: 4, to: 3), 0, "back: the songs after are the list again")
        XCTAssertEqual(Player.queued(3, movingFrom: 4, to: 7), 0, "a jump past them")
    }

    func testAShuffledOrderKeepsTheQueuedSongsAfterTheFirst() {
        let order = QueueShuffle.order(count: 8, first: 3, kept: [4, 5])
        XCTAssertEqual(Array(order.prefix(3)), [3, 4, 5])
        XCTAssertTrue(QueueShuffle.isValid(order, count: 8))
    }
}
