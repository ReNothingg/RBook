import SwiftUI

struct ShellSearchPanel: View {
    @Bindable var search: ShellSearchModel
    let isSheet: Bool
    let onClose: () -> Void
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    field
                    Button(action: onClose) {
                        Text("Done")
                            .font(.body.weight(.semibold))
                            .padding(.horizontal, 6)
                            .frame(minHeight: 32)
                    }
                    .buttonStyle(.glass)
                    .keyboardShortcut(.cancelAction)
                }
                if search.isSearching || search.isActive {
                    resultsCard
                }
            }
        }
        .onAppear { isFieldFocused = true }
        .onChange(of: search.query) { _, _ in search.queryDidChange() }
    }

    private var field: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search in Book", text: $search.query)
                .focused($isFieldFocused)
                .submitLabel(.search)
                .onSubmit { search.submit() }
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !search.query.isEmpty {
                Button {
                    search.clear()
                    isFieldFocused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear Search"))
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 46)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var resultsCard: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if search.isSearching {
                    ProgressView()
                        .controlSize(.small)
                    Text("Searching…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text(search.positionText)
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                ShellBarButton(title: "Previous Result", systemImage: "chevron.up", isEnabled: search.hasResults) { search.previous() }
                ShellBarButton(title: "Next Result", systemImage: "chevron.down", isEnabled: search.hasResults) { search.next() }
            }
            .padding(.leading, 18)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
            Divider()
                .padding(.horizontal, 12)
            if !search.isSearching && search.results.isEmpty {
                ContentUnavailableView.search(text: search.searchedQuery)
                    .frame(maxHeight: 260)
            } else {
                resultsList
            }
        }
        .frame(maxHeight: isSheet ? .infinity : 620)
        .clipShape(.rect(cornerRadius: 26))
        .glassEffect(.regular, in: .rect(cornerRadius: 26))
    }

    private var resultsList: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(Array(search.results.enumerated()), id: \.element.id) { index, result in
                    Button {
                        search.select(index)
                        if isSheet { onClose() }
                    } label: {
                        ShellSearchResultRow(result: result, isSelected: search.selectedIndex == index)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(rowBackground(search.selectedIndex == index))
                    .id(result.id)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onChange(of: search.selectedIndex) { _, index in
                guard let index, search.results.indices.contains(index) else { return }
                withAnimation { proxy.scrollTo(search.results[index].id, anchor: .center) }
            }
        }
    }

    @ViewBuilder
    private func rowBackground(_ isSelected: Bool) -> some View {
        if isSelected {
            RoundedRectangle(cornerRadius: 12)
                .fill(RBTheme.accent.opacity(0.16))
                .padding(.horizontal, 8)
        } else {
            Color.clear
        }
    }
}

struct ShellSearchResultRow: View {
    let result: ReaderSearchResult
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if result.sectionTitle != nil || result.pageLabel != nil {
                HStack(spacing: 8) {
                    if let section = result.sectionTitle, !section.isEmpty {
                        Text(section)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    if let page = result.pageLabel, !page.isEmpty {
                        Text(page)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Text(ShellSearchModel.snippet(for: result))
                .font(.callout)
                .lineLimit(3)
        }
        .padding(.vertical, 4)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
