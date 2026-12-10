import SwiftUI
import UIKit

struct ShellSidebarPanel: View {
    @Bindable var session: ReaderSession
    let isSheet: Bool
    let isKidsMode: Bool
    @Environment(\.dismiss) private var dismiss

    private var tabs: [ShellSidebarTab] {
        ShellSidebarTab.allCases.filter { $0 != .thumbnails || session.supportsThumbnails }
    }

    var body: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Text(session.sidebarTab.title)
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Button {
                    close()
                } label: {
                    Image(systemName: isSheet ? "xmark" : "sidebar.leading")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 32, height: 32)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel(Text("Close"))
            }
            .padding(.horizontal, 18)
            Picker("Section", selection: $session.sidebarTab) {
                ForEach(tabs) { tab in
                    Image(systemName: tab.systemImage)
                        .accessibilityLabel(Text(tab.title))
                        .tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal, 16)
            Group {
                switch session.sidebarTab {
                case .contents:
                    ShellContentsList(session: session, onSelect: didSelect)
                case .thumbnails:
                    ShellThumbnailGrid(session: session, onSelect: didSelect)
                case .bookmarks:
                    ShellBookmarksList(session: session, onSelect: didSelect)
                case .annotations:
                    ShellAnnotationsList(session: session, isKidsMode: isKidsMode, onSelect: didSelect)
                }
            }
            .frame(maxHeight: .infinity)
        }
        .padding(.top, 16)
        .onAppear {
            if !tabs.contains(session.sidebarTab) { session.sidebarTab = .contents }
        }
    }

    private func didSelect() {
        if isSheet {
            dismiss()
        }
    }

    private func close() {
        if isSheet {
            dismiss()
        } else {
            session.closePanels()
        }
    }
}

struct ShellContentsList: View {
    let session: ReaderSession
    let onSelect: () -> Void

    var body: some View {
        let toc = session.toc
        if toc.isEmpty {
            ContentUnavailableView("No Table of Contents", systemImage: "list.bullet", description: Text("This document doesn't include a table of contents."))
        } else {
            let current = session.currentTOCEntryID
            ScrollViewReader { proxy in
                List(toc) { entry in
                    Button {
                        session.go(to: entry)
                        onSelect()
                    } label: {
                        ShellTOCRow(entry: entry, isCurrent: entry.id == current, pageLabel: session.usesFixedPages ? session.displayPage(entry.index + 1) : nil)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(rowBackground(isCurrent: entry.id == current))
                    .listRowSeparator(.hidden)
                    .id(entry.id)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .onAppear {
                    if let current { proxy.scrollTo(current, anchor: .center) }
                }
            }
        }
    }

    @ViewBuilder
    private func rowBackground(isCurrent: Bool) -> some View {
        if isCurrent {
            RoundedRectangle(cornerRadius: 12)
                .fill(RBTheme.accent.opacity(0.18))
                .padding(.horizontal, 8)
        } else {
            Color.clear
        }
    }
}

struct ShellTOCRow: View {
    let entry: TOCEntry
    let isCurrent: Bool
    let pageLabel: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(entry.title.isEmpty ? String(localized: "Untitled") : entry.title)
                .font(entry.level == 0 ? .body.weight(.medium) : .callout)
                .foregroundStyle(isCurrent ? RBTheme.accent : (entry.level == 0 ? Color.primary : Color.secondary))
                .lineLimit(3)
                .padding(.leading, CGFloat(min(entry.level, 6)) * 16)
            Spacer(minLength: 0)
            if let pageLabel {
                Text(pageLabel)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}

struct ShellThumbnailGrid: View {
    let session: ReaderSession
    let onSelect: () -> Void

    var body: some View {
        let count = max(session.status.pageCount, 0)
        let current = max(session.status.pageNumber - 1, 0)
        if count == 0 {
            ContentUnavailableView("No Pages", systemImage: "square.grid.2x2")
        } else {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 92, maximum: 150), spacing: 14)], spacing: 18) {
                        ForEach(0..<count, id: \.self) { index in
                            Button {
                                session.go(toPage: index + 1)
                                onSelect()
                            } label: {
                                ShellThumbnailCell(session: session, index: index, isCurrent: index == current)
                            }
                            .buttonStyle(.plain)
                            .id(index)
                        }
                    }
                    .padding(16)
                }
                .onAppear {
                    proxy.scrollTo(current, anchor: .center)
                }
            }
        }
    }
}

struct ShellThumbnailCell: View {
    let session: ReaderSession
    let index: Int
    let isCurrent: Bool
    @State private var image: UIImage?

    var body: some View {
        VStack(spacing: 6) {
            Group {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                } else {
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.15))
                        .aspectRatio(0.72, contentMode: .fit)
                        .overlay { ProgressView().controlSize(.small) }
                }
            }
            .clipShape(.rect(cornerRadius: 4))
            .overlay {
                RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(isCurrent ? RBTheme.accent : Color.secondary.opacity(0.25), lineWidth: isCurrent ? 3 : 0.5)
            }
            .shadow(color: .black.opacity(0.15), radius: 3, y: 1)
            Text(session.displayPage(index + 1))
                .font(.caption.weight(isCurrent ? .bold : .regular))
                .monospacedDigit()
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .foregroundStyle(isCurrent ? Color.white : Color.secondary)
                .background(isCurrent ? RBTheme.accent : Color.clear, in: .capsule)
        }
        .contentShape(.rect)
        .hoverEffect(.lift)
        .task(id: index) {
            image = await session.thumbnail(forPage: index)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Page \(session.displayPage(index + 1))"))
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }
}

struct ShellBookmarksList: View {
    let session: ReaderSession
    let onSelect: () -> Void
    @State private var renaming: Bookmark?
    @State private var renameText = ""

    var body: some View {
        let bookmarks = session.bookmarks.sorted { $0.locator.progression < $1.locator.progression }
        Group {
            if bookmarks.isEmpty {
                ContentUnavailableView {
                    Label("No Bookmarks", systemImage: "bookmark")
                } description: {
                    Text("Tap the bookmark button or the top-right corner of a page to add one.")
                } actions: {
                    if session.status.isReady {
                        Button("Bookmark This Page") { session.toggleBookmark() }
                            .buttonStyle(.glass)
                    }
                }
            } else {
                List {
                    ForEach(bookmarks) { bookmark in
                        Button {
                            session.go(to: bookmark.locator)
                            onSelect()
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: "bookmark.fill")
                                    .foregroundStyle(.red)
                                    .padding(.top, 2)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(bookmark.title)
                                        .font(.body)
                                        .lineLimit(2)
                                    Text(session.locationLabel(for: bookmark.locator))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Text(bookmark.createdAt, format: .dateTime.day().month(.abbreviated).year())
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(rowBackground(session.isOnCurrentPage(bookmark.locator)))
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                session.removeBookmark(bookmark.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                startRename(bookmark)
                            } label: {
                                Label("Rename", systemImage: "pencil")
                            }
                            .tint(.orange)
                        }
                        .contextMenu {
                            Button("Rename", systemImage: "pencil") { startRename(bookmark) }
                            Button("Delete", systemImage: "trash", role: .destructive) { session.removeBookmark(bookmark.id) }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
        .alert("Rename Bookmark", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Save") {
                if let renaming { session.renameBookmark(renaming.id, to: renameText) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func startRename(_ bookmark: Bookmark) {
        renameText = bookmark.title
        renaming = bookmark
    }

    @ViewBuilder
    private func rowBackground(_ isCurrent: Bool) -> some View {
        if isCurrent {
            RoundedRectangle(cornerRadius: 12)
                .fill(RBTheme.accent.opacity(0.16))
                .padding(.horizontal, 8)
        } else {
            Color.clear
        }
    }
}

enum ShellAnnotationFilter: Hashable {
    case all
    case notes
    case color(HighlightColor)

    func matches(_ annotation: Annotation) -> Bool {
        switch self {
        case .all: true
        case .notes: annotation.hasNote
        case .color(let color): annotation.color == color
        }
    }
}

struct ShellAnnotationsList: View {
    let session: ReaderSession
    let isKidsMode: Bool
    let onSelect: () -> Void
    @State private var filter: ShellAnnotationFilter = .all

    var body: some View {
        let all = session.annotations.sorted { $0.progression < $1.progression }
        let items = all.filter { filter.matches($0) }
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Filter", selection: $filter) {
                        Label("All", systemImage: "line.3.horizontal.decrease").tag(ShellAnnotationFilter.all)
                        Label("Notes", systemImage: "note.text").tag(ShellAnnotationFilter.notes)
                        ForEach(HighlightColor.allCases) { color in
                            Label {
                                Text(color.title)
                            } icon: {
                                Image(systemName: "circle.fill")
                                    .foregroundStyle(color.color)
                            }
                            .tag(ShellAnnotationFilter.color(color))
                        }
                    }
                } label: {
                    Label(filterTitle, systemImage: "line.3.horizontal.decrease.circle")
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.glass)
                Spacer(minLength: 0)
                if !all.isEmpty, !isKidsMode, !session.isPreview {
                    ShareLink(item: session.notesExport, preview: SharePreview(Text("Notes & Highlights"), image: Image(systemName: "highlighter"))) {
                        Label("Share All", systemImage: "square.and.arrow.up")
                            .font(.subheadline.weight(.medium))
                    }
                    .buttonStyle(.glass)
                }
            }
            .padding(.horizontal, 16)
            if items.isEmpty {
                if all.isEmpty {
                    ContentUnavailableView("No Highlights", systemImage: "highlighter", description: Text("Select text on a page to highlight it or add a note."))
                } else {
                    ContentUnavailableView("No Matches", systemImage: "line.3.horizontal.decrease.circle", description: Text("No highlights match this filter."))
                }
                Spacer(minLength: 0)
            } else {
                List {
                    ForEach(items) { annotation in
                        Button {
                            session.reveal(annotation)
                            onSelect()
                        } label: {
                            ShellAnnotationRow(annotation: annotation, location: session.locationLabel(for: ReaderLocator(index: annotation.anchor.index, textOffset: annotation.anchor.start, progression: annotation.progression)))
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(Color.clear)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                session.deleteAnnotation(annotation.id)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                            Button {
                                session.openNoteEditor(for: annotation.id)
                            } label: {
                                Label("Edit Note", systemImage: "note.text")
                            }
                            .tint(.orange)
                        }
                        .contextMenu {
                            Button("Edit Note", systemImage: "note.text") { session.openNoteEditor(for: annotation.id) }
                            Button("Copy", systemImage: "doc.on.doc") {
                                UIPasteboard.general.string = annotation.text
                            }
                            Menu("Color", systemImage: "paintpalette") {
                                ForEach(HighlightColor.allCases) { color in
                                    Button(color.title) {
                                        var updated = annotation
                                        updated.color = color
                                        session.updateAnnotation(updated)
                                    }
                                }
                            }
                            Button("Delete", systemImage: "trash", role: .destructive) { session.deleteAnnotation(annotation.id) }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    private var filterTitle: String {
        switch filter {
        case .all: String(localized: "All")
        case .notes: String(localized: "Notes")
        case .color(let color): color.title
        }
    }
}

struct ShellAnnotationRow: View {
    let annotation: Annotation
    let location: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Circle()
                .fill(annotation.color.color)
                .frame(width: 10, height: 10)
                .padding(.top, 6)
            VStack(alignment: .leading, spacing: 6) {
                quote
                if annotation.hasNote, let note = annotation.note {
                    Label {
                        Text(note)
                            .lineLimit(4)
                    } icon: {
                        Image(systemName: "note.text")
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                Text(location)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var quote: some View {
        let text = Text(annotation.text.trimmingCharacters(in: .whitespacesAndNewlines))
            .font(.callout)
        switch annotation.style {
        case .highlight:
            text
                .lineLimit(5)
                .padding(.horizontal, 4)
                .background(annotation.color.color.opacity(0.28), in: .rect(cornerRadius: 4))
        case .underline:
            text
                .underline(true, color: annotation.color.color)
                .lineLimit(5)
        case .strikethrough:
            text
                .strikethrough(true, color: annotation.color.color)
                .lineLimit(5)
        }
    }
}
