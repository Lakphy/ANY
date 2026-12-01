import Testing
@testable import ANY

@MainActor
struct SystemControlsTests {
    @Test("Volume text keeps a percentage inside 0...100 and rejects anything else")
    func parseVolume() {
        #expect(SystemControls.parseVolume("40") == 40)
        #expect(SystemControls.parseVolume("40%") == 40)
        #expect(SystemControls.parseVolume("40％") == 40)
        #expect(SystemControls.parseVolume("  25 % ") == 25)
        #expect(SystemControls.parseVolume("0") == 0)
        #expect(SystemControls.parseVolume("100") == 100)
        #expect(SystemControls.parseVolume("40.4") == 40)
        #expect(SystemControls.parseVolume("40.5") == 41)
        #expect(SystemControls.parseVolume("99.5") == 100)

        for rejected in ["", "%", "101", "-1", "abc", "40db"] {
            #expect(SystemControls.parseVolume(rejected) == nil)
        }
    }

    @Test("Volume steps clamp, and any step or positive level cancels mute")
    func volumeStepsAndMute() throws {
        let audio = FakeAudio(level: 93, muted: true)
        let controls = makeControls(audio: audio)

        #expect(try controls.turnVolumeUp() == 100)
        #expect(audio.muted == false)
        #expect(audio.volumeWrites == [100])
        #expect(audio.muteWrites == [false])

        audio.level = 7
        audio.muted = true
        audio.volumeWrites.removeAll()
        audio.muteWrites.removeAll()
        #expect(try controls.turnVolumeDown() == 0)
        #expect(audio.muted == false)

        audio.muted = false
        audio.muteWrites.removeAll()
        #expect(try controls.turnVolumeDown() == 0)
        #expect(audio.muteWrites.isEmpty)

        audio.level = 40
        audio.muted = false
        #expect(try controls.toggleMute())
        #expect(audio.muted == true)
        #expect(try controls.toggleMute() == false)

        audio.level = 80
        audio.muted = true
        audio.muteWrites.removeAll()
        #expect(try controls.setVolume(0) == 0)
        #expect(audio.muted == true)
        #expect(audio.muteWrites.isEmpty)

        #expect(try controls.setVolume(25) == 25)
        #expect(audio.muted == false)

        audio.volumeWrites.removeAll()
        #expect(throws: SystemControlError.invalidVolume) {
            try controls.setVolume(101)
        }
        #expect(audio.volumeWrites.isEmpty)
        #expect(audio.level == 25)
    }

    @Test("A radio toggles only after its current power can be read")
    func radioToggle() throws {
        let bluetooth = FakeRadio(poweredOn: true)
        let wifi = FakeRadio(poweredOn: false)
        let controls = makeControls(bluetooth: bluetooth, wifi: wifi)

        #expect(try controls.toggleBluetooth() == false)
        #expect(bluetooth.writes == [false])
        #expect(bluetooth.reads == 2)
        #expect(try controls.toggleBluetooth() == true)
        #expect(bluetooth.writes == [false, true])
        #expect(bluetooth.reads == 4)
        #expect(wifi.writes.isEmpty)

        #expect(try controls.toggleWiFi() == true)
        #expect(wifi.writes == [true])
        #expect(bluetooth.poweredOn == true)

        bluetooth.failRead = true
        #expect(throws: SystemControlError.self) {
            try controls.toggleBluetooth()
        }
        #expect(bluetooth.writes == [false, true])
        #expect(bluetooth.poweredOn == true)

        bluetooth.failRead = false
        bluetooth.appliesWrites = false
        bluetooth.poweredOn = true
        #expect(throws: SystemControlError.unavailable("无法切换蓝牙")) {
            try controls.toggleBluetooth()
        }
        #expect(bluetooth.poweredOn == true)
        #expect(bluetooth.writes == [false, true, false])
    }

    @Test("Playback commands record play, next, and previous without changing volume or radios")
    func playback() throws {
        let audio = FakeAudio(level: 20, muted: false)
        let playback = FakePlayback()
        let bluetooth = FakeRadio(poweredOn: true)
        let wifi = FakeRadio(poweredOn: true)
        let controls = SystemControls(audio: audio, playback: playback, bluetooth: bluetooth, wifi: wifi)

        try controls.playPause()
        try controls.nextTrack()
        try controls.previousTrack()

        #expect(playback.events == ["toggle", "next", "previous"])
        #expect(audio.volumeWrites.isEmpty)
        #expect(audio.muteWrites.isEmpty)
        #expect(bluetooth.writes.isEmpty)
        #expect(wifi.writes.isEmpty)
    }

    @Test("Registered commands drive the doubles, keep the original system commands, and accept vol 40")
    func registeredCommands() async throws {
        let harness = SystemHarness()
        let kept = ["lock-screen", "sleep", "toggle-appearance", "screen-saver", "empty-trash", "restart", "shut-down"]
        for id in kept {
            #expect(harness.services.capabilities.command(qualifiedID: "system/\(id)") != nil)
        }

        harness.audio.level = 40
        try await harness.run("volume-up")
        #expect(harness.audio.level == 50)
        #expect(harness.host.toasts.last?.message == "音量 50%")
        #expect(harness.bluetooth.writes.isEmpty)
        #expect(harness.wifi.writes.isEmpty)

        try await harness.run("toggle-mute")
        #expect(harness.audio.muted == true)
        #expect(harness.host.toasts.last?.message == "已静音")

        try await harness.run("volume-75")
        #expect(harness.audio.level == 75)
        #expect(harness.audio.muted == false)
        #expect(harness.host.toasts.last?.message == "音量 75%")

        harness.audio.level = 10
        try await harness.run("set-volume", argument: "nope")
        #expect(harness.audio.level == 10)
        #expect(harness.host.toasts.last?.message == "请输入 0 到 100 的音量")
        #expect(isFailure(harness.host.toasts.last))

        try await harness.run("set-volume")
        #expect(harness.audio.level == 10)

        try await harness.run("play-pause")
        try await harness.run("next-track")
        try await harness.run("previous-track")
        #expect(harness.playback.events == ["toggle", "next", "previous"])

        try await harness.run("toggle-bluetooth")
        #expect(harness.bluetooth.poweredOn == false)
        #expect(harness.host.toasts.last?.message == "蓝牙已关闭")

        harness.wifi.poweredOn = false
        try await harness.run("toggle-wifi")
        #expect(harness.wifi.poweredOn == true)
        #expect(harness.host.toasts.last?.message == "Wi-Fi 已打开")

        harness.bluetooth.failRead = true
        let toastCount = harness.host.toasts.count
        try await harness.run("toggle-bluetooth")
        #expect(harness.bluetooth.poweredOn == false)
        #expect(harness.bluetooth.writes == [false])
        #expect(harness.host.toasts.count == toastCount + 1)
        #expect(isFailure(harness.host.toasts.last))

        harness.bluetooth.failRead = false
        harness.bluetooth.appliesWrites = false
        harness.bluetooth.poweredOn = true
        try await harness.run("toggle-bluetooth")
        #expect(harness.bluetooth.poweredOn == true)
        #expect(harness.host.toasts.last?.message == "无法切换蓝牙")
        #expect(isFailure(harness.host.toasts.last))

        let engine = SearchEngine(
            capabilities: harness.services.capabilities,
            commands: harness.services.commands,
            usage: UsageStore(defaults: harness.services.defaults)
        )
        let sections = await engine.sections(for: SearchQuery(raw: "vol 40"))
        let item = try #require(sections.flatMap(\.items).first { $0.id == "system/set-volume#arg" })
        #expect(item.title == "设置音量：40")
        _ = await item.actions[0].handler(ActionContext(query: "vol 40", host: harness.host))
        #expect(harness.audio.level == 40)
        #expect(harness.host.toasts.last?.message == "音量 40%")
    }
}

@MainActor
private func isFailure(_ toast: Toast?) -> Bool {
    guard let toast else { return false }
    if case .failure = toast.style { return true }
    return false
}

@MainActor
private func makeControls(
    audio: FakeAudio = FakeAudio(level: 40, muted: false),
    bluetooth: FakeRadio = FakeRadio(poweredOn: true),
    wifi: FakeRadio = FakeRadio(poweredOn: true)
) -> SystemControls {
    SystemControls(audio: audio, playback: FakePlayback(), bluetooth: bluetooth, wifi: wifi)
}

@MainActor
private struct SystemHarness {
    let audio = FakeAudio(level: 40, muted: false)
    let playback = FakePlayback()
    let bluetooth = FakeRadio(poweredOn: true)
    let wifi = FakeRadio(poweredOn: true)
    let services = makeIsolatedServices()
    let host = SpyExtensionHost()

    init() {
        let controls = SystemControls(audio: audio, playback: playback, bluetooth: bluetooth, wifi: wifi)
        let ext = SystemExtension(controls: controls)
        ext.activate(context: ExtensionContext(extensionID: ext.manifest.id, services: services, host: host))
    }

    func run(_ id: String, argument: String? = nil) async throws {
        let command = try #require(services.capabilities.command(qualifiedID: "system/\(id)"))
        let outcome = await command.descriptor.run(CommandInvocation(argument: argument, query: id, host: host))
        guard case .dismiss = outcome else {
            Issue.record("\(id) should close the launcher")
            return
        }
    }
}

@MainActor
private final class FakeAudio: SystemAudio {
    var level: Int
    var muted: Bool
    var volumeWrites: [Int] = []
    var muteWrites: [Bool] = []

    init(level: Int, muted: Bool) {
        self.level = level
        self.muted = muted
    }

    func volume() throws -> Int { level }

    func setVolume(_ percent: Int) throws {
        volumeWrites.append(percent)
        level = percent
    }

    func isMuted() throws -> Bool { muted }

    func setMuted(_ muted: Bool) throws {
        muteWrites.append(muted)
        self.muted = muted
    }
}

@MainActor
private final class FakePlayback: SystemPlayback {
    var events: [String] = []

    func playPause() throws { events.append("toggle") }
    func nextTrack() throws { events.append("next") }
    func previousTrack() throws { events.append("previous") }
}

@MainActor
private final class FakeRadio: SystemRadio {
    var poweredOn: Bool
    var writes: [Bool] = []
    var reads = 0
    var failRead = false
    var appliesWrites = true

    init(poweredOn: Bool) {
        self.poweredOn = poweredOn
    }

    func isPoweredOn() throws -> Bool {
        if failRead { throw SystemControlError.unavailable("无法读取状态") }
        reads += 1
        return poweredOn
    }

    func setPoweredOn(_ on: Bool) throws {
        writes.append(on)
        if appliesWrites { poweredOn = on }
    }
}
