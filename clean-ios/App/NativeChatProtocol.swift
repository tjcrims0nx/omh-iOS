import Foundation

enum NativeChatRole: String, Codable, Sendable { case user, assistant }

struct NativeChatMessage: Identifiable, Sendable {
    let id: UUID
    let role: NativeChatRole
    var text: String
    var incomplete: Bool
    let attachments: [NativeChatAttachment]

    init(id: UUID = UUID(), role: NativeChatRole, text: String, incomplete: Bool = false,
         attachments: [NativeChatAttachment] = []) {
        self.id = id
        self.role = role
        self.text = text
        self.incomplete = incomplete
        self.attachments = attachments
    }
}

struct NativeChatProvider: Codable, Identifiable, Sendable {
    let id: String
    let label: String
    let model: String
    let available: Bool

    static let personalID = "ios-personal"
    var supportsRichAttachments: Bool { ["openai", "anthropic", "gemini"].contains(id) }
    var supportsPDF: Bool { supportsRichAttachments }
}

struct NativeChatAttachment: Identifiable, Sendable {
    let id: UUID
    let name: String
    let type: String
    let contents: Data
    var size: Int { contents.count }

    init(id: UUID = UUID(), name: String, type: String, contents: Data) {
        self.id = id
        self.name = name
        self.type = type
        self.contents = contents
    }
}

enum NativeChatFailure: LocalizedError, Sendable {
    case invalidRuntime, unauthorized, runtimeHTTP(Int), providerHTTP(Int), malformed, interrupted, deadline
    case badRequest, oversized, badAttachment, unsupportedPDF, unsupportedImage, textOnly

    var errorDescription: String? {
        switch self {
        case .invalidRuntime: return "Enter a trusted root HTTPS runtime URL and access token."
        case .unauthorized: return "The runtime rejected this connection. Check its URL and access token."
        case .runtimeHTTP(let code): return "The runtime could not complete the request (HTTP \(code))."
        case .providerHTTP(let code): return "The custom HTTPS endpoint rejected the request (HTTP \(code))."
        case .malformed: return "The runtime returned an invalid response."
        case .interrupted: return "The reply ended before completion."
        case .deadline: return "The provider response timed out."
        case .badRequest: return "Enter a message or add a supported attachment."
        case .oversized: return "The message, attached files or reply exceeds the supported size."
        case .badAttachment: return "Choose a nonempty UTF-8 text, supported image or eligible PDF file."
        case .unsupportedPDF: return "Choose a PDF-capable runtime provider, or remove the PDF."
        case .unsupportedImage: return "Choose an image-capable runtime provider, or remove the image."
        case .textOnly: return "The custom HTTPS endpoint supports text only. Remove attachments first."
        }
    }
}

enum NativeChatWire {
    static let maxFiles = 8
    static let attachmentBudget = 8_388_608
    static let textFileLimit = 262_144
    static let attachmentRequestLimit = 11_220_000
    static let plainRequestLimit = 22_000
    static let maxMessageLength = 8_000
    static let maxReplyLength = 20_000

    private struct File: Encodable {
        let name: String
        let type: String
        let data: String
    }
    private struct Message: Encodable {
        let role: NativeChatRole
        let content: String
        let attachments: [File]?
    }
    private struct RuntimeBody: Encodable {
        let provider: String
        let messages: [Message]
    }
    private struct PersonalBody: Encodable {
        let model: String
        let messages: [Message]
        let stream = false
    }

    static func attachmentType(name: String, data: Data, isTextFile: Bool) throws -> String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.utf16.count <= 255,
              !name.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 || $0.value == 47 || $0.value == 92 }),
              !data.isEmpty, data.count <= attachmentBudget else { throw NativeChatFailure.badAttachment }
        let bytes = Array(data.prefix(12))
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if bytes.starts(with: Array("GIF87a".utf8)) || bytes.starts(with: Array("GIF89a".utf8)) { return "image/gif" }
        if bytes.count == 12 && bytes.starts(with: Array("RIFF".utf8)) &&
            Array(bytes.suffix(4)) == Array("WEBP".utf8) { return "image/webp" }
        if bytes.starts(with: Array("%PDF-".utf8)) { return "application/pdf" }
        guard isTextFile, data.count <= textFileLimit,
              let text = String(data: data, encoding: .utf8),
              !text.contains("\0"), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw NativeChatFailure.badAttachment
        }
        return "text/plain"
    }

    private static func clippedAssistant(_ text: String) -> String {
        guard text.utf16.count > maxMessageLength else { return text }
        let omission = "\n[… middle omitted …]\n"
        let side = (maxMessageLength - omission.utf16.count) / 2
        var prefix = Array(text.utf16.prefix(side))
        var suffix = Array(text.utf16.suffix(side))
        if let last = prefix.last, (0xD800...0xDBFF).contains(last) { prefix.removeLast() }
        if let first = suffix.first, (0xDC00...0xDFFF).contains(first) { suffix.removeFirst() }
        return String(decoding: prefix, as: UTF16.self) + omission + String(decoding: suffix, as: UTF16.self)
    }

    static func body(for provider: NativeChatProvider, history: [NativeChatMessage]) throws -> (Data, Bool) {
        guard let prompt = history.last, prompt.role == .user,
              !prompt.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !prompt.attachments.isEmpty else {
            throw NativeChatFailure.badRequest
        }
        guard prompt.text.utf16.count <= maxMessageLength else { throw NativeChatFailure.oversized }
        if provider.id == NativeChatProvider.personalID, !prompt.attachments.isEmpty { throw NativeChatFailure.textOnly }
        if !provider.supportsPDF, prompt.attachments.contains(where: { $0.type == "application/pdf" }) {
            throw NativeChatFailure.unsupportedPDF
        }

        if !provider.supportsRichAttachments, prompt.attachments.contains(where: { $0.type.hasPrefix("image/") }) {
            throw NativeChatFailure.unsupportedImage
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        var window = Array(history.filter { !$0.incomplete }.suffix(16)).map { message in
            var message = message
            if message.role == .assistant { message.text = clippedAssistant(message.text) }
            return message
        }
        while let first = window.first {
            let files = window.flatMap(\.attachments)
            let characterCount = window.reduce(0) { $0 + $1.text.utf16.count }
            let takesAttachments = provider.id != NativeChatProvider.personalID
            let valid = first.role == .user && characterCount <= 18_000 &&
                window.allSatisfy { $0.text.utf16.count <= maxMessageLength && ($0.role == .user || $0.attachments.isEmpty) } &&
                files.count <= maxFiles && files.reduce(0, { $0 + $1.size }) <= attachmentBudget &&
                (takesAttachments || files.isEmpty) &&
                (provider.supportsRichAttachments || files.allSatisfy { $0.type == "text/plain" })
            if valid {
                let messages = window.map { message in
                    Message(role: message.role, content: message.text, attachments: message.attachments.isEmpty ? nil :
                        message.attachments.map { File(name: $0.name, type: $0.type, data: $0.contents.base64EncodedString()) })
                }
                if takesAttachments {
                    let data = try encoder.encode(RuntimeBody(provider: provider.id, messages: messages))
                    if data.count <= (files.isEmpty ? plainRequestLimit : attachmentRequestLimit) {
                        return (data, !files.isEmpty)
                    }
                } else if messages.allSatisfy({ !$0.content.isEmpty && $0.content.utf8.count <= 16_000 }),
                          messages.reduce(0, { $0 + $1.content.utf8.count }) <= 48_000 {
                    return (try encoder.encode(PersonalBody(model: provider.model, messages: messages)), false)
                }
            }
            window.removeFirst()
        }
        throw NativeChatFailure.oversized
    }
}

struct NativeReplyFrames {
    enum Update: Equatable { case delta(String), complete }

    private struct Frame: Decodable {
        let delta: String?
        let done: Bool?
        let model: String?
        let error: String?
        let code: String?
    }
    private var buffer = Data()
    private var characters = 0
    private var hasVisibleText = false
    private var completed = false

    mutating func consume(_ byte: UInt8) throws -> Update? {
        guard !completed else { throw NativeChatFailure.malformed }
        if byte != 10 {
            guard buffer.count < 131_072 else { throw NativeChatFailure.oversized }
            buffer.append(byte)
            return nil
        }
        guard let frame = try? JSONDecoder().decode(Frame.self, from: buffer) else { throw NativeChatFailure.malformed }
        buffer.removeAll(keepingCapacity: true)
        if frame.error != nil {
            guard frame.delta == nil, frame.done == nil else { throw NativeChatFailure.malformed }
            throw frame.code == "provider-timeout" ? NativeChatFailure.deadline : NativeChatFailure.interrupted
        }
        if let delta = frame.delta {
            guard frame.done == nil, frame.model == nil, frame.code == nil else { throw NativeChatFailure.malformed }
            characters += delta.utf16.count
            hasVisibleText = hasVisibleText || delta.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
            guard characters <= NativeChatWire.maxReplyLength else { throw NativeChatFailure.oversized }
            return .delta(delta)
        }
        guard frame.done == true, frame.model?.isEmpty == false, frame.code == nil, hasVisibleText else {
            throw NativeChatFailure.malformed
        }
        completed = true
        return .complete
    }

    func finish() throws {
        guard completed else { throw NativeChatFailure.interrupted }
    }
}
