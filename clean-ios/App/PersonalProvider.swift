import Foundation
import Security
import SwiftUI
import WebKit

struct PersonalProvider {
    static let account = "personal-model-bearer"

    let endpoint: URL
    let model: String
    let bearer: String

    static func parse(_ address: String, model: String, bearer: String) -> Self? {
        guard let parts = URLComponents(string: address), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, !address.contains("\\"),
              !address.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              parts.path.hasSuffix("/chat/completions"),
              let endpoint = parts.url,
              !model.isEmpty, model.utf8.count <= 256,
              !model.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              bearer.utf8.count <= 8192,
              bearer.range(of: #"^[A-Za-z0-9._~+/-]+=*$"#, options: .regularExpression) != nil else { return nil }
        return Self(endpoint: endpoint, model: model, bearer: bearer)
    }

    private struct Record: Codable { let address: String; let model: String; let bearer: String }

    func save() -> Bool {
        let record = Record(address: endpoint.absoluteString, model: model, bearer: bearer)
        guard let data = try? JSONEncoder().encode(record), let json = String(data: data, encoding: .utf8) else { return false }
        return Keys.save(json, account: Self.account)
    }

    static func stored() -> Self? {
        guard let record = Keys.get(account),
              let data = record.data(using: .utf8),
              let value = try? JSONDecoder().decode(Record.self, from: data) else { return nil }
        return parse(value.address, model: value.model, bearer: value.bearer)
    }
}

struct PersonalProviderSettings: View {
    @Environment(\.dismiss) private var dismiss
    var changed: () -> Void
    @State private var url = PersonalProvider.stored()?.endpoint.absoluteString ?? ""
    @State private var model = PersonalProvider.stored()?.model ?? ""
    @State private var key = ""
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("OpenAI-compatible API") {
                    TextField("HTTPS chat completions URL", text: $url)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("Model ID", text: $model)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    SecureField("Bearer key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text("Use the full HTTPS URL ending in /chat/completions. Your key stays in this device’s Keychain.")
                }
                if let issue { Text(issue).foregroundStyle(.red).accessibilityIdentifier("personal-provider-error") }
                Button("Save provider") { save() }
                if PersonalProvider.stored() != nil {
                    Button("Remove provider", role: .destructive) {
                        guard Keys.remove(PersonalProvider.account) else { issue = "Could not remove the key from Keychain."; return }
                        changed()
                        dismiss()
                    }
                }
            }
            .navigationTitle("Custom model provider")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
    }

    private func save() {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelID = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let entered = key.trimmingCharacters(in: .whitespacesAndNewlines)
        // Never send the previous key to a changed URL.
        let existing = PersonalProvider.stored()
        let token = entered.isEmpty && existing?.endpoint.absoluteString == address ? (existing?.bearer ?? "") : entered
        guard let provider = PersonalProvider.parse(address, model: modelID, bearer: token) else {
            issue = "Enter a full HTTPS chat completions URL, model ID, and Bearer key."
            return
        }
        guard provider.save() else {
            issue = "Could not save the key in Keychain."; return
        }
        key = ""
        changed()
        dismiss()
    }
}

private final class NoProviderRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class PersonalProviderBridge: NSObject, WKScriptMessageHandlerWithReply {
    private let trustedOrigin: (URL?) -> Bool
    private let session: URLSession
    private var tasks: [String: Task<Void, Never>] = [:]

    init(trustedOrigin: @escaping (URL?) -> Bool) {
        self.trustedOrigin = trustedOrigin
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        session = URLSession(configuration: configuration, delegate: NoProviderRedirect(), delegateQueue: nil)
    }

    func cancelPending() { for task in tasks.values { task.cancel() } }

    func stop() {
        cancelPending()
        session.invalidateAndCancel()
    }

    func userContentController(_ userContentController: WKUserContentController,
                               didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard message.frameInfo.isMainFrame, trustedOrigin(message.frameInfo.request.url),
              let input = message.body as? [String: Any], let action = input["action"] as? String else {
            replyHandler(nil, "Custom provider request was not authorized."); return
        }
        if action == "list" {
            let item = PersonalProvider.stored().map {
                ["id": "ios-personal", "label": "Custom API", "model": $0.model, "available": true] as [String: Any]
            }
            replyHandler(item.map { [$0] } ?? [], nil); return
        }
        guard let id = input["id"] as? String, UUID(uuidString: id) != nil else {
            replyHandler(nil, "Invalid custom provider request."); return
        }
        if action == "cancel" { tasks[id]?.cancel(); replyHandler(true, nil); return }
        guard action == "chat", tasks.isEmpty, let provider = PersonalProvider.stored(),
              let records = input["messages"] as? [[String: Any]], (1...16).contains(records.count),
              (records.last?["role"] as? String) == "user" else {
            replyHandler(nil, "Custom provider is unavailable or busy."); return
        }
        var messages: [[String: String]] = []
        var length = 0
        for item in records {
            guard Set(item.keys) == ["role", "content"],
                  let role = item["role"] as? String, ["user", "assistant"].contains(role),
                  let content = item["content"] as? String, !content.isEmpty, content.utf8.count <= 16_000 else {
                replyHandler(nil, "Custom providers support text only."); return
            }
            length += content.utf8.count
            messages.append(["role": role, "content": content])
        }
        guard length <= 48_000,
              let body = try? JSONSerialization.data(withJSONObject: ["model": provider.model, "messages": messages, "stream": false]) else {
            replyHandler(nil, "Custom provider request is too large."); return
        }
        var request = URLRequest(url: provider.endpoint, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + provider.bearer, forHTTPHeaderField: "Authorization")
        tasks[id] = Task {
            defer { tasks.removeValue(forKey: id) }
            do {
                let (bytes, response) = try await session.bytes(for: request)
                guard let response = response as? HTTPURLResponse, (200...299).contains(response.statusCode) else {
                    replyHandler(nil, "The custom endpoint rejected the request."); return
                }
                var data = Data()
                for try await byte in bytes {
                    try Task.checkCancellation()
                    guard data.count < 524_288 else { replyHandler(nil, "Custom response is too large."); return }
                    data.append(byte)
                }
                guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let choices = root["choices"] as? [[String: Any]],
                      let reply = choices.first?["message"] as? [String: Any],
                      let text = reply["content"] as? String, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    replyHandler(nil, "The custom endpoint did not return a chat reply."); return
                }
                replyHandler(["text": text, "model": provider.model], nil)
            } catch {
                let stopped = Task.isCancelled || (error as? URLError)?.code == .cancelled
                replyHandler(nil, stopped ? "Reply stopped." : "Could not reach the custom HTTPS endpoint.")
            }
        }
    }
}
