import AppKit
import SwiftUI

/// The quick search panel's contents (see QuickSearch.swift).
struct QuickSearchView: View {
    static let width: CGFloat = 680
    @Bindable var model: QuickSearchModel

    var body: some View {
        VStack(spacing: 0) {
            searchBox
            if !model.hits.isEmpty {
                Divider()
                rows
                Divider()
                keys
            } else if let message = model.message {
                Divider()
                Text(message)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40)
            }
        }
        .frame(width: Self.width, height: model.contentHeight, alignment: .top)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(.separator))
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    private var searchBox: some View {
        HStack(spacing: 12) {
            Image(systemName: "magnifyingglass")
                .font(.title2)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            QuickSearchField(text: $model.query, focusSerial: model.focusSerial)
            Text(model.hotKeyTaken ? "Hotkey in use by another app" : model.databaseName)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 18)
        .frame(height: 56)
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(Array(model.hits.enumerated()), id: \.element.id) { index, hit in
                Button { model.open(at: index) } label: {
                    row(hit, selected: index == model.selected)
                }
                .buttonStyle(.plain)
            }
            if model.total > model.hits.count {
                Text("\(model.total >= 200 ? "200+" : String(model.total)) matches  ·  ⇧↩ shows them all in Trouvé")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .frame(height: 24)
            }
        }
        .padding(.vertical, 4)
        .padding(.horizontal, 8)
    }

    private func row(_ hit: QuickSearchModel.Hit, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(hit.item.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                if let count = hit.hits {
                    Text(count == 1 ? "1 hit" : "\(count) hits").font(.caption).opacity(0.8)
                }
            }
            Text(hit.place).font(.caption).opacity(0.75).lineLimit(1)
            if let snippet = hit.snippet {
                Text(snippet).font(.system(size: 12.5)).lineLimit(1).opacity(0.9)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: QuickSearchModel.rowHeight, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .background(selected ? Color.accentColor : Color.clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }

    private var keys: some View {
        HStack(spacing: 16) {
            Text("↩ Open at match")
            Text("⌥↩ Open in its app")
            Text("⌘↩ Show in Finder")
            Spacer()
            Text("esc Close")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 18)
        .frame(height: 32)
    }
}

/// The search box: a plain text field. The arrows, ↩ and Esc are taken by the panel before
/// they get here (see QuickSearchPanel).
struct QuickSearchField: NSViewRepresentable {
    @Binding var text: String
    var focusSerial: Int

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 22)
        field.placeholderString = "Search Trouvé"
        field.setAccessibilityLabel("Search Trouvé")
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
        if context.coordinator.focusSerial != focusSerial {
            context.coordinator.focusSerial = focusSerial
            // The panel is on screen by now: put the cursor here, with last time's text selected.
            DispatchQueue.main.async {
                field.window?.makeFirstResponder(field)
                field.selectText(nil)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var focusSerial = 0
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { text.wrappedValue = field.stringValue }
        }
    }
}
