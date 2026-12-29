import Foundation

// The ordering never contributes new IDs to the verified provider catalog.
struct ModelOrder {
    struct Item: Hashable {
        let provider: String
        let model: String
    }
    private(set) var favorites: Set<Item> = []
    private(set) var recent: [Item] = []

    mutating func toggle(_ item: Item) {
        if !favorites.insert(item).inserted { favorites.remove(item) }
    }

    mutating func selected(_ item: Item) {
        recent.removeAll { $0 == item }
        recent.insert(item, at: 0)
        recent = Array(recent.prefix(5))
    }

    func ordered<T>(_ rows: [T], item: (T) -> Item) -> [T] {
        func rank(_ id: Item) -> Int {
            favorites.contains(id) ? 0 : 1 + (recent.firstIndex(of: id) ?? recent.count)
        }
        return rows.sorted { rank(item($0)) < rank(item($1)) }
    }

    mutating func forgetPersonal() {
        recent.removeAll { $0.provider == NativeChatProvider.personalID }
        favorites = favorites.filter { $0.provider != NativeChatProvider.personalID }
    }
}

// Explicitly kept text chats only. Never retain files or drafts.
struct ChatShelf {
    struct Chat: Identifiable {
        let id: UUID
        let messages: [NativeChatMessage]
        var pinned: Bool
        var title: String { String((messages.first?.text ?? "Conversation").prefix(88)) }
    }
    private(set) var chats: [Chat] = []
    private(set) var current = UUID()

    mutating func start() { current = UUID() }

    mutating func keep(_ messages: [NativeChatMessage]) -> Bool {
        guard !messages.isEmpty, messages.allSatisfy({ $0.attachments.isEmpty }),
              messages.count <= 64 else { return false }
        let pinned = chats.first(where: { $0.id == current })?.pinned ?? false
        chats.removeAll { $0.id == current }
        if chats.count >= 12 {
            guard let index = chats.lastIndex(where: { !$0.pinned }) else { return false }
            chats.remove(at: index)
        }
        chats.insert(Chat(id: current, messages: messages, pinned: pinned), at: 0)
        return true
    }

    func matching(_ query: String) -> [Chat] {
        let phrase = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return chats.filter { chat in
            phrase.isEmpty || chat.messages.contains { $0.text.localizedCaseInsensitiveContains(phrase) }
        }.sorted { $0.pinned && !$1.pinned }
    }

    mutating func open(_ id: UUID) -> [NativeChatMessage]? {
        guard let chat = chats.first(where: { $0.id == id }) else { return nil }
        current = id
        return chat.messages
    }

    mutating func togglePin(_ id: UUID) {
        if let index = chats.firstIndex(where: { $0.id == id }) { chats[index].pinned.toggle() }
    }

    mutating func remove(_ id: UUID) { chats.removeAll { $0.id == id } }

    static func editable(_ message: NativeChatMessage, draft: String) -> String? {
        guard message.role == .user, !message.text.isEmpty, draft.isEmpty else { return nil }
        return message.text
    }
}

// Only allowlisted identifiers and closed-set outcomes enter the activity log.
struct BridgeActivity {
    enum Event: String {
        case connected = "Connected", denied = "Denied", approved = "Approved once"
        case completed = "Completed", cancelled = "Cancelled", failed = "Failed"
    }
    static let allowed: Set<String> = ["omjb_status","omjb_list_runs","omjb_run_summary","omjb_pending_reviews","omjb_compare_runs"]
    struct Entry: Identifiable {
        let id = UUID()
        let time = Date()
        let event: Event
        let tool: String?
    }
    private(set) var entries: [Entry] = []
    mutating func record(_ event: Event, tool: String? = nil) {
        entries.insert(Entry(event: event, tool: tool.flatMap { Self.allowed.contains($0) ? $0 : nil }), at: 0)
        entries = Array(entries.prefix(30))
    }
}
