import SwiftUI
import OMHMCP
import OSLog

struct BridgeView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("bridgeAddress") private var storedEndpoint = ""
    @State private var endpoint = ""
    @State private var token = ""
    @State private var client: MCPClient?
    @State private var transport: HTTPSClient?
    @State private var work: Task<Void, Never>?
    @State private var active = UUID()
    @State private var tools = [String]()
    @State private var selected = ""
    @State private var arguments = "{}"
    @State private var approved: Call?
    @State private var showingApproval = false
    @State private var result = ""
    private struct Call { let name: String; let json: String }
    private let callLog = Logger(subsystem: "app.jackfruit686.openmind-harness.clean", category: "BridgeCall")
    private let allowed: Set<String> = ["omjb_status","omjb_list_runs","omjb_run_summary","omjb_pending_reviews","omjb_compare_runs"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Trusted HTTPS Bridge") {
                    TextField("https://bridge.example/mcp", text: $endpoint)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .disabled(work != nil || client != nil)
                    SecureField("Bridge access token", text: $token)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .submitLabel(.go).onSubmit { if work == nil && client == nil { connect() } }
                        .disabled(work != nil || client != nil)
                    if client == nil { Button("Connect and list tools", action: connect).disabled(work != nil) }
                    else { Button("Disconnect", action: disconnect).disabled(work != nil) }
                }
                if !tools.isEmpty {
                    Section("Read-only evidence") {
                        Picker("Tool", selection: $selected) { ForEach(tools, id: \.self) { Text($0).tag($0) } }
                        TextField("Arguments (JSON)", text: $arguments, axis: .vertical)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Review tool call") {
                            guard allowed.contains(selected), tools.contains(selected), object(arguments) != nil else {
                                result = "Choose an allowed tool and enter a JSON object."; return
                            }
                            approved = Call(name: selected, json: arguments)
                            showingApproval = true
                        }
                    }.disabled(work != nil)
                }
                if work != nil { Button("Cancel request", role: .destructive, action: cancel) }
                if !result.isEmpty { Section("Result") { Text(result).textSelection(.enabled) } }
            }.navigationTitle("MCP Bridge")
             .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
             .alert("Allow this read-only call?", isPresented: $showingApproval, presenting: approved) { call in
                 Button("Allow once") { run(call); approved = nil }
                 Button("Deny", role: .cancel) { approved = nil; result = "Denied. No call sent." }
             } message: { call in Text(call.name + "\n" + call.json) }
             .onAppear { endpoint = storedEndpoint }
             .onDisappear(perform: disconnect)
        }
    }

    private func object(_ input: String) -> [String: Any]? {
        guard input.utf8.count <= 8192,
            let value = try? JSONSerialization.jsonObject(with: Data(input.utf8)) else { return nil }
        return value as? [String: Any]
    }

    private func connect() {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              isValidEndpoint(url),
              let supplied = token.isEmpty ? Keys.get("bridge:" + url.absoluteString) : token,
              let session = try? HTTPSClient(endpoint: url, token: supplied) else {
            result = "Enter a valid HTTPS endpoint and bearer token."; return
        }
        let account = "bridge:" + url.absoluteString
        guard Keys.save(supplied, account: account) else {
            Task { await session.close() }; result = "Could not save token in Keychain."; return
        }
        token = ""; storedEndpoint = url.absoluteString
        transport = session
        let candidate = MCPClient(transport: session)
        let generation = UUID(); active = generation
        work = Task { @MainActor in
            do {
                try await candidate.initialize()
                let listed = try await candidate.listTools()
                try Task.checkCancellation()
                guard active == generation else { return }
                tools = Array(Set(listed.compactMap { $0["name"] as? String }.filter { allowed.contains($0) })).sorted()
                selected = tools.first ?? ""
                client = candidate
                result = tools.isEmpty ? "Connected. No allowlisted tools advertised." : "Connected. Approve each call before sending it."
            } catch {
                guard active == generation else { return }
                await session.close(); transport = nil
                result = "Bridge connection failed. Check the endpoint, certificate, and token."
            }
            if active == generation { work = nil }
        }
    }

    private func run(_ call: Call) {
        guard work == nil, let client, allowed.contains(call.name), tools.contains(call.name),
              let args = object(call.json) else { return }
        let generation = UUID(); active = generation
        work = Task { @MainActor in
            do {
                let output = try await client.callTool(name: call.name, arguments: args)
                try Task.checkCancellation()
                guard active == generation else { return }
                let bytes = try JSONSerialization.data(withJSONObject: output, options: [.prettyPrinted, .sortedKeys])
                result = String(String(decoding: bytes, as: UTF8.self).prefix(48_000))
            } catch {
                guard active == generation else { return }
                callLog.error("Approved read-only request failed: \(failureCode(error), privacy: .public)")
                result = "Bridge call failed."
            }
            if active == generation { work = nil }
        }
    }

    // Only report categories and numeric codes, never remote messages, payloads or credentials.
    private func failureCode(_ error: Error) -> String {
        if let error = error as? MCPClientError {
            switch error {
            case .notInitialized: return "not-initialized"
            case .transportError(let cause): return failureCode(cause)
            case .protocolError: return "protocol"
            case .cancelled: return "cancelled"
            }
        }
        if let error = error as? MCPTransportError {
            switch error {
            case .invalidConfiguration: return "invalid-configuration"
            case .invalidResponse: return "non-http-response"
            case .authRequired: return "auth-required"
            case .httpStatus(let status): return "http-\(status)"
            }
        }
        if let error = error as? URLError { return "url-\(error.errorCode)" }
        return error is CancellationError ? "cancelled" : "decode-or-encode"
    }

    private func cancel() {
        disconnect()
        result = "Request canceled. Reconnect to continue."
    }
    private func disconnect() {
        active = UUID(); work?.cancel(); work = nil
        if let previous = transport { Task { await previous.close() } }; transport = nil
        client = nil; tools = []; showingApproval = false; approved = nil; token = ""
    }
}
