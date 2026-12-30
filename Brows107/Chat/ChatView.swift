//
//  ChatView.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 30/10/26.
//

import SwiftUI
import PhotosUI
import AVFoundation

/// Chat tab: composer, mode toggles and the thread.
struct ChatView: View {
    @Environment(BrowserStore.self) private var vault
    @Environment(\.colorScheme) private var interfaceScheme
    @State private var galleryAttachToken: PhotosPickerItem?
    @State private var chatPromptIdeas = [
        "Summarize a link I paste", "Find where this photo is from", "Explain a topic step by step",
    ]
    @FocusState private var composerFocused: Bool
    @State private var didDragConversation = false
    @State private var showsVoiceChat = false
    var body: some View {
        @Bindable var vault = vault
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 13) {
                        // Optional active thread, may be missing
                        if let activeThread = vault.currentThread, !activeThread.threadTurns.isEmpty {
                            ForEach(activeThread.threadTurns) { turn in
                                ChatBubble(turn: turn)
                            }
                            if vault.assistantBusy {
                                ChatLoadingIndicator()
                                .padding(.vertical, 10)
                                .accessibilityIdentifier("chat.generating")
                            }
                        } else {
                            emptyConversation
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }.padding(.horizontal, 20).padding(.top, vault.currentThread?.threadTurns.isEmpty == false ? 10.5 : 0).frame(
                        maxWidth: 700
                    ).frame(maxWidth: .infinity)
                }
                .chatInitialScrollAnchor(hasMessages: vault.currentThread?.threadTurns.isEmpty == false)
                .clipped()
                .scrollDismissesKeyboard(.immediately)
                .browsScrollEdgeEffectHidden()
                .simultaneousGesture(TapGesture().onEnded { composerFocused = false })
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in
                    didDragConversation = true
                })
                // The native initial anchor is an estimate while a long LazyVStack is laid out.
                // Align its real end once per history open, never while the reader is dragging.
                .task(id: vault.savedThreadOpenRevision) {
                    didDragConversation = false
                    guard vault.currentThread?.threadTurns.isEmpty == false else { return }
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled, !didDragConversation else { return }
                    proxy.scrollTo("bottom", anchor: .bottom)
                }
                // Scroll for new turns, not for layout changes or manual reading.
                .onChange(of: vault.currentThread?.threadTurns.last?.id) { _, lastTurn in
                    if lastTurn != nil { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
                // follow the value, not the action
                .onChange(of: vault.assistantBusy) { _, isBusy in
                    if isBusy { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
                }
            }
            // SwiftUI can retain the scroll offset when the tab swaps histories.
            // Start a new scroll view only when the conversation identity changes.
            .id(vault.currentThread?.id)
            inputDeck
                // Spacing from the design
                .padding(.horizontal, 12)
                // breathing room
                .padding(.bottom, Self.keyboardGap)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        // background goes behind everything
        .background {
            ClearHostBackdrop().ignoresSafeArea()
        }
        .overlay(alignment: .bottomLeading) {
            if vault.modalLane == .models {
                ModelPickerView()
                    .padding(.leading, 20).padding(.bottom, 142)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(2)
            }
        }
        .animation(.smooth(duration: 0.24), value: vault.modalLane == .models)
        .fullScreenCover(isPresented: $showsVoiceChat) {
            VoiceChatView()
        }
        .onChange(of: galleryAttachToken) { _, item in
            Task {
                var transferBlob: Data?
                do {
                    transferBlob = try await item?.loadTransferable(type: Data.self)
                } catch {
                    print("gallery attach failed: \(error)")
                }
                if let transferBlob,
                    let pickedBitmap = UIImage(data: transferBlob)
                {
                    vault.attachedPhoto = pickedBitmap
                }
            }
        }
    }

    // keeps keyboard gap
    private static let keyboardGap: CGFloat = 4

    // empty conversation row
    private var emptyConversation: some View {
        VStack(alignment: .leading, spacing: 0) {
            BrandMark(assetName: "chat_mark", markSide: 52)
            Text("How can I help?").font(.ui(28)).browsExactLineHeight(34).foregroundStyle(.primary).padding(.top, 18)
            Text("Ask anything, or start from a suggestion below.").font(.ui(15)).browsExactLineHeight(20)
                .foregroundStyle(.secondary).padding(.top, 6)
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    // rows are keyed by id so animations stay stable
                    ForEach(chatPromptIdeas, id: \.self) { suggestion in
                        // tap handler below
                        Button {
                            vault.composerDraft = suggestion
                            DispatchQueue.main.async { composerFocused = true }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: promptIdeaIcon(for: suggestion)).font(.ui(15)).foregroundStyle(
                                    Palette.brandInk
                                ).frame(width: 28, height: 28)
                                Text(LocalizedStringKey(suggestion)).font(.ui(16)).foregroundStyle(.primary).lineLimit(1)
                                Spacer(minLength: 0)
                            }.padding(.horizontal, 16).frame(height: 54).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        if suggestion != chatPromptIdeas.last {
                            Rectangle().fill(Color(uiColor: .separator)).frame(height: 1).padding(.leading, 52)
                        }
                    }
                }
                .frame(width: geometry.size.width + 40, height: geometry.size.height)
                // background goes behind everything
                .background(Palette.canvasView, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                .offset(x: -20)    
            }
            .frame(height: 164)
            // breathing room 
            .padding(.top, 24)
            // Plain button, styling comes from the modifiers
            Button {
                shufflePromptIdeas()
            } label: {
                Label("Shuffle suggestions", systemImage: "shuffle").font(.ui(13)).foregroundStyle(
                    Color(uiColor: .secondaryLabel))
            }.padding(.top, 14)
        }.padding(.top, 40)
    }

    // input deck row
    private var inputDeck: some View {
        @Bindable var vault = vault
        let canSend = !vault.assistantBusy && (!vault.composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vault.attachedPhoto != nil)
        return VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Button {
                        vault.modalLane = .models
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "chevron.down")
                                .font(.ui(15, weight: .regular))
                                .foregroundStyle(Palette.brandInk)
                            Text(LocalizedStringKey(vault.assistantModel))
                                .font(.ui(15))
                                .tracking(-0.23)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .padding(.leading, 14)
                        .padding(.trailing, 16)
                        .frame(height: 40)
                        .background {
                            Capsule()
                                .fill(Palette.composerChip)
                                .shadow(color: Color.black.opacity(0.10), radius: 6, x: 0, y: 2)
                        }
                        .overlay(Capsule().stroke(Color.primary.opacity(0.045), lineWidth: 0.5))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("AI model: \(vault.assistantModel)")
                    .accessibilityIdentifier("chat.modelPicker")
                    if vault.assistantModel == "Pro" {
                        modeToggle(headingText: "Web search", iconName: "globe", active: vault.webLookup) { vault.webLookup.toggle() }
                    }
                }
                .background(Color.clear)
            }
            .frame(height: 52)
            .scrollClipDisabled()
            .scrollContentBackground(.hidden)
            // background goes behind everything
            .background(Color.clear)
            .browsScrollEdgeEffectHidden()
            if let attachedBitmap = vault.attachedPhoto {
                HStack {  
                    ZStack(alignment: .topTrailing) {
                        Image(uiImage: attachedBitmap)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        Button {
                            vault.attachedPhoto = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.ui(10, weight: .bold))
                                .foregroundStyle(.white)
                                // fixed size from the design
                                .frame(width: 18, height: 18)
                                .background(Color.black.opacity(0.55), in: Circle())
                        }
                        .buttonStyle(.plain)
                        .padding(4)
                        .accessibilityLabel("Remove photo")
                    }
                    Spacer(minLength: 0)
                }
                .fixedSize(horizontal: false, vertical: true)
                // breathing room
                .padding(.top, 12)
            }
            HStack(alignment: .center, spacing: 12) {
                PhotosPicker(selection: $galleryAttachToken, matching: .images) {
                    Image(systemName: "plus.circle")
                        .font(.ui(20, weight: .regular))
                        .foregroundStyle(Color(uiColor: .tertiaryLabel))
                        // fixed size from the design
                        .frame(width: 24, height: 34)
                }
                TextField("Message", text: $vault.composerDraft, axis: .vertical)
                    .lineLimit(1...5)
                    .font(.ui(17))
                    .foregroundStyle(.primary)
                    .focused($composerFocused)
                    .submitLabel(.send)
                    .onSubmit { vault.submitComposer() }
                    .padding(.vertical, 6)
                    .accessibilityIdentifier("chat.input")
                if canSend {
                    Button {
                        vault.submitComposer()
                        composerFocused = false
                    } label: {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(Color.white)
                            .frame(width: 34, height: 34)
                            .background(Palette.brandInk, in: Circle())
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Send")
                    .accessibilityIdentifier("chat.send")
                } else {
                    Button {
                        composerFocused = false
                        showsVoiceChat = true
                    } label: {
                        Image(systemName: "waveform")
                            .font(.ui(17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 38, height: 38)
                            .background(Palette.brandInk, in: Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Voice chat")
                    .accessibilityIdentifier("chat.voiceChat")
                }
            }
            .padding(6)
            // Breathing room
            .padding(.leading, 8)    
            .background(Palette.canvasView, in: Capsule())
            .overlay(Capsule().stroke(Palette.brandInk.opacity(interfaceScheme == .dark ? 0.28 : 0.18)))
            .frame(minHeight: 52)
            // Spacing from the design
            .padding(.top, 12)
            Spacer(minLength: 8).frame(height: 8)
            Text("AI can make mistakes. Check important details.").font(.ui(11)).foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
        }
        .padding(.horizontal, 12)
        .padding(.top, 12)    
        // Breathing room
        .padding(.bottom, 10)
        .background(Color.clear)
    }
}

private struct ChatLoadingIndicator: View {
    @State private var activeDot = 0

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(Color(uiColor: .secondaryLabel).opacity(activeDot == index ? 0.9 : 0.35))
                    .frame(width: 6, height: 6)
                    .scaleEffect(activeDot == index ? 1.12 : 0.82)
                    .animation(.easeInOut(duration: 0.22), value: activeDot)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(Palette.composerChip, in: Capsule())
        .accessibilityLabel("Assistant is responding")
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(260))
                guard !Task.isCancelled else { return }
                activeDot = (activeDot + 1) % 3
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func chatInitialScrollAnchor(hasMessages: Bool) -> some View {
        if #available(iOS 18.0, *) {
            self.defaultScrollAnchor(hasMessages ? .bottom : .top, for: .initialOffset)
        } else {
            self.defaultScrollAnchor(hasMessages ? .bottom : .top)
        }
    }
}

// MARK: Helpers
extension ChatView {
    @ViewBuilder
    private func modeToggle(headingText: String, iconName: String, active: Bool, action: @escaping () -> Void) -> some View {
        // work out the button
        let button = Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.ui(15, weight: .regular))
                    .foregroundStyle(active ? Color.white : Color(uiColor: .secondaryLabel))
                Text(LocalizedStringKey(headingText))
                    .font(.ui(15, weight: active ? .medium : .regular))
                    .tracking(-0.23)
                    .foregroundStyle(active ? Color.white : Color(uiColor: .secondaryLabel))
                    .lineLimit(1)
            }
            // Breathing room
            .padding(.leading, 14)
            // breathing room
            .padding(.trailing, 16)
            .frame(height: 40)
            .fixedSize(horizontal: true, vertical: false)
            .background {
                Capsule()
                    .fill(active ? Palette.brandInk : Palette.canvasView)
                    .shadow(color: Color.black.opacity(0.10), radius: 6, x: 0, y: 2)
            }
            .overlay(Capsule().stroke(active ? Palette.brandInk : Color.primary.opacity(0.045), lineWidth: 0.5))
        }
        if headingText == "Think" {
            button.buttonStyle(.plain).contextMenu {
                Button("Choose AI model", systemImage: "sparkles") { vault.modalLane = .models }
            }
        } else {
            button.buttonStyle(.plain)
        }
    }
    // Picks a new set of starter prompts.
    private func shufflePromptIdeas() {
        var nextOrder = chatPromptIdeas.shuffled()
        if nextOrder == chatPromptIdeas, nextOrder.count > 1 {
            nextOrder.append(nextOrder.removeFirst())
        }
        withAnimation(.snappy(duration: 0.2)) { chatPromptIdeas = nextOrder } 
    }


    private func promptIdeaIcon(for suggestion: String) -> String {
        // map the state to what we show
        switch suggestion {
        case "Summarize a link I paste": "link"
        case "Find where this photo is from": "photo.on.rectangle"
        default: "book"
        }
    }
}


/// Turns markdown-ish answers into plain text for copy / share.
enum ChatAnswerText {
    // Plain
    static func plain(_ draftText: String) -> String {
        var slot = draftText
        let patterns = [
            #"\[[^\]]*\]\s*\(https?://[^)]*\)"#,
            #"https?://\S+"#,
            #"\(\s*Source:[^)]*\)"#,
            #"\(\s*\)"#,
        ]
        // one pass over the pattern items
        for pattern in patterns {
            // need expression to go on
            guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { continue }
            slot = expression.stringByReplacingMatches(in: slot, range: NSRange(slot.startIndex..., in: slot), withTemplate: "")
        }
        slot = slot.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        slot = slot.replacingOccurrences(of: " +([.,;:!?])", with: "$1", options: .regularExpression)
        slot = slot.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return slot.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Full duplex voice conversation backed by a Dola Realtime session.
@MainActor
private struct VoiceChatView: View {
    @Environment(BrowserStore.self) private var vault
    @Environment(\.dismiss) private var dismiss
    @StateObject private var audio = DolaRealtimeAudioClient()
    @State private var remoteChatID: String?
    @State private var sessionID: String?
    @State private var startedAt: Date?
    @State private var isEnding = false
    @State private var didComplete = false

    @State private var captionsOn = false

    private let secondaryText = Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.6)

    var body: some View {
        GeometryReader { geo in
            ZStack {
                voiceBackdrop
                orb
                    .position(x: geo.size.width / 2, y: 350)
                VStack(spacing: 0) {
                    header
                        .padding(.horizontal, 16)
                        .padding(.top, 0)
                    Spacer(minLength: 0)
                }
                statusBlock
                    .frame(width: geo.size.width)
                    .position(x: geo.size.width / 2, y: isSpeaking && captionsOn ? 572 : 546)
                if audio.isReconnecting {
                    weakConnectionBanner
                        .frame(width: geo.size.width - 32)
                        .position(x: geo.size.width / 2, y: 668)
                }
                controls
                    .position(x: geo.size.width / 2, y: geo.size.height - 130 + 46)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .background(Color.white.ignoresSafeArea())
        .task { await connect() }
        .onChange(of: audio.phase) { _, phase in
            if case .failed(let reason) = phase { vault.bannerText = reason }
        }
        .onDisappear {
            if !didComplete { finishAndClose() }
        }
    }

    private var voiceBackdrop: some View {
        ZStack {
            Color.white
            Circle().fill(Palette.rgb(0x00B8F5).opacity(0.35)).frame(width: 400, height: 330).blur(radius: 140)
                .offset(x: 130, y: -330)
            Circle().fill(Palette.rgb(0x0066FF).opacity(0.30)).frame(width: 360, height: 300).blur(radius: 150)
                .offset(x: -140, y: -350)
            Circle().fill(Palette.rgb(0x2894FF).opacity(0.25)).frame(width: 440, height: 280).blur(radius: 140)
                .offset(x: -30, y: -300)
        }
        .ignoresSafeArea()
    }

    private var header: some View {
        HStack {
            Button {
                finishAndClose()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.ui(16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .background(Color.white, in: Circle())
                    .shadow(color: Color(red: 0, green: 0x1A / 255, blue: 0x4D / 255).opacity(0.10), radius: 8, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close voice chat")
            Spacer()
            Text("Live").font(.ui(17, weight: .semibold))
            Spacer()
            Color.clear.frame(width: 44, height: 44).accessibilityHidden(true)
        }
    }

    private var orbDimmed: Bool { audio.isMuted || audio.isReconnecting || audio.phase == .connecting }

    private var orb: some View {
        let core: CGFloat = {
            if audio.isReconnecting || audio.isMuted { return 180 }
            switch audio.phase {
            case .connecting: return 150
            case .speaking: return 240
            case .thinking: return 170
            default: return 210
            }
        }()
        let gray = audio.isMuted || audio.isReconnecting
        return ZStack {
            if audio.phase == .speaking, !gray {
                Circle().fill(Palette.brandInk.opacity(0.06)).frame(width: 350, height: 350)
                Circle().fill(Palette.brandInk.opacity(0.08)).frame(width: 296, height: 296)
            } else if audio.phase == .listening, !gray {
                Circle().fill(Palette.brandInk.opacity(0.08)).frame(width: 262, height: 262)
            }
            Circle()
                .fill(Palette.brandInk.opacity(0.35))
                .frame(width: core + 30, height: core + 30)
                .blur(radius: 48)
            Circle()
                .fill(
                    gray
                        ? LinearGradient(colors: [Palette.rgb(0xD1D9E5), Palette.rgb(0x99A6BA)], startPoint: .top, endPoint: .bottom)
                        : LinearGradient(colors: [Palette.rgb(0x9ED1FF), Palette.rgb(0x0066FF)], startPoint: .top, endPoint: .bottom)
                )
                .frame(width: core, height: core)
                .opacity(audio.phase == .connecting && !gray ? 0.9 : 1)
            Circle()
                .fill(Color.white.opacity(0.85))
                .frame(width: core * 0.45, height: core * 0.45)
                .blur(radius: 36)
                .offset(x: -core * 0.12, y: -core * 0.05)
        }
        .scaleEffect(isListening && !gray ? 1.04 : 1)
        .animation(.easeInOut(duration: 1).repeatForever(autoreverses: true), value: isListening)
        .animation(.smooth(duration: 0.35), value: core)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var statusBlock: some View {
        VStack(spacing: 8) {
            if audio.isReconnecting {
                Text("Reconnecting…").font(.ui(22, weight: .semibold))
                Text("Your conversation is saved").font(.ui(15)).foregroundStyle(secondaryText)
            } else if audio.isMuted {
                Text("You’re muted").font(.ui(22, weight: .semibold))
                Text("Tap Unmute to keep talking").font(.ui(15)).foregroundStyle(secondaryText)
            } else {
                switch audio.phase {
                case .connecting:
                    Text("Connecting…").font(.ui(22, weight: .semibold))
                    Text("This takes a second").font(.ui(15)).foregroundStyle(secondaryText)
                case .listening:
                    Text("Listening").font(.ui(22, weight: .semibold))
                    Text(audio.latestUserText.isEmpty ? String(localized: "Talk naturally. The assistant will answer out loud.") : "“\(audio.latestUserText)”")
                        .font(.ui(15)).foregroundStyle(secondaryText)
                        .multilineTextAlignment(.center).lineLimit(2)
                case .thinking:
                    Text("Searching the web")
                        .font(.ui(14, weight: .medium))
                        .padding(.horizontal, 18)
                        .frame(height: 36)
                        .background(Color.white, in: Capsule())
                        .shadow(color: Color(red: 0, green: 0x1A / 255, blue: 0x4D / 255).opacity(0.10), radius: 8, y: 4)
                case .speaking:
                    if captionsOn, !audio.latestAssistantText.isEmpty {
                        Text(audio.latestAssistantText)
                            .font(.ui(20, weight: .medium))
                            .multilineTextAlignment(.center)
                            .lineLimit(4)
                    }
                    Text("Speak to interrupt")
                        .font(.ui(13))
                        .foregroundStyle(Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.3))
                        .padding(.top, 4)
                case .failed(let reason):
                    Text("Voice chat paused").font(.ui(22, weight: .semibold))
                    Text(LocalizedStringKey(reason)).font(.ui(15)).foregroundStyle(secondaryText).multilineTextAlignment(.center)
                case .ended:
                    Text("Voice chat ended").font(.ui(22, weight: .semibold))
                    Text("Your conversation has been saved.").font(.ui(15)).foregroundStyle(secondaryText)
                }
            }
        }
        .padding(.horizontal, 28)
    }

    private var weakConnectionBanner: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Weak connection").font(.ui(15, weight: .semibold))
            Text("We’ll continue as soon as you’re back").font(.ui(13)).foregroundStyle(secondaryText)
        }
        .padding(.horizontal, 18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 72)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color(red: 0, green: 0x1A / 255, blue: 0x4D / 255).opacity(0.10), radius: 8, y: 4)
    }

    private var controls: some View {
        HStack(spacing: 0) {
            controlButton(
                icon: audio.isMuted ? "mic.slash.fill" : "mic.fill",
                title: audio.isMuted ? "Unmute" : "Mute",
                fill: audio.isMuted ? Color.black : Color.white,
                tint: audio.isMuted ? Color.white : Color.black
            ) {
                audio.setMuted(!audio.isMuted)
            }
            Spacer()
            controlButton(
                icon: "captions.bubble.fill", title: "Captions",
                fill: captionsOn ? Palette.brandInk : Color.white,
                tint: captionsOn ? Color.white : Color.black
            ) {
                captionsOn.toggle()
            }
            Spacer()
            controlButton(icon: "xmark", title: "End", fill: Palette.rgb(0xFF3B30), tint: .white) {
                finishAndClose()
            }
            .disabled(isEnding)
            .opacity(isEnding ? 0.55 : 1)
        }
        .padding(.horizontal, 60)
    }

    private func controlButton(
        icon: String, title: String, fill: Color, tint: Color, action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(tint)
                    .frame(width: 64, height: 64)
                    .background(fill, in: Circle())
                    .shadow(color: Color(red: 0, green: 0x1A / 255, blue: 0x4D / 255).opacity(0.10), radius: 8, y: 4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(LocalizedStringKey(title))
            Text(LocalizedStringKey(title)).font(.ui(12)).foregroundStyle(secondaryText)
        }
        .frame(width: 88)
    }

    private var isListening: Bool { audio.phase == .listening }
    private var isSpeaking: Bool { audio.phase == .speaking }

    private func connect() async {
        do {
            let created = try await vault.createVoiceRealtimeSession()
            remoteChatID = created.remoteChatID
            sessionID = created.session.sessionID
            try await audio.connect(using: created.session)
            startedAt = .now
        } catch is CancellationError {
            dismiss()
        } catch {
            if (error as? APIError) == .balance { vault.presentTokenPaywall() }
            vault.bannerText = error.localizedDescription
            if sessionID != nil { finishAndClose() } else { dismiss() }
        }
    }

    private func finishAndClose() {
        guard !isEnding else { return }
        isEnding = true
        let turns = finishSession()
        guard let remoteChatID, let sessionID else {
            dismiss()
            return
        }
        let duration = startedAt.map { max(1, Int(Date().timeIntervalSince($0).rounded(.up))) } ?? 0
        Task {
            do {
                try await vault.completeVoiceRealtimeSession(
                    remoteChatID: remoteChatID, sessionID: sessionID, durationSeconds: duration, turns: turns)
            } catch {
                if (error as? APIError) == .balance { vault.presentTokenPaywall() }
                vault.bannerText = error.localizedDescription
            }
            dismiss()
        }
    }

    @discardableResult
    private func finishSession() -> [DolaRealtimeTurn] {
        guard !didComplete else { return audio.turns }
        didComplete = true
        return audio.end()
    }
}

/// Message bubble with actions under assistant replies.  
struct ChatBubble: View {
    // current turn
    let turn: ChatMessage
    @Environment(BrowserStore.self) private var vault
    @State private var expanded = false
    @State private var liked = false
    @State private var feedbackPresented = false
    @StateObject private var speech = NativeSpeechPlayer()
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if turn.fromVisitor {
                HStack {
                    Spacer(minLength: 40)
                    VStack(alignment: .trailing, spacing: 8) {
                        if let payloadBytes = turn.inlinePhotoBytes, let inlineBitmap = UIImage(data: payloadBytes) {
                            Image(uiImage: inlineBitmap).resizable().scaledToFit().frame(maxWidth: 220, maxHeight: 220).clipShape(
                                RoundedRectangle(cornerRadius: 16))
                        }
                        if !turn.messageBody.isEmpty {
                            Text(turn.messageBody)
                                .font(.ui(17))
                                .foregroundStyle(Palette.visitorInk)
                                .padding(.horizontal, 16)
                                // spacing from the design
                                .padding(.vertical, 12)
                                .background(Palette.brandWash, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                                // spacing from the design
                                .padding(.trailing, 0.7)
                        }
                    }
                }
            } else {
                if !turn.citationPages.isEmpty {
                    Button {
                        self.expanded.toggle()
                    } label: {
                        HStack(spacing: 6) { 
                            Image(systemName: "link").foregroundStyle(Color(uiColor: .tertiaryLabel))
                            Text("Referenced \(turn.citationPages.count) sources").foregroundStyle(
                                Color(uiColor: .secondaryLabel))
                            Image(systemName: "chevron.down")
                                .font(.ui(11))
                                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                                .rotationEffect(.degrees(expanded ? 180 : 0))
                        }
                        .font(.ui(12)) 
                    }
                    .buttonStyle(.plain)
                    // fixed size from the design
                    .frame(height: 20, alignment: .leading)
                    if expanded {
                        VStack(spacing: 0) {
                            // Rows are keyed by id so animations stay stable
                            ForEach(Array(turn.citationPages.enumerated()), id: \.element.id) { index, source in
                                if index > 0 {
                                    Rectangle().fill(Color(uiColor: .separator)).frame(height: 1).padding(.leading, 46)
                                }
                                // plain button, styling comes from the modifiers
                                Button {
                                    vault.navigateInput(source.pageURL.absoluteString)
                                } label: {
                                    HStack(spacing: 10) {
                                        Text("\(index + 1)")
                                            .font(.ui(11, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .frame(width: 22, height: 22)
                                            .background(Palette.brandInk, in: RoundedRectangle(cornerRadius: 6))
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(source.pageTitle).font(.ui(15)).tracking(-0.23).foregroundStyle(
                                                .primary
                                            ).lineLimit(2)
                                            Text(source.pageURL.host ?? "").font(.ui(12)).foregroundStyle(
                                                Color(uiColor: .secondaryLabel)
                                            ).lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 14)
                                    // Fixed size from the design
                                    .frame(height: 59)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        // spacing from the design
                        .padding(.top, 8)
                    }
                    Spacer().frame(height: 10)
                }
                Text(ChatAnswerText.plain(turn.messageBody))
                    .font(.ui(17))
                    .browsExactLineHeight(22)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .contextMenu {
                        Button(
                            liked ? String(localized: "Liked") : String(localized: "Helpful"),
                            systemImage: liked ? "hand.thumbsup.fill" : "hand.thumbsup"
                        ) {
                            self.liked.toggle()
                        }
                        .tint(liked ? Palette.brandInk : nil)
                        Button("Report answer", systemImage: "hand.thumbsdown") { feedbackPresented = true }
                    }
                if !turn.citationPages.isEmpty {
                    Spacer().frame(height: 8)
                    HStack(spacing: 4) {
                        // rows are keyed by id so animations stay stable
                        ForEach(Array(turn.citationPages.prefix(3).enumerated()), id: \.offset) { index, citationPage in
                            // tap handler below
                            Button {
                                vault.navigateInput(citationPage.pageURL.absoluteString)
                            } label: {
                                Text("\(index + 1)")
                                    .font(.ui(11))
                                    .foregroundStyle(Palette.brandInk)
                                    // Breathing room
                                    .padding(.horizontal, 5)
                                    .frame(height: 15)
                                    // background fill
                                    .background(Palette.brandWash, in: RoundedRectangle(cornerRadius: 5))
                            }    
                            .buttonStyle(.plain)
                            .accessibilityLabel("Source \(index + 1): \(citationPage.pageTitle)")
                        }
                    }
                }
                Spacer().frame(height: 14)
                HStack(spacing: 8) {
                    actionButton(
                        speech.isSpeaking ? String(localized: "Stop speaking") : String(localized: "Read aloud"),
                        iconName: speech.isSpeaking ? "stop.fill" : "speaker.wave.2"
                    ) {
                        self.speech.toggle(ChatAnswerText.plain(turn.messageBody))  
                    }
                    ShareLink(item: ChatAnswerText.plain(turn.messageBody)) {
                        actionIcon("Share", iconName: "square.and.arrow.up")
                    }
                    Button("Copy", systemImage: "doc.on.doc") {
                        vault.copyTextToPasteboard(ChatAnswerText.plain(turn.messageBody))
                    }
                    .labelStyle(.iconOnly)
                    .font(.ui(14))
                    // size matches the mock
                    .frame(width: 36, height: 36)
                    .background(Palette.raisedFill, in: Circle())
                    actionButton("Regenerate", iconName: "arrow.clockwise") { vault.regenerateAssistant() }
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color(uiColor: .secondaryLabel))
            }
        }
        .padding(.vertical, turn.fromVisitor ? 6 : 0)
        .sheet(isPresented: $feedbackPresented) { FeedbackView() }
        // cleanup
        .onDisappear { speech.stop() }
    }
}


// MARK: - Helpers
extension ChatBubble {
    // Action button
    private func actionButton(_ headingText: String, iconName: String, action: @escaping () -> Void) -> some View {
        // plain button, styling comes from the modifiers
        Button(LocalizedStringKey(headingText), systemImage: iconName, action: action)
            .labelStyle(.iconOnly)
            .font(.ui(14))
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .frame(width: 36, height: 36)
            .background(Palette.raisedFill, in: Circle())
    }

    // action icon
    private func actionIcon(_ headingText: String, iconName: String) -> some View {
        Image(systemName: iconName)
            .font(.ui(14))
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .frame(width: 36, height: 36)
            .background(Palette.raisedFill, in: Circle())
            .accessibilityLabel(LocalizedStringKey(headingText))
    }
}

@MainActor
final class NativeSpeechPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    enum ListenState: Equatable { case idle, playing, paused, finished, failed }

    @Published private(set) var isSpeaking = false
    /// Listen player (4287:33228 / 33319 / 33410 / 33508).
    @Published private(set) var listenState: ListenState = .idle
    @Published private(set) var listenTitle = ""
    @Published private(set) var listenFromSelection = true
    @Published private(set) var spokenCharacters = 0
    @Published private(set) var speed: Float = 1
    private(set) var listenText = ""
    private let synthesizer = AVSpeechSynthesizer()
    private var utteranceOffset = 0
    private var restarting = false
    /// True while Listen holds a .playback session it set up itself (so it plays with the silent switch on).
    private var holdsSpokenAudioSession = false

    static let speeds: [Float] = [0.75, 1, 1.25, 1.5, 2]

    override init() {
        super.init()
        synthesizer.delegate = self
        // Speak through our own AVAudioSession so the .playback category below applies to Listen.
        synthesizer.usesApplicationAudioSession = true
    }

    /// The default session category obeys the ring/silent switch; .playback + .spokenAudio does not.
    /// A running voice chat or dictation (.playAndRecord) already plays through the switch, so it is left alone.
    private func claimSpokenAudioSession() {
        let session = AVAudioSession.sharedInstance()
        guard session.category != .playAndRecord else { return }
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
            holdsSpokenAudioSession = true
        } catch {
            AppDiagnosticsLog.failure("listen audio-session claim failed error=\(error.localizedDescription)")
        }
    }

    /// Hands audio back to other apps once Listen is really done (not on pause or speed change).
    private func releaseSpokenAudioSession() {
        guard holdsSpokenAudioSession else { return }
        holdsSpokenAudioSession = false
        Task.detached(priority: .utility) {
            // Only drop the session if nobody switched it to voice chat / dictation meanwhile.
            let session = AVAudioSession.sharedInstance()
            guard session.category == .playback else { return }
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    var listenVisible: Bool { listenState != .idle }
    var totalCharacters: Int { (listenText as NSString).length }
    var progress: Double {
        guard totalCharacters > 0 else { return 0 }
        if listenState == .finished { return 1 }
        return min(1, Double(spokenCharacters) / Double(totalCharacters))
    }
    /// Rough duration: about 15 characters a second at 1×.
    private func seconds(forCharacters count: Int) -> Int {
        Int((Double(count) / (15.0 * Double(speed))).rounded())
    }
    var timeLabel: String {
        let total = seconds(forCharacters: totalCharacters)
        let done = listenState == .finished ? total : min(total, seconds(forCharacters: spokenCharacters))
        func fmt(_ v: Int) -> String { String(format: "%d:%02d", v / 60, v % 60) }
        return "\(fmt(done)) / \(fmt(total))"
    }

    // Flips it
    func toggle(_ text: String) {
        if isSpeaking {
            stop()
            return
        }
        speak(text)
    }

    /// Starts the Listen player for a selection or the whole page.
    func startListening(_ text: String, fromSelection: Bool) {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        listenText = clean
        listenFromSelection = fromSelection
        listenTitle = fromSelection ? String(localized: "Selected text") : String(localized: "This page")
        spokenCharacters = 0
        utteranceOffset = 0
        guard !clean.isEmpty else {
            listenState = .failed
            isSpeaking = false
            return
        }
        speak(clean)
        listenState = .playing
    }

    private func speak(_ text: String) {
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
        let utterance = AVSpeechUtterance(string: text)
        let hasCyrillic = text.unicodeScalars.contains { (0x0400...0x052F).contains($0.value) }
        let language = hasCyrillic ? "ru-RU" : (Locale.preferredLanguages.first ?? Locale.current.identifier)
        utterance.voice = AVSpeechSynthesisVoice(language: language) ?? AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = min(AVSpeechUtteranceMaximumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * speed)
        isSpeaking = true
        claimSpokenAudioSession()
        synthesizer.speak(utterance)
    }

    func pauseListening() {
        guard listenState == .playing else { return }
        synthesizer.pauseSpeaking(at: .word)
        listenState = .paused
        isSpeaking = false
    }

    func resumeListening() {
        switch listenState {
        case .paused:
            claimSpokenAudioSession()
            synthesizer.continueSpeaking()
            listenState = .playing
            isSpeaking = true
        case .finished, .failed:
            startListening(listenText, fromSelection: listenFromSelection)
        default:
            break
        }
    }

    func setSpeed(_ value: Float) {
        guard value != speed else { return }
        speed = value
        guard listenState == .playing || listenState == .paused else { return }
        let wasPaused = listenState == .paused
        let ns = listenText as NSString
        let offset = min(spokenCharacters, ns.length)
        restarting = true
        synthesizer.stopSpeaking(at: .immediate)
        restarting = false
        utteranceOffset = offset
        let rest = ns.substring(from: offset)
        guard !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            listenState = .finished
            return
        }
        speak(rest)
        if wasPaused {
            synthesizer.pauseSpeaking(at: .word)
            listenState = .paused
            isSpeaking = false
        } else {
            listenState = .playing
        }
    }

    func retryListening() {
        startListening(listenText, fromSelection: listenFromSelection)
    }

    func closeListening() {
        stop()
        listenState = .idle
        listenText = ""
        spokenCharacters = 0
    }

    // stops it
    func stop() {
        synthesizer.stopSpeaking(at: .immediate)
        isSpeaking = false
        releaseSpokenAudioSession()
        if listenState == .playing || listenState == .paused { listenState = .finished }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString characterRange: NSRange, utterance: AVSpeechUtterance
    ) {
        let location = characterRange.location
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.spokenCharacters = self.utteranceOffset + location
        }
    }

    // speech synthesizer
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.isSpeaking = false
            if self.listenState == .playing {
                self.spokenCharacters = self.totalCharacters
                self.listenState = .finished
            }
            if !self.synthesizer.isSpeaking { self.releaseSpokenAudioSession() }
        }
    }

    // speech synthesizer
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            guard let self, !self.restarting else { return }
            self.isSpeaking = false
        }
    }
}
