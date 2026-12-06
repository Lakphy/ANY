import Foundation
import Observation

@Observable
final class FanControl {
    private(set) var isEnabled = false
    private(set) var isManual = false
    private(set) var isRestoring = false
    private(set) var canRetryRestore = false
    private(set) var pendingRPM: [Int: Int] = [:]
    private(set) var appliedRPM: [Int: Int] = [:]
    private(set) var errors: [Int: String] = [:]
    private(set) var message: String?
    @ObservationIgnored private var connection: NSXPCConnection?
    @ObservationIgnored private var connectionID: UUID?

    func activate() { isEnabled = true }

    func deactivate() {
        isEnabled = false
        disconnect()
        message = nil
    }

    func readings() async -> Result<[FanReading], Error> {
        await Task.detached(priority: .utility) { Result { try FanHardware().readings() } }.value
    }

    func enableManual(for fans: [FanReading]) {
        guard isEnabled, !isManual, !isRestoring, fans.contains(where: { $0.manualStartingRPM != nil }),
              let (proxy, id) = service() else { return }
        isManual = true
        canRetryRestore = false
        proxy.beginSession(reply: completion(for: id, sessionEnded: true))
        for fan in fans {
            if let rpm = fan.manualStartingRPM {
                update(rpm, for: fan, proxy: proxy, id: id)
            }
        }
    }

    func set(_ rpm: Int, for fan: FanReading) {
        guard isManual, !isRestoring, pendingRPM[fan.id] == nil,
              fan.canSetSpeed, fan.limits?.contains(rpm) == true else { return }
        guard let (proxy, id) = service() else { return }
        update(rpm, for: fan, proxy: proxy, id: id)
    }

    private func update(_ rpm: Int, for fan: FanReading, proxy: FanServiceProtocol, id: UUID) {
        let span = RuntimeLog.Span()
        RuntimeLog.record("fan.target", .started, span: span, metrics: ["fan": fan.id, "rpm": rpm])
        pendingRPM[fan.id] = rpm
        errors[fan.id] = nil
        message = nil
        proxy.updateFan(fan.id, rpm: rpm) { [weak self] error in
            RuntimeLog.record("fan.target.reply", error == nil ? .ok : .failed, span: span)
            Task { @MainActor in
                guard let self, self.connectionID == id else { return }
                self.pendingRPM[fan.id] = nil
                self.appliedRPM[fan.id] = error == nil ? rpm : nil
                self.errors[fan.id] = error
            }
        }
    }

    func restore() {
        guard isEnabled, !isRestoring else { return }
        guard let (proxy, id) = service() else { return }
        isRestoring = true
        message = nil
        let span = RuntimeLog.Span()
        RuntimeLog.record("fan.restore", .started, span: span)
        let finish = completion(for: id)
        proxy.restore { error in
            RuntimeLog.record("fan.restore.reply", error == nil ? .ok : .failed, span: span)
            finish(error)
        }
    }

    private func disconnect() {
        connectionID = nil
        connection?.invalidate()
        connection = nil
        isManual = false
        isRestoring = false
        canRetryRestore = false
        pendingRPM.removeAll()
        appliedRPM.removeAll()
        errors.removeAll()
    }

    private func completion(for id: UUID, sessionEnded: Bool = false) -> @Sendable (String?) -> Void {
        { [weak self] error in
            Task { @MainActor in
                guard let self, self.connectionID == id else { return }
                if sessionEnded && self.isRestoring { return }
                self.disconnect()
                self.canRetryRestore = error != nil
                self.message = error ?? "已恢复系统自动控制。"
            }
        }
    }

    private func service() -> (FanServiceProtocol, UUID)? {
        guard Permissions.fan.status == .enabled else {
            RuntimeLog.record("fan.service.permission", .failed)
            disconnect()
            message = nil
            return nil
        }
        if connection == nil {
            let id = UUID()
            let connection = NSXPCConnection(machServiceName: FanServiceID.name, options: .privileged)
            connectionID = id
            self.connection = connection
            let finish = completion(for: id)
            connection.remoteObjectInterface = NSXPCInterface(with: FanServiceProtocol.self)
            connection.invalidationHandler = { @Sendable in
                RuntimeLog.record("fan.connection.invalidation")
                finish("风扇服务连接已关闭，请检查权限设置。")
            }
            connection.interruptionHandler = { @Sendable in
                RuntimeLog.record("fan.connection.interruption")
                finish("风扇服务连接已中断。")
            }
            connection.resume()
        }
        guard let connection, let id = connectionID else { return nil }
        let finish = completion(for: id)
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ @Sendable error in
            RuntimeLog.record("fan.proxy", .failed, error: error)
            finish(error.localizedDescription)
        }) as? FanServiceProtocol else {
            disconnect()
            message = "无法连接风扇服务。"
            return nil
        }
        return (proxy, id)
    }
}
