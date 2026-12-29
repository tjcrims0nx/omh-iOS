import SwiftUI

@MainActor
struct WorkspaceHistory: View {
    @ObservedObject var model: NativeChatModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var full = false

    private var canOpen: Bool {
        model.messages.isEmpty && model.attachments.isEmpty && model.draft.isEmpty
            && !model.readingAttachments && !model.busy
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Keep up to 12 text chats until you switch providers or disconnect. The oldest unpinned chat makes room for a new one.").font(.footnote)
                    if !model.messages.isEmpty {
                        if model.messages.contains(where: { !$0.attachments.isEmpty }) {
                            Text("Chats with files stay out of history.")
                        } else {
                            Button("Keep current chat") { full = !model.shelf.keep(model.messages) }
                                .disabled(model.busy || model.readingAttachments)
                        }
                    }
                    if full { Text("Unpin a chat to make room.") }
                    if !canOpen { Text("Start a new chat before opening a saved one.").font(.footnote) }
                }
                Section("This session") {
                    let matches = model.shelf.matching(query)
                    if matches.isEmpty { Text(query.isEmpty ? "No saved chats" : "No matching chats") }
                    ForEach(matches) { chat in
                        HStack {
                            Button {
                                if model.resumeChat(chat.id) { dismiss() }
                            } label: {
                                Text(verbatim: chat.title).lineLimit(2)
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            }.disabled(!canOpen)
                            Button {
                                model.shelf.togglePin(chat.id)
                                full = false
                            } label: {
                                Image(systemName: chat.pinned ? "pin.fill" : "pin").frame(width: 44, height: 44)
                            }.accessibilityLabel(chat.pinned ? "Unpin chat" : "Pin chat")
                        }
                        .buttonStyle(.borderless)
                        .swipeActions {
                            Button("Remove", role: .destructive) { model.shelf.remove(chat.id); full = false }
                        }
                    }
                }
            }
            .navigationTitle("Chat history")
            .searchable(text: $query, prompt: "Search saved messages")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
