import AVFoundation
import AppKit
import CoreAudio
import Observation
import ScenesRecorderCore

/// The microphone of the takes: off, or one input device.
@MainActor
@Observable
final class Microphone {
    struct Device: Identifiable, Equatable {
        let id: String
        let name: String
    }

    private(set) var isOn = Settings.microphone && Microphone.allowed
    private(set) var devices: [Device] = []
    /// The chosen device; nil selects one, see `automaticInput`.
    private(set) var chosenID = Settings.microphoneDevice
    /// The level now, 0 to 1; nil while no capture reads the microphone.
    var level: Double?

    init() { refresh() }

    private static var allowed: Bool { AVCaptureDevice.authorizationStatus(for: .audio) == .authorized }

    /// The device to record now; nil when off or without any device.
    var active: Device? { isOn ? device : nil }

    /// The chosen device, else the automatic one when it is not connected.
    var device: Device? {
        if let chosenID, let device = AVCaptureDevice(uniqueID: chosenID), device.isConnected {
            return Device(id: device.uniqueID, name: device.localizedName)
        }
        return Microphone.automatic
    }

    static var automatic: Device? {
        let cameras = Set(AVCaptureDevice.DiscoverySession(
            deviceTypes: [.external, .builtInWideAngleCamera], mediaType: .video, position: .unspecified
        ).devices.map(\.localizedName))
        let input = automaticInput(
            system: AVCaptureDevice.default(for: .audio).map { audioInput($0, cameras: cameras) },
            inputs: connected.map { audioInput($0, cameras: cameras) })
        return input.map { Device(id: $0.id, name: $0.name) }
    }

    private static var connected: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(
            deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified
        ).devices
    }

    private static func audioInput(_ device: AVCaptureDevice, cameras: Set<String>) -> AudioInput {
        let connection: AudioInput.Connection = switch UInt32(bitPattern: device.transportType) {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypePCI:
            cameras.contains(device.localizedName) ? .camera : .wired
        default: .other
        }
        return AudioInput(id: device.uniqueID, name: device.localizedName, connection: connection)
    }

    func refresh() {
        devices = Microphone.connected.map { Device(id: $0.uniqueID, name: $0.localizedName) }
        if isOn, !Microphone.allowed { isOn = false }
    }

    func choose(_ id: String?) {
        chosenID = id
        Settings.microphoneDevice = id
    }

    /// Turn the microphone on or off. The first time, macOS asks the person;
    /// after a refusal, its privacy settings open.
    func toggle() async {
        if !isOn {
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized:
                break
            case .notDetermined:
                guard await AVCaptureDevice.requestAccess(for: .audio) else { return }
            default:
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") {
                    NSWorkspace.shared.open(url)
                }
                return
            }
        }
        isOn.toggle()
        Settings.microphone = isOn
        refresh()
    }
}

/// The peak level of the microphone samples, on the queue of the stream.
struct LevelMeter {
    private var peak: Float = 0
    private var sentAt = 0.0

    /// Add SAMPLE; returns a level from 0 to 1 at most 20 times a second.
    mutating func add(_ sample: CMSampleBuffer) -> Double? {
        guard let format = sample.formatDescription?.audioStreamBasicDescription else { return nil }
        let isFloat = format.mFormatFlags & kAudioFormatFlagIsFloat != 0
        try? sample.withAudioBufferList { list, _ in
            for buffer in list {
                guard let data = buffer.mData else { continue }
                let bytes = UnsafeRawBufferPointer(start: data, count: Int(buffer.mDataByteSize))
                if isFloat, format.mBitsPerChannel == 32 {
                    for value in bytes.bindMemory(to: Float.self) { peak = max(peak, abs(value)) }
                } else if format.mBitsPerChannel == 16 {
                    for value in bytes.bindMemory(to: Int16.self) { peak = max(peak, abs(Float(value)) / 32768) }
                }
            }
        }
        let now = CACurrentMediaTime()
        guard now - sentAt >= 0.05 else { return nil }
        sentAt = now
        // -50 dB to -6 dB, the range of a voice.
        let level = (20 * log10(max(peak, 0.00001)) + 50) / 44
        peak = 0
        return Double(min(max(level, 0), 1))
    }
}
