import SwiftUI
import UIKit

/// The task markdown, with the desktop editor's list keys.
struct TaskMarkdownTextView: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView()
        let pointSize = UIFont.preferredFont(forTextStyle: .body).pointSize
        let font = UIFont.monospacedSystemFont(ofSize: pointSize, weight: .regular)
        textView.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: font)
        textView.adjustsFontForContentSizeCategory = true
        textView.backgroundColor = .clear
        textView.isScrollEnabled = true
        textView.smartDashesType = .no
        textView.smartQuotesType = .no
        textView.smartInsertDeleteType = .no
        textView.text = text
        textView.delegate = context.coordinator
        Task { @MainActor in
            textView.becomeFirstResponder()
            textView.selectedRange = NSRange(location: (textView.text as NSString).length, length: 0)
        }
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.text = $text
        if textView.text != text {
            textView.text = text
        }
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        private var isReplacing = false

        init(text: Binding<String>) {
            self.text = text
        }

        func textViewDidChange(_ textView: UITextView) {
            if text.wrappedValue != textView.text {
                text.wrappedValue = textView.text
            }
        }

        func textView(
            _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText replacement: String
        ) -> Bool {
            guard !isReplacing,
                let key = HerdrAppTaskMarkdown.listKey(typing: replacement, over: range, in: textView.text ?? ""),
                let start = textView.position(from: textView.beginningOfDocument, offset: key.range.location),
                let end = textView.position(from: start, offset: key.range.length),
                let replaced = textView.textRange(from: start, to: end)
            else { return true }
            // Replacing through UITextInput keeps undo working.
            isReplacing = true
            textView.replace(replaced, withText: key.text)
            isReplacing = false
            textViewDidChange(textView)
            return false
        }
    }
}

/// A task's markdown, saved through `save`; a save that was not applied keeps the sheet open.
struct SpacesTaskEditorSheet: View {
    let title: String
    let save: @MainActor (String) async -> HerdrAppSharedStore.SubmitOutcome

    private let original: String
    @State private var text: String
    @State private var isSaving = false
    @State private var notApplied: String?
    @Environment(\.dismiss) private var dismiss

    init(
        title: String, text: String, save: @escaping @MainActor (String) async -> HerdrAppSharedStore.SubmitOutcome
    ) {
        self.title = title
        self.save = save
        original = text
        _text = State(initialValue: text)
    }

    var body: some View {
        let blocks = HerdrAppTaskMarkdown.blocks(in: text)
        let ignored = blocks.flatMap { $0?.ignored ?? [] }
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TaskMarkdownTextView(text: $text)
                if !ignored.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("These lines are not saved:", comment: "Under the task editor: the lines that follow are not part of any task and are dropped on save.")
                        ForEach(Array(ignored.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line)
                                .font(.footnote.monospaced())
                        }
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
                if let notApplied {
                    Text(verbatim: notApplied)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding()
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") {
                            isSaving = true
                            Task {
                                let outcome = await save(text)
                                isSaving = false
                                if let message = outcome.notApplied {
                                    notApplied = message
                                } else {
                                    dismiss()
                                }
                            }
                        }
                        .disabled(!blocks.contains { $0 != nil })
                    }
                }
            }
        }
        .interactiveDismissDisabled(text != original)
    }
}

/// The open spaces, pinned first, then each machine's.
struct SpacesSpacePicker: View {
    let model: SpacesTabModel
    let pick: (SpacesTabModel.Space) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if !model.pinned.isEmpty {
                    Section("Pinned") { rows(model.pinned) }
                }
                ForEach(Array(model.groups.enumerated()), id: \.offset) { _, group in
                    Section {
                        rows(group.spaces)
                    } header: {
                        if let title = group.title {
                            Text(verbatim: title)
                        }
                    }
                }
            }
            .navigationTitle(Text("Choose a Space", comment: "Title of the sheet that picks a space to link a task to."))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func rows(_ spaces: [SpacesTabModel.Space]) -> some View {
        ForEach(spaces) { space in
            Button {
                pick(space)
                dismiss()
            } label: {
                HStack(spacing: 10) {
                    Tile(tile: space.tile)
                    Text(verbatim: space.row.name)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }
}

/// A space's panes, by tab.
struct SpacesPanePicker: View {
    let space: SpacesTabModel.Space
    let pick: (SpacesTabModel.Pane) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(space.tabs) { tab in
                    Section {
                        ForEach(tab.panes) { pane in
                            Button {
                                pick(pane)
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: pane.terminal.displayTitle)
                                    Text(verbatim: pane.terminal.displayCwd)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    } header: {
                        Text(verbatim: tab.title)
                    }
                }
            }
            .navigationTitle(Text("Choose a Pane", comment: "Title of the sheet that picks a pane for a task's link."))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

extension HerdrAppSharedStore.SubmitOutcome {
    /// Why a task change was not applied; nil once it was applied or waits on the device.
    var notApplied: String? {
        switch self {
        case .applied, .queued:
            nil
        case .conflict:
            String(localized: "The Herdr desktop app did not apply this change, because its tasks, pins or tiles changed first. Try again.")
        case .failed:
            String(localized: "The change could not be sent to the Herdr desktop app. Try again.")
        }
    }
}

extension View {
    func taskChangeNotice(_ notice: Binding<String?>) -> some View {
        alert(
            Text("Not Applied", comment: "Title of the alert telling that a task change made in the Spaces tab was not applied."),
            isPresented: Binding(get: { notice.wrappedValue != nil }, set: { if !$0 { notice.wrappedValue = nil } }),
            presenting: notice.wrappedValue
        ) { _ in
            Button("OK") {}
        } message: { message in
            Text(verbatim: message)
        }
    }
}
