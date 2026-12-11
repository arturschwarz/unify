import CoreAudio
import Foundation
import Observation

/// A device the Mac can play sound through: built-in speakers, headphones, a display, a USB or
/// Bluetooth device. AirPlay devices are left out: the AirPlay button chooses those.
struct AudioOutput: Identifiable, Equatable {
    /// Core Audio's unique id of the device, which stays the same between launches.
    let id: String
    let name: String
    let transport: UInt32

    /// A symbol for the kind of device.
    var symbol: String {
        if name.localizedCaseInsensitiveContains("headphone") || name.localizedCaseInsensitiveContains("airpods") { return "headphones" }
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: return "laptopcomputer"
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: return "headphones"
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: return "tv"
        default: return "hifispeaker"
        }
    }
}

/// The Mac's output devices and its own choice among them, kept up to date as devices come and go.
@MainActor
@Observable
final class AudioOutputs {
    static let shared = AudioOutputs()

    private(set) var devices: [AudioOutput] = []
    /// The output the Mac's sound settings have chosen.
    private(set) var systemDefault: String?

    private init() {
        refresh()
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var address = Self.address(selector)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.refresh() }
            }
        }
    }

    func refresh() {
        devices = Self.read()
        systemDefault = Self.defaultOutput()
        // A device chosen for Unify that is gone (headphones switched off): the Mac's choice again.
        let player = Player.shared
        if let chosen = player.outputDevice, !devices.contains(where: { $0.id == chosen }) { player.outputDevice = nil }
    }

    /// The output devices there are now, in Core Audio's order.
    nonisolated static func read() -> [AudioOutput] {
        var address = address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap(output)
    }

    nonisolated static func defaultOutput() -> String? {
        var address = address(kAudioHardwarePropertyDefaultOutputDevice)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != 0 else { return nil }
        return string(device, kAudioDevicePropertyDeviceUID)
    }

    private nonisolated static func output(_ device: AudioObjectID) -> AudioOutput? {
        // Only devices with somewhere to send sound, and not hidden ones.
        var streams = address(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeOutput)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(device, &streams, 0, nil, &size) == noErr, size > 0 else { return nil }
        if number(device, kAudioDevicePropertyIsHidden) == 1 { return nil }
        let transport = number(device, kAudioDevicePropertyTransportType) ?? 0
        guard transport != kAudioDeviceTransportTypeAirPlay,
              let id = string(device, kAudioDevicePropertyDeviceUID), !id.isEmpty else { return nil }
        let name = string(device, kAudioObjectPropertyName).flatMap { $0.isEmpty ? nil : $0 } ?? "Audio Device"
        return AudioOutput(id: id, name: name, transport: transport)
    }

    private nonisolated static func address(_ selector: AudioObjectPropertySelector,
                                            scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private nonisolated static func number(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var address = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value) == noErr ? value : nil
    }

    private nonisolated static func string(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = address(selector)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let status = withUnsafeMutablePointer(to: &value) { AudioObjectGetPropertyData(device, &address, 0, nil, &size, $0) }
        guard status == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
}
