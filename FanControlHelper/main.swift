import Foundation
import Security
import os

private let shuttingDown = OSAllocatedUnfairLock(initialState: false)
private let jobs = DispatchGroup()

private nonisolated final class FanSession: NSObject, FanServiceProtocol, Sendable {
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    private let worker = DispatchQueue(label: "fan-session")

    func stop() { stopped.withLock { $0 = true } }

    private func perform(_ reply: @escaping @Sendable (String?) -> Void, work: @escaping @Sendable () throws -> Void) {
        worker.async(group: jobs) {
            let fd = open("/var/run/com.lakphy.any.fan-control.lock", O_CREAT | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { reply("无法锁定风扇设备。"); return }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { reply(FanControlError.busy.localizedDescription); return }
            do {
                try work()
                reply(nil)
            } catch FanControlError.interrupted {
                reply(nil)
            } catch {
                reply(error.localizedDescription)
            }
        }
    }

    func setFan(_ index: Int, rpm: Int, reply: @escaping @Sendable (String?) -> Void) {
        perform(reply) { [self] in
            let start = ContinuousClock.now
            let awake = SuspendingClock.now
            try FanHardware().runManual(fan: index, rpm: rpm) {
                guard !stopped.withLock({ $0 }), !shuttingDown.withLock({ $0 }),
                      start.duration(to: .now) - awake.duration(to: .now) < .seconds(1) else {
                    throw FanControlError.interrupted
                }
                guard ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue else {
                    throw FanControlError.temperature
                }
            }
        }
    }

    func restore(reply: @escaping @Sendable (String?) -> Void) {
        perform(reply) { try FanHardware().restoreAutomatic() }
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

guard geteuid() == 0, let teamID = currentSigningTeamID() else { exit(EXIT_FAILURE) }
private let listener = NSXPCListener(machServiceName: FanServiceID.name)
listener.setConnectionCodeSigningRequirement("anchor apple generic and identifier \"com.lakphy.any\" and certificate leaf[subject.OU] = \"\(teamID)\"")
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
