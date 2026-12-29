import SwiftUI
import UIKit

/// Typing changes only the text. A deliberate model replacement (suggestion,
/// discard, send, provider reset) starts a new editing generation, even when
/// its text happens to equal an older draft.
struct NativeComposerDraft {
    var text: String = ""
    private(set) var generation: UInt64 = 0

    mutating func replace(with value: String) {
        generation += 1
        text = value
    }
}

/// Owns the real editable surface, not a duplicate text buffer. A Send action
/// synchronously resolves the native input method before reading the text.
@MainActor
final class NativeComposerInput: ObservableObject {
    private weak var editor: UITextView?
    private var editing = false
    private var displayedGeneration: UInt64?
    private var applyingModelChange = false

    func attach(_ view: UITextView) {
        editor = view
        displayedGeneration = nil
        editing = view.isFirstResponder
    }

    func detach(_ view: UITextView) {
        guard owns(view) else { return }
        editing = false
        editor = nil
    }

    func owns(_ view: UITextView) -> Bool { editor === view }

    func beganEditing(_ view: UITextView) {
        guard owns(view) else { return }
        editing = true
    }

    func acceptsChanges(from view: UITextView, generation: UInt64) -> Bool {
        owns(view) && editing && view.isFirstResponder && !applyingModelChange && displayedGeneration == generation
    }

    func endedEditing(_ view: UITextView, generation: UInt64) -> Bool {
        guard owns(view), editing else { return false }
        editing = false
        return !applyingModelChange && displayedGeneration == generation
    }

    func finishEditing(fallback: NativeComposerDraft) -> String {
        synchronize(to: fallback)
        guard let editor, editing || editor.isFirstResponder else {
            // A suggestion or clear may already have updated the model even
            // if a nonediting UIKit view has not repainted yet.
            return fallback.text
        }
        // Stop forwarding editing callbacks *before* unmark/resign. Read the
        // final visible text from UIKit once both synchronous actions finish.
        editing = false
        if editor.markedTextRange != nil { editor.unmarkText() }
        if editor.isFirstResponder { editor.resignFirstResponder() }
        return editor.text ?? ""
    }

    func synchronize(to draft: NativeComposerDraft) {
        guard let editor, displayedGeneration.map({ draft.generation >= $0 }) ?? true else { return }
        let replacement = displayedGeneration != draft.generation
        displayedGeneration = draft.generation
        // SwiftUI may redraw between a UIKit edit and its delegate publication.
        // A redraw is not an instruction to replace active text, selection, or IME.
        guard replacement || (!editing && !editor.isFirstResponder && editor.markedTextRange == nil) else { return }
        applyingModelChange = true
        defer { applyingModelChange = false }
        if replacement && editor.markedTextRange != nil { editor.unmarkText() }
        guard !(editor.text ?? "").utf8.elementsEqual(draft.text.utf8) else { return }
        editor.text = draft.text
        editor.selectedRange = NSRange(location: draft.text.utf16.count, length: 0)
    }
}

@MainActor
struct NativeComposerEditor: UIViewRepresentable {
    @Binding var draft: NativeComposerDraft
    @Binding var focused: Bool
    let input: NativeComposerInput

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let editor = UITextView()
        editor.accessibilityIdentifier = "native-chat-composer"
        editor.accessibilityLabel = "Message composer"
        editor.backgroundColor = .clear
        editor.textColor = UIColor(NativeChatPalette.primary)
        editor.tintColor = UIColor(NativeChatPalette.accent)
        editor.font = .preferredFont(forTextStyle: .body)
        editor.adjustsFontForContentSizeCategory = true
        editor.contentInsetAdjustmentBehavior = .never
        editor.textContainerInset = UIEdgeInsets(top: 8, left: 0, bottom: 8, right: 0)
        editor.textContainer.lineFragmentPadding = 5
        editor.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        editor.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        input.attach(editor)
        input.synchronize(to: draft)
        editor.delegate = context.coordinator
        return editor
    }

    func updateUIView(_ editor: UITextView, context: Context) {
        context.coordinator.parent = self
        input.synchronize(to: draft)
    }

    static func dismantleUIView(_ editor: UITextView, coordinator: Coordinator) {
        editor.delegate = nil
        coordinator.parent.input.detach(editor)
    }

    @MainActor
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: NativeComposerEditor
        init(_ parent: NativeComposerEditor) { self.parent = parent }

        func textViewDidBeginEditing(_ editor: UITextView) {
            guard parent.input.owns(editor) else { return }
            parent.input.beganEditing(editor)
            parent.focused = true
        }

        func textViewDidChange(_ editor: UITextView) {
            guard parent.input.acceptsChanges(from: editor, generation: parent.draft.generation) else { return }
            parent.draft.text = editor.text ?? ""
        }

        func textViewDidEndEditing(_ editor: UITextView) {
            guard parent.input.owns(editor) else { return }
            if parent.input.endedEditing(editor, generation: parent.draft.generation) { parent.draft.text = editor.text ?? "" }
            parent.focused = false
        }
    }
}
