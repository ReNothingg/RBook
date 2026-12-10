import SwiftUI
import UIKit

struct ShellPageIndicator: View {
    let style: PageIndicatorStyle
    let status: ReaderStatus
    let pageText: String
    let color: Color
    let isRightToLeft: Bool

    var body: some View {
        Group {
            switch style {
            case .hidden:
                EmptyView()
            case .line, .lineWithPosition:
                GeometryReader { geo in
                    let width = geo.size.width
                    let fraction = CGFloat(ShellMath.unit(status.progression))
                    ZStack(alignment: isRightToLeft ? .trailing : .leading) {
                        Capsule()
                            .fill(color.opacity(0.18))
                            .frame(height: 2)
                        Capsule()
                            .fill(color.opacity(style == .line ? 0.6 : 0.4))
                            .frame(width: max(2, width * fraction), height: 2)
                        if style == .lineWithPosition {
                            Circle()
                                .fill(color)
                                .frame(width: 7, height: 7)
                                .offset(x: (isRightToLeft ? -1 : 1) * max(0, width * fraction - 3.5))
                        }
                    }
                    .frame(width: width, height: geo.size.height)
                }
                .frame(height: 8)
            case .pageNumber:
                Text(pageText)
                    .font(.caption2.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(color)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct ShellRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY - rect.width * 0.42))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct ShellBookmarkRibbon: View {
    var body: some View {
        ShellRibbonShape()
            .fill(LinearGradient(colors: [Color(red: 0.96, green: 0.30, blue: 0.29), Color(red: 0.80, green: 0.13, blue: 0.17)], startPoint: .top, endPoint: .bottom))
            .frame(width: 22, height: 44)
            .shadow(color: .black.opacity(0.25), radius: 3, y: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct ShellToastView: View {
    let toast: ShellToast

    var body: some View {
        Label(toast.message, systemImage: toast.systemImage)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .glassEffect(.regular, in: .capsule)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

struct ShellBrightnessHUD: View {
    let level: Double

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: level > 0.5 ? "sun.max.fill" : "sun.min.fill")
                .font(.title3)
            ZStack(alignment: .bottom) {
                Capsule().fill(Color.secondary.opacity(0.25))
                Capsule().fill(Color.primary).frame(height: 120 * CGFloat(ShellMath.unit(level)))
            }
            .frame(width: 6, height: 120)
            Text(level, format: .percent.precision(.fractionLength(0)))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 14)
        .glassEffect(.regular, in: .capsule)
        .allowsHitTesting(false)
    }
}

struct ShellBrightnessEdge: UIViewRepresentable {
    let session: ReaderSession

    func makeUIView(context: Context) -> ShellBrightnessEdgeView {
        let view = ShellBrightnessEdgeView(frame: .zero)
        configure(view)
        return view
    }

    func updateUIView(_ uiView: ShellBrightnessEdgeView, context: Context) {
        configure(uiView)
    }

    static func dismantleUIView(_ uiView: ShellBrightnessEdgeView, coordinator: ()) {
        uiView.endIfNeeded()
    }

    private func configure(_ view: ShellBrightnessEdgeView) {
        let session = self.session
        view.currentLevel = { [weak session] in session?.brightnessLevel ?? 0.5 }
        view.onAdjust = { [weak session] level in session?.adjustBrightnessFromGesture(level) }
        view.onEnd = { [weak session] in session?.endBrightnessGesture() }
        view.onTap = { [weak session] location, size in session?.readerDidTap(at: location, in: size) }
    }
}

final class ShellBrightnessEdgeView: UIView, UIGestureRecognizerDelegate {
    var currentLevel: () -> Double = { 0.5 }
    var onAdjust: (Double) -> Void = { _ in }
    var onEnd: () -> Void = {}
    var onTap: (CGPoint, CGSize) -> Void = { _, _ in }

    private let pan = UIPanGestureRecognizer()
    private let tap = UITapGestureRecognizer()
    private var startLevel: Double?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isAccessibilityElement = false
        let fingers = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        pan.allowedTouchTypes = fingers
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.addTarget(self, action: #selector(handlePan(_:)))
        tap.allowedTouchTypes = fingers + [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        tap.addTarget(self, action: #selector(handleTap(_:)))
        tap.require(toFail: pan)
        addGestureRecognizer(pan)
        addGestureRecognizer(tap)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    private var stripWidth: CGFloat {
        min(max(bounds.width * 0.1, 24), 56)
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard point.x >= 0, point.x <= stripWidth, point.y >= 0, point.y <= bounds.height else { return false }
        guard let event, event.type == .touches else { return false }
        if let touches = event.allTouches, touches.contains(where: { $0.type == .pencil }) {
            return false
        }
        return true
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === pan else { return super.gestureRecognizerShouldBegin(gestureRecognizer) }
        let velocity = pan.velocity(in: self)
        return abs(velocity.y) > abs(velocity.x)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        switch recognizer.state {
        case .began:
            startLevel = currentLevel()
        case .changed:
            guard let startLevel else { return }
            let translation = recognizer.translation(in: self)
            let delta = -Double(translation.y) / Double(max(bounds.height * 0.7, 1))
            onAdjust(startLevel + delta)
        case .ended, .cancelled, .failed:
            endIfNeeded()
        default:
            break
        }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, bounds.width > 0, bounds.height > 0 else { return }
        onTap(recognizer.location(in: self), bounds.size)
    }

    func endIfNeeded() {
        guard startLevel != nil else { return }
        startLevel = nil
        onEnd()
    }
}

struct ShellSearchNavigator: View {
    let search: ShellSearchModel
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onOpen) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                    Text(search.searchedQuery)
                        .lineLimit(1)
                        .frame(maxWidth: 180)
                    Text(search.positionText)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .font(.subheadline.weight(.medium))
                .padding(.leading, 14)
                .padding(.trailing, 6)
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Show Search Results"))
            ShellBarButton(title: "Previous Result", systemImage: "chevron.up", isEnabled: search.hasResults) { search.previous() }
            ShellBarButton(title: "Next Result", systemImage: "chevron.down", isEnabled: search.hasResults) { search.next() }
            ShellBarButton(title: "Clear Search", systemImage: "xmark") { search.clear() }
        }
        .padding(.trailing, 4)
        .glassEffect(.regular.interactive(), in: .capsule)
    }
}

struct ShellTapHintOverlay: View {
    let scheme: TapZoneScheme
    let isRightToLeft: Bool
    let showsDayNightCorner: Bool
    let showsBookmarkCorner: Bool
    let showsPencilHint: Bool
    let onDismiss: () -> Void

    private struct Cell: Identifiable {
        let id: Int
        let rect: CGRect
        let action: TapZoneAction
    }

    private func cells(in size: CGSize) -> [Cell] {
        var result: [Cell] = []
        let w = size.width / 3
        let h = size.height / 3
        for row in 0..<3 {
            for column in 0..<3 {
                let x = (Double(column) + 0.5) / 3
                let y = (Double(row) + 0.5) / 3
                var action = AppSettings.tapAction(scheme: scheme, x: x, y: y)
                if isRightToLeft, scheme == .scheme1 || scheme == .scheme3 {
                    if action == .nextPage { action = .previousPage } else if action == .previousPage { action = .nextPage }
                }
                result.append(Cell(id: row * 3 + column, rect: CGRect(x: CGFloat(column) * w, y: CGFloat(row) * h, width: w, height: h), action: action))
            }
        }
        return result
    }

    private func centroid(of action: TapZoneAction, in cells: [Cell]) -> CGPoint? {
        let matching = cells.filter { $0.action == action }
        guard !matching.isEmpty else { return nil }
        let x = matching.map(\.rect.midX).reduce(0, +) / CGFloat(matching.count)
        let y = matching.map(\.rect.midY).reduce(0, +) / CGFloat(matching.count)
        return CGPoint(x: x, y: y)
    }

    private func color(for action: TapZoneAction) -> Color {
        switch action {
        case .previousPage: Color.blue.opacity(0.28)
        case .nextPage: Color.green.opacity(0.26)
        case .toggleMenu: Color.white.opacity(0.08)
        case .none: Color.clear
        }
    }

    var body: some View {
        GeometryReader { geo in
            let all = cells(in: geo.size)
            ZStack {
                Color.black.opacity(0.45)
                ForEach(all) { cell in
                    Rectangle()
                        .fill(color(for: cell.action))
                        .frame(width: cell.rect.width, height: cell.rect.height)
                        .position(x: cell.rect.midX, y: cell.rect.midY)
                }
                if let point = centroid(of: .previousPage, in: all) {
                    zoneLabel(String(localized: "Previous Page"), systemImage: "chevron.backward")
                        .position(point)
                }
                if let point = centroid(of: .nextPage, in: all) {
                    zoneLabel(String(localized: "Next Page"), systemImage: "chevron.forward")
                        .position(point)
                }
                if showsDayNightCorner {
                    cornerBadge(String(localized: "Day / Night"), systemImage: "circle.lefthalf.filled")
                        .position(x: 70, y: 70)
                }
                if showsBookmarkCorner {
                    cornerBadge(String(localized: "Bookmark"), systemImage: "bookmark.fill")
                        .position(x: geo.size.width - 70, y: 70)
                }
                card
                    .position(x: geo.size.width / 2, y: geo.size.height / 2)
            }
            .contentShape(.rect)
            .onTapGesture(perform: onDismiss)
        }
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
    }

    private func zoneLabel(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .font(.headline)
            .foregroundStyle(.white)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .capsule)
    }

    private func cornerBadge(_ title: String, systemImage: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: systemImage)
                .font(.title3)
            Text(title)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(.white)
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 18))
    }

    private var card: some View {
        VStack(spacing: 14) {
            Image(systemName: "hand.tap.fill")
                .font(.system(size: 40))
                .symbolRenderingMode(.hierarchical)
            Text("Tap the center of the page to show the menu")
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
            Text(scheme == .disabled ? "Swipe or scroll to move through the book." : "Tap the highlighted edges to turn pages.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if showsPencilHint {
                Label("Touch the page with Apple Pencil to start drawing right away.", systemImage: "applepencil.tip")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Button(action: onDismiss) {
                Text("Got It")
                    .font(.headline)
                    .padding(.horizontal, 22)
                    .frame(minHeight: 34)
            }
            .buttonStyle(.glassProminent)
            .tint(RBTheme.accent)
        }
        .foregroundStyle(.white)
        .padding(28)
        .frame(maxWidth: 360)
        .glassEffect(.regular, in: .rect(cornerRadius: 32))
    }
}

struct ShellLoadingView: View {
    let book: Book?
    let isDownloading: Bool
    let onClose: () -> Void
    @State private var cover: UIImage?

    var body: some View {
        ZStack(alignment: .topLeading) {
            VStack(spacing: 20) {
                coverView
                    .frame(width: 150)
                    .shadow(color: .black.opacity(0.25), radius: 14, y: 8)
                VStack(spacing: 6) {
                    Text(book?.title ?? "")
                        .font(.headline)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                    if let authors = book?.displayAuthors, !authors.isEmpty {
                        Text(authors)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                HStack(spacing: 10) {
                    ProgressView()
                    Text(isDownloading ? "Downloading from iCloud…" : "Opening…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(32)
            .frame(maxWidth: 360)
            .glassEffect(.regular, in: .rect(cornerRadius: 36))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            GlassIconButton(title: "Close Book", systemImage: "xmark", action: onClose)
                .padding(16)
        }
        .task(id: book?.id) {
            guard let id = book?.id else { return }
            cover = await LibraryStore.shared.loadCover(for: id)
        }
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder
    private var coverView: some View {
        if let cover {
            Image(uiImage: cover)
                .resizable()
                .scaledToFit()
                .clipShape(.rect(cornerRadius: RBTheme.coverCornerRadius))
        } else if let book {
            BookCoverPlaceholder(title: book.title, author: book.displayAuthors, format: book.format)
                .clipShape(.rect(cornerRadius: RBTheme.coverCornerRadius))
        } else {
            RoundedRectangle(cornerRadius: RBTheme.coverCornerRadius)
                .fill(.quaternary)
                .aspectRatio(0.68, contentMode: .fit)
        }
    }
}

struct ShellMessageView: View {
    let title: String
    let message: String
    let systemImage: String
    let canRetry: Bool
    let shareURL: URL?
    var recoveryTitle: String? = nil
    var onRecovery: (() -> Void)? = nil
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: systemImage)
                .font(.system(size: 46))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.secondary)
            Text(title)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            GlassEffectContainer(spacing: 12) {
                HStack(spacing: 12) {
                    Button(action: onClose) {
                        Text("Close")
                            .frame(minWidth: 90)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    if canRetry {
                        Button(action: onRetry) {
                            Text("Try Again")
                                .frame(minWidth: 90)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(RBTheme.accent)
                        .controlSize(.large)
                    }
                    if let recoveryTitle, let onRecovery {
                        Button(action: onRecovery) {
                            Text(recoveryTitle)
                                .frame(minWidth: 90)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(RBTheme.accent)
                        .controlSize(.large)
                    }
                }
            }
            if let shareURL {
                ShareLink(item: shareURL) {
                    Label("Open in Another App", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(.glass)
            }
        }
        .padding(36)
        .frame(maxWidth: 460)
        .glassEffect(.regular, in: .rect(cornerRadius: 36))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
