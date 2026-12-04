import Foundation

nonisolated enum FanServiceID {
    static let name = "com.lakphy.any.fan-control"
}

@objc nonisolated protocol FanServiceProtocol {
    // The session reply arrives after the helper has released its manual controls.
    func beginSession(reply: @escaping @Sendable (String?) -> Void)
    func updateFan(_ index: Int, rpm: Int, reply: @escaping @Sendable (String?) -> Void)
    func restore(reply: @escaping @Sendable (String?) -> Void)
}
