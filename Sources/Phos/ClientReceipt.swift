import Foundation
import CryptoKit
import ImageIO

enum ReceiptRowIssue: String, Codable, Sendable {
    case invalidID, invalidPick, invalidRating, conflicting, incomplete

    var explanation: String {
        switch self {
        case .invalidID: return L10n.tr("编号不完整，请核对前导零")
        case .invalidPick: return L10n.tr("入选标记无效")
        case .invalidRating: return L10n.tr("星级应为 0 至 5 的整数")
        case .conflicting: return L10n.tr("同一编号有矛盾记录")
        case .incomplete: return L10n.tr("回执列数不符")
        }
    }
}

/// A round is a complete set, never an incremental patch. Keep only local
/// feedback and the identity of its immutable map, not a second copy of the RAW.
struct ClientReceipt: Codable, Equatable, Sendable {
    let galleryID: String
    let title: String
    let roundID: String?
    let mapDigest: Data
    let rows: [ProofingClientSelection]

    var isLegacy: Bool { roundID == nil }
    func selected(_ row: ProofingClientSelection) -> Bool {
        row.issue == nil && (row.picked || (isLegacy && row.rating > 0))
    }
    var choices: Set<String> { Set(rows.filter(selected).map(\.id)) }
    var rule: String {
        isLegacy ? L10n.tr("旧版图库 · 爱心或星级均入选") : L10n.tr("仅爱心入选 · 星级表示偏好")
    }
}

extension ProofingExporter {
    static func editDigest(_ params: EditParams) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return Data(SHA256.hash(data: try encoder.encode(params)))
    }

    static func sampleDirectory(_ gallery: String, in directory: URL) -> URL {
        directory.appendingPathComponent("Samples", isDirectory: true)
            .appendingPathComponent(gallery, isDirectory: true)
    }

    static func sampleURL(gallery: String, id: String, directory: URL) -> URL? {
        guard isValidGalleryID(gallery), validSequence(id) else { return nil }
        return sampleDirectory(gallery, in: directory).appendingPathComponent(id + ".jpg")
    }

    static func validSequence(_ id: String) -> Bool {
        guard (3...10).contains(id.utf8.count), id.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(id), number > 0 else { return false }
        return id == String(format: "%03ld", number)
    }

    /// Derive the comparison image from the actual sent JPEG, including
    /// watermark and crop. Re-encoding only pixels drops all source metadata.
    static func storeSample(from url: URL, at out: URL) throws {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 480]
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary),
              let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil)
        else { throw CocoaError(.fileWriteUnknown) }
        CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// A duplicate record may never override a "no". Older galleries sometimes
    /// wrote one positive row for the heart and another for the star rating.
    static func uniqueFeedback(_ rows: [ProofingClientSelection], legacy: Bool) -> [ProofingClientSelection] {
        var result: [ProofingClientSelection] = []
        var offsets: [String: Int] = [:]
        var seen: Set<ProofingClientSelection> = []
        for row in rows {
            var normalized = row
            normalized.recordNumber = 0
            guard seen.insert(normalized).inserted else { continue }
            guard let index = offsets[row.id] else {
                offsets[row.id] = result.count
                result.append(row)
                continue
            }
            let previous = result[index]
            let pair = [previous, row]
            if legacy, pair.allSatisfy({ $0.issue == nil }),
               previous.note == row.note, previous.filename == row.filename,
               pair.contains(where: { $0.picked && $0.rating == 0 }),
               pair.contains(where: { !$0.picked && $0.rating > 0 }) {
                result[index] = ProofingClientSelection(id: row.id, picked: true,
                    rating: max(previous.rating, row.rating), note: row.note, filename: row.filename,
                    recordNumber: previous.recordNumber)
            } else {
                result[index].issue = .conflicting
            }
        }
        return result
    }
}
