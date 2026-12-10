import SwiftUI

struct ShellAnnotationPopover: View {
    let session: ReaderSession
    let annotationID: UUID
    let isKidsMode: Bool

    var body: some View {
        Group {
            if let annotation = session.annotation(id: annotationID) {
                content(annotation)
            } else {
                Text("This highlight was deleted.")
                    .foregroundStyle(.secondary)
                    .padding(24)
            }
        }
        .preferredColorScheme(session.chromeColorScheme)
    }

    private func content(_ annotation: Annotation) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                ForEach(HighlightColor.allCases) { color in
                    Button {
                        var updated = annotation
                        updated.color = color
                        session.updateAnnotation(updated)
                    } label: {
                        Circle()
                            .fill(color.color)
                            .frame(width: 30, height: 30)
                            .overlay {
                                if color == annotation.color {
                                    Image(systemName: "checkmark")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(.white)
                                        .shadow(radius: 1)
                                }
                            }
                            .overlay {
                                Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                            }
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.lift)
                    .accessibilityLabel(Text(color.title))
                    .accessibilityAddTraits(color == annotation.color ? [.isButton, .isSelected] : .isButton)
                }
            }
            Picker("Style", selection: Binding(get: { annotation.style }, set: { style in
                var updated = annotation
                updated.style = style
                session.updateAnnotation(updated)
            })) {
                Image(systemName: "highlighter")
                    .accessibilityLabel(Text("Highlight"))
                    .tag(AnnotationStyle.highlight)
                Image(systemName: "underline")
                    .accessibilityLabel(Text("Underline"))
                    .tag(AnnotationStyle.underline)
                Image(systemName: "strikethrough")
                    .accessibilityLabel(Text("Strikethrough"))
                    .tag(AnnotationStyle.strikethrough)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if annotation.hasNote, let note = annotation.note {
                Text(note)
                    .font(.callout)
                    .lineLimit(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 12))
                    .onTapGesture { session.openNoteEditor(for: annotation.id) }
            }
            Divider()
            HStack(spacing: 4) {
                action(annotation.hasNote ? "Edit Note" : "Add Note", systemImage: "note.text") {
                    session.openNoteEditor(for: annotation.id)
                }
                action("Copy", systemImage: "doc.on.doc") {
                    session.copyAnnotation(annotation.id)
                }
                if !isKidsMode {
                    action("Share", systemImage: "square.and.arrow.up") {
                        session.shareAnnotation(annotation.id)
                    }
                }
                action("Delete", systemImage: "trash", role: .destructive) {
                    session.deleteAnnotation(annotation.id)
                }
            }
        }
        .padding(16)
        .frame(width: 340)
    }

    private func action(_ title: LocalizedStringKey, systemImage: String, role: ButtonRole? = nil, perform: @escaping () -> Void) -> some View {
        Button(role: role, action: perform) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 18, weight: .medium))
                Text(title)
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(role == .destructive ? Color.red : Color.primary)
        .hoverEffect(.highlight)
    }
}

struct ShellNoteEditor: View {
    let session: ReaderSession
    let annotationID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var hasLoaded = false
    @FocusState private var isFocused: Bool

    var body: some View {
        NavigationStack {
            Group {
                if let annotation = session.annotation(id: annotationID) {
                    VStack(alignment: .leading, spacing: 16) {
                        HStack(alignment: .top, spacing: 10) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(annotation.color.color)
                                .frame(width: 4)
                            Text(annotation.text.trimmingCharacters(in: .whitespacesAndNewlines))
                                .font(.callout)
                                .italic()
                                .foregroundStyle(.secondary)
                                .lineLimit(6)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        TextEditor(text: $text)
                            .focused($isFocused)
                            .font(.body)
                            .scrollContentBackground(.hidden)
                            .padding(10)
                            .background(Color.primary.opacity(0.06), in: .rect(cornerRadius: 16))
                            .frame(minHeight: 180)
                            .accessibilityLabel(Text("Note"))
                    }
                    .padding(20)
                } else {
                    ContentUnavailableView("Highlight Not Found", systemImage: "highlighter", description: Text("This highlight may have been deleted."))
                }
            }
            .navigationTitle("Note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        session.setNote(text, for: annotationID)
                        dismiss()
                    }
                    .disabled(session.annotation(id: annotationID) == nil)
                }
            }
        }
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            text = session.annotation(id: annotationID)?.note ?? ""
            isFocused = true
        }
    }
}
