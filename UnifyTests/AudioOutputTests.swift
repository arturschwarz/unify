import CoreAudio
import XCTest

/// Choosing the device Unify plays through. Read from this Mac's own devices; no sound is played.
@MainActor
final class AudioOutputTests: XCTestCase {
    override func tearDown() async throws {
        Player.shared.outputDevice = nil
    }

    func testTheMacListsItsOutputsWithoutAirPlay() throws {
        let devices = AudioOutputs.read()
        try XCTSkipIf(devices.isEmpty, "this Mac has no output device")
        XCTAssertEqual(Set(devices.map(\.id)).count, devices.count, "each device once")
        XCTAssertTrue(devices.allSatisfy { !$0.id.isEmpty && !$0.name.isEmpty })
        XCTAssertFalse(devices.contains { $0.transport == kAudioDeviceTransportTypeAirPlay }, "the AirPlay button chooses those")
        // The Mac's own choice is among them, unless it is an AirPlay device.
        if let mac = AudioOutputs.defaultOutput(), !mac.localizedCaseInsensitiveContains("airplay") {
            XCTAssertTrue(devices.contains { $0.id == mac }, "the Mac's output \(mac) is listed")
        }
    }

    func testTheChosenDeviceIsThePlayers() throws {
        let device = try XCTUnwrap(AudioOutputs.read().first, "this Mac has no output device")
        let player = Player.shared
        player.outputDevice = device.id
        XCTAssertEqual(player.engine.audioOutputDeviceUniqueID, device.id)
        player.outputDevice = nil
        XCTAssertNil(player.engine.audioOutputDeviceUniqueID, "nil follows the Mac's sound settings")
    }

    func testADeviceThatIsGoneIsLetGo() {
        let player = Player.shared
        player.outputDevice = "unify-test-device-that-is-not-there"
        AudioOutputs.shared.refresh()
        XCTAssertNil(player.outputDevice)
        XCTAssertNil(player.engine.audioOutputDeviceUniqueID)
    }
}
