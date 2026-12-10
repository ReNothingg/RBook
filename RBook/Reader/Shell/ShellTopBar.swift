import SwiftUI

struct ShellBarButton: View {
    let title: LocalizedStringKey
    let systemImage: String
    var isActive: Bool = false
    var tint: Color? = nil
    var isEnabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .medium))
                .symbolVariant(isActive ? .fill : .none)
                .foregroundStyle(isActive ? (tint ?? RBTheme.accent) : Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.4)
        .contentShape(.hoverEffect, .circle)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(Text(title))
    }
}

struct ShellTopBar: View {
    @Bindable var session: ReaderSession
    let isCompact: Bool
    let isKidsMode: Bool
    let router: AppRouter?
    let onClose: () -> Void

    @State private var leadingWidth: CGFloat = 100
    @State private var trailingWidth: CGFloat = 280
    @State private var totalWidth: CGFloat = 0

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            standardBar
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { totalWidth = $0 }
    }

    private var standardBar: some View {
        ZStack {
            HStack(spacing: 12) {
                HStack(spacing: 10) {
                    leadingGroup
                    if isKidsMode {
                        ShellKidsModeBadge()
                    }
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { leadingWidth = $0 }
                Spacer(minLength: 0)
                trailingGroup
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { trailingWidth = $0 }
            }
            let side = max(leadingWidth, trailingWidth) + 16
            let available = totalWidth - side * 2
            if available > 140 {
                titleView
                    .frame(maxWidth: min(available, 520))
            }
        }
    }

    private var leadingGroup: some View {
        HStack(spacing: 0) {
            ShellBarButton(title: isKidsMode ? "Exit Kids Mode and Close" : "Close Book", systemImage: "chevron.backward", action: onClose)
            ShellBarButton(title: "Contents", systemImage: "sidebar.leading", isActive: session.isSidebarVisible) {
                session.toggleSidebar()
            }
        }
        .padding(.horizontal, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var titleView: some View {
        Menu {
            Button("Contents", systemImage: "list.bullet") { session.showSidebar(.contents) }
            Button("Bookmarks", systemImage: "bookmark") { session.showSidebar(.bookmarks) }
            Button("Highlights & Notes", systemImage: "highlighter") { session.showSidebar(.annotations) }
            Divider()
            Button("Go to Page…", systemImage: "arrow.right.to.line") { session.isGoToPagePresented = true }
            if let router {
                Button("About Document", systemImage: "info.circle") { router.aboutBookID = session.bookID }
            }
        } label: {
            HStack(spacing: 8) {
                VStack(spacing: 1) {
                    Text(session.book?.title ?? "")
                        .font(.headline)
                        .lineLimit(1)
                    if let chapter = session.status.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !chapter.isEmpty {
                        Text(chapter)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 18)
            .frame(minHeight: 44)
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .accessibilityLabel(Text(session.book?.title ?? ""))
        .accessibilityHint(Text("Shows navigation options"))
    }

    private var trailingGroup: some View {
        HStack(spacing: 0) {
            if !isCompact {
                if session.supportsSpeech {
                    ShellBarButton(title: "Read Aloud", systemImage: "speaker.wave.2", isActive: session.speech.isActive) {
                        session.toggleSpeech()
                    }
                }
            }
            if session.supportsSearch {
                ShellBarButton(title: "Search", systemImage: "magnifyingglass", isActive: session.isSearchVisible) {
                    session.toggleSearch()
                }
            }
            if !isCompact {
                ShellBarButton(title: session.isCurrentPageBookmarked ? "Remove Bookmark" : "Add Bookmark", systemImage: "bookmark", isActive: session.isCurrentPageBookmarked, tint: .red) {
                    session.toggleBookmark()
                }
            }
            if session.supportsMarkup {
                ShellBarButton(title: "Markup", systemImage: "pencil.tip.crop.circle", isActive: session.isMarkupActive) {
                    session.toggleMarkup()
                }
                .keyboardShortcut(session.isMarkupActive ? KeyboardShortcut(.escape, modifiers: []) : nil)
                .accessibilityHint(session.isMarkupActive ? Text("Stops drawing and returns to reading") : Text("Draw and write on the page"))
            }
            if session.supportsAppearanceSettings {
                ShellBarButton(title: "Reading Settings", systemImage: session.usesReflowSettings ? "textformat.size" : "slider.horizontal.3", isActive: session.isSettingsPresented) {
                    session.isSettingsPresented.toggle()
                }
                .popover(isPresented: $session.isSettingsPresented, arrowEdge: .top) {
                    ShellSettingsPanel(session: session, isSheet: isCompact)
                }
            }
            ShellMoreMenu(session: session, isCompact: isCompact, isKidsMode: isKidsMode, router: router)
        }
        .padding(.horizontal, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

struct ShellMoreMenu: View {
    @Bindable var session: ReaderSession
    let isCompact: Bool
    let isKidsMode: Bool
    let router: AppRouter?
    @Environment(\.openURL) private var openURL

    var body: some View {
        Menu {
            if isCompact {
                Section {
                    if session.supportsSpeech {
                        Button(session.speech.isActive ? "Stop Reading Aloud" : "Read Aloud", systemImage: "speaker.wave.2") {
                            session.toggleSpeech()
                        }
                    }
                    Button(session.isCurrentPageBookmarked ? "Remove Bookmark" : "Add Bookmark", systemImage: session.isCurrentPageBookmarked ? "bookmark.slash" : "bookmark") {
                        session.toggleBookmark()
                    }
                }
            }
            Section {
                if let router, !isKidsMode {
                    Button("My Review", systemImage: "star.bubble") { router.reviewBookID = session.bookID }
                    Button("Add to Collection", systemImage: "books.vertical") { router.collectionPickerBookIDs = [session.bookID] }
                }
                Button("Notebook", systemImage: "pencil.and.scribble") { session.isNotebookPresented = true }
                if let router {
                    Button("About Document", systemImage: "info.circle") { router.aboutBookID = session.bookID }
                }
            }
            if !isKidsMode {
                Section {
                    if let url = session.fileURL {
                        ShareLink(item: url) {
                            Label("Share File", systemImage: "square.and.arrow.up")
                        }
                    }
                    if session.canExportAnnotatedCopy {
                        Button("Export Annotated Copy", systemImage: "doc.badge.arrow.up") {
                            session.exportAnnotatedCopy()
                        }
                        .disabled(session.isExportingAnnotatedCopy)
                    }
                    if !session.annotations.isEmpty, !session.isPreview {
                        ShareLink(item: session.notesExport, preview: SharePreview(Text("Notes & Highlights"), image: Image(systemName: "highlighter"))) {
                            Label("Export Notes & Highlights", systemImage: "square.and.arrow.up.on.square")
                        }
                    }
                }
            }
            Section {
                Toggle(isOn: Binding(get: { session.isRotationLocked }, set: { _ in session.toggleRotationLock() })) {
                    Label("Lock Rotation", systemImage: "lock.rotation")
                }
                if isKidsMode {
                    Button("Exit Kids Mode", systemImage: "figure.child") { session.exitKidsModeInteractively() }
                } else {
                    Button("Kids Mode", systemImage: "figure.child") { session.enterKidsMode() }
                    if let url = AppSettings.systemSettingsURL {
                        Button("Settings", systemImage: "gear") { openURL(url) }
                    }
                }
            }
            if !isKidsMode, !session.isPreview {
                Section {
                    Button("Move to Trash", systemImage: "trash", role: .destructive) {
                        session.isTrashConfirmationPresented = true
                    }
                }
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(Color.primary)
                .frame(width: 44, height: 44)
                .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .contentShape(.hoverEffect, .circle)
        .hoverEffect(.highlight)
        .accessibilityLabel(Text("More"))
        .help(Text("More"))
    }
}

struct ShellKidsModeBadge: View {
    var body: some View {
        Label("Kids Mode", systemImage: "figure.child")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(minHeight: 36)
            .glassEffect(.regular.tint(.orange), in: .capsule)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isStaticText)
    }
}
