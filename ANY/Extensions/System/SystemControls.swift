import Foundation

enum SystemControlError: LocalizedError, Equatable {
    case invalidVolume
    case unavailable(String)

    var errorDescription: String? {
        switch self {
        case .invalidVolume: "请输入 0 到 100 的音量"
        case .unavailable(let message): message
        }
    }
}

protocol SystemAudio {
    func volume() throws -> Int
    func setVolume(_ percent: Int) throws
    func isMuted() throws -> Bool
    func setMuted(_ muted: Bool) throws
}

protocol SystemPlayback {
    func playPause() throws
    func nextTrack() throws
    func previousTrack() throws
}

protocol SystemRadio {
    func isPoweredOn() throws -> Bool
    func setPoweredOn(_ on: Bool) throws
}

/// Volume, media, Bluetooth, and Wi-Fi operations. Callers pass doubles in tests;
/// `SystemControls.live` is the only path that talks to the Mac.
struct SystemControls {
    /// One step of Turn Volume Up / Turn Volume Down, in percentage points.
    static let volumeStep = 10
    static let volumeRange = 0...100
    static let presets = [0, 25, 50, 75, 100]

    let audio: any SystemAudio
    let playback: any SystemPlayback
    let bluetooth: any SystemRadio
    let wifi: any SystemRadio

    func turnVolumeUp() throws -> Int { try stepVolume(by: Self.volumeStep) }
    func turnVolumeDown() throws -> Int { try stepVolume(by: -Self.volumeStep) }

    func setVolume(_ percent: Int) throws -> Int {
        guard Self.volumeRange.contains(percent) else { throw SystemControlError.invalidVolume }
        try audio.setVolume(percent)
        if percent > 0, try audio.isMuted() {
            try audio.setMuted(false)
        }
        return percent
    }

    /// Accepts `40`, `40%`, or a decimal that rounds to a whole point. Values outside 0...100 are rejected.
    static func parseVolume(_ raw: String) -> Int? {
        let stripped = raw
            .replacingOccurrences(of: "%", with: "")
            .replacingOccurrences(of: "％", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return nil }
        let value: Int
        if let whole = Int(stripped) {
            value = whole
        } else if let number = Double(stripped), number.isFinite {
            value = Int(number.rounded())
        } else {
            return nil
        }
        return volumeRange.contains(value) ? value : nil
    }

    func toggleMute() throws -> Bool {
        let muted = try !audio.isMuted()
        try audio.setMuted(muted)
        return muted
    }

    func playPause() throws { try playback.playPause() }
    func nextTrack() throws { try playback.nextTrack() }
    func previousTrack() throws { try playback.previousTrack() }

    /// The Bluetooth setter is void, so the reported state is the power read after the write.
    func toggleBluetooth() throws -> Bool {
        let requested = try !bluetooth.isPoweredOn()
        try bluetooth.setPoweredOn(requested)
        let actual = try bluetooth.isPoweredOn()
        guard actual == requested else {
            throw SystemControlError.unavailable("无法切换蓝牙")
        }
        return actual
    }

    func toggleWiFi() throws -> Bool { try toggle(wifi) }

    static func volumeMessage(_ percent: Int) -> String { "音量 \(percent)%" }
    static func muteMessage(isMuted: Bool) -> String { isMuted ? "已静音" : "已取消静音" }
    static func bluetoothMessage(isOn: Bool) -> String { isOn ? "蓝牙已打开" : "蓝牙已关闭" }
    static func wifiMessage(isOn: Bool) -> String { isOn ? "Wi-Fi 已打开" : "Wi-Fi 已关闭" }

    private func stepVolume(by delta: Int) throws -> Int {
        let next = min(max(try audio.volume() + delta, Self.volumeRange.lowerBound), Self.volumeRange.upperBound)
        try audio.setVolume(next)
        if try audio.isMuted() {
            try audio.setMuted(false)
        }
        return next
    }

    private func toggle(_ radio: any SystemRadio) throws -> Bool {
        let on = try !radio.isPoweredOn()
        try radio.setPoweredOn(on)
        return on
    }
}
