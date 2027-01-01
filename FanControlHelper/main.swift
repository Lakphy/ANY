import Foundation
import Security
import os

private let shuttingDown = OSAllocatedUnfairLock(initialState: false)
private let jobs = DispatchGroup()

private func logFanFailure(_ name: StaticString, _ error: Error, span: RuntimeLog.Span? = nil) {
    switch error {
    case SMCError.io(_, let code):
        RuntimeLog.record(name, .failed, component: "iokit", span: span, code: Int(code))
    case SMCError.firmware(_, let code):
        RuntimeLog.record(name, .failed, component: "firmware", span: span, code: Int(code))
    case let reason as FanControlError:
        RuntimeLog.record(name, .failed, component: reason.rawValue, span: span)
    default:
        RuntimeLog.record(name, .failed, span: span, error: error)
    }
}

private nonisolated final class FanSession: NSObject, FanServiceProtocol, Sendable {
    private typealias Reply = @Sendable (String?) -> Void
    private struct Update: Sendable {
        let fan: Int
        let rpm: Int
        let reply: Reply
    }
    private struct Requests: Sendable {
        var started = false
        var stopped = false
        var updates: [Update] = []
    }
    private let requests = OSAllocatedUnfairLock(initialState: Requests())
    private let worker = DispatchQueue(label: "fan-session")

    func stop() { requests.withLock { $0.stopped = true } }

    private func withDeviceLock(_ work: () throws -> Void) throws {
        let fd = open("/var/run/com.lakphy.any.fan-control.lock", O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw FanControlError.busy }
        try work()
    }

    func beginSession(reply: @escaping @Sendable (String?) -> Void) {
        let canStart = requests.withLock {
            guard !$0.started, !$0.stopped else { return false }
            $0.started = true
            return true
        }
        guard canStart else { reply(FanControlError.busy.localizedDescription); return }
        worker.async(group: jobs) { [self] in
            let span = RuntimeLog.Span()
            RuntimeLog.record("fan.session", .started, span: span)
            let result = Result {
                try RuntimeLog.$operation.withValue(span.id) {
                    try withDeviceLock { try runSession() }
                }
            }
            let remaining = requests.withLock {
                $0.stopped = true
                let updates = $0.updates
                $0.updates.removeAll()
                return updates
            }
            for update in remaining { update.reply(FanControlError.interrupted.localizedDescription) }
            switch result {
            case .success, .failure(FanControlError.interrupted):
                RuntimeLog.record("fan.session.end", span: span)
                reply(nil)
            case .failure(let error):
                logFanFailure("fan.session.end", error, span: span)
                reply(error.localizedDescription)
            }
        }
    }

    private func runSession() throws {
        let hardware = try FanHardware()
        let start = ContinuousClock.now
        let awake = SuspendingClock.now
        func checkSession() throws {
            // Only ContinuousClock advances while the Mac sleeps.
            let timeAsleep = start.duration(to: .now) - awake.duration(to: .now)
            guard !requests.withLock({ $0.stopped }), !shuttingDown.withLock({ $0 }),
                  timeAsleep < .seconds(1) else {
                throw FanControlError.interrupted
            }
            guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else {
                throw FanControlError.temperature
            }
        }

        let result = Result<Void, Error> {
            while true {
                try checkSession()
                try hardware.verifyTargets()
                let update = requests.withLock { $0.updates.isEmpty ? nil : $0.updates.removeFirst() }
                if let update {
                    do {
                        try hardware.setTarget(fan: update.fan, rpm: update.rpm, checkSession: checkSession)
                        RuntimeLog.record("fan.target.applied")
                        update.reply(nil)
                    } catch {
                        logFanFailure("fan.target.apply", error)
                        update.reply(error.localizedDescription)
                        if case FanControlError.restoreFailed = error { throw error }
                        if !hardware.hasManualTargets {
                            let endIdleSession = requests.withLock {
                                guard $0.updates.isEmpty else { return false }
                                $0.stopped = true
                                return true
                            }
                            if endIdleSession { throw error }
                        }
                        try checkSession()
                    }
                } else {
                    Thread.sleep(forTimeInterval: 0.2)
                }
            }
        }
        do {
            try hardware.releaseTargets()
            RuntimeLog.record("fan.targets.released")
        } catch {
            logFanFailure("fan.targets.release", error)
            throw error
        }
        try result.get()
    }

    func updateFan(_ index: Int, rpm: Int, reply: @escaping @Sendable (String?) -> Void) {
        let accepted = requests.withLock {
            guard $0.started, !$0.stopped else { return false }
            $0.updates.append(Update(fan: index, rpm: rpm, reply: reply))
            return true
        }
        if !accepted { reply(FanControlError.interrupted.localizedDescription) }
    }

    func restore(reply: @escaping @Sendable (String?) -> Void) {
        stop()
        worker.async(group: jobs) { [self] in
            do {
                try withDeviceLock { try FanHardware().restoreAutomatic() }
                reply(nil)
                RuntimeLog.record("fan.restore")
            } catch {
                logFanFailure("fan.restore", error)
                reply(error.localizedDescription)
            }
        }
    }
}

private nonisolated final class Delegate: NSObject, NSXPCListenerDelegate {
    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        guard !shuttingDown.withLock({ $0 }) else { return false }
        let session = FanSession()
        connection.exportedInterface = NSXPCInterface(with: FanServiceProtocol.self)
        connection.exportedObject = session
        connection.invalidationHandler = { session.stop() }
        connection.interruptionHandler = { session.stop() }
        connection.resume()
        return true
    }
}

private nonisolated func currentSigningTeamID() -> String? {
    var selfCode: SecCode?
    guard SecCodeCopySelf(SecCSFlags(), &selfCode) == errSecSuccess, let selfCode else {
        return nil
    }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(selfCode, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else {
        return nil
    }
    var info: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
          let dict = info as? [String: Any],
          let teamID = dict[kSecCodeInfoTeamIdentifier as String] as? String,
          teamID.count == 10,
          teamID.allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else {
        return nil
    }
    return teamID
}

#if DEBUG
private let clientBundleID = "com.lakphy.any.debug"
#else
private let clientBundleID = "com.lakphy.any"
#endif

guard geteuid() == 0, let teamID = currentSigningTeamID() else { exit(EXIT_FAILURE) }
private let listener = NSXPCListener(machServiceName: FanServiceID.name)
listener.setConnectionCodeSigningRequirement("anchor apple generic and identifier \"\(clientBundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\"")
private let delegate = Delegate()
listener.delegate = delegate
signal(SIGTERM, SIG_IGN)
private let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
termination.setEventHandler {
    shuttingDown.withLock { $0 = true }
    listener.invalidate()
    jobs.notify(queue: .main) { exit(EXIT_SUCCESS) }
}
termination.resume()
listener.resume()
dispatchMain()
