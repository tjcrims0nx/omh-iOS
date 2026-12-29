import Foundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The view owns presentation and the native document picker. The model owns
/// credentials, file validation, request cancellation, and the transcript.
@MainActor
struct NativeChatView: View {
    @ObservedObject var model: NativeChatModel
    let onSettings: () -> Void
    let onProviderSettings: () -> Void
    let onBridge: () -> Void

    @Environment(\.horizontalSizeClass) private var horizontalSize
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var composerFocused = false
    @State private var emptyChatContentFrame: CGRect?
    @State private var backdropTouch: NativeChatTouchLight?
    @StateObject private var composerInput = NativeComposerInput()
    @State private var drawerOpen = false
    @State private var sidebarCollapsed = false
    @State private var deferredNavigation: (() -> Void)?
    @State private var importOpen = false
    @State private var importTypes: [UTType] = [.plainText]
    @State private var importProblem = false
    @State private var historyOpen = false
    @State private var pickingModel = false
    @State private var picked: ComposerChoice?
    @State private var proposedChoice: ComposerChoice?
    @State private var confirmingProviderSwitch = false
    @State private var confirmingNewChat = false
    @State private var followsLatest = true
    @State private var nearTail = true
    @State private var draggingTranscript = false
    @State private var followTask: Task<Void, Never>?
    @State private var activeReplyID: UUID?
    @State private var completedReplyID: UUID?
    @State private var copiedReplyID: UUID?
    @State private var settlingReplyID: UUID?
    @State private var settleTask: Task<Void, Never>?

    private enum TranscriptMarker: Hashable {
        case bottom
    }

    private struct TailStamp: Equatable {
        let message: UUID?
        let bytes: Int
        let waiting: Bool
    }

    private let suggestions: [(id: String, title: String)] = [
        ("plan", "Plan a project"),
        ("review", "Review some code"),
        ("explain", "Explain a concept"),
    ]

    private var selectedProvider: NativeChatProvider? {
        model.providers.first { $0.id == model.providerID && $0.available }
    }

    private var canSend: Bool {
        guard selectedProvider != nil, !model.busy, !model.readingAttachments else { return false }
        if !model.attachments.isEmpty && model.attachmentTypes.isEmpty { return false }
        return !model.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !model.attachments.isEmpty
    }

    private var reduceMotion: Bool { systemReduceMotion || NativeChatMotionEvidence.forceReducedMotion }

    private var waitingForReply: Bool {
        guard model.busy else { return false }
        return model.waiting || (model.messages.last?.role == .assistant && model.messages.last?.text.isEmpty == true)
    }

    private var tail: TailStamp {
        .init(message: model.messages.last?.id, bytes: model.messages.last?.text.utf8.count ?? 0, waiting: waitingForReply)
    }

    var body: some View {
        GeometryReader { geometry in
            let wide = horizontalSize == .regular && geometry.size.width >= 760
            HStack(spacing: 0) {
                if wide && !sidebarCollapsed {
                    sidebar(inDrawer: false)
                        .frame(width: 222)
                }
                VStack(spacing: 0) {
                    header(showsDrawerButton: !wide)
                        .fixedSize(horizontal: false, vertical: true)
                        .layoutPriority(2)
                    transcript(in: geometry)
                        .frame(minHeight: 0)
                    composer(expandsToChatWidth: wide && sidebarCollapsed)
                        .layoutPriority(1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
        }
        .coordinateSpace(name: "native-chat-workspace-points")
        .background { NativeChatBackdrop(touchLight: backdropTouch).ignoresSafeArea() }
        .preferredColorScheme(.dark)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-chat-workspace")
        .sheet(isPresented: $drawerOpen, onDismiss: runDeferredNavigation) {
            sidebar(inDrawer: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background { NativeChatBackdrop().ignoresSafeArea() }
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $historyOpen) {
            WorkspaceHistory(model: model)
        }
        .sheet(isPresented: $pickingModel, onDismiss: finishModelChoice) {
            ComposerChoices(providers: model.providers, selected: selectedProvider, order: $model.order) { choice in
                picked = choice
                pickingModel = false
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .fileImporter(isPresented: $importOpen, allowedContentTypes: importTypes,
                      allowsMultipleSelection: true, onCompletion: completeImport)
        .confirmationDialog("Switch model and start a new chat?", isPresented: $confirmingProviderSwitch,
                            titleVisibility: .visible) {
            Button("Switch model", role: .destructive) {
                let next = proposedChoice
                proposedChoice = nil
                if let next { applyChoice(next) }
            }
            Button("Cancel", role: .cancel) { proposedChoice = nil }
        } message: {
            Text("Switching clears this conversation, draft, and attachments. Nothing from this chat is sent to the new model.")
        }
        .onChange(of: model.busy) {
            if $0 {
                backdropTouch = nil
                copiedReplyID = nil
            }
            updateReplyMotion(isBusy: $0)
        }
        .onChange(of: reduceMotion) { reduced in
            if reduced {
                clearSettling()
                backdropTouch = nil
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase != .active {
                backdropTouch = nil
                copiedReplyID = nil
            }
        }
        .onAppear {
            if model.busy { updateReplyMotion(isBusy: true) }
        }
        .onDisappear {
            backdropTouch = nil
            followTask?.cancel()
            followTask = nil
            clearSettling()
        }
    }

    private func header(showsDrawerButton: Bool) -> some View {
        HStack(spacing: 10) {
            if showsDrawerButton {
                Button {
                    finishComposerEditing()
                    drawerOpen = true
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .foregroundStyle(NativeChatPalette.primary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open navigation")
                .accessibilityIdentifier("native-chat-navigation")
            } else {
                Button {
                    sidebarCollapsed.toggle()
                } label: {
                    Image(systemName: "sidebar.left")
                        .font(.body.weight(.semibold))
                        .frame(width: 44, height: 44)
                        .foregroundStyle(NativeChatPalette.accent)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(sidebarCollapsed ? "Show sidebar" : "Hide sidebar")
                .accessibilityIdentifier("native-chat-sidebar-toggle")
            }
            VStack(alignment: .leading, spacing: 2) {
                Text("OpenMind")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(NativeChatPalette.primary)
                    .accessibilityAddTraits(.isHeader)
                if !typeSize.isAccessibilitySize {
                    Text("Chat workspace")
                        .font(.caption)
                        .foregroundStyle(NativeChatPalette.muted)
                }
            }
            Spacer(minLength: 4)
            newChatButton(iconOnly: typeSize.isAccessibilitySize)
        }
        .padding(.horizontal, showsDrawerButton ? 12 : 24)
        .padding(.vertical, 8)
        .background(showsDrawerButton ? NativeChatPalette.surface.opacity(0.89) : Color.clear)
        .overlay(alignment: .bottom) {
            if showsDrawerButton {
                Rectangle()
                    .fill(NativeChatPalette.divider)
                    .frame(height: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func sidebar(inDrawer: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "square.stack.3d.up")
                        .font(.title3.weight(.medium))
                        .foregroundStyle(NativeChatPalette.accent)
                        .accessibilityHidden(true)
                    Text("OpenMind Harness")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(NativeChatPalette.primary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if inDrawer {
                        Button("Done") { drawerOpen = false }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(NativeChatPalette.accent)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                }
                .padding(.bottom, 16)
                sidebarRow("Chat", icon: "bubble.left.and.bubble.right", id: "native-chat-sidebar-chat", selected: true) {
                    if inDrawer { drawerOpen = false }
                }
                sidebarRow("Chat history", icon: "clock", id: "native-chat-history") {
                    navigate { historyOpen = true }
                }
                Text("Settings")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NativeChatPalette.muted)
                    .padding(.top, 16)
                    .accessibilityAddTraits(.isHeader)
                sidebarRow("Connection", icon: "network", id: "native-chat-connection") { navigate(onSettings) }
                sidebarRow("Models", icon: "slider.horizontal.3", id: "native-chat-provider-settings") {
                    navigate(onProviderSettings)
                }
                sidebarRow("MCP Bridge", icon: "point.3.connected.trianglepath.dotted", id: "native-chat-bridge") {
                    navigate(onBridge)
                }
            }
            .padding(inDrawer ? 22 : 16)
        }
        .background(NativeChatPalette.surface.opacity(0.92))
    }

    private func sidebarRow(_ title: String, icon: String, id: String, selected: Bool = false,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 11) {
                Image(systemName: icon)
                    .frame(width: 22)
                    .foregroundStyle(selected ? NativeChatPalette.accent : NativeChatPalette.muted)
                    .accessibilityHidden(true)
                Text(title).font(.subheadline.weight(selected ? .semibold : .medium))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 11)
            .foregroundStyle(NativeChatPalette.primary)
            .background(selected ? NativeChatPalette.selection : Color.clear, in: RoundedRectangle(cornerRadius: 11))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier(id)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func newChatButton(iconOnly: Bool = false) -> some View {
        Button {
            finishComposerEditing()
            if model.messages.isEmpty && model.draft.isEmpty && model.attachments.isEmpty {
                beginNewChat()
            } else {
                confirmingNewChat = true
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "square.and.pencil")
                    .accessibilityHidden(true)
                if !iconOnly { Text("New chat") }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 8)
            .frame(minWidth: 44, minHeight: 44)
            .foregroundStyle(NativeChatPalette.accent)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.busy || model.readingAttachments)
        .opacity(model.busy || model.readingAttachments ? 0.47 : 1)
        .accessibilityLabel("New chat")
        .accessibilityIdentifier("native-chat-new")
        // A confirmationDialog becomes a popover on iPad and removes the Cancel
        // button. Both choices must be explicit, including for VoiceOver users.
        .alert("Start a new chat?", isPresented: $confirmingNewChat) {
            if !model.messages.isEmpty && model.draft.isEmpty && model.attachments.isEmpty
                && model.messages.allSatisfy({ $0.attachments.isEmpty }) {
                Button("Keep in history and start new") {
                    if model.shelf.keep(model.messages) { beginNewChat() }
                    else { historyOpen = true }
                }
            }
            Button("Discard chat and draft", role: .destructive) { beginNewChat() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Discard clears the current chat, draft and attachments. Kept chats last until you change provider or disconnect.")
        }
    }

    private func beginNewChat() {
        guard !model.busy, !model.readingAttachments else { return }
        followTask?.cancel()
        followTask = nil
        followsLatest = true
        finishComposerEditing()
        activeReplyID = nil
        completedReplyID = nil
        copiedReplyID = nil
        clearSettling()
        model.newChat()
        composerInput.synchronize(to: model.composerDraft)
    }

    private func transcript(in workspace: GeometryProxy) -> some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 22) {
                        if model.messages.isEmpty {
                            emptyChat
                                .background {
                                    GeometryReader { content in
                                        Color.clear.preference(key: NativeChatEmptyContentFrame.self,
                                            value: content.frame(in: .named("native-chat-workspace-points")))
                                    }
                                }
                        } else {
                            ForEach(model.messages, id: \.id) { entry in
                                // The model creates an empty assistant row on Send.
                                // Show only the waiting indicator until there is real text.
                                if !isWaitingPlaceholder(entry) { message(entry) }
                            }
                        }
                        if waitingForReply { thinking }
                        Color.clear
                            .frame(height: 1)
                            .id(TranscriptMarker.bottom)
                            .background {
                                GeometryReader { marker in
                                    Color.clear.preference(
                                        key: NativeChatTailPosition.self,
                                        value: marker.frame(in: .named("native-chat-transcript")).maxY
                                    )
                                }
                            }
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, horizontalSize == .regular ? 28 : 16)
                    .padding(.vertical, 24)
                    .frame(maxWidth: 820)
                    .frame(maxWidth: .infinity)
                }
                .coordinateSpace(name: "native-chat-transcript")
                .onPreferenceChange(NativeChatEmptyContentFrame.self) { emptyChatContentFrame = $0 }
                .background {
                    if model.messages.isEmpty && !reduceMotion && scenePhase == .active {
                        NativeChatContactProbe { phase, point in
                            observeBackdropContact(phase, at: point, viewport: viewport, workspace: workspace)
                        }
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .scrollDismissesKeyboard(.interactively)
                .onPreferenceChange(NativeChatTailPosition.self) { end in
                    // A LazyVStack drops its marker when the user scrolls
                    // well away from the end; that is not "near latest".
                    let close = end.map { $0 <= viewport.size.height + 80 } ?? model.messages.isEmpty
                    nearTail = close
                    if close && !draggingTranscript { followsLatest = true }
                }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { _ in
                            guard !draggingTranscript else { return }
                            draggingTranscript = true
                            followsLatest = false
                            followTask?.cancel()
                            followTask = nil
                        }
                        .onEnded { _ in
                            draggingTranscript = false
                            if nearTail { followsLatest = true }
                        }
                )
                .onChange(of: tail) { _ in scheduleFollow(proxy) }
                .onChange(of: viewport.size.height) { _ in scheduleFollow(proxy) }
                .onAppear { scheduleFollow(proxy) }
                .overlay(alignment: .bottomTrailing) {
                    if !followsLatest && !nearTail && !model.messages.isEmpty {
                        Button {
                            followsLatest = true
                            if reduceMotion { proxy.scrollTo(TranscriptMarker.bottom, anchor: .bottom) }
                            else {
                                withAnimation(.easeOut(duration: 0.22)) {
                                    proxy.scrollTo(TranscriptMarker.bottom, anchor: .bottom)
                                }
                            }
                        } label: {
                            Label("Latest message", systemImage: "arrow.down")
                                .font(.footnote.weight(.semibold))
                                .frame(minHeight: 44)
                                .padding(.horizontal, 14)
                                .background(NativeChatPalette.elevated, in: Capsule())
                                .foregroundStyle(NativeChatPalette.primary)
                        }
                        .buttonStyle(.plain)
                        .padding(12)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("native-chat-transcript")
    }

    private func observeBackdropContact(_ phase: NativeChatContactPhase, at point: CGPoint,
                                         viewport: GeometryProxy, workspace: GeometryProxy) -> Bool {
        if phase == .ended {
            if var light = backdropTouch, light.released == nil {
                light.released = Date()
                backdropTouch = light
            }
            return true
        }
        let viewportFrame = viewport.frame(in: .named("native-chat-workspace-points"))
        let location = CGPoint(x: viewportFrame.minX + point.x, y: viewportFrame.minY + point.y)
        guard scenePhase == .active, !reduceMotion, model.messages.isEmpty, !model.busy,
              !composerFocused, !drawerOpen, viewportFrame.contains(location),
              let content = emptyChatContentFrame, location.y >= content.maxY + 4,
              // When the foreground occupies a scrollable area, only scrolling
              // gets the touch. 80pt allows the current outer padding + tail.
              content.height + 80 <= viewportFrame.height else { return false }
        let insets = workspace.safeAreaInsets
        let width = workspace.size.width + insets.leading + insets.trailing
        let height = workspace.size.height + insets.top + insets.bottom
        guard width > 0, height > 0 else { return false }
        let x = min(1, max(0, (location.x + insets.leading) / width))
        let y = min(1, max(0, (location.y + insets.top) / height))
        if phase == .began {
            backdropTouch = NativeChatTouchLight(point: UnitPoint(x: x, y: y), began: Date(),
                                                fieldSize: CGSize(width: width, height: height))
        } else if var light = backdropTouch, light.released == nil {
            light.point = UnitPoint(x: light.point.x * 0.30 + x * 0.70, y: light.point.y * 0.30 + y * 0.70)
            backdropTouch = light
        } else {
            return false
        }
        return true
    }

    private func scheduleFollow(_ proxy: ScrollViewProxy) {
        guard followsLatest, !draggingTranscript, followTask == nil else { return }
        // Coalesce streaming deltas; do not restart the delay on every token.
        followTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 33_000_000)
            guard !Task.isCancelled else { return }
            followTask = nil
            guard followsLatest, !draggingTranscript else { return }
            proxy.scrollTo(TranscriptMarker.bottom, anchor: .bottom)
        }
    }

    private var emptyChat: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What can I help you build?")
                .font(.title2.weight(.semibold))
                .foregroundStyle(NativeChatPalette.primary)
                .accessibilityAddTraits(.isHeader)
            Text("Ask a question or bring work from your device.")
                .font(.subheadline)
                .foregroundStyle(NativeChatPalette.muted)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 18) { suggestionButtons(multiline: false) }
                VStack(alignment: .leading, spacing: 6) { suggestionButtons(multiline: true) }
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 20)
    }

    private func suggestionButtons(multiline: Bool) -> some View {
        ForEach(suggestions, id: \.id) { suggestion in
            Button {
                // Insert into the real draft without changing keyboard focus.
                // The user can tap the editor to type or send the draft as is.
                model.composerDraft.replace(with: suggestion.title)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(suggestion.title)
                        .multilineTextAlignment(.leading)
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                        .accessibilityHidden(true)
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(NativeChatPalette.accent)
                .fixedSize(horizontal: !multiline, vertical: true)
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Fills the message field without sending.")
            .accessibilityIdentifier("native-chat-suggestion-" + suggestion.id)
        }
    }

    private func isWaitingPlaceholder(_ entry: NativeChatMessage) -> Bool {
        waitingForReply && model.messages.last?.id == entry.id && entry.role == .assistant && entry.text.isEmpty
    }

    private func updateReplyMotion(isBusy: Bool) {
        clearSettling()
        if isBusy {
            completedReplyID = nil
            activeReplyID = model.messages.last.flatMap { $0.role == .assistant ? $0.id : nil }
            return
        }

        let startedID = activeReplyID
        activeReplyID = nil
        guard let response = model.messages.last, response.id == startedID,
              response.role == .assistant, !response.incomplete, !response.text.isEmpty else { return }
        completedReplyID = response.id
        guard !reduceMotion else { return }
        settlingReplyID = response.id
        settleTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            settlingReplyID = nil
            settleTask = nil
        }
    }

    private func clearSettling() {
        settleTask?.cancel()
        settleTask = nil
        settlingReplyID = nil
    }

    private func message(_ entry: NativeChatMessage) -> some View {
        let streaming = entry.role == .assistant && model.busy && !waitingForReply
            && !entry.text.isEmpty && model.messages.last?.id == entry.id
        let completed = entry.role == .assistant && !model.busy && completedReplyID == entry.id && !entry.incomplete
        let settles = settlingReplyID == entry.id && !reduceMotion
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                if entry.role == .assistant {
                    NativeChatChromeOrb(style: .purple, diameter: 19, animates: streaming || completed,
                                       tempo: streaming ? 0.77 : 1.9,
                                       evidenceID: streaming || completed ? "native-orb-response" : nil)
                }
                Text(entry.role == .assistant ? "OpenMind" : "You")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(NativeChatPalette.muted)
            }
            .accessibilityElement(children: .contain)
            if !entry.text.isEmpty {
                NativeChatMessageBody(
                    text: entry.text,
                    inProgress: streaming,
                    interrupted: entry.role == .assistant && entry.incomplete && !streaming,
                    rendersOpenUI: entry.role == .assistant && (streaming || !entry.incomplete),
                    identifier: entry.role == .assistant ? "native-chat-assistant-reply" : "native-chat-user-message"
                )
                .equatable()
            }
            ForEach(entry.attachments, id: \.id) { file in
                Label(file.name, systemImage: "doc")
                    .font(.footnote)
                    .foregroundStyle(NativeChatPalette.muted)
            }
            if streaming {
                HStack(spacing: 7) {
                    NativeChatSignalDots(period: 1.08)
                    Text("Receiving reply…")
                        .font(.caption)
                        .foregroundStyle(NativeChatPalette.muted)
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("native-chat-streaming")
            } else if entry.incomplete {
                Label("Response incomplete", systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(NativeChatPalette.attention)
                    .accessibilityIdentifier("native-chat-incomplete")
            } else if completed {
                Text("Reply complete")
                    .font(.caption)
                    .foregroundStyle(NativeChatPalette.muted)
                    .accessibilityIdentifier("native-chat-reply-complete")
            }
            if entry.role == .user && !entry.text.isEmpty {
                Button {
                    finishComposerEditing()
                    if let text = ChatShelf.editable(entry, draft: model.draft) {
                        model.composerDraft.replace(with: text)
                        composerInput.synchronize(to: model.composerDraft)
                        composerFocused = true
                    }
                } label: { Label("Edit as draft", systemImage: "pencil") }
                .font(.footnote)
                .disabled(model.busy || model.readingAttachments || !model.draft.isEmpty || !model.attachments.isEmpty)
                .accessibilityHint("Copies text into an empty draft without sending or changing history.")
            }
            if NativeReplyClipboard.canCopy(entry) {
                copyReplyButton(entry)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(entry.role == .assistant ? NativeChatPalette.surface : NativeChatPalette.userBubble,
                    in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16)
                .strokeBorder(settles ? NativeChatPalette.accent.opacity(0.80) : NativeChatPalette.divider,
                              lineWidth: settles ? 1.5 : 1)
                .shadow(color: settles ? NativeChatPalette.accent.opacity(0.35) : .clear, radius: 8)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: settles)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func copyReplyButton(_ entry: NativeChatMessage) -> some View {
        let copied = copiedReplyID == entry.id
        return Button {
            guard NativeReplyClipboard.copy(entry) else { return }
            copiedReplyID = entry.id
            if UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: "Reply copied")
            }
        } label: {
            Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                .font(.footnote.weight(.medium))
                .frame(minWidth: 44, minHeight: 44, alignment: .leading)
                .padding(.horizontal, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(copied ? NativeChatPalette.accent : NativeChatPalette.muted)
        .accessibilityLabel("Copy reply")
        .accessibilityValue(copied ? "Copied" : "")
        .accessibilityHint("Copies the complete reply text to the clipboard.")
        .accessibilityIdentifier("native-chat-copy-reply-" + entry.id.uuidString)
    }

    private var thinking: some View {
        HStack(spacing: 10) {
            NativeChatChromeOrb(style: .purple, diameter: 23, animates: true, tempo: 0.83,
                                evidenceID: "native-orb-waiting")
            Text("Working on a reply…")
                .font(.subheadline)
                .foregroundStyle(NativeChatPalette.muted)
            NativeChatSignalDots(period: 1.28)
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: NativeChatMotionEvidence.exposeAnchors ? .contain : .combine)
        .accessibilityIdentifier("native-chat-thinking")
    }

    private func composer(expandsToChatWidth: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = model.status, !notice.isEmpty {
                Label(notice, systemImage: "info.circle")
                    .font(.footnote)
                    .foregroundStyle(NativeChatPalette.muted)
                    .accessibilityIdentifier("native-chat-status")
            }
            if importProblem {
                Text("Couldn’t open the document picker. Try again.")
                    .font(.footnote)
                    .foregroundStyle(NativeChatPalette.attention)
            }
            if model.readingAttachments {
                ProgressView("Preparing attachments")
                    .font(.footnote)
                    .tint(NativeChatPalette.accent)
            }
            if !model.attachments.isEmpty {
                attachmentStrip
                if model.attachmentTypes.isEmpty {
                    Text("Remove the attachments or select a model that accepts them.")
                        .font(.footnote)
                        .foregroundStyle(NativeChatPalette.attention)
                }
            }

            HStack(alignment: .top, spacing: 8) {
                NativeChatChromeOrb(style: .silver, diameter: 24, animates: true, evidenceID: "native-orb-silver")
                    .padding(.top, 11)
                draftInput
            }
            .accessibilityElement(children: .contain)
            .padding(.horizontal, 12)

            HStack(spacing: 8) {
                attachmentButton
                providerMenu
                Spacer(minLength: 0)
                if composerFocused { dismissKeyboardButton }
                submitButton
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 7)
        }
        .padding(7)
        .background(NativeChatPalette.composer, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).strokeBorder(NativeChatPalette.divider, lineWidth: 1) }
        .frame(maxWidth: expandsToChatWidth ? .infinity : 820)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, horizontalSize == .regular ? 24 : 12)
        .padding(.top, 5)
        .padding(.bottom, 8)
        .background(NativeChatPalette.surface.opacity(0.96))
    }

    private var draftInput: some View {
        let sizingText = model.draft.isEmpty ? " " : String(model.draft.prefix(800)) + " "
        return ZStack(alignment: .topLeading) {
            Text(verbatim: sizingText)
                .font(.body)
                .lineLimit(5)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
                .padding(.horizontal, 5)
                .padding(.vertical, 8)
                .hidden()
                .accessibilityHidden(true)
        }
        .overlay {
                NativeComposerEditor(draft: $model.composerDraft, focused: $composerFocused, input: composerInput)
                    .overlay(alignment: .topLeading) {
                        if model.draft.isEmpty {
                            Text("Message OpenMind Harness…")
                                .font(.body)
                                .foregroundStyle(NativeChatPalette.muted)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
            }
    }

    private var attachmentStrip: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(model.attachments, id: \.id) { file in
                    HStack(spacing: 0) {
                        Label(file.name, systemImage: "doc")
                            .font(.footnote)
                            .lineLimit(1)
                            .foregroundStyle(NativeChatPalette.primary)
                            .padding(.leading, 10)
                        Button {
                            model.removeAttachment(file.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(model.busy)
                        .accessibilityLabel("Remove \(file.name)")
                    }
                    .background(NativeChatPalette.selection, in: Capsule())
                }
            }
            .padding(.horizontal, 7)
        }
        .scrollIndicators(.hidden)
        .accessibilityIdentifier("native-chat-attachments")
    }

    private var attachmentButton: some View {
        let allowed = !model.attachmentTypes.isEmpty && !model.readingAttachments && !model.busy
        return Button {
            guard allowed else { return }
            importProblem = false
            importTypes = model.attachmentTypes
            finishComposerEditing()
            importOpen = true
        } label: {
            Image(systemName: "plus")
                .font(.title3.weight(.medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(NativeChatPalette.accent)
                .background(NativeChatPalette.elevated, in: RoundedRectangle(cornerRadius: 12))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!allowed)
        .opacity(allowed ? 1 : 0.45)
        .accessibilityLabel("Add files")
        .accessibilityHint(allowed ? "Opens the document picker" : "Choose a model that accepts files")
        .accessibilityIdentifier("native-chat-attach")
    }

    private var providerMenu: some View {
        Button {
            finishComposerEditing()
            picked = nil
            pickingModel = true
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: selectedProvider.map { $0.model.isEmpty ? $0.label : $0.model } ?? "Model")
                    .font(.subheadline.weight(.medium))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
            .foregroundStyle(NativeChatPalette.primary)
        }
        .buttonStyle(.plain)
        .disabled(model.busy || model.readingAttachments)
        .accessibilityLabel("Model")
        .accessibilityValue(selectedProvider.map { $0.label + ", " + ($0.model.isEmpty ? "Runtime default" : $0.model) } ?? "None selected")
        .accessibilityIdentifier("native-chat-model")
    }

    private func finishModelChoice() {
        guard let choice = picked else { return }
        picked = nil
        let target: String
        switch choice {
        case .settings: navigate(onProviderSettings); return
        case .runtime(let id): target = id
        case .personal: target = NativeChatProvider.personalID
        }
        if !model.providerID.isEmpty && model.providerID != target &&
            (!model.messages.isEmpty || !model.attachments.isEmpty || !model.draft.isEmpty) {
            proposedChoice = choice
            confirmingProviderSwitch = true
        } else {
            applyChoice(choice)
        }
    }

    private func applyChoice(_ choice: ComposerChoice) {
        guard !model.busy, !model.readingAttachments else { return }
        let initialDraft = model.providerID.isEmpty ? model.draft : nil
        switch choice {
        case .settings: return
        case .personal(let account, let id): model.selectPersonal(account, modelID: id)
        case .runtime(let id):
            guard let provider = model.providers.first(where: { $0.id == id && $0.available }) else { return }
            model.providerID = id
            model.order.selected(.init(provider: id, model: provider.model))
        }
        if let initialDraft { model.composerDraft.replace(with: initialDraft) }
    }

    private func finishComposerEditing() {
        let committed = composerInput.finishEditing(fallback: model.composerDraft)
        if !model.draft.utf8.elementsEqual(committed.utf8) { model.composerDraft.text = committed }
        composerFocused = false
    }

    private var dismissKeyboardButton: some View {
        Button {
            finishComposerEditing()
        } label: {
            Image(systemName: "keyboard.chevron.compact.down")
                .font(.body.weight(.medium))
                .frame(width: 44, height: 44)
                .foregroundStyle(NativeChatPalette.accent)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Hide keyboard")
        .accessibilityIdentifier("native-chat-dismiss-keyboard")
    }

    private var submitButton: some View {
        Button {
            if model.busy {
                model.stop()
            } else if canSend {
                finishComposerEditing()
                guard canSend else { return }
                followsLatest = true
                model.send()
                // A successful send consumes the exact draft immediately;
                // don't let stale UIKit content survive the user's action.
                composerInput.synchronize(to: model.composerDraft)
            }
        } label: {
            Image(systemName: model.busy ? "stop.fill" : "arrow.up")
                .font(.body.weight(.bold))
                .frame(width: 44, height: 44)
                .foregroundStyle(NativeChatPalette.ink)
                .background(NativeChatPalette.accent, in: RoundedRectangle(cornerRadius: 13))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!model.busy && !canSend)
        .opacity(model.busy || canSend ? 1 : 0.42)
        .accessibilityLabel(model.busy ? "Stop reply" : "Send message")
        .accessibilityIdentifier(model.busy ? "native-chat-stop" : "native-chat-send")
    }

    private func completeImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            if !urls.isEmpty { model.addAttachments(urls) }
        case .failure(let error):
            if (error as? CocoaError)?.code != .userCancelled {
                importProblem = true
            }
        }
    }

    private func navigate(_ operation: @escaping () -> Void) {
        finishComposerEditing()
        if drawerOpen {
            deferredNavigation = operation
            drawerOpen = false
        } else {
            operation()
        }
    }

    private func runDeferredNavigation() {
        let operation = deferredNavigation
        deferredNavigation = nil
        operation?()
    }
}

private struct NativeChatTailPosition: PreferenceKey {
    static var defaultValue: CGFloat? { nil }
    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        value = nextValue() ?? value
    }
}

private struct NativeChatEmptyContentFrame: PreferenceKey {
    static var defaultValue: CGRect? { nil }
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = nextValue() ?? value
    }
}

/// Copies only the explicit, complete assistant message. No transcript history,
/// attachment bytes, provider configuration, or credentials enter the clipboard.
@MainActor
enum NativeReplyClipboard {
    static func canCopy(_ entry: NativeChatMessage) -> Bool {
        entry.role == .assistant && !entry.incomplete
            && !entry.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @discardableResult
    static func copy(_ entry: NativeChatMessage, into pasteboard: UIPasteboard? = nil) -> Bool {
        guard canCopy(entry) else { return false }
        // Preserve exact Markdown/code and Unicode; do not sync the clipboard
        // to another device through Handoff. No clipboard reads occur here.
        (pasteboard ?? .general).setItems([[UTType.utf8PlainText.identifier: entry.text]],
                                          options: [.localOnly: true])
        return true
    }
}

private enum ComposerChoice {
    case settings, runtime(String), personal(PersonalProvider, String)
}

private struct ComposerChoices: View {
    @Environment(\.dismiss) private var dismiss
    let providers: [NativeChatProvider]
    let selected: NativeChatProvider?
    @Binding var order: ModelOrder
    let choose: (ComposerChoice) -> Void
    @State private var query = ""
    @State private var account = PersonalProvider.stored()
    @State private var ids: [String] = []
    @State private var notice: String? = "Loading models…"
    @State private var manual = false

    private func matches(_ title: String) -> Bool {
        query.isEmpty || title.localizedCaseInsensitiveContains(query)
    }

    var body: some View {
        NavigationStack {
            List {
                if let account {
                    Section(ProviderModelListing.resolve(account.endpoint.absoluteString)?.label ?? "Custom API") {
                        if let notice { Text(notice).font(.footnote).foregroundStyle(.secondary) }
                        ForEach(orderedIDs, id: \.self) { id in
                            modelRow(.init(provider: NativeChatProvider.personalID, model: id), title: id,
                                     checked: selected?.id == NativeChatProvider.personalID && selected?.model == id,
                                     identifier: "personal-model-option-" + id) { choose(.personal(account, id)) }
                        }
                        if notice == nil && !ids.contains(where: matches) { Text("No matching models") }
                    }
                }
                if manual, let account, matches(account.model) {
                    Section("Saved ID · not verified by provider") {
                        Button { choose(.personal(account, account.model)) } label: {
                            row(account.model, checked: selected?.id == NativeChatProvider.personalID && selected?.model == account.model)
                        }
                    }
                }
                ForEach(runtimeChoices) { item in
                    Section(item.label) {
                        modelRow(.init(provider: item.id, model: item.model),
                                 title: item.model.isEmpty ? "Runtime default" : item.model,
                                 checked: selected?.id == item.id, identifier: item.label) { choose(.runtime(item.id)) }
                            .disabled(!item.available)
                    }
                }
            }
            .navigationTitle("Choose model")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Filter models")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { choose(.settings) } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Model settings")
                        .accessibilityIdentifier("composer-model-settings")
                }
            }
            .task {
                guard let account, let service = ProviderModelListing.resolve(account.endpoint.absoluteString) else { return }
                do {
                    let result = try await NativeRuntimeChatClient.discoverModels(service, key: account.bearer)
                    guard !Task.isCancelled, account == PersonalProvider.stored() else { return }
                    ids = result.ids
                    notice = ids.isEmpty ? "No models returned." : (result.partial ? "Partial provider list" : nil)
                } catch {
                    guard !Task.isCancelled, account == PersonalProvider.stored() else { return }
                    notice = "Could not load models. Check this provider’s key and address."
                }
                // Saved manual IDs stay separate from provider-reported results.
                manual = !account.model.isEmpty && !ids.contains(account.model) && notice != nil
            }
        }
    }

    private var orderedIDs: [String] {
        order.ordered(ids.filter(matches)) { .init(provider: NativeChatProvider.personalID, model: $0) }
    }

    private var runtimeChoices: [NativeChatProvider] {
        let options = providers.filter { $0.id != NativeChatProvider.personalID && matches($0.label + " " + $0.model) }
        return order.ordered(options) { .init(provider: $0.id, model: $0.model) }
    }

    private func modelRow(_ item: ModelOrder.Item, title: String, checked: Bool,
                          identifier: String, select: @escaping () -> Void) -> some View {
        let favorite = order.favorites.contains(item)
        return HStack {
            Button(action: select) {
                HStack {
                    Text(verbatim: title).multilineTextAlignment(.leading)
                    Spacer()
                    if order.recent.contains(item) { Image(systemName: "clock").foregroundStyle(.secondary) }
                    if checked { Image(systemName: "checkmark") }
                }.frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityIdentifier(identifier)
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityValue(checked ? "Selected" : (order.recent.contains(item) ? "Recent" : ""))
            Button { order.toggle(item) } label: {
                Image(systemName: favorite ? "star.fill" : "star").frame(width: 44, height: 44)
            }
            .accessibilityLabel((favorite ? "Unfavorite " : "Favorite ") + title)
        }
        .buttonStyle(.borderless)
    }

    private func row(_ title: String, checked: Bool) -> some View {
        HStack {
            Text(verbatim: title).multilineTextAlignment(.leading)
            Spacer()
            if checked { Image(systemName: "checkmark").accessibilityHidden(true) }
        }
        .frame(minHeight: 44).contentShape(Rectangle())
    }
}
