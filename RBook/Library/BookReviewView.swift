import SwiftUI

struct BookReviewView: View {
    let bookID: UUID

    @Environment(\.libraryStore) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var rating = 0
    @State private var text = ""
    @State private var didLoad = false
    @State private var isDeleteConfirmationPresented = false
    @FocusState private var isEditorFocused: Bool

    init(bookID: UUID) {
        self.bookID = bookID
    }

    var body: some View {
        NavigationStack {
            Group {
                if let book = store.book(id: bookID) {
                    form(book)
                } else {
                    ContentUnavailableView {
                        Label("Document Not Found", systemImage: "questionmark.folder")
                    } description: {
                        Text("This document is no longer in your library.")
                    }
                }
            }
            .navigationTitle("My Review")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                        .disabled(store.book(id: bookID) == nil)
                        .keyboardShortcut("s", modifiers: .command)
                }
            }
        }
        .onAppear(perform: load)
        .interactiveDismissDisabled(hasChanges)
        .alert(Text("Delete Review?"), isPresented: $isDeleteConfirmationPresented) {
            Button("Delete", role: .destructive) {
                store.setReview(nil, for: bookID)
                dismiss()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func form(_ book: Book) -> some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    BookCoverView(book: book, cornerRadius: 4)
                        .frame(width: 54, height: 78)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(book.title)
                            .font(.headline)
                            .lineLimit(2)
                        if !book.authors.isEmpty {
                            Text(book.displayAuthors)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            Section("Rating") {
                LibraryStarRating(rating: $rating)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }

            Section {
                TextEditor(text: $text)
                    .focused($isEditorFocused)
                    .frame(minHeight: 220)
                    .overlay(alignment: .topLeading) {
                        if text.isEmpty {
                            Text("What did you think of this book?")
                                .foregroundStyle(.tertiary)
                                .padding(.top, 8)
                                .padding(.leading, 5)
                                .allowsHitTesting(false)
                        }
                    }
            } header: {
                Text("Review")
            } footer: {
                Text("You can write with Apple Pencil right in the text area — Scribble turns handwriting into text.")
            }

            if let review = book.review {
                Section {
                    Button(role: .destructive) {
                        isDeleteConfirmationPresented = true
                    } label: {
                        Label("Delete Review", systemImage: "trash")
                    }
                } footer: {
                    Text("Last edited \(review.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                }
            }
        }
    }

    private var hasChanges: Bool {
        guard didLoad else { return false }
        let saved = store.book(id: bookID)?.review
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return rating != (saved?.rating ?? 0) || trimmed != (saved?.text ?? "")
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        guard let review = store.book(id: bookID)?.review else { return }
        rating = review.rating
        text = review.text
    }

    private func save() {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if rating == 0 && trimmed.isEmpty {
            store.setReview(nil, for: bookID)
        } else {
            store.setReview(BookReview(rating: rating, text: trimmed, updatedAt: .now), for: bookID)
        }
        dismiss()
    }
}

struct LibraryStarRating: View {
    @Binding var rating: Int
    var size: CGFloat = 34

    var body: some View {
        HStack(spacing: 12) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    withAnimation(.snappy) {
                        rating = rating == star ? star - 1 : star
                    }
                } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .font(.system(size: size))
                        .foregroundStyle(star <= rating ? Color.yellow : Color.secondary.opacity(0.6))
                        .symbolEffect(.bounce, value: rating == star)
                        .frame(width: size + 10, height: size + 10)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }
        }
        .sensoryFeedback(.selection, trigger: rating)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Rating"))
        .accessibilityValue(Text("\(rating) of 5 stars"))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: rating = min(5, rating + 1)
            case .decrement: rating = max(0, rating - 1)
            @unknown default: break
            }
        }
    }
}
