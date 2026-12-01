import Foundation
import Observation

@Observable
final class FanControl {
    private(set) var isEnabled = false
    private(set) var operation: Operation?
    private(set) var message: String?
    private(set) var hasError = false
    @ObservationIgnored private var connection: NSXPCConnection?
    private var requestID: UUID?

    enum Operation: Equatable {
        case set(fan: Int, rpm: Int)
        case restore
    }

    func activate() { isEnabled = true }
    func deactivate() {
        connection?.invalidate()
        isEnabled = false
    }

    func readings() async -> Result<[FanReading], Error> {
        await Task.detached(priority: .utility) { Result { try FanHardware().readings() } }.value
    }

    func set(_ rpm: Int, for fan: FanReading) {
        guard fan.canSetSpeed, fan.limits?.contains(rpm) == true else { return }
        launch(.set(fan: fan.id, rpm: rpm))
    }

    func restore() {
        if case .set = operation, let connection {
            operation = .restore
            (connection.remoteObjectProxy as? FanServiceProtocol)?.stop()
        } else {
            launch(.restore)
        }
    }

    private func launch(_ request: Operation) {
        guard isEnabled, operation == nil else { return }
        guard Permissions.fan.status == .enabled else {
            hasError = true
            message = "请先在 ANY 设置的「权限」中启用风扇控制服务。"
            return
        }
        let id = UUID()
        let connection = NSXPCConnection(machServiceName: FanServiceID.name, options: .privileged)
        self.connection = connection
        requestID = id
        operation = request
        message = nil
        let finish: @Sendable (String?) -> Void = { [weak self] error in
            Task { @MainActor in
                guard let self, self.requestID == id else { return }
                self.requestID = nil
                self.connection?.invalidate()
                self.connection = nil
                self.operation = nil
                self.hasError = error != nil
                self.message = error ?? "已恢复系统自动控制。"
            }
        }
        connection.remoteObjectInterface = NSXPCInterface(with: FanServiceProtocol.self)
        connection.invalidationHandler = { finish("风扇服务连接已关闭，请检查权限设置。") }
        connection.interruptionHandler = { finish("风扇服务连接已中断。") }
        connection.resume()
        guard let proxy = connection.remoteObjectProxyWithErrorHandler({ finish($0.localizedDescription) }) as? FanServiceProtocol else {
            finish("无法连接风扇服务。")
            return
        }
        switch request {
        case let .set(fan, rpm): proxy.setFan(fan, rpm: rpm, reply: finish)
        case .restore: proxy.restore(reply: finish)
        }
    }
}
