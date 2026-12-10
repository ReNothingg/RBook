import SwiftUI

struct LibraryBookGridItem: View {
    let book: Book
    let selection: LibrarySelectionState
    let showsSeriesIndex: Bool
    let onActivate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: onActivate) {
                Color.clear
                    .aspectRatio(0.7, contentMode: .fit)
                    .overlay(alignment: .bottom) {
                        BookCoverView(book: book)
                            .modifier(LibraryTransitionSource(id: book.id))
                            .overlay(alignment: .topTrailing) {
                                LibrarySelectionBadge(state: selection)
                                    .padding(6)
                            }
                            .overlay(alignment: .bottomLeading) {
                                if showsSeriesIndex, let index = book.seriesIndex {
                                    LibrarySeriesBadge(index: index)
                                        .padding(6)
                                }
                            }
                            .contentShape(.hoverEffect, .rect(cornerRadius: RBTheme.coverCornerRadius))
                            .hoverEffect(.lift)
                    }
                    .contentShape(.rect)
            }
            .buttonStyle(LibraryPressableButtonStyle())
            .accessibilityLabel(LibraryText.accessibilityLabel(for: book))
            .accessibilityAddTraits(selection == .selected ? .isSelected : [])
            .accessibilityHint(selection == .none ? Text("Opens the book") : Text("Toggles selection"))

            Group {
                if book.progress > 0 && book.status != .finished {
                    LibraryLinearProgress(progress: book.progress)
                } else {
                    Color.clear.frame(height: 3)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(book.title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 4) {
                    Text(LibraryText.subtitle(for: book))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    LibraryStatusGlyphs(book: book)
                }
            }
            .accessibilityHidden(true)
        }
    }
}

struct LibraryBookCard: View {
    let book: Book
    let selection: LibrarySelectionState
    let compact: Bool
    let isTrash: Bool
    let showsSeriesIndex: Bool
    let onActivate: () -> Void

    private var coverSize: CGSize { compact ? CGSize(width: 64, height: 92) : CGSize(width: 90, height: 130) }
    private var showsActions: Bool { selection == .none }
    private var showsProgress: Bool { !isTrash && (book.progress > 0 || book.lastOpenedAt != nil) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: RBTheme.cardCornerRadius, style: .continuous)
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: compact ? 12 : 16) {
                if selection != .none {
                    Button(action: onActivate) {
                        LibrarySelectionBadge(state: selection, size: 24)
                            .frame(height: coverSize.height)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHidden(true)
                }
                Button(action: onActivate) {
                    BookCoverView(book: book, cornerRadius: 5)
                        .modifier(LibraryTransitionSource(id: book.id, cornerRadius: 5))
                        .frame(width: coverSize.width, height: coverSize.height, alignment: .center)
                        .overlay(alignment: .bottomLeading) {
                            if showsSeriesIndex, let index = book.seriesIndex {
                                LibrarySeriesBadge(index: index)
                                    .padding(4)
                            }
                        }
                }
                .buttonStyle(LibraryPressableButtonStyle())
                .hoverEffect(.lift)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    Button(action: onActivate) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(book.title)
                                .font(compact ? .subheadline.weight(.bold) : .headline)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                            if !book.authors.isEmpty {
                                Text(book.displayAuthors)
                                    .font(compact ? .caption : .subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            HStack(spacing: 6) {
                                Text(book.formatAndSize)
                                if let series = book.series, !showsSeriesIndex {
                                    if let index = book.seriesIndex {
                                        Text("\(series) #\(LibraryText.seriesNumber(index))")
                                            .lineLimit(1)
                                    } else {
                                        Text(series)
                                            .lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 0)
                                LibraryStatusGlyphs(book: book)
                            }
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.primary)
                    .accessibilityLabel(LibraryText.accessibilityLabel(for: book))
                    .accessibilityAddTraits(selection == .selected ? .isSelected : [])
                    .accessibilityHint(selection == .none ? Text("Opens the book") : Text("Toggles selection"))

                    Spacer(minLength: 0)

                    if showsProgress {
                        HStack(spacing: 10) {
                            LibraryLinearProgress(progress: book.progress, showsKnob: true)
                            Text(LibraryText.percent(book.progress))
                                .font(.caption.weight(.medium))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                                .contentTransition(.numericText(value: book.progress))
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(Text("Progress"))
                        .accessibilityValue(Text(LibraryText.percent(book.progress)))
                    }

                    if showsActions && !compact {
                        LibraryBookQuickActions(book: book, isTrash: isTrash, size: 40)
                    }
                }
                .frame(minHeight: coverSize.height, alignment: .top)
            }

            if showsActions && compact {
                LibraryBookQuickActions(book: book, isTrash: isTrash, size: 36)
            }
        }
        .padding(compact ? 12 : 14)
        .background(LibraryPalette.cardFill, in: shape)
        .overlay {
            if selection == .selected {
                shape.strokeBorder(RBTheme.accent, lineWidth: 2)
            }
        }
        .contentShape(.contextMenuPreview, shape)
        .contentShape(.dragPreview, shape)
        .animation(.snappy, value: selection)
    }
}

struct LibraryBookQuickActions: View {
    let book: Book
    let isTrash: Bool
    let size: CGFloat

    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center
    @Environment(\.libraryStore) private var store
    @Environment(\.isKidsMode) private var isKidsMode

    var body: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if isTrash {
                    LibraryQuickActionButton(title: "Restore", systemImage: "arrow.uturn.backward", size: size) {
                        withAnimation(.snappy) { store.restoreFromTrash([book.id]) }
                    }
                    LibraryQuickActionButton(title: "Delete Permanently", systemImage: "trash", tint: .red, size: size) {
                        center.permanentDeletionIDs = [book.id]
                    }
                } else {
                    LibraryQuickActionButton(title: "Favorite", systemImage: "star", isActive: book.isFavorite, size: size) {
                        withAnimation(.snappy) { store.toggleFavorite(book.id) }
                    }
                    if !isKidsMode {
                        LibraryQuickActionButton(title: "To Read", systemImage: "clock", isActive: book.status == .toRead, size: size) {
                            withAnimation(.snappy) { store.toggleStatus(.toRead, for: book.id) }
                        }
                        LibraryQuickActionButton(title: "Have Read", systemImage: "checkmark.circle", isActive: book.status == .finished, size: size) {
                            withAnimation(.snappy) { store.toggleStatus(.finished, for: book.id) }
                        }
                        LibraryQuickActionButton(title: "Collections", systemImage: "books.vertical", isActive: !book.collectionIDs.isEmpty, size: size) {
                            router.collectionPickerBookIDs = [book.id]
                        }
                    }
                    LibraryMoreMenuButton(book: book, size: size)
                }
            }
        }
    }
}

struct LibraryQuickActionButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var isActive: Bool = false
    var tint: Color = RBTheme.accent
    var size: CGFloat = 40
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: size * 0.4, weight: .semibold))
                .symbolVariant(isActive ? .fill : .none)
                .symbolEffect(.bounce, value: isActive)
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .foregroundStyle(isActive ? tint : (tint == RBTheme.accent ? Color.primary : tint))
        .glassEffect(.regular.tint(isActive ? tint.opacity(0.24) : nil).interactive(), in: .circle)
        .sensoryFeedback(.selection, trigger: isActive)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(Text(title))
    }
}

struct LibraryMoreMenuButton: View {
    let book: Book
    let size: CGFloat

    var body: some View {
        Menu {
            LibraryBookMenuItems(book: book)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: size * 0.4, weight: .semibold))
                .frame(width: size, height: size)
                .contentShape(.circle)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .glassEffect(.regular.interactive(), in: .circle)
        .accessibilityLabel(Text("More"))
        .help(Text("More"))
    }
}

struct LibrarySelectionBadge: View {
    let state: LibrarySelectionState
    var size: CGFloat = 22

    var body: some View {
        if state != .none {
            Image(systemName: state == .selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: size, weight: .semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(state == .selected ? Color.white : Color.white, state == .selected ? RBTheme.accent : Color.black.opacity(0.25))
                .background(Circle().fill(state == .selected ? Color.white : Color.black.opacity(0.15)).padding(2))
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityHidden(true)
        }
    }
}

struct LibrarySeriesBadge: View {
    let index: Double

    var body: some View {
        Text("#\(LibraryText.seriesNumber(index))")
            .font(.caption2.weight(.bold))
            .monospacedDigit()
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(.white)
            .background(.black.opacity(0.55), in: .capsule)
            .accessibilityLabel(Text("Book \(LibraryText.seriesNumber(index))"))
    }
}

struct LibraryStatusGlyphs: View {
    let book: Book

    var body: some View {
        HStack(spacing: 3) {
            if book.isFavorite {
                Image(systemName: "star.fill").foregroundStyle(.yellow)
            }
            if book.status == .toRead {
                Image(systemName: "clock.fill").foregroundStyle(RBTheme.accent)
            }
            if book.status == .finished {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
            }
            if book.review != nil {
                Image(systemName: "text.bubble.fill").foregroundStyle(.orange)
            }
        }
        .font(.caption)
        .imageScale(.small)
        .accessibilityHidden(true)
    }
}

struct LibraryLinearProgress: View {
    let progress: Double
    var showsKnob: Bool = false

    var body: some View {
        let value = min(max(progress, 0), 1)
        GeometryReader { proxy in
            let width = proxy.size.width
            let filled = value > 0 ? max(width * value, 3) : 0
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.22)).frame(height: 3)
                Capsule().fill(RBTheme.accent).frame(width: filled, height: 3)
                if showsKnob {
                    Circle()
                        .fill(RBTheme.accent)
                        .frame(width: 9, height: 9)
                        .overlay(Circle().strokeBorder(Color(uiColor: .systemBackground), lineWidth: 1.5))
                        .offset(x: min(max(width * value - 4.5, 0), max(width - 9, 0)))
                }
            }
            .frame(width: width, height: proxy.size.height, alignment: .leading)
        }
        .frame(height: showsKnob ? 9 : 3)
        .animation(.spring, value: value)
    }
}

struct LibraryProgressRing: View {
    let progress: Double
    var lineWidth: CGFloat = 6

    var body: some View {
        let value = min(max(progress, 0), 1)
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.22), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: value)
                .stroke(RBTheme.accent, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(LibraryText.percent(value))
                .font(.system(.subheadline, design: .rounded, weight: .bold))
                .monospacedDigit()
                .minimumScaleFactor(0.5)
                .lineLimit(1)
                .padding(lineWidth + 2)
                .contentTransition(.numericText(value: value))
        }
        .animation(.spring, value: value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Progress"))
        .accessibilityValue(Text(LibraryText.percent(value)))
    }
}

struct LibraryBookMenuItems: View {
    let book: Book

    @Environment(AppRouter.self) private var router
    @Environment(LibraryActionCenter.self) private var center
    @Environment(\.libraryStore) private var store
    @Environment(\.openBook) private var openBook
    @Environment(\.isKidsMode) private var isKidsMode
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    var body: some View {
        if book.isTrashed {
            trashItems
        } else {
            regularItems
        }
    }

    @ViewBuilder
    private var regularItems: some View {
        Section {
            Button("Open", systemImage: "book") { openBook(book.id) }
            if supportsMultipleWindows {
                Button("Open in New Window", systemImage: "macwindow.badge.plus") { openBook(book.id, newWindow: true) }
            }
        }
        Section {
            Button(book.isFavorite ? String(localized: "Remove from Favorites") : String(localized: "Add to Favorites"),
                   systemImage: book.isFavorite ? "star.slash" : "star") {
                withAnimation(.snappy) { store.toggleFavorite(book.id) }
            }
            if !isKidsMode {
                Button(book.status == .toRead ? String(localized: "Remove from To Read") : String(localized: "Mark as To Read"),
                       systemImage: "clock") {
                    withAnimation(.snappy) { store.toggleStatus(.toRead, for: book.id) }
                }
                Button(book.status == .finished ? String(localized: "Mark as Unread") : String(localized: "Mark as Read"),
                       systemImage: book.status == .finished ? "checkmark.circle.badge.xmark" : "checkmark.circle") {
                    withAnimation(.snappy) { store.toggleStatus(.finished, for: book.id) }
                }
                Button("Add to Collection…", systemImage: "books.vertical") {
                    router.collectionPickerBookIDs = [book.id]
                }
            }
        }
        Section {
            Button("About Document", systemImage: "info.circle") { router.aboutBookID = book.id }
            if !isKidsMode {
                Button("My Review", systemImage: "star.bubble") { router.reviewBookID = book.id }
                ShareLink(item: LibraryBookTransfer(book: book), preview: SharePreview(book.title)) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
            }
        }
        if !isKidsMode {
            Section {
                Toggle(isOn: Binding(get: { book.isKidsAllowed }, set: { store.setKidsAllowed($0, for: [book.id]) })) {
                    Label("Allowed in Kids Mode", systemImage: "figure.and.child.holdinghands")
                }
                if book.lastOpenedAt != nil {
                    Button("Remove from Reading Now", systemImage: "minus.circle") {
                        withAnimation(.snappy) { store.removeFromReadingNow([book.id]) }
                    }
                }
                Button("Move to Trash", systemImage: "trash", role: .destructive) {
                    withAnimation(.snappy) { store.moveToTrash([book.id]) }
                    router.showToast(String(localized: "Moved “\(book.title)” to Trash"))
                }
            }
        }
    }

    @ViewBuilder
    private var trashItems: some View {
        Section {
            Button("Restore", systemImage: "arrow.uturn.backward") {
                withAnimation(.snappy) { store.restoreFromTrash([book.id]) }
            }
            Button("About Document", systemImage: "info.circle") { router.aboutBookID = book.id }
        }
        if !isKidsMode {
            Section {
                Button("Delete Permanently…", systemImage: "trash", role: .destructive) {
                    center.permanentDeletionIDs = [book.id]
                }
                Button("Empty Trash…", systemImage: "trash.slash", role: .destructive) {
                    center.isEmptyTrashPresented = true
                }
            }
        }
    }
}

struct LibraryBookMenuPreview: View {
    let book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            BookCoverView(book: book, cornerRadius: 8)
                .frame(width: 220, height: 320)
            VStack(alignment: .leading, spacing: 4) {
                Text(book.title)
                    .font(.headline)
                    .lineLimit(2)
                if !book.authors.isEmpty {
                    Text(book.displayAuthors)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    Text(book.formatAndSize)
                    if book.progress > 0 {
                        Text("·")
                        Text(LibraryText.percent(book.progress))
                    }
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
            .frame(width: 220, alignment: .leading)
        }
        .padding(16)
        .background(Color(uiColor: .systemBackground))
    }
}

struct LibraryBookDragSource: ViewModifier {
    let book: Book
    let isEnabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content.draggable(LibraryBookTransfer(book: book)) {
                LibraryDragPreview(book: book)
            }
        } else {
            content
        }
    }
}

struct LibraryDragPreview: View {
    let book: Book

    var body: some View {
        BookCoverView(book: book)
            .frame(width: 110, height: 160)
    }
}
