import SwiftUI
import TrouveCore

// Quick tag editing: chips in the Details panel, and Rename/Delete/drop on the sidebar's tags.
// (The ⌘T sheet in TagEditor.swift is still there, for several files at once.)

/// A file's tags as chips. × takes a tag off, + adds one.
struct TagChips: View {
    @Environment(WindowState.self) private var state
    let item: FileItem
    @State private var adding = false

    var body: some View {
        FlowLayout(spacing: 4) {
            ForEach(item.tags, id: \.self) { tag in
                TagChip(tag: tag) {
                    state.applyTags([tag: false], to: [item])
                }
            }
            Button {
                adding = true
            } label: {
                Label("Add Tag", systemImage: "plus")
                    .labelStyle(.iconOnly)
                    .imageScale(.small)
                    .bold()
                    .frame(width: 18, height: 16)
                    .background(Capsule().strokeBorder(.tertiary, style: StrokeStyle(lineWidth: 1, dash: [2])))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Add a tag (⌘T for the full list)")
            .popover(isPresented: $adding, arrowEdge: .bottom) {
                TagAddPopover(itemID: item.id)
                    .environment(state)
            }
        }
    }
}

/// One tag: its name and an ×.
private struct TagChip: View {
    @Environment(WindowState.self) private var state
    let tag: String
    let remove: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 3) {
            Text(tag).lineLimit(1)
            Button(action: remove) {
                Label("Remove \(tag)", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .imageScale(.small)
                    .bold()
                    .frame(width: 10, height: 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(hovering ? Color.primary : Color.secondary)
            .help("Remove “\(tag)” from this file")
        }
        .padding(.leading, 7)
        .padding(.trailing, 5)
        .padding(.vertical, 2)
        .background(Capsule().fill(hovering ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.quaternary)))
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Show Files Tagged “\(tag)”") {
                state.session.tagSectionExpanded = true
                state.selectSidebar(.tag(tag))
            }
            Button("Remove from This File", action: remove)
        }
    }
}

/// The + popover: type a tag, or pick one you already use.
/// Return adds what's typed (or the suggestion picked with ↓/↑); it stays open for the next one.
private struct TagAddPopover: View {
    @Environment(WindowState.self) private var state
    @Environment(\.dismiss) private var dismiss
    let itemID: Int64
    @State private var text = ""
    @State private var known: [String] = []
    @State private var picked = -1          // index into suggestions; -1 = the typed text
    @FocusState private var focused: Bool

    private var item: FileItem? { state.itemsByID[itemID] }

    private var suggestions: [String] {
        let have = Set((item?.tags ?? []).map { $0.lowercased() })
        let typed = DatabaseSession.cleanedTag(text)
        return Array(known.filter {
            !have.contains($0.lowercased()) && (typed.isEmpty || $0.localizedCaseInsensitiveContains(typed))
        }.prefix(8))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Add tag", text: $text, prompt: Text("Tag name"))
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(addPicked)
                .onKeyPress(.downArrow) {
                    picked = min(picked + 1, suggestions.count - 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    picked = max(picked - 1, -1)
                    return .handled
                }
            if !suggestions.isEmpty {
                ForEach(Array(suggestions.enumerated()), id: \.element) { index, tag in
                    Button { add(tag) } label: {
                        Label(tag, systemImage: "tag")
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 4)
                                .fill(index == picked ? Color.accentColor.opacity(0.25) : Color.clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            Text("Return adds · ↓ picks a tag · Esc closes")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(10)
        .frame(width: 220)
        .onAppear {
            known = state.session.knownTags()
            focused = true
        }
        .onChange(of: text) { picked = -1 }
    }

    private func addPicked() {
        if picked >= 0, picked < suggestions.count {
            add(suggestions[picked])
            return
        }
        let typed = DatabaseSession.cleanedTag(text)
        guard !typed.isEmpty else {
            dismiss()   // Return in an empty box closes
            return
        }
        // Reuse an existing tag if only the capitals differ.
        add(known.first { $0.caseInsensitiveCompare(typed) == .orderedSame } ?? typed)
    }

    private func add(_ tag: String) {
        guard let item else { return }
        state.applyTags([tag: true], to: [item])
        if !known.contains(tag) { known.append(tag) }
        text = ""
        picked = -1
    }
}

/// One tag under "Tags" in the sidebar. Right-click to rename or delete it on every file;
/// drop files on it to give them the tag.
struct TagSidebarRow: View {
    @Environment(WindowState.self) private var state
    let tag: String
    @State private var renaming = false
    @State private var newName = ""
    @State private var deleting = false
    @State private var dropTargeted = false

    private var count: Int { state.session.smartCounts[.tag(tag)] ?? 0 }
    private var filesText: String { count == 1 ? "1 file" : "\(count) files" }

    var body: some View {
        Label(tag, systemImage: dropTargeted ? "tag.fill" : "tag")
            .lineLimit(1)
            .badge(count)
            .listRowBackground(dropTargeted ? RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(0.25)) : nil)
            .contextMenu {
                Button("Rename Tag…") {
                    newName = tag
                    renaming = true
                }
                Button("Delete Tag…") { deleting = true }
            }
            // Not .dropDestination: rows dragged from the file list would arrive empty
            // (see loadFileURLs in Reading.swift).
            .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { providers in
                loadFileURLs(providers) { urls in _ = state.addTag(tag, toFilesAt: urls) }
            }
            .alert("Rename “\(tag)”", isPresented: $renaming) {
                TextField("New name", text: $newName)
                Button("Rename") { state.renameTag(tag, to: newName) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The new name goes on all \(filesText) with this tag. Finder sees it too.")
            }
            .alert("Delete the tag “\(tag)”?", isPresented: $deleting) {
                Button("Delete Tag", role: .destructive) { state.deleteTag(tag) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("It is taken off all \(filesText). The files themselves stay where they are.")
            }
    }
}

/// Lays its views out left to right, wrapping onto a new line when the row is full.
struct FlowLayout: Layout {
    var spacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let result = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return result.size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(width: bounds.width, subviews: subviews)
        for (index, frame) in result.frames.enumerated() {
            subviews[index].place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                                  proposal: ProposedViewSize(frame.size))
        }
    }

    private func arrange(width maxWidth: CGFloat, subviews: Subviews) -> (frames: [CGRect], size: CGSize) {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            var size = subview.sizeThatFits(.unspecified)
            size.width = min(size.width, maxWidth)
            if x > 0, x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            widest = max(widest, x - spacing)
        }
        // Centre each view vertically in its row.
        var rowStart = 0
        for index in frames.indices where index == frames.count - 1 || frames[index + 1].minX == 0 {
            let row = rowStart...index
            let height = row.map { frames[$0].height }.max() ?? 0
            for i in row { frames[i].origin.y += (height - frames[i].height) / 2 }
            rowStart = index + 1
        }
        return (frames, CGSize(width: widest, height: y + rowHeight))
    }
}
