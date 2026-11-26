//
//  CardImageAnalyzer.swift
//  GymTracker
//
//  Normalizes a card photo and extracts barcode and printed ID candidates.
//

import Foundation
import ImageIO
import UIKit
import Vision

struct CardImageAnalysis: Sendable {
    let imageData: Data
    let membershipID: String?
    let symbology: String?
    let textCandidates: [String]
}

enum CardImageError: LocalizedError {
    case unreadableImage

    var errorDescription: String? {
        "This image could not be opened. Choose another photo or file."
    }
}

enum CardImageAnalyzer {
    static func analyze(_ originalData: Data) async throws -> CardImageAnalysis {
        try await Task.detached(priority: .userInitiated) {
            let data = try normalizedJPEG(originalData)
            let barcodeRequest = VNDetectBarcodesRequest()
            let textRequest = VNRecognizeTextRequest()
            textRequest.recognitionLevel = .accurate
            textRequest.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(data: data)
            try handler.perform([barcodeRequest, textRequest])

            let barcode = barcodeRequest.results?
                .filter { $0.payloadStringValue?.isEmpty == false }
                .max { $0.confidence < $1.confidence }
            let candidates = textRequest.results?
                .compactMap { $0.topCandidates(1).first?.string }
                .flatMap { line in
                    line.components(separatedBy: .whitespacesAndNewlines)
                }
                .map { $0.trimmingCharacters(in: .punctuationCharacters) }
                .filter { candidate in
                    (5...32).contains(candidate.count) && candidate.contains(where: \.isNumber)
                } ?? []
            let uniqueCandidates = Array(NSOrderedSet(array: candidates)) as? [String] ?? candidates

            return CardImageAnalysis(
                imageData: data,
                membershipID: barcode?.payloadStringValue ?? uniqueCandidates.first,
                symbology: barcode?.symbology.rawValue,
                textCandidates: uniqueCandidates
            )
        }.value
    }

    private static func normalizedJPEG(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
            throw CardImageError.unreadableImage
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1800
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else {
            throw CardImageError.unreadableImage
        }
        return jpeg
    }
}
