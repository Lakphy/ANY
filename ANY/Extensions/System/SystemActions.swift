import AppKit

enum SystemActions {
    struct AppleScriptError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func lockScreen() {
        typealias LockScreen = @convention(c) () -> Void
        let loginFramework = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        if let handle = dlopen(loginFramework, RTLD_NOW), let symbol = dlsym(handle, "SACLockScreenImmediate") {
            unsafeBitCast(symbol, to: LockScreen.self)()
        } else {
            runProcess("/usr/bin/pmset", arguments: ["displaysleepnow"])
        }
    }

    static func sleep() {
        runProcess("/usr/bin/pmset", arguments: ["sleepnow"])
    }

    static func startScreenSaver() {
        NSWorkspace.shared.open(URL(filePath: "/System/Library/CoreServices/ScreenSaverEngine.app"))
    }

    static func toggleDarkMode() async throws {
        try await runAppleScript(target: "com.apple.systemevents", """
        tell application "System Events" to tell appearance preferences to set dark mode to not dark mode
        """)
    }

    static func emptyTrash() async throws {
        try await runAppleScript(target: "com.apple.finder", #"tell application "Finder" to empty trash"#)
    }

    static func restart() async throws {
        try await runAppleScript(target: "com.apple.systemevents", #"tell application "System Events" to restart"#)
    }

    static func shutDown() async throws {
        try await runAppleScript(target: "com.apple.systemevents", #"tell application "System Events" to shut down"#)
    }

    private static func runAppleScript(target: String, _ source: String) async throws {
        try await Permissions.startTarget(target)
        // Let macOS authorize the actual event for this target, including newly granted access.
        var errorInfo: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&errorInfo)
        if let errorInfo {
            RuntimeLog.record("automation.script", .failed, component: target, code: (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue)
            if let number = errorInfo[NSAppleScript.errorNumber] as? NSNumber,
               number.int32Value == errAEEventNotPermitted {
                throw AppleScriptError(message: "请在 ANY 设置的「权限」中配置自动化。")
            }
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "AppleScript 执行失败"
            throw AppleScriptError(message: message)
        }
    }

    private static func runProcess(_ path: String, arguments: [String]) {
        do {
            _ = try Process.run(URL(filePath: path), arguments: arguments) { process in
                RuntimeLog.record("system.process.exit", process.terminationStatus == 0 ? .ok : .failed, code: Int(process.terminationStatus))
            }
        } catch {
            RuntimeLog.record("system.process.launch", .failed, error: error)
        }
    }
}
