import SwiftUI
import UIKit
import PencilKit

struct ShellNotebookView: View {
    @State private var model: ShellNotebookModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @State private var scene: UIWindowScene?
    @State private var isExporting = false
    @State private var pendingDeletion: UUID?
    @State private var exportFailed = false

    init(bookID: UUID, bookTitle: String) {
        _model = State(initialValue: ShellNotebookModel(bookID: bookID, bookTitle: bookTitle))
    }

    private var isCompact: Bool { horizontalSizeClass == .compact }

    private var subtitle: String {
        guard let index = model.currentIndex else { return model.bookTitle }
        return String(localized: "\(model.bookTitle) · Page \(index + 1) of \(model.pages.count)")
    }

    var body: some View {
        NavigationStack {
            Group {
                if isCompact {
                    VStack(spacing: 0) {
                        horizontalStrip
                        canvasArea
                    }
                } else {
                    HStack(spacing: 0) {
                        verticalStrip
                            .frame(width: 128)
                        canvasArea
                    }
                }
            }
            .background(Color(uiColor: .secondarySystemBackground).ignoresSafeArea())
            .navigationTitle("Notebook")
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
        }
        .background {
            ShellWindowSceneReader { scene = $0 }
                .frame(width: 0, height: 0)
        }
        .onAppear { model.loadIfNeeded() }
        .onDisappear { model.saveNow() }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { model.saveNow() }
        }
        .confirmationDialog("Delete This Page?", isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } }), titleVisibility: .visible) {
            Button("Delete Page", role: .destructive) {
                if let pendingDeletion { model.deletePage(pendingDeletion) }
                pendingDeletion = nil
            }
            Button("Cancel", role: .cancel) { pendingDeletion = nil }
        } message: {
            Text("The handwriting on this page will be deleted.")
        }
        .alert("Couldn't Export the Notebook", isPresented: $exportFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("There isn't enough free space, or the file couldn't be written. Try again later.")
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") {
                model.saveNow()
                dismiss()
            }
        }
        ToolbarItemGroup(placement: .topBarLeading) {
            Button {
                model.selectPrevious()
            } label: {
                Label("Previous Page", systemImage: "chevron.backward")
            }
            .keyboardShortcut(.leftArrow, modifiers: .command)
            .disabled((model.currentIndex ?? 0) == 0)
            Button {
                model.selectNext()
            } label: {
                Label("Next Page", systemImage: "chevron.forward")
            }
            .keyboardShortcut(.rightArrow, modifiers: .command)
            .disabled((model.currentIndex ?? model.pages.count) >= model.pages.count - 1)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            Menu {
                Picker("Paper", selection: Binding(get: { model.currentPage?.paper ?? model.defaultPaper }, set: { paper in
                    if let id = model.currentPageID { model.setPaper(paper, for: id) }
                })) {
                    ForEach(ShellNotebookPaper.allCases) { paper in
                        Label(paper.title, systemImage: paper.systemImage).tag(paper)
                    }
                }
            } label: {
                Label("Paper", systemImage: "doc.richtext")
            }
            Button {
                model.addPage(after: model.currentPageID)
            } label: {
                Label("Add Page", systemImage: "plus")
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(role: .destructive) {
                requestDeletion(model.currentPageID)
            } label: {
                Label("Delete Page", systemImage: "trash")
            }
            .disabled(model.currentPageID == nil)
        }
        ToolbarSpacer(.fixed, placement: .topBarTrailing)
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                exportPDF()
            } label: {
                if isExporting {
                    ProgressView()
                } else {
                    Label("Export as PDF", systemImage: "square.and.arrow.up")
                }
            }
            .disabled(isExporting)
        }
    }

    @ViewBuilder
    private var canvasArea: some View {
        if let page = model.currentPage {
            ShellNotebookCanvas(model: model, pageID: page.id, paper: page.paper, pencilOnly: AppSettings.shared.pencil.pencilOnlyDrawing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var verticalStrip: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 14) {
                    ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
                        thumb(page, number: index + 1)
                    }
                    addButton
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity)
            }
            .scrollIndicators(.hidden)
            .onChange(of: model.currentPageID) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var horizontalStrip: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                LazyHStack(spacing: 12) {
                    ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
                        thumb(page, number: index + 1)
                    }
                    addButton
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .scrollIndicators(.hidden)
            .frame(height: 150)
            .onChange(of: model.currentPageID) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var addButton: some View {
        Button {
            model.addPage(after: model.pages.last?.id)
        } label: {
            Image(systemName: "plus")
                .font(.title3.weight(.semibold))
                .frame(width: 64, height: 88)
        }
        .buttonStyle(.glass)
        .accessibilityLabel(Text("Add Page"))
    }

    private func thumb(_ page: ShellNotebookPage, number: Int) -> some View {
        let isSelected = page.id == model.currentPageID
        return Button {
            model.select(page.id)
        } label: {
            VStack(spacing: 6) {
                Group {
                    if let image = model.thumbnails[page.id] {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Rectangle()
                            .fill(Color.white)
                            .aspectRatio(ShellNotebookPaperRenderer.pageSize.width / ShellNotebookPaperRenderer.pageSize.height, contentMode: .fit)
                    }
                }
                .frame(width: 80)
                .clipShape(.rect(cornerRadius: 4))
                .overlay {
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(isSelected ? RBTheme.accent : Color.secondary.opacity(0.3), lineWidth: isSelected ? 3 : 0.5)
                }
                .shadow(color: .black.opacity(0.12), radius: 3, y: 1)
                Text(number, format: .number)
                    .font(.caption.weight(isSelected ? .bold : .regular))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? RBTheme.accent : Color.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .hoverEffect(.lift)
        .id(page.id)
        .onAppear { model.ensureThumbnail(for: page.id) }
        .contextMenu {
            Button("Move Up", systemImage: "arrow.up") { model.movePage(page.id, by: -1) }
                .disabled(number == 1)
            Button("Move Down", systemImage: "arrow.down") { model.movePage(page.id, by: 1) }
                .disabled(number == model.pages.count)
            Button("Duplicate", systemImage: "plus.square.on.square") { model.duplicatePage(page.id) }
            Menu("Paper", systemImage: "doc.richtext") {
                ForEach(ShellNotebookPaper.allCases) { paper in
                    Button(paper.title, systemImage: paper.systemImage) { model.setPaper(paper, for: page.id) }
                }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { requestDeletion(page.id) }
        }
        .draggable(page.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let first = items.first, let id = UUID(uuidString: first) else { return }
            withAnimation { model.movePage(id, before: page.id) }
        }
        .accessibilityLabel(Text("Page \(number)"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func requestDeletion(_ id: UUID?) {
        guard let id else { return }
        if model.isEmpty(id) {
            model.deletePage(id)
        } else {
            pendingDeletion = id
        }
    }

    private func exportPDF() {
        guard !isExporting else { return }
        isExporting = true
        Task { @MainActor in
            let url = await model.exportPDF()
            isExporting = false
            if let url {
                ShellSharePresenter.present(items: [url], scene: scene, sourceRect: nil)
            } else {
                exportFailed = true
            }
        }
    }
}

struct ShellNotebookCanvas: UIViewRepresentable {
    let model: ShellNotebookModel
    let pageID: UUID
    let paper: ShellNotebookPaper
    let pencilOnly: Bool

    func makeUIView(context: Context) -> ShellNotebookCanvasView {
        let view = ShellNotebookCanvasView(frame: .zero)
        let model = self.model
        view.onDrawingChange = { [weak model] drawing, id in
            model?.updateDrawing(drawing, for: id)
        }
        view.load(pageID: pageID, drawing: model.drawing(for: pageID), paper: paper)
        view.setPencilOnly(pencilOnly)
        return view
    }

    func updateUIView(_ uiView: ShellNotebookCanvasView, context: Context) {
        if uiView.pageID != pageID {
            uiView.load(pageID: pageID, drawing: model.drawing(for: pageID), paper: paper)
        } else {
            uiView.setPaper(paper)
        }
        uiView.setPencilOnly(pencilOnly)
    }

    static func dismantleUIView(_ uiView: ShellNotebookCanvasView, coordinator: ()) {
        uiView.tearDown()
    }
}

final class ShellNotebookCanvasView: UIView, PKCanvasViewDelegate {
    let canvas = PKCanvasView()
    private let paperView = ShellNotebookPaperView()
    private let toolPicker = PKToolPicker()
    private(set) var pageID: UUID?
    private var scale: CGFloat = 1
    private var isApplyingDrawing = false
    private var logicalDrawing = PKDrawing()
    var onDrawingChange: ((PKDrawing, UUID) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        paperView.layer.shadowColor = UIColor.black.cgColor
        paperView.layer.shadowOpacity = 0.14
        paperView.layer.shadowRadius = 10
        paperView.layer.shadowOffset = CGSize(width: 0, height: 4)
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.isScrollEnabled = false
        canvas.bounces = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.overrideUserInterfaceStyle = .light
        canvas.delegate = self
        canvas.accessibilityLabel = String(localized: "Notebook Page")
        addSubview(paperView)
        addSubview(canvas)
        toolPicker.showsDrawingPolicyControls = false
        toolPicker.addObserver(canvas)
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil else { return }
        showToolPicker()
    }

    private func showToolPicker() {
        guard window != nil, onDrawingChange != nil else { return }
        toolPicker.setVisible(true, forFirstResponder: canvas)
        if !canvas.isFirstResponder {
            canvas.becomeFirstResponder()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let page = ShellNotebookPaperRenderer.pageSize
        let available = bounds.insetBy(dx: 20, dy: 20)
        guard available.width > 10, available.height > 10 else { return }
        let fit = min(available.width / page.width, available.height / page.height)
        let size = CGSize(width: floor(page.width * fit), height: floor(page.height * fit))
        let frame = CGRect(x: floor(bounds.midX - size.width / 2), y: floor(bounds.midY - size.height / 2), width: size.width, height: size.height)
        paperView.frame = frame
        paperView.layer.shadowPath = UIBezierPath(rect: paperView.bounds).cgPath
        canvas.frame = frame
        canvas.contentSize = frame.size
        if abs(fit - scale) > 0.0001 {
            scale = fit
            applyDrawing()
            canvas.undoManager?.removeAllActions()
        }
    }

    func load(pageID: UUID, drawing: PKDrawing, paper: ShellNotebookPaper) {
        self.pageID = pageID
        logicalDrawing = drawing
        paperView.paper = paper
        applyDrawing()
        canvas.undoManager?.removeAllActions()
        showToolPicker()
    }

    func setPaper(_ paper: ShellNotebookPaper) {
        paperView.paper = paper
    }

    func setPencilOnly(_ pencilOnly: Bool) {
        let policy: PKCanvasViewDrawingPolicy = pencilOnly ? .pencilOnly : .anyInput
        if canvas.drawingPolicy != policy {
            canvas.drawingPolicy = policy
        }
    }

    func tearDown() {
        onDrawingChange = nil
        toolPicker.setVisible(false, forFirstResponder: canvas)
        toolPicker.removeObserver(canvas)
        canvas.resignFirstResponder()
    }

    private func applyDrawing() {
        isApplyingDrawing = true
        canvas.drawing = logicalDrawing.transformed(using: CGAffineTransform(scaleX: scale, y: scale))
        isApplyingDrawing = false
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        guard !canvasView.isFirstResponder else { return }
        showToolPicker()
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        guard !isApplyingDrawing, let pageID, scale > 0 else { return }
        let inverse = 1 / scale
        logicalDrawing = canvasView.drawing.transformed(using: CGAffineTransform(scaleX: inverse, y: inverse))
        onDrawingChange?(logicalDrawing, pageID)
    }
}

final class ShellNotebookPaperView: UIView {
    var paper: ShellNotebookPaper = .plain {
        didSet {
            if paper != oldValue { setNeedsDisplay() }
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        backgroundColor = .white
        contentMode = .redraw
        isUserInteractionEnabled = false
    }

    required init?(coder: NSCoder) {
        return nil
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        ShellNotebookPaperRenderer.draw(paper, in: context, rect: bounds)
    }
}
