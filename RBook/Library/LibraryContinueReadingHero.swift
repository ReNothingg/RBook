import SwiftUI

struct LibraryContinueReadingHero: View {
    let book: Book
    let compact: Bool

    @Environment(AppRouter.self) private var router
    @Environment(\.openBook) private var openBook
    @Environment(\.isKidsMode) private var isKidsMode

    var body: some View {
        let layout = compact
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 20))
            : AnyLayout(HStackLayout(alignment: .bottom, spacing: 32))
        layout {
            Button {
                openBook(book.id)
            } label: {
                BookCoverView(book: book, cornerRadius: 10)
                    .modifier(LibraryTransitionSource(id: book.id, cornerRadius: 10))
                    .frame(width: compact ? 150 : 210, height: compact ? 220 : 308, alignment: .bottom)
                    .contentShape(.hoverEffect, .rect(cornerRadius: 10))
                    .hoverEffect(.lift)
            }
            .buttonStyle(LibraryPressableButtonStyle())
            .accessibilityLabel(LibraryText.accessibilityLabel(for: book))
            .accessibilityHint(Text("Continues reading"))
            .contextMenu {
                LibraryBookMenuItems(book: book)
            } preview: {
                LibraryBookMenuPreview(book: book)
            }
            .modifier(LibraryBookDragSource(book: book, isEnabled: !isKidsMode))

            details
        }
        .padding(.horizontal, compact ? 16 : 32)
        .padding(.top, compact ? 20 : 32)
        .padding(.bottom, 28)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            LibraryCoverBackdrop(book: book)
        }
    }

    private var details: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Continue Reading")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(RBTheme.accent)
                .textCase(.uppercase)
            Text(book.title)
                .font(.system(compact ? .title : .largeTitle, design: .serif, weight: .bold))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
            if !book.authors.isEmpty {
                Text(book.displayAuthors)
                    .font(compact ? .headline : .title3)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 22) {
                LibraryProgressRing(progress: book.progress)
                    .frame(width: 58, height: 58)
                if book.readingTime > 0 {
                    stat(value: LibraryText.readingTime(book.readingTime), label: String(localized: "Time Read"))
                }
                if let pages = book.pageCount, pages > 0 {
                    stat(value: pages.formatted(), label: String(localized: "Pages"))
                } else {
                    stat(value: book.format.displayName, label: book.formattedSize)
                }
            }
            .padding(.vertical, 6)
            HStack(spacing: 12) {
                Button {
                    openBook(book.id)
                } label: {
                    Label("Continue", systemImage: "book.fill")
                        .font(.headline)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .tint(RBTheme.accent)
                Button {
                    router.aboutBookID = book.id
                } label: {
                    Label("About Document", systemImage: "info")
                        .labelStyle(.iconOnly)
                        .font(.headline)
                        .padding(4)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .controlSize(.large)
                .help(Text("About Document"))
            }
        }
    }

    private func stat(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.system(.title3, design: .rounded, weight: .semibold))
                .monospacedDigit()
                .lineLimit(1)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }
}
