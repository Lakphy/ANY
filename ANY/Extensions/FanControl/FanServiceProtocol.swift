import Foundation

nonisolated enum FanServiceID {
    static let name = "com.lakphy.any.fan-control"
}

@objc nonisolated protocol FanServiceProtocol {
    func setFan(_ index: Int, rpm: Int, reply: @escaping @Sendable (String?) -> Void)
    func stop()
    func restore(reply: @escaping @Sendable (String?) -> Void)
}
