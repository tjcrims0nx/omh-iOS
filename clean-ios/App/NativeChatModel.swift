import Darwin
import Foundation
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class NativeChatModel: ObservableObject {
    @Published var shelf = ChatShelf()
    @Published var order = ModelOrder()
    @Published var composerDraft = NativeComposerDraft()
    var draft: String { composerDraft.text }
    @Published var providerID = "" {
        didSet {
            guard providerID != oldValue else { return }
            // A transcript and its attachments must never silently move to a
            // different provider, especially when changing to a user endpoint.
            cancelReply()
            cancelImport()
            shelf = ChatShelf()
            status = nil
            messages = []
            attachments = []
            composerDraft.replace(with: "")
        }
    }
    @Published private(set) var messages: [NativeChatMessage] = []
    @Published private(set) var providers: [NativeChatProvider] = []
    @Published private(set) var attachments: [NativeChatAttachment] = []
    @Published private(set) var busy = false
    @Published private(set) var waiting = false
    @Published private(set) var readingAttachments = false
    @Published private(set) var status: String?

    private let client: NativeRuntimeChatClient
    private var disconnected = false
    private var catalogTask: Task<Bool, Never>?
    private var catalogID: UUID?
    private var replyTask: Task<Void, Never>?
    private var replyID: UUID?
    private var assistantID: UUID?
    private var attachmentTask: Task<Void, Never>?
    private var attachmentID: UUID?
    private var catalogAccount: PersonalProvider?

    init(runtimeURL: URL, runtimeToken: String) {
        client = NativeRuntimeChatClient(runtimeURL: runtimeURL, runtimeToken: runtimeToken)
    }

    deinit {
        catalogTask?.cancel()
        replyTask?.cancel()
        attachmentTask?.cancel()
        client.invalidate()
    }

    private var selected: NativeChatProvider? {
        providers.first { $0.id == providerID && $0.available }
    }

    var attachmentTypes: [UTType] {
        guard !disconnected, let provider = selected, provider.id != NativeChatProvider.personalID else { return [] }
        var types: [UTType] = [.plainText, .text, .sourceCode, .commaSeparatedText, .json, .xml]
        if provider.supportsRichAttachments {
            types += [.png, .jpeg, .gif, .pdf]
            if let webp = UTType("org.webmproject.webp") { types.append(webp) }
        }
        return types
    }

    func refreshProviders() {
        _ = startCatalog()
    }

    func reloadProviders() async -> Bool {
        guard let pending = startCatalog() else { return false }
        return await withTaskCancellationHandler(operation: { await pending.value }, onCancel: { pending.cancel() })
    }

    private func startCatalog() -> Task<Bool, Never>? {
        guard !disconnected else { return nil }
        catalogTask?.cancel()
        let ticket = UUID()
        catalogID = ticket
        let request = client
        let task = Task { @MainActor [weak self] in
            defer { self?.finishCatalog(ticket) }
            do {
                var providers = try await request.providers()
                try Task.checkCancellation()
                guard let self, self.catalogID == ticket, !self.disconnected else { return false }
                let personal = PersonalProvider.stored()
                if self.catalogAccount != personal {
                    self.order.forgetPersonal()
                    if self.providerID == NativeChatProvider.personalID { self.providerID = "" }
                }
                self.catalogAccount = personal
                if let personal {
                    providers.append(NativeChatProvider(id: NativeChatProvider.personalID, label: ProviderModelListing.resolve(personal.endpoint.absoluteString)?.label ?? "Custom API",
                                                        model: personal.model, available: !personal.model.isEmpty))
                }
                self.providers = providers
                if !providers.contains(where: { $0.id == self.providerID && $0.available }) { self.providerID = "" }
                if self.selected != nil {
                    self.status = nil
                } else if personal?.model.isEmpty == true {
                    self.status = "Choose a model beside + to start chatting."
                } else {
                    self.status = providers.contains(where: \.available) ? "Connected. Choose a model provider."
                        : "Connected. No model is configured. Add a custom API or configure a provider on your runtime."
                }
                return true
            } catch {
                guard !Task.isCancelled, let self, self.catalogID == ticket, !self.disconnected else { return false }
                self.providers = []
                self.catalogAccount = nil
                self.order.forgetPersonal()
                self.status = Self.describe(error, fallback: "Could not reach the trusted HTTPS runtime.")
                return false
            }
        }
        catalogTask = task
        return task
    }

    private func finishCatalog(_ ticket: UUID) {
        guard catalogID == ticket else { return }
        catalogID = nil
        catalogTask = nil
    }

    // Recheck the exact Keychain record after discovery and any switch confirmation.
    func selectPersonal(_ account: PersonalProvider, modelID: String) {
        guard !busy, !readingAttachments, !disconnected else { return }
        if providerID == NativeChatProvider.personalID && catalogAccount != account {
            providerSettingsDidChange()
            status = "Provider changed. Choose your model again."
            return
        }
        guard PersonalProvider.stored() == account,
              let next = PersonalProvider.parse(account.endpoint.absoluteString, model: modelID, bearer: account.bearer),
              next.save() else {
            status = "Provider changed or could not be saved. Reopen the model picker."
            return
        }
        // A model change on the same account keeps its draft and conversation.
        catalogID = nil
        catalogTask?.cancel()
        catalogTask = nil
        catalogAccount = next
        providers.removeAll { $0.id == NativeChatProvider.personalID }
        let name = ProviderModelListing.resolve(next.endpoint.absoluteString)?.label ?? "Custom API"
        providers.append(NativeChatProvider(id: NativeChatProvider.personalID, label: name, model: modelID, available: true))
        providerID = NativeChatProvider.personalID
        order.selected(.init(provider: providerID, model: modelID))
        status = nil
    }

    func providerSettingsDidChange() {
        if catalogAccount == PersonalProvider.stored(), catalogAccount != nil { return }
        if providerID == NativeChatProvider.personalID { providerID = "" }
        catalogAccount = nil
        order.forgetPersonal()
        providers.removeAll { $0.id == NativeChatProvider.personalID }
        refreshProviders()
    }

    func disconnect() {
        guard !disconnected else { return }
        disconnected = true
        catalogID = nil
        catalogTask?.cancel()
        catalogTask = nil
        cancelReply()
        cancelImport()
        client.invalidate()
        catalogAccount = nil
        order.forgetPersonal()
        providerID = ""
        providers = []
        messages = []
        attachments = []
        composerDraft.replace(with: "")
        status = "Disconnected."
    }

    func send() {
        guard !disconnected, !busy, !readingAttachments, let provider = selected else { return }
        let submittedText = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !submittedText.isEmpty || !attachments.isEmpty else { return }
        let request = client
        let personal: PersonalProvider?
        if provider.id == NativeChatProvider.personalID {
            guard !provider.model.isEmpty, let configuration = PersonalProvider.stored(), catalogAccount == configuration,
                  provider.model == configuration.model else {
                providerSettingsDidChange()
                status = "The custom provider changed. Select it again before sending."
                return
            }
            personal = configuration
        } else {
            personal = nil
        }
        let question = NativeChatMessage(role: .user, text: submittedText, attachments: attachments)
        let encoded: (Data, Bool)
        do {
            encoded = try NativeChatWire.body(for: provider, history: messages + [question])
        } catch {
            status = Self.describe(error, fallback: "Could not prepare this message.")
            return
        }

        let (body, includesFiles) = encoded
        let ticket = UUID()
        let reply = NativeChatMessage(role: .assistant, text: "", incomplete: true)
        messages += [question, reply]
        // Bound process-only conversation memory separately from the wire window.
        if messages.count > 64 { messages.removeFirst(messages.count - 64) }
        trimAttachmentHistory()
        attachments = []
        composerDraft.replace(with: "")
        busy = true
        waiting = true
        status = nil
        replyID = ticket
        assistantID = reply.id
        replyTask = Task { @MainActor [weak self] in
            do {
                if let personal {
                    let text = try await request.sendCustom(body: body, provider: personal)
                    try Task.checkCancellation()
                    self?.append(text, to: reply.id, in: ticket)
                } else {
                    try await request.streamRuntime(body: body, attachments: includesFiles) { [weak self] delta in
                        self?.append(delta, to: reply.id, in: ticket)
                    }
                }
                try Task.checkCancellation()
                self?.finishReply(ticket, problem: nil)
            } catch {
                guard !Task.isCancelled else { return }
                self?.finishReply(ticket, problem: Self.describe(error, fallback: "Could not complete the HTTPS reply."))
            }
        }
    }

    private func trimAttachmentHistory() {
        // The last request is already encoded. Older raw file bytes never persist
        // without bound; retain at most the runtime's aggregate attachment budget.
        var remaining = NativeChatWire.attachmentBudget
        var fileCount = NativeChatWire.maxFiles
        for index in messages.indices.reversed() {
            let message = messages[index]
            let bytes = message.attachments.reduce(0) { $0 + $1.size }
            if bytes <= remaining, message.attachments.count <= fileCount {
                remaining -= bytes
                fileCount -= message.attachments.count
            } else {
                let names = message.attachments.map(\.name).joined(separator: ", ")
                let note = "[Older attachments omitted: " + names + "]"
                messages[index] = NativeChatMessage(id: message.id, role: message.role,
                    text: message.text.isEmpty ? note : message.text, incomplete: message.incomplete)
            }
        }
    }

    private func append(_ delta: String, to id: UUID, in ticket: UUID) {
        guard replyID == ticket, let index = messages.firstIndex(where: { $0.id == id }) else { return }
        messages[index].text += delta
        waiting = false
    }

    private func finishReply(_ ticket: UUID, problem: String?) {
        guard replyID == ticket else { return }
        if let id = assistantID, let index = messages.firstIndex(where: { $0.id == id }) {
            if messages[index].text.isEmpty { messages.remove(at: index) }
            else { messages[index].incomplete = problem != nil }
        }
        replyID = nil
        assistantID = nil
        replyTask = nil
        busy = false
        waiting = false
        status = problem
    }

    private func cancelReply() {
        guard let ticket = replyID else { return }
        replyTask?.cancel()
        finishReply(ticket, problem: "Reply stopped.")
    }

    func stop() { cancelReply() }

    func resumeChat(_ id: UUID) -> Bool {
        guard !busy, !readingAttachments, !disconnected, selected != nil,
              draft.isEmpty, messages.isEmpty, attachments.isEmpty,
              let saved = shelf.open(id) else { return false }
        messages = saved
        status = nil
        return true
    }

    func newChat() {
        shelf.start()
        cancelReply()
        cancelImport()
        composerDraft.replace(with: "")
        messages = []
        attachments = []
        status = nil
    }

    func removeAttachment(_ id: UUID) {
        guard !busy, !readingAttachments else { return }
        attachments.removeAll { $0.id == id }
    }

    func addAttachments(_ urls: [URL]) {
        guard !disconnected, !busy, !readingAttachments, let provider = selected, !attachmentTypes.isEmpty, !urls.isEmpty else { return }
        guard urls.count + attachments.count <= NativeChatWire.maxFiles else {
            status = "Choose up to eight files."
            return
        }
        let budget = NativeChatWire.attachmentBudget - attachments.reduce(0) { $0 + $1.size }
        let ticket = UUID()
        let supportsRichAttachments = provider.supportsRichAttachments
        attachmentID = ticket
        readingAttachments = true
        status = nil
        let worker = Task.detached(priority: .userInitiated) {
            try NativeAttachmentReader.read(urls, budget: budget, supportsRichAttachments: supportsRichAttachments)
        }
        attachmentTask = Task { @MainActor [weak self] in
            defer { self?.finishImport(ticket) }
            do {
                let added = try await withTaskCancellationHandler(operation: { try await worker.value },
                                                                 onCancel: { worker.cancel() })
                try Task.checkCancellation()
                guard let self, self.attachmentID == ticket else { return }
                self.attachments.append(contentsOf: added)
            } catch {
                guard !Task.isCancelled, let self, self.attachmentID == ticket else { return }
                self.status = Self.describe(error, fallback: "Could not safely read the selected file.")
            }
        }
    }

    private func finishImport(_ ticket: UUID) {
        guard attachmentID == ticket else { return }
        attachmentID = nil
        attachmentTask = nil
        readingAttachments = false
    }

    private func cancelImport() {
        attachmentID = nil
        attachmentTask?.cancel()
        attachmentTask = nil
        readingAttachments = false
    }

    private static func describe(_ error: Error, fallback: String) -> String {
        // Do not interpolate arbitrary service bodies, URLs, or credential-bearing errors.
        if let failure = error as? NativeChatFailure { return failure.localizedDescription }
        if (error as? URLError)?.code == .timedOut { return "The HTTPS request timed out." }
        return fallback
    }
}

private enum NativeAttachmentReader {
    private static let textExtensions: Set<String> = [
        "txt","md","markdown","csv","tsv","json","jsonl","yaml","yml","toml","xml","html","htm","css","log","ini",
        "sql","sh","py","rb","go","rs","java","kt","swift","js","jsx","mjs","cjs","ts","tsx","mts","cts","c","cpp","h","hpp","r","ipynb"
    ]

    static func read(_ urls: [URL], budget: Int, supportsRichAttachments: Bool) throws -> [NativeChatAttachment] {
        var remaining = budget
        return try urls.map { url in
            try Task.checkCancellation()
            let file = try readOne(url, budget: remaining)
            if !supportsRichAttachments {
                if file.type == "application/pdf" { throw NativeChatFailure.unsupportedPDF }
                if file.type.hasPrefix("image/") { throw NativeChatFailure.unsupportedImage }
            }
            remaining -= file.size
            return file
        }
    }

    private static func readOne(_ url: URL, budget: Int) throws -> NativeChatAttachment {
        guard url.isFileURL, budget > 0 else { throw NativeChatFailure.badAttachment }
        let securityScope = url.startAccessingSecurityScopedResource()
        defer { if securityScope { url.stopAccessingSecurityScopedResource() } }
        let descriptor = url.withUnsafeFileSystemRepresentation { name in
            guard let name else { return Int32(-1) }
            return Darwin.open(name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        }
        guard descriptor >= 0 else { throw NativeChatFailure.badAttachment }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat()
        guard fstat(descriptor, &before) == 0, before.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG),
              before.st_size > 0, before.st_size <= Int64(budget) else {
            throw NativeChatFailure.badAttachment
        }
        var contents = Data()
        while let chunk = try handle.read(upToCount: min(65_536, budget + 1 - contents.count)), !chunk.isEmpty {
            try Task.checkCancellation()
            contents.append(chunk)
            guard contents.count <= budget else { throw NativeChatFailure.oversized }
        }
        var after = stat()
        guard fstat(descriptor, &after) == 0, before.st_size == after.st_size, Int64(contents.count) == after.st_size,
              before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
              before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec else {
            throw NativeChatFailure.badAttachment
        }
        let ext = url.pathExtension.lowercased()
        let isText = textExtensions.contains(ext) || UTType(filenameExtension: ext)?.conforms(to: .plainText) == true
        let type = try NativeChatWire.attachmentType(name: url.lastPathComponent, data: contents, isTextFile: isText)
        return NativeChatAttachment(name: url.lastPathComponent, type: type, contents: contents)
    }
}
