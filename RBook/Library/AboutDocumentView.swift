import SwiftUI
import PhotosUI

struct AboutDocumentView: View {
    let bookID: UUID

    @Environment(AppRouter.self) private var router
    @Environment(\.libraryStore) private var store
    @Environment(\.openBook) private var openBook
    @Environment(\.isKidsMode) private var isKidsMode
    @Environment(\.librarySheetAllowsOpen) private var allowsOpen
    @Environment(\.closeReader) private var closeReader
    @Environment(\.dismiss) private var dismiss

    @State private var photoItem: PhotosPickerItem?
    @State private var isSummaryExpanded = false
    @State private var isEditing = false
    @State private var isReviewPresented = false
    @State private var isCollectionPickerPresented = false
    @State private var isTrashConfirmationPresented = false
    @State private var isLoadingCover = false

    init(bookID: UUID) {
        self.bookID = bookID
    }

    var body: some View {
        NavigationStack {
            Group {
                if let book = store.book(id: bookID) {
                    content(book)
                } else {
                    ContentUnavailableView {
                        Label("Document Not Found", systemImage: "questionmark.folder")
                    } description: {
                        Text("This document is no longer in your library.")
                    }
                }
            }
            .navigationTitle("About Document")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                if !isKidsMode && store.book(id: bookID) != nil {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Edit") { isEditing = true }
                            .help(Text("Edit Info"))
                    }
                }
            }
            .navigationDestination(isPresented: $isEditing) {
                LibraryMetadataEditor(bookID: bookID)
            }
        }
        .presentationSizing(.page)
        .sheet(isPresented: $isReviewPresented) {
            BookReviewView(bookID: bookID)
        }
        .sheet(isPresented: $isCollectionPickerPresented) {
            CollectionPickerView(bookIDs: [bookID])
        }
        .alert(Text("Move to Trash?"), isPresented: $isTrashConfirmationPresented) {
            Button("Move to Trash", role: .destructive) {
                moveToTrash()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("You can restore it from the Trash later.")
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            loadCover(from: item)
        }
    }

    private func content(_ book: Book) -> some View {
        Form {
            Section {
                header(book)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 8, trailing: 0))
            }

            Section {
                actions(book)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
            }

            Section("Reading") {
                LabeledContent("Progress") {
                    HStack(spacing: 10) {
                        LibraryLinearProgress(progress: book.progress, showsKnob: true)
                            .frame(width: 120)
                        Text(LibraryText.percent(book.progress))
                            .monospacedDigit()
                    }
                }
                LabeledContent("Status", value: statusText(book))
                if book.readingTime > 0 {
                    LabeledContent("Time Read", value: LibraryText.readingTime(book.readingTime))
                }
                if let opened = book.lastOpenedAt {
                    LabeledContent("Last Opened", value: opened.formatted(date: .abbreviated, time: .shortened))
                }
                if let finished = book.finishedAt {
                    LabeledContent("Finished", value: finished.formatted(date: .abbreviated, time: .omitted))
                }
                LabeledContent("Bookmarks", value: book.bookmarks.count.formatted())
                LabeledContent("Notes", value: book.annotations.filter(\.hasNote).count.formatted())
                LabeledContent("Quotes", value: book.annotations.filter { !$0.hasNote }.count.formatted())
            }

            Section("File") {
                LabeledContent("Format", value: book.format.displayName)
                LabeledContent("Size", value: book.formattedSize)
                if let pages = book.pageCount, pages > 0 {
                    LabeledContent("Pages", value: pages.formatted())
                }
                LabeledContent("Location") {
                    Text(locationText(book))
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                LabeledContent("File Name") {
                    Text(book.fileName)
                        .multilineTextAlignment(.trailing)
                        .textSelection(.enabled)
                }
                LabeledContent("Added", value: book.addedAt.formatted(date: .abbreviated, time: .shortened))
                if book.isMissing {
                    Label("The file can’t be found. It may have been moved or deleted.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
            }

            if hasPublicationInfo(book) {
                Section("Publication") {
                    if let language = book.language, !language.isEmpty {
                        LabeledContent("Language", value: LibraryText.languageName(language))
                    }
                    if let publisher = book.publisher, !publisher.isEmpty {
                        LabeledContent("Publisher", value: publisher)
                    }
                    if let year = book.year, !year.isEmpty {
                        LabeledContent("Year", value: year)
                    }
                    if let identifier = book.identifier, !identifier.isEmpty {
                        LabeledContent("Identifier") {
                            Text(identifier)
                                .multilineTextAlignment(.trailing)
                                .textSelection(.enabled)
                        }
                    }
                }
            }

            if !book.genres.isEmpty {
                Section("Genres") {
                    LibraryFlowLayout(spacing: 8, lineSpacing: 8) {
                        ForEach(book.genres, id: \.self) { genre in
                            Text(genre)
                                .font(.subheadline.weight(.medium))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(RBTheme.accent.opacity(0.14), in: .capsule)
                                .foregroundStyle(RBTheme.accent)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            if let summary = book.summary.map(LibraryText.plainSummary), !summary.isEmpty {
                Section("Summary") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(summary)
                            .font(.body)
                            .lineLimit(isSummaryExpanded ? nil : 5)
                            .textSelection(.enabled)
                        Button(isSummaryExpanded ? String(localized: "Show Less") : String(localized: "Show More")) {
                            withAnimation(.snappy) { isSummaryExpanded.toggle() }
                        }
                        .buttonStyle(.borderless)
                        .font(.subheadline.weight(.semibold))
                    }
                }
            }

            if let review = book.review {
                Section("My Review") {
                    Button {
                        isReviewPresented = true
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 3) {
                                ForEach(1...5, id: \.self) { star in
                                    Image(systemName: star <= review.rating ? "star.fill" : "star")
                                        .foregroundStyle(star <= review.rating ? Color.yellow : Color.secondary)
                                }
                            }
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text("\(review.rating) of 5 stars"))
                            if !review.text.isEmpty {
                                Text(review.text)
                                    .lineLimit(4)
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            if !isKidsMode {
                Section {
                    Toggle(isOn: Binding(get: { book.isKidsAllowed }, set: { store.setKidsAllowed($0, for: [book.id]) })) {
                        Label("Allowed in Kids Mode", systemImage: "figure.and.child.holdinghands")
                    }
                    if book.isTrashed {
                        Button {
                            store.restoreFromTrash([book.id])
                        } label: {
                            Label("Restore from Trash", systemImage: "arrow.uturn.backward")
                        }
                    } else {
                        Button(role: .destructive) {
                            isTrashConfirmationPresented = true
                        } label: {
                            Label("Move to Trash", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }

    private func header(_ book: Book) -> some View {
        VStack(spacing: 14) {
            PhotosPicker(selection: $photoItem, matching: .images, photoLibrary: .shared()) {
                BookCoverView(book: book, cornerRadius: 10)
                    .frame(width: 170, height: 250)
                    .overlay(alignment: .bottomTrailing) {
                        if !isKidsMode {
                            Group {
                                if isLoadingCover {
                                    ProgressView()
                                } else {
                                    Image(systemName: "photo.badge.plus")
                                        .font(.system(size: 15, weight: .semibold))
                                }
                            }
                            .frame(width: 36, height: 36)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .padding(8)
                        }
                    }
                    .contentShape(.hoverEffect, .rect(cornerRadius: 10))
                    .hoverEffect(.lift)
            }
            .buttonStyle(.plain)
            .disabled(isKidsMode || isLoadingCover)
            .accessibilityLabel(Text("Cover of \(book.title)"))
            .accessibilityHint(isKidsMode ? Text("") : Text("Choose a new cover from Photos"))

            VStack(spacing: 6) {
                Text(book.title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                if !book.authors.isEmpty {
                    Text(book.displayAuthors)
                        .font(.headline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if let series = book.series, !series.isEmpty {
                    if let index = book.seriesIndex {
                        Text("\(series), book \(LibraryText.seriesNumber(index))")
                            .font(.subheadline)
                            .foregroundStyle(RBTheme.accent)
                    } else {
                        Text(series)
                            .font(.subheadline)
                            .foregroundStyle(RBTheme.accent)
                    }
                }
                Text(book.formatAndSize)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func actions(_ book: Book) -> some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if allowsOpen && !book.isTrashed && router.readerBookID != book.id {
                    Button {
                        let id = book.id
                        dismiss()
                        openBook(id)
                    } label: {
                        Label(book.progress > 0 ? String(localized: "Continue") : String(localized: "Open"), systemImage: "book.fill")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .tint(RBTheme.accent)
                }
                if !isKidsMode {
                    ShareLink(item: LibraryBookTransfer(book: book), preview: SharePreview(book.title)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.glass)
                    .help(Text("Share"))
                    Button {
                        isReviewPresented = true
                    } label: {
                        Label("My Review", systemImage: book.review == nil ? "star.bubble" : "star.bubble.fill")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.glass)
                    .help(Text("My Review"))
                    Button {
                        isCollectionPickerPresented = true
                    } label: {
                        Label("Add to Collection", systemImage: "books.vertical")
                            .labelStyle(.iconOnly)
                    }
                    .buttonStyle(.glass)
                    .help(Text("Add to Collection"))
                }
                Button {
                    withAnimation(.snappy) { store.toggleFavorite(book.id) }
                } label: {
                    Label(book.isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"),
                          systemImage: book.isFavorite ? "star.fill" : "star")
                        .labelStyle(.iconOnly)
                        .foregroundStyle(book.isFavorite ? Color.yellow : Color.primary)
                        .symbolEffect(.bounce, value: book.isFavorite)
                }
                .buttonStyle(.glass)
                .sensoryFeedback(.selection, trigger: book.isFavorite)
                .help(Text("Favorite"))
            }
            .controlSize(.large)
        }
        .padding(.vertical, 4)
    }

    private func statusText(_ book: Book) -> String {
        if book.isTrashed { return String(localized: "In Trash") }
        switch book.status {
        case .finished: return String(localized: "Have Read")
        case .toRead: return String(localized: "To Read")
        case .none: return book.lastOpenedAt == nil ? String(localized: "Not Started") : String(localized: "Reading")
        }
    }

    private func locationText(_ book: Book) -> String {
        let location = store.locationName(for: book.source)
        let path = book.source.displayPath
        return path.isEmpty ? location : "\(location) › \(path)"
    }

    private func hasPublicationInfo(_ book: Book) -> Bool {
        [book.language, book.publisher, book.year, book.identifier].contains { !($0 ?? "").isEmpty }
    }

    private func moveToTrash() {
        store.moveToTrash([bookID])
        router.showToast(String(localized: "Moved to Trash"))
        dismiss()
        if router.readerBookID == bookID {
            router.readerBookID = nil
        } else if !allowsOpen {
            closeReader()
        }
    }

    private func loadCover(from item: PhotosPickerItem) {
        isLoadingCover = true
        Task {
            defer {
                isLoadingCover = false
                photoItem = nil
            }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    router.showToast(String(localized: "Couldn’t load the selected image."))
                    return
                }
                guard let jpeg = await LibraryCoverImport.prepare(data) else {
                    router.showToast(String(localized: "This image can’t be used as a cover."))
                    return
                }
                store.setCover(jpeg, for: bookID)
                LibraryCoverCache.shared.invalidate(bookID)
                router.showToast(String(localized: "Cover updated"))
            } catch {
                router.showToast(error.localizedDescription)
            }
        }
    }
}

nonisolated enum LibraryCoverImport {
    @concurrent static func prepare(_ data: Data) async -> Data? {
        ImageDownscaler.jpegThumbnail(from: data, maxPixelSize: 900)
    }
}

struct LibraryMetadataEditor: View {
    let bookID: UUID

    @Environment(\.libraryStore) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var authors = ""
    @State private var series = ""
    @State private var seriesIndex = ""
    @State private var didLoad = false

    var body: some View {
        Form {
            Section("Title") {
                TextField("Title", text: $title, axis: .vertical)
                    .font(.headline)
            }
            Section {
                TextField("Authors", text: $authors, axis: .vertical)
                    .textInputAutocapitalization(.words)
            } header: {
                Text("Authors")
            } footer: {
                Text("Separate multiple authors with commas.")
            }
            Section("Series") {
                TextField("Series Name", text: $series)
                    .textInputAutocapitalization(.words)
                TextField("Number in Series", text: $seriesIndex)
                    .keyboardType(.decimalPad)
            }
        }
        .navigationTitle("Edit Info")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(hasChanges)
        .toolbar {
            if hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save", action: save)
                    .disabled(title.libraryTrimmed.isEmpty)
                    .keyboardShortcut("s", modifiers: .command)
            }
        }
        .interactiveDismissDisabled(hasChanges)
        .onAppear(perform: load)
    }

    private var hasChanges: Bool {
        guard didLoad, let book = store.book(id: bookID) else { return false }
        return title.libraryTrimmed != book.title
            || parsedAuthors != book.authors
            || series.libraryTrimmed != (book.series ?? "")
            || seriesIndex.libraryTrimmed != (book.seriesIndex.map(LibraryText.seriesNumber) ?? "")
    }

    private var parsedAuthors: [String] {
        authors
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0 == "\n" })
            .map { String($0).libraryTrimmed }
            .filter { !$0.isEmpty }
    }

    private func load() {
        guard !didLoad, let book = store.book(id: bookID) else { return }
        didLoad = true
        title = book.title
        authors = book.authors.joined(separator: ", ")
        series = book.series ?? ""
        seriesIndex = book.seriesIndex.map(LibraryText.seriesNumber) ?? ""
    }

    private func save() {
        let trimmedTitle = title.libraryTrimmed
        guard !trimmedTitle.isEmpty else { return }
        let authorList = parsedAuthors
        let seriesName = series.libraryTrimmed
        let indexText = seriesIndex.libraryTrimmed.replacingOccurrences(of: ",", with: ".")
        let index = seriesName.isEmpty ? nil : Double(indexText)
        store.updateMetadata(bookID, title: trimmedTitle, authors: authorList, series: seriesName.isEmpty ? nil : seriesName, seriesIndex: index)
        dismiss()
    }
}
