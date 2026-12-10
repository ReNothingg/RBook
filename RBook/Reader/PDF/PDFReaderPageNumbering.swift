import Foundation
import CoreGraphics
import PDFKit
import Vision

nonisolated enum PDFReaderPageNumbering: Equatable, Sendable {
    case none
    case labels([String?])
    case offset(Int)

    func label(forIndex index: Int) -> String? {
        switch self {
        case .none:
            return nil
        case .labels(let labels):
            guard labels.indices.contains(index) else { return nil }
            return labels[index]
        case .offset(let offset):
            let printed = index + 1 - offset
            return printed >= 1 ? String(printed) : nil
        }
    }

    func index(forLabel label: String, pageCount: Int) -> Int? {
        let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        switch self {
        case .none:
            return nil
        case .labels(let labels):
            return labels.firstIndex { $0?.caseInsensitiveCompare(trimmed) == .orderedSame }
        case .offset(let offset):
            guard let printed = Int(trimmed), printed >= 1 else { return nil }
            let index = printed - 1 + offset
            return (0..<pageCount).contains(index) ? index : nil
        }
    }
}

nonisolated enum PDFReaderPageNumberDetector {
    static func detect(in document: PDFDocument, isCancelled: () -> Bool = { false }) -> PDFReaderPageNumbering {
        let count = document.pageCount
        guard count > 2 else { return .none }
        if let labels = nativeLabels(in: document) { return .labels(labels) }
        if isCancelled() { return .none }
        let textSamples = sampleIndices(count: count, limit: 48).map { ($0, textNumbers(on: document.page(at: $0))) }
        if let offset = vote(textSamples, pageCount: count) {
            return offset == 0 ? .none : .offset(offset)
        }
        var visualSamples: [(Int, Set<Int>)] = []
        for index in sampleIndices(count: count, limit: 12) {
            if isCancelled() { return .none }
            visualSamples.append((index, recognizedNumbers(on: document.page(at: index))))
            if visualSamples.count == 5, visualSamples.allSatisfy({ $0.1.isEmpty }) { return .none }
            if visualSamples.count >= 6, let offset = vote(visualSamples, pageCount: count, minimumVotes: 5) {
                return offset == 0 ? .none : .offset(offset)
            }
        }
        if let offset = vote(visualSamples, pageCount: count) {
            return offset == 0 ? .none : .offset(offset)
        }
        return .none
    }

    static func integers(in text: String) -> Set<Int> {
        var result = Set<Int>()
        var digits = ""
        func flush() {
            if !digits.isEmpty, digits.count <= 4, let value = Int(digits) { result.insert(value) }
            digits = ""
        }
        for scalar in text.unicodeScalars {
            if ("0"..."9").contains(scalar) {
                digits.unicodeScalars.append(scalar)
            } else {
                flush()
            }
        }
        flush()
        return result
    }

    static func vote(_ samples: [(Int, Set<Int>)], pageCount: Int, minimumVotes: Int = 3) -> Int? {
        var tally: [Int: Int] = [:]
        var informative = 0
        for (index, numbers) in samples {
            let offsets = Set(numbers.filter { $0 >= 1 && $0 <= pageCount * 2 }.map { index + 1 - $0 }.filter { abs($0) < pageCount })
            guard !offsets.isEmpty else { continue }
            informative += 1
            for offset in offsets { tally[offset, default: 0] += 1 }
        }
        let ranked = tally.sorted { $0.value == $1.value ? abs($0.key) < abs($1.key) : $0.value > $1.value }
        guard let best = ranked.first else { return nil }
        let runnerUp = ranked.dropFirst().first?.value ?? 0
        guard best.value >= minimumVotes, Double(best.value) >= Double(informative) * 0.3, best.value >= runnerUp * 2 else { return nil }
        return best.key
    }

    private static func nativeLabels(in document: PDFDocument) -> [String?]? {
        var labels: [String?] = []
        labels.reserveCapacity(document.pageCount)
        var differs = false
        for index in 0..<document.pageCount {
            let raw = document.page(at: index)?.label?.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = (raw?.isEmpty ?? true) ? nil : raw
            if let label, label != String(index + 1) { differs = true }
            labels.append(label)
        }
        return differs ? labels : nil
    }

    private static func sampleIndices(count: Int, limit: Int) -> [Int] {
        let n = min(limit, count)
        guard n > 1 else { return [0] }
        var seen = Set<Int>()
        return (0..<n).compactMap { step in
            let index = Int((Double(step) * Double(count - 1) / Double(n - 1)).rounded())
            return seen.insert(index).inserted ? index : nil
        }
    }

    private static func bands(of page: PDFPage) -> [CGRect] {
        let box = page.bounds(for: .cropBox)
        guard box.width > 1, box.height > 1 else { return [] }
        let fraction: CGFloat = 0.14
        if page.rotation % 180 == 0 {
            let height = box.height * fraction
            return [
                CGRect(x: box.minX, y: box.maxY - height, width: box.width, height: height),
                CGRect(x: box.minX, y: box.minY, width: box.width, height: height)
            ]
        }
        let width = box.width * fraction
        return [
            CGRect(x: box.minX, y: box.minY, width: width, height: box.height),
            CGRect(x: box.maxX - width, y: box.minY, width: width, height: box.height)
        ]
    }

    private static func textNumbers(on page: PDFPage?) -> Set<Int> {
        guard let page else { return [] }
        var numbers = Set<Int>()
        for band in bands(of: page) {
            if let text = page.selection(for: band)?.string {
                numbers.formUnion(integers(in: text))
            }
        }
        return numbers
    }

    private static func recognizedNumbers(on page: PDFPage?) -> Set<Int> {
        guard let page, page.rotation % 180 == 0 else { return [] }
        var numbers = Set<Int>()
        for band in bands(of: page) {
            guard let image = render(page, band: band) else { continue }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = false
            let handler = VNImageRequestHandler(cgImage: image)
            guard (try? handler.perform([request])) != nil else { continue }
            for observation in request.results ?? [] {
                if let text = observation.topCandidates(1).first?.string {
                    numbers.formUnion(integers(in: text))
                }
            }
        }
        return numbers
    }

    private static func render(_ page: PDFPage, band: CGRect) -> CGImage? {
        let scale = min(2, 1000 / max(band.width, band.height, 1))
        let width = Int(band.width * scale)
        let height = Int(band.height * scale)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -band.minX, y: -band.minY)
        page.draw(with: .cropBox, to: context)
        return context.makeImage()
    }
}
