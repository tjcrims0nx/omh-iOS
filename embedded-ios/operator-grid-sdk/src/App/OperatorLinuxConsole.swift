#if OMH_EMBEDDED_GUEST
import SwiftUI
import UIKit
import CryptoKit
import Foundation

// Only constructed by the operator's local SwiftUI screen. Never passed to
// providers, OpenUI decoders, the embedded Harness server or MCP. No IPC.
private actor ConsoleCPU {
    private var handle: OpaquePointer?
    private var last: UInt64 = 0
    func open() -> Bool {
        guard handle == nil, let url = Bundle.main.url(forResource: "omh-operator-linux", withExtension: "img"),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size == OperatorLinuxImagePin.size,
              let bytes = try? Data(contentsOf: url, options: .mappedIfSafe), bytes.count == size,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == OperatorLinuxImagePin.sha
        else { return false }
        handle = bytes.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            omh_console_new(raw.bindMemory(to: UInt8.self).baseAddress, raw.count)
        }
        last = DispatchTime.now().uptimeNanoseconds
        return handle != nil
    }
    func key(_ bytes: [UInt8]) -> Bool {
        guard let h = handle, !bytes.isEmpty, bytes.count <= 1024 else { return false }
        return bytes.withUnsafeBufferPointer { omh_console_send(h, $0.baseAddress, $0.count) == 1 }
    }
    struct Frame: Sendable { let output: [UInt8]; let stopped: Bool; let idle: Bool }
    func tick() -> Frame {
        guard let h = handle else { return Frame(output: [], stopped: true, idle: true) }
        let start = DispatchTime.now().uptimeNanoseconds
        var result: Int32 = 0
        repeat {
            let now = DispatchTime.now().uptimeNanoseconds
            result = omh_console_step(h, UInt32(min(50_000, (now - last)/1000)))
            last = now
        } while result == 0 && DispatchTime.now().uptimeNanoseconds - start < 8_000_000
        var bytes = [UInt8](repeating: 0, count: 32768)
        let n = bytes.withUnsafeMutableBufferPointer { omh_console_receive(h, $0.baseAddress, $0.count) }
        return Frame(output: Array(bytes.prefix(n)), stopped: result == 2, idle: result == 1)
    }
    func close() { if let h = handle { omh_console_free(h); handle = nil } }
    deinit { if let h = handle { omh_console_free(h) } }
}

// Inert printable transcript. Never execute, open links, write pasteboard,
// or pass escape sequences to the platform. State survives chunk boundaries.
private struct PlainConsole {
    private var mode = 0
    private var history: [UInt8] = []
    mutating func accept(_ bytes: [UInt8]) {
        for b in bytes {
            switch mode {
            case 1: if b == 91 { mode = 2 } else if b == 93 { mode = 3 } else { mode = 0 }
            case 2: if (64...126).contains(b) { mode = 0 }
            case 3: if b == 7 { mode = 0 } else if b == 27 { mode = 4 }
            case 4: mode = b == 92 ? 0 : 3
            default:
                if b == 27 { mode = 1 }
                else if b == 8 || b == 127 { if history.last != 10 && !history.isEmpty { history.removeLast() } }
                else if b == 10 || b == 9 || (32...126).contains(b) { history.append(b) }
            }
        }
        if history.count > 8192 { history = Array(history.suffix(8192)) }
    }
    var text: String { String(decoding: history, as: UTF8.self) }
}

@MainActor
private final class OperatorSession: ObservableObject {
    @Published private(set) var running = false
    #if OMH_NATIVE_TERMINAL_GRID
    @Published private(set) var screen = OperatorTerminalScreen(columns: 80, rows: 24).snapshot
    #else
    @Published private(set) var log = ""
    #endif
    @Published private(set) var status = "Not running"
    @Published private(set) var sending = false
    private var worker: Task<Void, Never>?
    private var ticket = UUID()
    private var cpu: ConsoleCPU?
    func start() {
        guard !running else { return }
        let id = UUID(), vm = ConsoleCPU()
        ticket = id; cpu = vm; running = true; clearDisplay(); status = "Booting isolated Linux"
        worker = Task { @MainActor [weak self] in
            guard await vm.open() else {
                if self?.ticket == id { self?.end("Verified Linux image unavailable") }
                return
            }
            if self?.ticket == id { self?.status = "Linux console running" }
            let start = DispatchTime.now().uptimeNanoseconds
            #if OMH_NATIVE_TERMINAL_GRID
            // Same guest, same single raw serial reader. Never feed any responses from the model.
            var grid = OperatorTerminalScreen(columns: 80, rows: 24)
            #else
            var plain = PlainConsole()
            #endif
            var renderedAt = start
            var dirty = false
            while !Task.isCancelled, self?.ticket == id {
                if DispatchTime.now().uptimeNanoseconds - start >= 600_000_000_000 {
                    self?.end("Ten-minute session limit reached. Guest memory discarded."); break
                }
                let frame = await vm.tick()
                guard !Task.isCancelled, self?.ticket == id else { break }
                if !frame.output.isEmpty {
                    #if OMH_NATIVE_TERMINAL_GRID
                    grid.accept(frame.output)
                    #else
                    plain.accept(frame.output)
                    #endif
                    dirty = true
                }
                let now = DispatchTime.now().uptimeNanoseconds
                if dirty && now-renderedAt >= 120_000_000 {
                    #if OMH_NATIVE_TERMINAL_GRID
                    self?.screen = grid.snapshot
                    #else
                    self?.log = plain.text
                    #endif
                    renderedAt = now; dirty = false
                }
                if frame.stopped { self?.end("Guest powered off. Guest memory discarded."); break }
                try? await Task.sleep(nanoseconds: frame.idle ? 2_000_000 : 500_000)
            }
            await vm.close()
        }
    }
    func send(_ bytes: [UInt8]) async -> Bool {
        guard running, !sending, let vm = cpu else { return false }
        let current = ticket
        sending = true
        let ok = await vm.key(bytes)
        guard current == ticket else { return false }
        sending = false
        if !ok { status = "Key input was not accepted; try again." }
        return ok
    }
    func end(_ reason: String = "Session ended. Guest memory discarded.") {
        ticket = UUID(); worker?.cancel(); worker = nil
        if let vm = cpu { Task { await vm.close() } }
        cpu = nil; running = false; sending = false; clearDisplay(); status = reason
    }
    private func clearDisplay() {
        #if OMH_NATIVE_TERMINAL_GRID
        screen = OperatorTerminalScreen(columns: 80, rows: 24).snapshot
        #else
        log = ""
        #endif
    }
}

@MainActor
struct OperatorLinuxConsole: View {
    @StateObject private var session = OperatorSession()
    @Environment(\.scenePhase) private var scene
    @ScaledMetric(relativeTo: .body) private var consoleHeight: CGFloat = 226
    @State private var line = ""
    @FocusState private var keyboard: Bool
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("A separate, temporary Linux computer. It cannot reach your Harness, models, files or network. At the Buildroot login prompt enter root (no password). Closing this screen discards the session.")
                    Text(session.status).accessibilityIdentifier("operator-status")
                    #if OMH_NATIVE_TERMINAL_GRID
                    OperatorTerminalGridView(screen: session.screen, height: min(consoleHeight, 410), running: session.running)
                    #elseif OMH_TERN_THEME_SPIKE
                    TernTerminalSurface(transcript: session.log, height: min(consoleHeight, 410), running: session.running)
                    #else
                    ScrollViewReader { output in
                        ScrollView {
                            Text(verbatim: session.log.isEmpty ? "Console output appears here." : session.log)
                                .font(.system(.caption, design: .monospaced))
                                // The panel stays black even in Light appearance. Do not inherit .primary (also black there).
                                .foregroundStyle(Color(red: 0.76, green: 1.00, blue: 0.86))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .accessibilityIdentifier("operator-transcript")
                            Color.clear.frame(height: 1).id("serial-end")
                        }
                        .accessibilityIdentifier("operator-transcript-window")
                        .onChange(of: session.log) { _ in
                            if !UIAccessibility.isVoiceOverRunning { output.scrollTo("serial-end", anchor: .bottom) }
                        }
                    }.frame(height: min(consoleHeight, 410))
                    .padding(10).background(Color.black, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.green.opacity(0.8)))
                    #endif
                    if !session.running {
                        Button(action: { session.start() }) { Text("Start temporary Linux console").frame(minWidth: 44, minHeight: 44) }
                            .accessibilityIdentifier("operator-start")
                    } else {
                        TextField("Shell input", text: $line)
                            .keyboardType(.asciiCapable).textInputAutocapitalization(.never)
                            .autocorrectionDisabled().focused($keyboard).textFieldStyle(.roundedBorder)
                            .frame(minHeight: 44).submitLabel(.done).onSubmit { submit() }.accessibilityIdentifier("operator-command")
                        if !valid { Text("Use printable ASCII, up to 1,023 bytes per line.").font(.footnote) }
                        ViewThatFits(in: .horizontal) {
                            HStack { controls }
                            VStack(alignment: .leading) { controls }
                        }
                        Button(role: .destructive) { line = ""; keyboard = false; session.end() } label: { Text("End session").frame(minWidth: 44, minHeight: 44) }
                            .accessibilityIdentifier("operator-end")
                    }
                }.frame(maxWidth: 760, alignment: .leading).padding()
                Color.clear.frame(height: 1).id("input-end")
            }
            .onChange(of: keyboard) { if $0 { proxy.scrollTo("input-end") } }
        }
        .navigationTitle("Operator terminal").navigationBarTitleDisplayMode(.inline)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            guard session.running else { return }
            keyboard = false; line = ""; session.end("Memory pressure. Guest memory discarded.")
        }
        .onDisappear { keyboard = false; line = ""; session.end() }
        .onChange(of: scene) { if $0 == .background { keyboard = false; line = ""; session.end("Backgrounded. Guest memory discarded.") } }
    }
    @ViewBuilder private var controls: some View {
        Button(action: submit) { Text("Send line").frame(minWidth: 44, minHeight: 44) }
            .disabled(!valid || session.sending).accessibilityIdentifier("operator-send")
        Button { Task { _ = await session.send([3]) } } label: { Text("Ctrl-C").frame(minWidth: 44, minHeight: 44) }
            .disabled(session.sending).accessibilityLabel("Interrupt foreground command")
        Button { Task { _ = await session.send([4]) } } label: { Text("Ctrl-D").frame(minWidth: 44, minHeight: 44) }
            .disabled(session.sending).accessibilityLabel("Send end of input")
    }
    private var valid: Bool { line.utf8.count < 1024 && line.utf8.allSatisfy { (32...126).contains($0) } }
    private func submit() {
        guard valid, !session.sending else { return }
        let original = line
        Task {
            if await session.send(Array(original.utf8) + [13]), line == original {
                line = ""; keyboard = false
            }
        }
    }
}
#endif
