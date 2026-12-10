import SwiftUI
import UIKit
import PDFKit

final class PDFReaderPDFView: PDFView {
    var selectionMenuProvider: (() -> PDFReaderMenuGroups?)?
    var spreadCanvasProvider: (() -> [UIView])?

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if let canvases = spreadCanvasProvider?(), !canvases.isEmpty, isUserInteractionEnabled, !isHidden, self.point(inside: point, with: event) {
            for canvas in canvases where canvas.window != nil && !canvas.isHidden && canvas.isUserInteractionEnabled {
                let local = canvas.convert(point, from: self)
                guard canvas.bounds.contains(local), let hit = canvas.hitTest(local, with: event) else { continue }
                return hit
            }
        }
        return super.hitTest(point, with: event)
    }

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context, let groups = selectionMenuProvider?() else { return }
        if builder.menu(for: .standardEdit) != nil {
            builder.replaceChildren(ofMenu: .standardEdit) { children in
                children.filter { ($0 as? UICommand)?.action != #selector(UIResponderStandardEditActions.copy(_:)) }
            }
        }
        builder.remove(menu: .lookup)
        builder.remove(menu: .share)
        builder.remove(menu: .speech)
        if !groups.leading.isEmpty {
            builder.insertChild(UIMenu(title: "", options: .displayInline, children: groups.leading), atStartOfMenu: .root)
        }
        if !groups.trailing.isEmpty {
            builder.insertChild(UIMenu(title: "", options: .displayInline, children: groups.trailing), atEndOfMenu: .root)
        }
    }
}

final class PDFReaderContainerView: UIView {
    let pdfView = PDFReaderPDFView()
    let schemeOverlay = PDFReaderSchemeOverlay()
    var sizeWillChange: ((CGSize) -> Void)?
    var sizeDidChange: ((CGSize) -> Void)?
    private var lastSize: CGSize = .zero
    private var regionViews: [(invert: UIView, dim: UIView)] = []
    private var visibleRegionCount = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        clipsToBounds = true
        addSubview(pdfView)
        for layer in schemeOverlay.layers { addSubview(layer) }
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func layoutSubviews() {
        let size = bounds.size
        let changed = size != lastSize
        if changed { sizeWillChange?(size) }
        super.layoutSubviews()
        pdfView.frame = bounds
        for layer in schemeOverlay.layers { layer.frame = bounds }
        if changed {
            lastSize = size
            sizeDidChange?(size)
        }
    }
}

extension PDFReaderContainerView {
    func updateImageRegions(_ rects: [CGRect], dimming: CGFloat) {
        if rects.isEmpty && visibleRegionCount == 0 { return }
        UIView.performWithoutAnimation {
            while regionViews.count < rects.count {
                let invert = UIView()
                invert.backgroundColor = .white
                invert.layer.compositingFilter = "differenceBlendMode"
                invert.isUserInteractionEnabled = false
                invert.accessibilityElementsHidden = true
                let dim = UIView()
                dim.isUserInteractionEnabled = false
                dim.accessibilityElementsHidden = true
                let anchor = regionViews.last?.dim ?? pdfView
                insertSubview(invert, aboveSubview: anchor)
                insertSubview(dim, aboveSubview: invert)
                regionViews.append((invert, dim))
            }
            let dimColor = UIColor(white: 1, alpha: dimming)
            for (index, pair) in regionViews.enumerated() {
                if index < rects.count {
                    pair.invert.frame = rects[index]
                    pair.invert.isHidden = false
                    pair.dim.frame = rects[index]
                    pair.dim.backgroundColor = dimColor
                    pair.dim.isHidden = dimming <= 0
                } else {
                    pair.invert.isHidden = true
                    pair.dim.isHidden = true
                }
            }
        }
        visibleRegionCount = rects.count
    }
}

struct PDFReaderRepresentable: UIViewRepresentable {
    let controller: PDFReaderController

    func makeUIView(context: Context) -> PDFReaderContainerView {
        controller.container
    }

    func updateUIView(_ uiView: PDFReaderContainerView, context: Context) {}
}

struct PDFReaderRootView: View {
    @Bindable var engine: PDFReaderEngine
    @State private var password = ""

    var body: some View {
        ZStack {
            engine.colorScheme.background
                .ignoresSafeArea()
            PDFReaderRepresentable(controller: engine.controller)
                .opacity(engine.phase == .ready ? 1 : 0)
                .accessibilityHidden(engine.phase != .ready)
            statusContent
                .environment(\.colorScheme, engine.colorScheme.colorScheme)
        }
        .animation(.smooth(duration: 0.25), value: engine.phase)
        .alert(Text("Unlock PDF"), isPresented: $engine.isPasswordPromptPresented) {
            SecureField(String(localized: "Password"), text: $password)
                .submitLabel(.go)
            Button("Unlock") {
                let value = password
                password = ""
                engine.unlock(with: value)
            }
            Button("Cancel", role: .cancel) {
                password = ""
                engine.cancelPasswordPrompt()
            }
        } message: {
            if engine.passwordWasRejected {
                Text("The password is incorrect. Try again.")
            } else {
                Text("Enter the password for “\(engine.book.title)”.")
            }
        }
    }

    @ViewBuilder
    private var statusContent: some View {
        switch engine.phase {
        case .loading:
            ProgressView()
                .controlSize(.large)
                .padding(22)
                .glassEffect(.regular, in: .circle)
                .accessibilityLabel(Text("Opening document"))
                .transition(.opacity)
        case .locked:
            lockedPanel
                .transition(.scale(scale: 0.96).combined(with: .opacity))
        case .failed(let message):
            failurePanel(message)
                .transition(.opacity)
        case .ready:
            EmptyView()
        }
    }

    private var lockedPanel: some View {
        VStack(spacing: 14) {
            Image(systemName: "lock.doc.fill")
                .font(.system(size: 46, weight: .regular))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("Password Protected")
                .font(.title3.weight(.semibold))
            Text("“\(engine.book.title)” is locked. Enter the document password to open it.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button {
                engine.isPasswordPromptPresented = true
            } label: {
                Label("Enter Password", systemImage: "key.fill")
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.defaultAction)
            .padding(.top, 6)
        }
        .padding(28)
        .frame(maxWidth: 400)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(24)
    }

    private func failurePanel(_ message: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 42))
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text("Can’t Open PDF")
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: 420)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .padding(24)
        .accessibilityElement(children: .combine)
    }
}
