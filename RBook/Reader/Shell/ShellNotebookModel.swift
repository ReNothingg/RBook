import SwiftUI
import UIKit
import PencilKit
import Observation

nonisolated enum ShellNotebookPaper: String, Codable, CaseIterable, Sendable, Identifiable {
    case plain
    case lined
    case grid
    case dots

    var id: String { rawValue }

    var title: String {
        switch self {
        case .plain: String(localized: "Plain")
        case .lined: String(localized: "Lined")
        case .grid: String(localized: "Grid")
        case .dots: String(localized: "Dots")
        }
    }

    var systemImage: String {
        switch self {
        case .plain: "doc"
        case .lined: "line.3.horizontal"
        case .grid: "squareshape.split.3x3"
        case .dots: "circle.grid.3x3"
        }
    }
}

nonisolated struct ShellNotebookPage: Codable, Hashable, Sendable, Identifiable {
    var id: UUID
    var paper: ShellNotebookPaper
    var createdAt: Date
}

nonisolated struct ShellNotebookManifest: Codable, Sendable {
    var version: Int = 1
    var pages: [ShellNotebookPage]
    var defaultPaper: ShellNotebookPaper?
}

nonisolated enum ShellNotebookPaperRenderer {
    static let pageSize = CGSize(width: 820, height: 1160)

    static func draw(_ paper: ShellNotebookPaper, in context: CGContext, rect: CGRect) {
        let scale = rect.width / pageSize.width
        context.saveGState()
        context.setFillColor(UIColor(red: 1, green: 1, blue: 0.995, alpha: 1).cgColor)
        context.fill(rect)
        let lineColor = UIColor(red: 0.52, green: 0.64, blue: 0.80, alpha: 0.5).cgColor
        switch paper {
        case .plain:
            break
        case .lined:
            context.setStrokeColor(lineColor)
            context.setLineWidth(max(0.5, scale))
            var y = rect.minY + 112 * scale
            while y < rect.maxY - 24 * scale {
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += 36 * scale
            }
            context.strokePath()
            context.setStrokeColor(UIColor(red: 0.90, green: 0.42, blue: 0.42, alpha: 0.5).cgColor)
            context.move(to: CGPoint(x: rect.minX + 84 * scale, y: rect.minY))
            context.addLine(to: CGPoint(x: rect.minX + 84 * scale, y: rect.maxY))
            context.strokePath()
        case .grid:
            context.setStrokeColor(lineColor)
            context.setLineWidth(max(0.4, 0.75 * scale))
            let step = 32 * scale
            var x = rect.minX + step
            while x < rect.maxX {
                context.move(to: CGPoint(x: x, y: rect.minY))
                context.addLine(to: CGPoint(x: x, y: rect.maxY))
                x += step
            }
            var y = rect.minY + step
            while y < rect.maxY {
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
                y += step
            }
            context.strokePath()
        case .dots:
            context.setFillColor(UIColor(red: 0.45, green: 0.52, blue: 0.62, alpha: 0.6).cgColor)
            let step = 32 * scale
            let radius = max(0.6, 1.6 * scale)
            var y = rect.minY + step
            while y < rect.maxY {
                var x = rect.minX + step
                while x < rect.maxX {
                    context.fillEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                    x += step
                }
                y += step
            }
        }
        context.restoreGState()
    }
}

nonisolated enum ShellNotebookRenderer {
    static func inkImage(_ drawing: PKDrawing, rect: CGRect, scale: CGFloat) -> UIImage? {
        guard !drawing.strokes.isEmpty else { return nil }
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: rect, scale: scale)
        }
        return image
    }

    static func thumbnail(paper: ShellNotebookPaper, drawing: PKDrawing, width: CGFloat, displayScale: CGFloat) -> UIImage {
        let pageSize = ShellNotebookPaperRenderer.pageSize
        let factor = width / pageSize.width
        let size = CGSize(width: width, height: pageSize.height * factor)
        let format = UIGraphicsImageRendererFormat()
        format.scale = displayScale
        format.opaque = true
        let ink = inkImage(drawing, rect: CGRect(origin: .zero, size: pageSize), scale: factor * displayScale)
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            ShellNotebookPaperRenderer.draw(paper, in: context.cgContext, rect: CGRect(origin: .zero, size: size))
            ink?.draw(in: CGRect(origin: .zero, size: size))
        }
    }

    static func pdfData(pages: [(ShellNotebookPaper, PKDrawing)], title: String) -> Data {
        let pageRect = CGRect(origin: .zero, size: ShellNotebookPaperRenderer.pageSize)
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = [
            kCGPDFContextTitle as String: title,
            kCGPDFContextCreator as String: "RBook"
        ]
        let renderer = UIGraphicsPDFRenderer(bounds: pageRect, format: format)
        return renderer.pdfData { context in
            for (paper, drawing) in pages {
                context.beginPage()
                ShellNotebookPaperRenderer.draw(paper, in: context.cgContext, rect: pageRect)
                if let ink = inkImage(drawing, rect: pageRect, scale: 3) {
                    ink.draw(in: pageRect)
                }
            }
        }
    }
}

@Observable
final class ShellNotebookModel {
    let bookID: UUID
    let bookTitle: String
    private(set) var pages: [ShellNotebookPage] = []
    var currentPageID: UUID?
    private(set) var thumbnails: [UUID: UIImage] = [:]
    private(set) var defaultPaper: ShellNotebookPaper = .lined
    private(set) var isLoaded = false

    @ObservationIgnored private var drawings: [UUID: PKDrawing] = [:]
    @ObservationIgnored private var dirtyDrawings: Set<UUID> = []
    @ObservationIgnored private var manifestDirty = false
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var thumbnailTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var directory: URL?

    init(bookID: UUID, bookTitle: String) {
        self.bookID = bookID
        self.bookTitle = bookTitle
    }

    var currentPage: ShellNotebookPage? {
        pages.first { $0.id == currentPageID }
    }

    var currentIndex: Int? {
        pages.firstIndex { $0.id == currentPageID }
    }

    private var notebookDirectory: URL {
        if let directory { return directory }
        let url = FileLocations.notebookDirectory(for: bookID)
        directory = url
        return url
    }

    private var manifestURL: URL { notebookDirectory.appendingPathComponent("manifest.json") }

    private func drawingURL(_ id: UUID) -> URL {
        notebookDirectory.appendingPathComponent("\(id.uuidString).drawing")
    }

    func loadIfNeeded() {
        guard !isLoaded else { return }
        isLoaded = true
        if let data = try? Data(contentsOf: manifestURL),
           let manifest = try? JSONDecoder().decode(ShellNotebookManifest.self, from: data),
           !manifest.pages.isEmpty {
            pages = manifest.pages
            defaultPaper = manifest.defaultPaper ?? .lined
        } else {
            pages = [ShellNotebookPage(id: UUID(), paper: .lined, createdAt: .now)]
            manifestDirty = true
        }
        currentPageID = pages.first?.id
    }

    func drawing(for id: UUID) -> PKDrawing {
        if let cached = drawings[id] { return cached }
        var result = PKDrawing()
        if let data = try? Data(contentsOf: drawingURL(id)), let decoded = try? PKDrawing(data: data) {
            result = decoded
        }
        drawings[id] = result
        return result
    }

    func updateDrawing(_ drawing: PKDrawing, for id: UUID) {
        guard pages.contains(where: { $0.id == id }) else { return }
        drawings[id] = drawing
        dirtyDrawings.insert(id)
        scheduleSave()
        scheduleThumbnail(for: id, delay: 0.6)
    }

    func select(_ id: UUID) {
        guard pages.contains(where: { $0.id == id }) else { return }
        currentPageID = id
    }

    func selectNext() {
        guard let index = currentIndex, index + 1 < pages.count else { return }
        currentPageID = pages[index + 1].id
    }

    func selectPrevious() {
        guard let index = currentIndex, index > 0 else { return }
        currentPageID = pages[index - 1].id
    }

    func addPage(after id: UUID?) {
        let paper = currentPage?.paper ?? defaultPaper
        let page = ShellNotebookPage(id: UUID(), paper: paper, createdAt: .now)
        var insertAt = pages.count
        if let id, let index = pages.firstIndex(where: { $0.id == id }) {
            insertAt = index + 1
        }
        pages.insert(page, at: insertAt)
        drawings[page.id] = PKDrawing()
        currentPageID = page.id
        manifestDirty = true
        scheduleSave()
    }

    func duplicatePage(_ id: UUID) {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
        let source = pages[index]
        let copy = ShellNotebookPage(id: UUID(), paper: source.paper, createdAt: .now)
        pages.insert(copy, at: index + 1)
        drawings[copy.id] = drawing(for: id)
        dirtyDrawings.insert(copy.id)
        currentPageID = copy.id
        manifestDirty = true
        scheduleSave()
        scheduleThumbnail(for: copy.id, delay: 0)
    }

    func deletePage(_ id: UUID) {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
        pages.remove(at: index)
        drawings[id] = nil
        thumbnails[id] = nil
        dirtyDrawings.remove(id)
        thumbnailTasks[id]?.cancel()
        thumbnailTasks[id] = nil
        let url = drawingURL(id)
        BackgroundPersistence.perform {
            try? FileManager.default.removeItem(at: url)
        }
        if pages.isEmpty {
            let page = ShellNotebookPage(id: UUID(), paper: defaultPaper, createdAt: .now)
            pages = [page]
            drawings[page.id] = PKDrawing()
        }
        if currentPageID == id || currentPage == nil {
            currentPageID = pages[min(index, pages.count - 1)].id
        }
        manifestDirty = true
        scheduleSave()
    }

    func movePage(_ id: UUID, by offset: Int) {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard pages.indices.contains(target) else { return }
        pages.swapAt(index, target)
        manifestDirty = true
        scheduleSave()
    }

    func movePage(_ id: UUID, before targetID: UUID) {
        guard id != targetID, let from = pages.firstIndex(where: { $0.id == id }) else { return }
        let page = pages.remove(at: from)
        let to = pages.firstIndex(where: { $0.id == targetID }) ?? pages.count
        pages.insert(page, at: to)
        manifestDirty = true
        scheduleSave()
    }

    func setPaper(_ paper: ShellNotebookPaper, for id: UUID) {
        guard let index = pages.firstIndex(where: { $0.id == id }) else { return }
        pages[index].paper = paper
        defaultPaper = paper
        manifestDirty = true
        scheduleSave()
        scheduleThumbnail(for: id, delay: 0)
    }

    func isEmpty(_ id: UUID) -> Bool {
        drawing(for: id).strokes.isEmpty
    }

    func ensureThumbnail(for id: UUID) {
        guard thumbnails[id] == nil, thumbnailTasks[id] == nil else { return }
        scheduleThumbnail(for: id, delay: 0)
    }

    private func scheduleThumbnail(for id: UUID, delay: Double) {
        thumbnailTasks[id]?.cancel()
        thumbnailTasks[id] = Task { [weak self] in
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            } else {
                await Task.yield()
            }
            guard !Task.isCancelled, let self, let page = self.pages.first(where: { $0.id == id }) else { return }
            let drawing = self.drawing(for: id)
            self.thumbnails[id] = ShellNotebookRenderer.thumbnail(paper: page.paper, drawing: drawing, width: 96, displayScale: 2)
            self.thumbnailTasks[id] = nil
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard isLoaded else { return }
        var jobs: [(URL, PKDrawing)] = []
        for id in dirtyDrawings {
            guard let drawing = drawings[id] else { continue }
            jobs.append((drawingURL(id), drawing))
        }
        dirtyDrawings.removeAll()
        let manifest = manifestDirty ? ShellNotebookManifest(pages: pages, defaultPaper: defaultPaper) : nil
        manifestDirty = false
        guard !jobs.isEmpty || manifest != nil else { return }
        let url = manifestURL
        let drawings = jobs
        BackgroundPersistence.perform {
            for (target, drawing) in drawings {
                try? drawing.dataRepresentation().write(to: target, options: .atomic)
            }
            if let manifest, let data = try? JSONEncoder().encode(manifest) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    func exportPDF() async -> URL? {
        saveNow()
        let items = pages.map { ($0.paper, drawing(for: $0.id)) }
        let title = bookTitle
        let name = String(localized: "\(ShellExportFiles.safeName(bookTitle)) – Notebook") + ".pdf"
        return await Self.renderPDF(items, title: title, fileName: name)
    }

    @concurrent private static func renderPDF(_ items: [(ShellNotebookPaper, PKDrawing)], title: String, fileName: String) async -> URL? {
        let data = ShellNotebookRenderer.pdfData(pages: items, title: title)
        return try? ShellExportFiles.write(data, named: fileName)
    }
}
