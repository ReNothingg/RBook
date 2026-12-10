import UIKit
import SwiftUI
import PDFKit

nonisolated struct PDFReaderSchemeStyle: Equatable, Sendable {
    var scheme: ReaderColorScheme
    var invertImages: Bool

    var invertsDocument: Bool { scheme.isDark }
    var preservesImages: Bool { scheme.isDark && !invertImages }

    var imageDimming: CGFloat {
        switch scheme {
        case .night: 0.38
        case .dusk: 0.22
        case .console: 0.3
        default: 0
        }
    }

    var showsPageShadows: Bool { !scheme.isDark }
}

extension UIColor {
    convenience init(pdfReaderHex hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var value: UInt64 = 0
        Scanner(string: s).scanHexInt64(&value)
        self.init(red: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var pdfReaderInverted: UIColor {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard getRed(&r, green: &g, blue: &b, alpha: &a) else { return self }
        return UIColor(red: 1 - r, green: 1 - g, blue: 1 - b, alpha: a)
    }
}

extension PDFReaderSchemeStyle {
    func documentColor(_ color: UIColor) -> UIColor {
        invertsDocument ? color.pdfReaderInverted : color
    }

    func highlightColor(_ color: HighlightColor, style: AnnotationStyle) -> UIColor {
        let c = color.rgb
        let alpha: CGFloat = style == .highlight ? 0.38 : 0.95
        return documentColor(UIColor(red: c.red, green: c.green, blue: c.blue, alpha: alpha))
    }

    var pageBackground: UIColor {
        switch scheme {
        case .day: UIColor(pdfReaderHex: scheme.backgroundHex)
        default: .white
        }
    }

    var selectionTint: UIColor? {
        invertsDocument ? UIColor.systemBlue.resolvedColor(with: UITraitCollection(userInterfaceStyle: .light)).pdfReaderInverted : nil
    }
}

final class PDFReaderSchemeOverlay {
    let layers: [UIView]

    init() {
        layers = (0..<3).map { _ in
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.isHidden = true
            view.accessibilityElementsHidden = true
            view.isAccessibilityElement = false
            return view
        }
    }

    func apply(_ style: PDFReaderSchemeStyle) {
        let text = UIColor(pdfReaderHex: style.scheme.textHex)
        let background = UIColor(pdfReaderHex: style.scheme.backgroundHex)
        var specs: [(UIColor, String)?] = [nil, nil, nil]
        switch style.scheme {
        case .day:
            break
        case .sepia:
            specs[0] = (text, "screenBlendMode")
            specs[1] = (background, "multiplyBlendMode")
        case .dusk, .night, .console:
            specs[0] = (.white, "differenceBlendMode")
            specs[1] = (text, "multiplyBlendMode")
            if style.scheme.backgroundHex.uppercased() != "#000000" {
                specs[2] = (background, "screenBlendMode")
            }
        }
        for (view, spec) in zip(layers, specs) {
            if let spec {
                view.backgroundColor = spec.0
                view.layer.compositingFilter = spec.1
                view.isHidden = false
            } else {
                view.layer.compositingFilter = nil
                view.isHidden = true
            }
        }
    }
}

extension PDFReaderController {
    func updateImageRegionOverlay() {
        guard schemeStyle.preservesImages, isConfigured, document != nil else {
            container.updateImageRegions([], dimming: 0)
            return
        }
        var rects: [CGRect] = []
        for page in pdfView.visiblePages {
            guard let index = pageIndex(of: page) else { continue }
            guard let regions = imageRegionCache[index] else {
                requestImageRegions(for: index)
                continue
            }
            guard !regions.isEmpty else { continue }
            let box = page.bounds(for: pdfView.displayBox)
            for region in regions {
                let clipped = region.intersection(box)
                guard !clipped.isNull, clipped.width > 1, clipped.height > 1 else { continue }
                let inContainer = container.convert(pdfView.convert(clipped, from: page), from: pdfView).insetBy(dx: 0.5, dy: 0.5)
                let visible = inContainer.intersection(container.bounds)
                if !visible.isNull, visible.width > 0.5, visible.height > 0.5 { rects.append(visible) }
            }
        }
        container.updateImageRegions(rects, dimming: schemeStyle.imageDimming)
    }

    private func requestImageRegions(for index: Int) {
        guard !isClosed, isSceneActive, !imageRegionRequests.contains(index) else { return }
        imageRegionRequests.insert(index)
        let worker = renderWorker
        Task { [weak self] in
            let rects = await worker.imageRegions(for: index)
            guard let self, !self.isClosed else { return }
            self.imageRegionRequests.remove(index)
            self.imageRegionCache[index] = rects
            self.updateImageRegionOverlay()
        }
    }

    func trimImageRegionCache() {
        guard imageRegionCache.count > 64 else { return }
        let visible = Set(pdfView.visiblePages.compactMap { pageIndex(of: $0) })
        imageRegionCache = imageRegionCache.filter { visible.contains($0.key) }
    }
}
