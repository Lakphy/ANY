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
            RuntimeLog.record(operation, ok ? .ok : .failed, span: span, code: status)
            return result
        } catch {
            RuntimeLog.record(operation, .failed, span: span, error: error)
            throw error
        }
    }
}
