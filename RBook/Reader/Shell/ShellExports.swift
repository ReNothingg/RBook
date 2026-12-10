import SwiftUI
import CoreTransferable
import UniformTypeIdentifiers

nonisolated enum ShellMath {
    static func unit(_ value: Double) -> Double {
        value.isFinite ? min(max(value, 0), 1) : 0
    }

    static func percent(_ value: Double) -> Int {
        Int((unit(value) * 100).rounded())
    }
}

nonisolated enum ShellExportFiles {
    static var directory: URL {
        let url = FileLocations.cache.appendingPathComponent("Exports", isDirectory: true)
        FileLocations.ensureDirectory(url)
        return url
    }

    static func safeName(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\:?%*|\"<>\n\r\t")
        let cleaned = title.components(separatedBy: invalid).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let limited = String(cleaned.prefix(120))
        return limited.isEmpty ? "RBook" : limited
    }

    static func notesFileName(for title: String) -> String {
        let base = safeName(title)
        return String(localized: "\(base) – Notes") + ".md"
    }

    static func write(_ text: String, named fileName: String) throws -> URL {
        let url = directory.appendingPathComponent(fileName)
        try Data(text.utf8).write(to: url, options: .atomic)
        return url
    }

    static func write(_ data: Data, named fileName: String) throws -> URL {
        let url = directory.appendingPathComponent(fileName)
        try data.write(to: url, options: .atomic)
        return url
    }
}

enum ShellNotesFormatter {
    static func markdown(book: Book, toc: [TOCEntry], usesPages: Bool) -> String {
        var lines: [String] = ["# \(book.title)"]
        if !book.displayAuthors.isEmpty {
            lines.append("")
            lines.append("*\(book.displayAuthors)*")
        }
        lines.append("")
        let annotations = book.annotations.sorted { $0.progression < $1.progression }
        if annotations.isEmpty {
            lines.append(String(localized: "No highlights or notes yet."))
            return lines.joined(separator: "\n")
        }
        var lastHeading: String?
        for annotation in annotations {
            let heading = chapterTitle(for: annotation.anchor.index, in: toc)
            if let heading, heading != lastHeading {
                lines.append("## \(heading)")
                lines.append("")
                lastHeading = heading
            }
            let quote = annotation.text
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .components(separatedBy: .newlines)
                .map { "> \($0)" }
                .joined(separator: "\n")
            lines.append(quote)
            if annotation.hasNote, let note = annotation.note?.trimmingCharacters(in: .whitespacesAndNewlines) {
                lines.append("")
                lines.append(String(localized: "**Note:** \(note)"))
            }
            lines.append("")
            let percent = ShellMath.percent(annotation.progression)
            let location = usesPages
                ? String(localized: "Page \(annotation.anchor.index + 1) · \(percent)%")
                : String(localized: "\(percent)%")
            lines.append("_\(location) · \(annotation.color.title)_")
            lines.append("")
            lines.append("---")
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    static func chapterTitle(for index: Int, in toc: [TOCEntry]) -> String? {
        var best: TOCEntry?
        for entry in toc where entry.index <= index {
            if let current = best {
                if entry.index >= current.index { best = entry }
            } else {
                best = entry
            }
        }
        guard let title = best?.title.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty else { return nil }
        return title
    }
}

nonisolated struct ShellNotesExport: Transferable, Sendable {
    let bookID: UUID
    let fileName: String
    let toc: [TOCEntry]
    let usesPages: Bool

    static var markdownType: UTType {
        UTType(filenameExtension: "md", conformingTo: .plainText) ?? .plainText
    }

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: ShellNotesExport.markdownType) { item in
            let markdown: String? = await MainActor.run {
                guard let book = LibraryStore.shared.book(id: item.bookID) else { return nil }
                return ShellNotesFormatter.markdown(book: book, toc: item.toc, usesPages: item.usesPages)
            }
            guard let markdown else { throw DocumentError.notFound }
            let url = try ShellExportFiles.write(markdown, named: item.fileName)
            return SentTransferredFile(url)
        }
    }
}
