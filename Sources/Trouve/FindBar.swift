import SwiftUI

/// What the find bar needs from the PDF finder (PDFFind.swift) or the text finder (TextPreview.swift).
@MainActor
protocol PreviewFind: ObservableObject {
    var findText: String { get set }
    var searchTerms: [String] { get }
    var terms: [String] { get }
    var matchCount: Int { get }
    var currentIndex: Int? { get }
    var isFinding: Bool { get }
    var canStep: Bool { get }
    func next()
    func previous()
}

/// The bar above a PDF or text preview: a find box, "3 of 17", and ‹ › buttons.
/// `leading` goes before the find box (the Preview | Text switch).
struct FindBar<Find: PreviewFind, Leading: View>: View {
    @ObservedObject var find: Find
    /// What's being searched, for the box's placeholder: "PDF" or "Text".
    let noun: String
    /// Changes when the box should take the keyboard.
    var focusRequest = 0
    /// Told when the keyboard enters or leaves the box.
    var focusChanged: (Bool) -> Void = { _ in }
    @ViewBuilder var leading: Leading
    @FocusState private var boxFocused: Bool

    var body: some View {
        bar
            .onChange(of: focusRequest) { boxFocused = true }
            .onChange(of: boxFocused) { focusChanged(boxFocused) }
            .onDisappear { focusChanged(false) }
    }

    private var bar: some View {
        HStack(spacing: 6) {
            leading
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find in \(noun)", text: $find.findText,
                          prompt: Text(find.searchTerms.isEmpty ? "Find in \(noun)" : "Find in \(noun) (showing search words)"))
                    .textFieldStyle(.plain)
                    .focused($boxFocused)
                    .onSubmit {
                        // Return: next match; ⇧Return: previous
                        if NSEvent.modifierFlags.contains(.shift) { find.previous() } else { find.next() }
                        boxFocused = true
                    }
                    .onExitCommand { find.findText = "" }
                if !find.findText.isEmpty {
                    Button { find.findText = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Go back to the words of the main search")
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.3)))

            Group {
                if find.isFinding && find.matchCount == 0 {
                    ProgressView().controlSize(.small)
                } else if !find.terms.isEmpty {
                    Text(countText)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .monospacedDigit()
            .fixedSize()

            ControlGroup {
                Button { find.previous() } label: { Image(systemName: "chevron.left") }
                    .help("Previous match (⇧⌘G)")
                Button { find.next() } label: { Image(systemName: "chevron.right") }
                    .help("Next match (⌘G)")
            }
            .controlSize(.small)
            .frame(width: 56)
            .disabled(!find.canStep)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.bar)
    }

    private var countText: String {
        if find.matchCount == 0 { return "No matches" }
        let total = find.matchCount.formatted() + (find.isFinding ? "+" : "")
        if let index = find.currentIndex { return "\(index + 1) of \(total)" }
        return "\(total) matches"
    }
}

extension FindBar where Leading == EmptyView {
    init(find: Find, noun: String, focusRequest: Int = 0, focusChanged: @escaping (Bool) -> Void = { _ in }) {
        self.init(find: find, noun: noun, focusRequest: focusRequest, focusChanged: focusChanged) { EmptyView() }
    }
}
