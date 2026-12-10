import UIKit
import PDFKit

nonisolated enum PDFReaderPageSizing {
    static let exactSpread: CGFloat = 0.04
    static let croppedSpread: CGFloat = 0.3

    static func typicalExtent(_ values: [CGFloat], spread: CGFloat) -> CGFloat? {
        let sorted = values.filter { $0.isFinite && $0 > 1 }.sorted()
        guard !sorted.isEmpty else { return nil }
        let limit = sorted[sorted.count / 2] * (1 + spread)
        return sorted.last { $0 <= limit }
    }
}

extension PDFReaderController {
    func applyPageBoxes(_ indices: Set<Int>? = nil) {
        guard let document else { return }
        let count = document.pageCount
        var widths: [CGFloat] = []
        var heights: [CGFloat] = []
        widths.reserveCapacity(count)
        heights.reserveCapacity(count)
        for index in 0..<count {
            guard let page = document.page(at: index) else { continue }
            let box = baseBox(for: page, index: index)
            let rotated = page.rotation % 180 != 0
            widths.append(rotated ? box.height : box.width)
            heights.append(rotated ? box.width : box.height)
        }
        let spread = cropper.isActive ? PDFReaderPageSizing.croppedSpread : PDFReaderPageSizing.exactSpread
        if let typicalWidth = PDFReaderPageSizing.typicalExtent(widths, spread: spread), let typicalHeight = PDFReaderPageSizing.typicalExtent(heights, spread: spread) {
            referencePageSize = CGSize(width: typicalWidth, height: typicalHeight)
        } else {
            referencePageSize = nil
        }
        let widest = widths.max() ?? 0
        let width: CGFloat? = layout.twoUp && widest > 1 ? widest : nil
        let refreshAll = indices == nil || width != spreadWidth
        spreadWidth = width
        let targets = refreshAll ? Array(0..<count) : indices.map { $0.filter { $0 >= 0 && $0 < count }.sorted() } ?? []
        var changed = false
        for index in targets {
            guard let page = document.page(at: index) else { continue }
            let base = baseBox(for: page, index: index)
            let target = width.map { spreadBox(base, page: page, index: index, width: $0) } ?? base
            let current = page.bounds(for: .cropBox)
            guard current != target else { continue }
            if originalBoxes[index] == nil { originalBoxes[index] = current }
            let media = originalMediaBoxes[index] ?? page.bounds(for: .mediaBox)
            if originalMediaBoxes[index] == nil { originalMediaBoxes[index] = media }
            let neededMedia = media.union(target)
            if page.bounds(for: .mediaBox) != neededMedia { page.setBounds(neededMedia, for: .mediaBox) }
            page.setBounds(target, for: .cropBox)
            changed = true
        }
        guard changed else { return }
        pdfView.layoutDocumentView()
        markup.invalidateOverlayLayout()
    }

    func maskedBox(for page: PDFPage, index: Int) -> CGRect? {
        guard spreadWidth != nil else { return nil }
        let base = baseBox(for: page, index: index)
        return base == page.bounds(for: .cropBox) ? nil : base
    }

    private func baseBox(for page: PDFPage, index: Int) -> CGRect {
        cropper.croppedBox(for: index) ?? originalBox(for: page, index: index)
    }

    private func displayWidth(of box: CGRect, page: PDFPage) -> CGFloat {
        page.rotation % 180 == 0 ? box.width : box.height
    }

    private func spreadBox(_ base: CGRect, page: PDFPage, index: Int, width: CGFloat) -> CGRect {
        let extra = width - displayWidth(of: base, page: page)
        guard extra > 0.5 else { return base }
        let leading = (index + (pdfView.displaysAsBook ? 1 : 0)) % 2 == 0
        let outerIsLeft = leading != pdfView.displaysRTL
        var box = base
        switch (page.rotation % 360 + 360) % 360 {
        case 90:
            if outerIsLeft { box.origin.y -= extra }
            box.size.height += extra
        case 180:
            if !outerIsLeft { box.origin.x -= extra }
            box.size.width += extra
        case 270:
            if !outerIsLeft { box.origin.y -= extra }
            box.size.height += extra
        default:
            if outerIsLeft { box.origin.x -= extra }
            box.size.width += extra
        }
        return box
    }
}
