import SwiftUI

struct ShellBottomBar: View {
    @Bindable var session: ReaderSession
    let isCompact: Bool

    @State private var scrubValue: Double = 0
    @State private var isScrubbing = false
    @State private var isBrightnessPresented = false
    @State private var sliderFrame: CGRect = .zero

    private var status: ReaderStatus { session.status }

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(spacing: 10) {
                if let page = session.backTargetPage, !isScrubbing {
                    Button {
                        session.goBack()
                    } label: {
                        Label("Back to Page \(session.displayPage(page))", systemImage: "arrow.uturn.backward")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 4)
                            .frame(minHeight: 30)
                    }
                    .buttonStyle(.glass)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
                    .accessibilityHint(Text("Returns to where you were before the last jump"))
                }
                bar
                    .glassEffect(.regular, in: .rect(cornerRadius: isCompact ? 26 : 30))
                    .overlay(alignment: .topLeading) {
                        if isScrubbing {
                            scrubBubble
                        }
                    }
                    .coordinateSpace(.named(ShellBottomBar.space))
            }
        }
        .frame(maxWidth: isCompact ? .infinity : 860)
        .animation(.smooth(duration: 0.25), value: session.backTargetPage)
        .onAppear { scrubValue = ShellMath.unit(status.progression) }
        .onChange(of: status.progression) { _, value in
            if !isScrubbing { scrubValue = ShellMath.unit(value) }
        }
        .onChange(of: scrubValue) { _, value in
            if isScrubbing { session.scrub(to: value) }
        }
    }

    static let space = "ShellBottomBar"

    @ViewBuilder
    private var bar: some View {
        if isCompact {
            VStack(spacing: 4) {
                HStack(spacing: 8) {
                    pageInfo
                    Spacer(minLength: 0)
                    controls
                }
                scrubber
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
        } else {
            HStack(spacing: 14) {
                pageInfo
                    .frame(minWidth: 140, maxWidth: 260, alignment: .leading)
                scrubber
                controls
            }
            .padding(.leading, 22)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
        }
    }

    private var pageInfo: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(primaryText)
                .font(.subheadline.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .contentTransition(.numericText())
            if let secondary = secondaryText {
                Text(secondary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var primaryText: String {
        guard status.isReady else { return String(localized: "Loading…") }
        if isScrubbing {
            return session.pageStatusText(forPage: session.scrubPreview(scrubValue).page)
        }
        return session.pageStatusText(forPage: status.pageNumber)
    }

    private var secondaryText: String? {
        guard status.isReady else { return nil }
        if isScrubbing {
            let percent = ShellMath.percent(scrubValue)
            return String(localized: "\(percent)% of book")
        }
        let chapter = status.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? session.tocTitle(forIndex: status.locator.index)
        if !session.usesFixedPages, let left = session.pagesLeftInChapter {
            let leftText = left == 0 ? String(localized: "Last page in chapter") : String(localized: "\(left) pages left in chapter")
            if let chapter, !chapter.isEmpty {
                return String(localized: "\(chapter) · \(leftText)")
            }
            return leftText
        }
        if let chapter, !chapter.isEmpty { return chapter }
        let percent = ShellMath.percent(status.progression)
        return String(localized: "\(percent)% of book")
    }

    private var scrubber: some View {
        Slider(value: $scrubValue, in: 0...1) { editing in
            if editing {
                isScrubbing = true
                session.beginScrub()
            } else {
                isScrubbing = false
                session.commitScrub(scrubValue)
            }
        }
        .tint(RBTheme.accent)
        .environment(\.layoutDirection, session.isRightToLeft ? .rightToLeft : .leftToRight)
        .disabled(!status.isReady || status.pageCount <= 1)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(ShellBottomBar.space)) } action: { sliderFrame = $0 }
        .accessibilityLabel(Text("Position in Book"))
        .accessibilityValue(Text(primaryText))
    }

    private var scrubBubble: some View {
        let preview = session.scrubPreview(scrubValue)
        let inset: CGFloat = 14
        let usable = max(sliderFrame.width - inset * 2, 1)
        let fraction = CGFloat(ShellMath.unit(scrubValue))
        let x = session.isRightToLeft
            ? sliderFrame.maxX - inset - fraction * usable
            : sliderFrame.minX + inset + fraction * usable
        return VStack(spacing: 2) {
            Text("Page \(session.displayPage(preview.page))")
                .font(.headline)
                .monospacedDigit()
            if let title = preview.title {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: 240)
        .fixedSize()
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .position(x: x, y: -34)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            ShellBarButton(title: session.isRotationLocked ? "Unlock Rotation" : "Lock Rotation", systemImage: session.isRotationLocked ? "lock.rotation" : "lock.rotation.open", isActive: session.isRotationLocked) {
                session.toggleRotationLock()
            }
            ShellBarButton(title: "Brightness", systemImage: "sun.max", isActive: !session.usesSystemBrightness) {
                isBrightnessPresented = true
            }
            .popover(isPresented: $isBrightnessPresented, arrowEdge: .bottom) {
                ShellBrightnessPanel(session: session)
                    .presentationCompactAdaptation(.popover)
                    .preferredColorScheme(session.chromeColorScheme)
            }
        }
    }
}

struct ShellBrightnessPanel: View {
    @Bindable var session: ReaderSession

    private var usesSystem: Bool { session.usesSystemBrightness }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Brightness")
                .font(.headline)
            HStack(spacing: 12) {
                Image(systemName: "sun.min")
                    .foregroundStyle(.secondary)
                Slider(
                    value: Binding(get: { session.brightnessLevel }, set: { session.setBrightness($0, persist: false) }),
                    in: 0.02...1,
                    onEditingChanged: { editing in
                        if !editing { session.commitBrightness() }
                    }
                )
                .tint(RBTheme.accent)
                .accessibilityLabel(Text("Brightness"))
                Image(systemName: "sun.max.fill")
                    .foregroundStyle(.secondary)
            }
            Toggle("Use System Brightness", isOn: Binding(get: { usesSystem }, set: { useSystem in
                if useSystem {
                    session.useSystemBrightness()
                } else {
                    session.setBrightness(session.brightnessLevel)
                }
            }))
            .tint(RBTheme.accent)
            Text("Brightness is restored when you close the book.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 340)
        .onDisappear { session.commitBrightness() }
    }
}
