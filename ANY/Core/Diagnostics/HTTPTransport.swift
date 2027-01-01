import Foundation

/// Preserves URLSession's exact response and error. Diagnostics only receive the operation label,
/// HTTP status and elapsed time, never the request, response body, headers or URL.
nonisolated enum HTTPTransport {
    static func data(for request: URLRequest, operation: StaticString) async throws -> (Data, URLResponse) {
        let span = RuntimeLog.Span()
        do {
            let result = try await URLSession.shared.data(for: request)
            let status = (result.1 as? HTTPURLResponse)?.statusCode
            let ok = status.map { (200..<400).contains($0) } ?? false
            RuntimeLog.record(operation, ok ? .ok : .failed, span: span, code: status,
                              metrics: ["responseBytes": result.0.count, "timedOut": 0])
            return result
        } catch {
            let timedOut = (error as? URLError)?.code == .timedOut
            RuntimeLog.record(operation, .failed, span: span, error: error,
                              metrics: ["timedOut": timedOut ? 1 : 0])
            throw error
        }
    }
}
