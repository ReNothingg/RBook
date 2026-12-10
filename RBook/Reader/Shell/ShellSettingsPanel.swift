import SwiftUI

struct ShellSettingsPanel: View {
    let session: ReaderSession
    let isSheet: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                if session.usesReflowSettings {
                    if session.isPDFDocument {
                        ShellSingleColumnSection()
                    }
                    ShellReflowSettingsSections()
                } else {
                    ShellFixedSettingsSections(isPDF: session.isPDFDocument)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(isSheet ? .automatic : .hidden)
            .navigationTitle(session.usesReflowSettings ? "Text & Layout" : "Page Layout")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Reset") {
                        withAnimation {
                            reset()
                        }
                    }
                }
                if isSheet {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
        .frame(minWidth: isSheet ? nil : 400, idealWidth: 420, minHeight: isSheet ? nil : 560, idealHeight: 660)
        .presentationDetents([.medium, .large])
        .presentationCompactAdaptation(.sheet)
        .preferredColorScheme(session.chromeColorScheme)
    }

    private func reset() {
        let settings = AppSettings.shared
        if session.usesReflowSettings {
            settings.reflow = ReflowSettings()
        } else {
            let singleColumn = settings.fixed.singleColumnMode
            var fresh = FixedLayoutSettings()
            fresh.singleColumnMode = singleColumn
            settings.fixed = fresh
        }
    }
}

struct ShellSingleColumnSection: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Section {
            Toggle("Single-Column Mode", isOn: $settings.fixed.singleColumnMode)
        } footer: {
            Text("Shows the text of this PDF as a single reflowable column. Turn off to return to the original page layout.")
        }
    }
}

struct ShellReflowSettingsSections: View {
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Section {
            ShellColorSchemePicker(selection: $settings.reflow.colorScheme)
        } header: {
            Text("Theme")
        }
        Section {
            ShellFontSizeRow(size: $settings.reflow.fontSize)
            NavigationLink {
                ShellFontList(selection: $settings.reflow.font)
            } label: {
                LabeledContent("Font") {
                    Text(settings.reflow.font.displayName)
                        .font(ShellFonts.font(for: settings.reflow.font, size: 17))
                }
            }
            Toggle("Bold Text", isOn: $settings.reflow.boldText)
            Toggle("Publisher Styles", isOn: $settings.reflow.usePublisherStyles)
        } header: {
            Text("Text")
        }
        Section {
            Stepper(value: $settings.reflow.lineHeight, in: 1.0...2.5, step: 0.1) {
                LabeledContent("Line Spacing", value: settings.reflow.lineHeight.formatted(.number.precision(.fractionLength(1))))
            }
            Stepper(value: $settings.reflow.horizontalMargin, in: 0...120, step: 4) {
                LabeledContent("Side Margins", value: String(localized: "\(Int(settings.reflow.horizontalMargin)) pt"))
            }
            Stepper(value: $settings.reflow.verticalMargin, in: 0...100, step: 4) {
                LabeledContent("Top & Bottom Margins", value: String(localized: "\(Int(settings.reflow.verticalMargin)) pt"))
            }
            Stepper(value: $settings.reflow.paragraphIndent, in: 0...4, step: 0.5) {
                LabeledContent("Paragraph Indent", value: String(localized: "\(settings.reflow.paragraphIndent.formatted(.number.precision(.fractionLength(1)))) em"))
            }
            Stepper(value: $settings.reflow.paragraphSpacing, in: 0...2, step: 0.1) {
                LabeledContent("Paragraph Spacing", value: String(localized: "\(settings.reflow.paragraphSpacing.formatted(.number.precision(.fractionLength(1)))) em"))
            }
            ShellSegmentedRow(title: "Alignment") {
                Picker("Alignment", selection: $settings.reflow.textAlignment) {
                    Text("Original").tag(TextAlignmentMode.publisher)
                    Text("Justified").tag(TextAlignmentMode.justify)
                    Text("Left").tag(TextAlignmentMode.left)
                }
            }
            Toggle("Hyphenation", isOn: $settings.reflow.hyphenation)
        } header: {
            Text("Layout")
        }
        Section {
            ShellSegmentedRow(title: "Page Turning") {
                Picker("Page Turning", selection: $settings.reflow.paging) {
                    Text("Pages").tag(PagingMode.horizontal)
                    Text("Scroll").tag(PagingMode.vertical)
                }
            }
            Toggle("Two Columns in Landscape", isOn: $settings.reflow.twoColumnsInLandscape)
                .disabled(settings.reflow.paging == .vertical)
            ShellSegmentedRow(title: "Text Direction") {
                Picker("Text Direction", selection: $settings.reflow.textDirection) {
                    Text("Auto").tag(TextDirectionMode.auto)
                    Text("Left to Right").tag(TextDirectionMode.leftToRight)
                    Text("Right to Left").tag(TextDirectionMode.rightToLeft)
                }
            }
        } header: {
            Text("Pages")
        }
    }
}

struct ShellFixedSettingsSections: View {
    let isPDF: Bool
    @Bindable private var settings = AppSettings.shared

    var body: some View {
        Section {
            ShellColorSchemePicker(selection: $settings.fixed.colorScheme)
            Toggle("Invert Images in Night Mode", isOn: $settings.fixed.invertImagesInNight)
                .disabled(!settings.fixed.colorScheme.isDark)
        } header: {
            Text("Color Scheme")
        } footer: {
            if !settings.fixed.colorScheme.isDark {
                Text("Available with Dusk, Night and Console schemes.")
            }
        }
        Section {
            ShellSegmentedRow(title: "Page Turning") {
                Picker("Page Turning", selection: $settings.fixed.paging) {
                    Text("Vertical").tag(PagingMode.vertical)
                    Text("Horizontal").tag(PagingMode.horizontal)
                }
            }
            ShellSegmentedRow(title: "Zoom") {
                Picker("Zoom", selection: $settings.fixed.zoomMode) {
                    Text("Fit Width").tag(FixedZoomMode.fitWidth)
                    Text("Fit Page").tag(FixedZoomMode.fitPage)
                }
            }
            ShellSegmentedRow(title: "Text Direction") {
                Picker("Text Direction", selection: $settings.fixed.textDirection) {
                    Text("Left to Right").tag(TextDirectionMode.leftToRight)
                    Text("Right to Left").tag(TextDirectionMode.rightToLeft)
                }
            }
        } header: {
            Text("Navigation")
        }
        Section {
            if isPDF {
                Toggle("Single-Column Mode", isOn: $settings.fixed.singleColumnMode)
            }
            Toggle("Two Pages in Landscape", isOn: $settings.fixed.twoPagesInLandscape)
            Toggle("Skip Cover", isOn: $settings.fixed.skipCover)
                .disabled(!settings.fixed.twoPagesInLandscape)
            Toggle("Page Margins", isOn: $settings.fixed.showPageMargins)
        } header: {
            Text("Layout")
        } footer: {
            if isPDF {
                Text("Single-column mode reflows the text of the PDF so it fits the screen.")
            }
        }
    }
}

struct ShellSegmentedRow<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            content()
                .pickerStyle(.segmented)
                .labelsHidden()
        }
        .padding(.vertical, 2)
    }
}

struct ShellColorSchemePicker: View {
    @Binding var selection: ReaderColorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(ReaderColorScheme.allCases) { scheme in
                let isSelected = scheme == selection
                Button {
                    selection = scheme
                } label: {
                    VStack(spacing: 6) {
                        Text(verbatim: "Aa")
                            .font(.system(size: 18, weight: .semibold, design: .serif))
                            .foregroundStyle(scheme.text)
                            .frame(width: 50, height: 50)
                            .background(scheme.background, in: .circle)
                            .overlay {
                                Circle()
                                    .strokeBorder(isSelected ? RBTheme.accent : Color.secondary.opacity(0.35), lineWidth: isSelected ? 3 : 1)
                            }
                        Text(scheme.title)
                            .font(.caption2.weight(isSelected ? .semibold : .regular))
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .hoverEffect(.lift)
                .accessibilityLabel(Text(scheme.title))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            }
        }
        .padding(.vertical, 6)
    }
}

struct ShellFontSizeRow: View {
    @Binding var size: Double

    var body: some View {
        HStack(spacing: 12) {
            Button {
                size = max(10, size - 1)
            } label: {
                Text(verbatim: "A")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 48, height: 30)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(size <= 10)
            .accessibilityLabel(Text("Smaller Text"))
            Spacer(minLength: 0)
            VStack(spacing: 0) {
                Text("Font Size")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("\(Int(size)) pt")
                    .font(.body.weight(.semibold))
                    .monospacedDigit()
                    .contentTransition(.numericText())
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            Button {
                size = min(48, size + 1)
            } label: {
                Text(verbatim: "A")
                    .font(.system(size: 22, weight: .semibold))
                    .frame(width: 48, height: 30)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .disabled(size >= 48)
            .accessibilityLabel(Text("Larger Text"))
        }
        .animation(.snappy, value: size)
    }
}

struct ShellFontList: View {
    @Binding var selection: ReaderFont

    var body: some View {
        List(ReaderFont.allCases) { font in
            Button {
                selection = font
            } label: {
                HStack {
                    Text(font.displayName)
                        .font(ShellFonts.font(for: font, size: 19))
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 0)
                    if font == selection {
                        Image(systemName: "checkmark")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(RBTheme.accent)
                    }
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(font == selection ? [.isButton, .isSelected] : .isButton)
        }
        .scrollContentBackground(.hidden)
        .navigationTitle("Font")
        .navigationBarTitleDisplayMode(.inline)
    }
}

enum ShellFonts {
    static func font(for font: ReaderFont, size: CGFloat) -> Font {
        switch font {
        case .publisher: .system(size: size)
        case .newYork: .system(size: size, design: .serif)
        case .georgia: .custom("Georgia", size: size)
        case .charter: .custom("Charter-Roman", size: size)
        case .palatino: .custom("Palatino-Roman", size: size)
        case .iowan: .custom("IowanOldStyle-Roman", size: size)
        case .times: .custom("TimesNewRomanPSMT", size: size)
        case .sanFrancisco: .system(size: size)
        case .helvetica: .custom("HelveticaNeue", size: size)
        case .avenir: .custom("AvenirNext-Regular", size: size)
        case .openDyslexicLike: .system(size: size, design: .rounded)
        case .menlo: .custom("Menlo-Regular", size: size)
        }
    }
}
