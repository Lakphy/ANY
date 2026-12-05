import CoreGraphics
import Foundation
import ImageIO
import Vision

nonisolated enum ImageTextRead: Equatable, Sendable {
    case unreadable
    case text(String)
}

/// On-device text and QR recognition for screenshots and clipboard images.
nonisolated enum ImageVision {
    static func qrPayloads(png: Data?, tiff: Data?) async -> [String] {
        let png = png
        let tiff = tiff
        return await Task.detached(priority: .utility) {
            guard let image = cgImage(png: png, tiff: tiff) else { return [] }
            return readQRCodes(in: image)
        }.value
    }

    static func recognizeText(png: Data?, tiff: Data?) async -> ImageTextRead {
        let png = png
        let tiff = tiff
        return await Task.detached(priority: .userInitiated) {
            guard let image = cgImage(png: png, tiff: tiff) else { return .unreadable }
            guard let text = try? recognizeLines(in: image) else { return .unreadable }
            return .text(text)
        }.value
    }

    private static func cgImage(png: Data?, tiff: Data?) -> CGImage? {
        for data in [png, tiff].compactMap({ $0 }) where !data.isEmpty {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                  let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { continue }
            return image
        }
        return nil
    }

    private static func readQRCodes(in image: CGImage) -> [String] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: image)
        guard (try? handler.perform([request])) != nil else { return [] }
        let observations = (request.results ?? []).sorted { readingOrder($0.boundingBox, $1.boundingBox) }
        var seen = Set<String>()
        return observations.compactMap { observation -> String? in
            guard let payload = observation.payloadStringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !payload.isEmpty,
                  seen.insert(payload).inserted
            else { return nil }
            return payload
        }
    }

    static func recognizeLines(in image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.recognitionLanguages = ["zh-Hans", "en-US"]
        let handler = VNImageRequestHandler(cgImage: image)
        try handler.perform([request])
        let observations = (request.results ?? []).sorted { readingOrder($0.boundingBox, $1.boundingBox) }
        return observations
            .compactMap { $0.topCandidates(1).first?.string }
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .joined(separator: "\n")
    }

    /// Vision's origin is the bottom left. Read top-to-bottom, then left-to-right.
    private static func readingOrder(_ lhs: CGRect, _ rhs: CGRect) -> Bool {
        let dy = lhs.midY - rhs.midY
        if abs(dy) > 0.015 { return dy > 0 }
        return lhs.minX < rhs.minX
    }
}
