import AudioToolbox
import CoreAudio
import CoreWLAN
import Darwin
import Foundation

extension SystemControls {
    static var live: SystemControls {
        SystemControls(
            audio: CoreAudioOutput(),
            playback: MediaRemotePlayback(),
            bluetooth: BluetoothRadio(),
            wifi: WiFiRadio()
        )
    }
}

struct CoreAudioOutput: SystemAudio {
    func volume() throws -> Int {
        let device = try defaultOutputDevice()
        let scalar = try readFloat(device, selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, failure: "无法读取音量")
        let percent = Int((Double(scalar) * 100).rounded())
        return min(max(percent, 0), 100)
    }

    func setVolume(_ percent: Int) throws {
        let device = try defaultOutputDevice()
        let bounded = min(max(percent, 0), 100)
        var scalar = Float32(bounded) / 100
        try writeFloat(device, selector: kAudioHardwareServiceDeviceProperty_VirtualMainVolume, value: &scalar, failure: "无法设置音量")
    }

    func isMuted() throws -> Bool {
        let device = try defaultOutputDevice()
        return try readUInt32(device, selector: kAudioDevicePropertyMute, failure: "无法读取静音状态") != 0
    }

    func setMuted(_ muted: Bool) throws {
        let device = try defaultOutputDevice()
        var value: UInt32 = muted ? 1 : 0
        try writeUInt32(device, selector: kAudioDevicePropertyMute, value: &value, failure: "无法设置静音")
    }

    private func defaultOutputDevice() throws -> AudioDeviceID {
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr, device != kAudioObjectUnknown else {
            throw SystemControlError.unavailable("找不到默认的音频输出")
        }
        return device
    }

    private func readFloat(_ device: AudioDeviceID, selector: AudioObjectPropertySelector, failure: String) throws -> Float32 {
        var address = try outputAddress(device, selector: selector, failure: failure)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { throw SystemControlError.unavailable(failure) }
        return value
    }

    private func readUInt32(_ device: AudioDeviceID, selector: AudioObjectPropertySelector, failure: String) throws -> UInt32 {
        var address = try outputAddress(device, selector: selector, failure: failure)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &value)
        guard status == noErr else { throw SystemControlError.unavailable(failure) }
        return value
    }

    private func writeFloat(_ device: AudioDeviceID, selector: AudioObjectPropertySelector, value: inout Float32, failure: String) throws {
        var address = try outputAddress(device, selector: selector, failure: failure)
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<Float32>.size), &value)
        guard status == noErr else { throw SystemControlError.unavailable(failure) }
    }

    private func writeUInt32(_ device: AudioDeviceID, selector: AudioObjectPropertySelector, value: inout UInt32, failure: String) throws {
        var address = try outputAddress(device, selector: selector, failure: failure)
        let status = AudioObjectSetPropertyData(device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
        guard status == noErr else { throw SystemControlError.unavailable(failure) }
    }

    private func outputAddress(_ device: AudioDeviceID, selector: AudioObjectPropertySelector, failure: String) throws -> AudioObjectPropertyAddress {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectHasProperty(device, &address) else {
            throw SystemControlError.unavailable(failure)
        }
        return address
    }
}

/// Now Playing commands. 2 toggles play/pause, 4 skips forward, 5 skips back.
struct MediaRemotePlayback: SystemPlayback {
    func playPause() throws { try send(2, failure: "无法切换播放") }
    func nextTrack() throws { try send(4, failure: "无法切换到下一首") }
    func previousTrack() throws { try send(5, failure: "无法切换到上一首") }

    private func send(_ command: Int32, failure: String) throws {
        typealias Send = @convention(c) (Int32, UnsafeRawPointer?) -> Void
        let send = unsafeBitCast(
            try SystemSymbol.pointer(
                "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote",
                "MRMediaRemoteSendCommand",
                failure: failure
            ),
            to: Send.self
        )
        send(command, nil)
    }
}

struct BluetoothRadio: SystemRadio {
    func isPoweredOn() throws -> Bool {
        typealias GetPower = @convention(c) () -> Int32
        let get = unsafeBitCast(
            try SystemSymbol.pointer(Self.framework, "IOBluetoothPreferenceGetControllerPowerState", failure: "无法读取蓝牙状态"),
            to: GetPower.self
        )
        return get() != 0
    }

    func setPoweredOn(_ on: Bool) throws {
        typealias SetPower = @convention(c) (Int32) -> Void
        let set = unsafeBitCast(
            try SystemSymbol.pointer(Self.framework, "IOBluetoothPreferenceSetControllerPowerState", failure: "无法切换蓝牙"),
            to: SetPower.self
        )
        set(on ? 1 : 0)
        DistributedNotificationCenter.default().post(
            name: Notification.Name("IOBluetoothPreferenceChangedNotification"),
            object: nil,
            userInfo: ["kIOBluetoothPowerNotificationState": on ? 1 : 0]
        )
    }

    private static let framework = "/System/Library/Frameworks/IOBluetooth.framework/IOBluetooth"
}

struct WiFiRadio: SystemRadio {
    func isPoweredOn() throws -> Bool {
        try interface().powerOn()
    }

    func setPoweredOn(_ on: Bool) throws {
        do {
            try interface().setPower(on)
        } catch {
            throw SystemControlError.unavailable("无法切换 Wi-Fi")
        }
    }

    private func interface() throws -> CWInterface {
        guard let interface = CWWiFiClient.shared().interface() else {
            throw SystemControlError.unavailable("找不到 Wi-Fi 接口")
        }
        return interface
    }
}

private enum SystemSymbol {
    static func pointer(_ path: String, _ name: String, failure: String) throws -> UnsafeMutableRawPointer {
        guard let handle = dlopen(path, RTLD_NOW), let symbol = dlsym(handle, name) else {
            throw SystemControlError.unavailable(failure)
        }
        return symbol
    }
}
