import SwiftUI
import UIKit

/// Owns the real editable surface, not a duplicate text buffer. A Send action
/// synchronously resolves the native input method before reading the text.
@MainActor
final class NativeComposerInput: ObservableObject {
    private weak var editor: UITextView?
    private var editing = false

    func attach(_ view: UITextView) {
        editor = view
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

    func acceptsChanges(from view: UITextView) -> Bool {
        owns(view) && editing && view.isFirstResponder
    }

    func endedEditing(_ view: UITextView) -> Bool {
        guard owns(view), editing else { return false }
        editing = false
        return true
    }

    func finishEditing(fallback: String) -> String {
        guard let editor, editing || editor.isFirstResponder else {
            // A suggestion or clear may already have updated the model even
            // if a nonediting UIKit view has not repainted yet.
            return fallback
        }
        // Stop forwarding editing callbacks *before* unmark/resign. Read the
        // final visible text from UIKit once both synchronous actions finish.
        editing = false
        if editor.markedTextRange != nil { editor.unmarkText() }
        if editor.isFirstResponder { editor.resignFirstResponder() }
        return editor.text ?? ""
    }

    func synchronize(to draft: String) {
        guard let editor, editor.markedTextRange == nil, editor.text != draft else { return }
        editor.text = draft
        editor.selectedRange = NSRange(location: draft.utf16.count, length: 0)
    }
}

@MainActor
struct NativeComposerEditor: UIViewRepresentable {
    @Binding var draft: String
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
            guard parent.input.acceptsChanges(from: editor) else { return }
            parent.draft = editor.text ?? ""
        }

        func textViewDidEndEditing(_ editor: UITextView) {
            guard parent.input.owns(editor) else { return }
            if parent.input.endedEditing(editor) { parent.draft = editor.text ?? "" }
            parent.focused = false
        }
    }
}
