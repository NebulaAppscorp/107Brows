//
//  PageAIView.swift
//  Brows107 
//
//  Created by Aleksandra Savchuk on 09/11/26.
//

import SwiftUI
@preconcurrency import Translation
import NaturalLanguage

/// Where the page-AI sheet is: asking, generating, answered, failed.
private enum PageAIPhase: Equatable {
    case panel, generating, stopped, offline, answer, error, notOnPage
}

/// Bottom sheet that summarises or asks about the current page.
struct PageAIView: View {
    // web lane
    let webLane: WebSession
    @Environment(BrowserStore.self) private var vault
    @Environment(\.dismiss) private var dismissSheet
    @State private var assistStage: PageAIPhase = .panel
    @State private var pendingAction: String?
    @State private var followUp = ""
    @State private var assistWorkUnit: Task<Void, Never>?
    @State private var feedbackPresented = false
    @State private var harvestedPageText = ""
    @State private var citationsExpanded = false
    @State private var assistReply: AIReply?
    @State private var answerLiked = false
    @State private var remoteChatID = UUID().uuidString
    private static let shortDetent = PresentationDetent.height(443)
    // sheet detent
    @State private var sheetDetent: PresentationDetent = PageAIView.shortDetent
    @State private var didSeed = false
    @State private var selectedPassage: String?
    @State private var pageTextPrimed = false
    @State private var assistErrorDetail = String(localized: "Something went wrong on our side. Try again in a moment.")
    /// The question or action this answer belongs to (shown under "YOUR QUESTION").
    @State private var askedQuestion: String?

    private var review: String { vault.launchScenario ?? "" }
    private var headingText: String { assistStage == .panel ? "AI" : vault.pageAssistKind }
    private var k: CGFloat { sheetDetent == Self.shortDetent ? 1 / 0.96 : 1 }
    // Scales a design point to the sheet width (sheets render slightly inset).
    private func u(_ v: CGFloat) -> CGFloat { v * k }

    var body: some View {
        VStack(spacing: 0) {
            sheetTitleBar.padding(.top, sheetDetent == Self.shortDetent ? u(19) : 20)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    contextChip.padding(.bottom, assistStage == .answer ? u(14) : u(5))
                    stageBody
                }.padding(.horizontal, sheetDetent == Self.shortDetent ? u(18) : 20).padding(
                    .top, sheetDetent == Self.shortDetent ? u(5) : 0)
            }
            inputDeck
        } 
        .ignoresSafeArea(.container, edges: sheetDetent == Self.shortDetent ? .bottom : [])
        .animation(.smooth(duration: 0.3), value: assistStage)
        .overlay(alignment: .top) {
            if vault.copyToastVisible {
                Label { 
                    Text("Copied")
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(Palette.brandInk)
                }
                .font(.ui(15, weight: .semibold))
                .foregroundStyle(.primary)
                // Spacing from the design
                .padding(.horizontal, 17)
                // spacing from the design
                .padding(.vertical, 11)
                // background fill
                .background(.regularMaterial, in: Capsule())
                // overlay lives outside the layout
                .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.7))
                .shadow(color: .black.opacity(0.12), radius: 15, y: 6)
                // spacing from the design
                .padding(.top, 48)
                .transition(.move(edge: .top).combined(with: .opacity))
                .allowsHitTesting(false)
                .zIndex(20)
            }
        }
        .sheet(isPresented: $feedbackPresented) { FeedbackView() }
        // kicked off here so it cancels with the view
        .task {
            primeScenarioPhase()
            // Suspends here
            await primePageText()
        }
        .onDisappear { assistWorkUnit?.cancel() }
        .presentationDetents([Self.shortDetent, .large], selection: $sheetDetent)
        .presentationDragIndicator(.visible)
    }


    private func primeScenarioPhase() {
        guard !didSeed else { return }
        didSeed = true
        switch review {
        case "answer", "answer-sources", "answer-streaming", "feedback", "feedback-sent", "feedback-error":
            assistStage = .answer
            sheetDetent = .large
        case "answer-medium", "answer-citation", "ai-quota":
            assistStage = review == "ai-quota" ? .panel : .answer
            sheetDetent = Self.shortDetent
        case "answer-error":
            assistStage = .error
            sheetDetent = .large
            pendingAction = "Summarize this page"
        case "answer-notonpage":
            assistStage = .notOnPage
            sheetDetent = .large
        case "generating": assistStage = .generating
        case "gen-stopped": assistStage = .stopped
        case "gen-offline", "ai-offline": assistStage = .offline
        default:
            if vault.launchScenario == nil, LinkPulse.singleton.linkSevered { assistStage = .offline }
        }
        if assistStage != .panel { vault.pageAssistKind = "Summary" }
        if review == "answer-sources" { citationsExpanded = true }
        if review.hasPrefix("feedback") { feedbackPresented = true }
        if let selection = vault.quotedSpan?.trimmingCharacters(in: .whitespacesAndNewlines), !selection.isEmpty {
            vault.quotedSpan = nil
            selectedPassage = selection
            pendingAction = "Explain this passage:\n\(selection)"
        }
    }

    // Grabs the readable text once before the first question.
    private func primePageText() async {
        // bail out early if there is nothing to do
        guard vault.launchScenario == nil else { return }
        // async hop, keep the work above it cheap
        let fullPageText = await webLane.harvestReadableText()
        // suspends here until the result is back
        let quotedSnippet = await webLane.selectedText()
        if !quotedSnippet.isEmpty { selectedPassage = quotedSnippet }
        harvestedPageText =
            fullPageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? (selectedPassage ?? "") : fullPageText
        pageTextPrimed = true
        if assistStage == .panel, let pendingAction {
            runPageAIAction(pendingAction)
        }  
    }

    private var sheetTitleBar: some View {
        HStack(spacing: u(10)) {
            Text(LocalizedStringKey(headingText)).font(.ui(u(20), weight: .regular)).foregroundStyle(.primary)
            Spacer(minLength: u(10))
            Button {
                dismissSheet()
            } label: {
                Image(systemName: "checkmark")
                    .font(.ui(u(17), weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: u(44), height: u(44))
                    .background(Palette.brandInk, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Done").accessibilityIdentifier("pageAI.done")
            .padding(.trailing, -u(5.6))
        }.padding(.horizontal, sheetDetent == Self.shortDetent ? u(18) : 20).frame(
            height: sheetDetent == Self.shortDetent ? u(50) : 64, alignment: .top)
    }

    // Context chip
    private var contextChip: some View {
        HStack(spacing: u(10)) {
            Image(systemName: "globe").font(.ui(u(16))).foregroundStyle(Palette.brandInk).frame(
                width: u(20), height: u(20))
            Text("\(vault.currentTab?.pageTitle ?? "Current page") · \(vault.currentTab?.pageURL?.host ?? "")").font(
                .ui(u(15))
            ).foregroundStyle(.primary).lineLimit(1)
            Spacer(minLength: 0)
        }.padding(.horizontal, u(12)).frame(height: u(40))
            .background(
                assistStage == .panel || assistStage == .generating || assistStage == .stopped || assistStage == .offline
                    ? PageAIColors.panelFill : PageAIColors.chipSoft, in: RoundedRectangle(cornerRadius: u(14)))
    }

    // stage body
    @ViewBuilder private var stageBody: some View {
        switch assistStage {
        // when panel
        case .panel: assistHome
        // when offline
        case .offline: aiOfflineState
        // generating case
        case .generating, .stopped: generatingSteps
        // answer case
        case .answer: answerView
        case .error: aiAnswerErrorState
        // not on page
        case .notOnPage:
            notice(
                "magnifyingglass", "Not on this page", "The page doesn’t cover that. Ask it in chat and AI will search the web.",
                64)
        }
    }


    // the assist home block
    @ViewBuilder private var assistHome: some View { 
        switch review {
        case "ai-nocontent":
            notice(
                "doc.text", "Nothing to read here",
                "This page is mostly an image or hidden behind a login, so there’s no text to work with.", 56, retry: false)
        default:
            if let saved = savedConversation {
                continueConversationRow(saved)
            }
            assistCaptionLine("Read", first: true)
            group {
                row("Summarize this page", "ai_summarize") { runPageAIAction("Summarize this page") }
                separator
                row("Key points", "ai_keypoints") { runPageAIAction("Key points") }
            }
            assistCaptionLine("Ask")
            group {
                row("Find info on this page", "ai_find") { runPageAIAction("Find info on this page") }
                separator
                row(
                    "Explain", "ai_explain", hint: selectedPassage == nil ? "Highlight text on the page, then tap Explain" : nil,
                    disabled: false
                ) {
                    Task { await runExplainFromSelection() }
                }
            }
        }
    }

}

// MARK: - PageAIView helpers
extension PageAIView {
    // Assist caption line
    private func assistCaptionLine(_ s: String, first: Bool = false) -> some View {
        Text(LocalizedStringKey(s)).font(.ui(u(13))).foregroundStyle(Color(uiColor: .tertiaryLabel)).frame(height: u(18)).padding(
            .top, first ? 0 : u(5)
        ).padding(.bottom, u(5))
    }
    // group
    private func group<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(spacing: 0, content: c).background(PageAIColors.panelFill, in: RoundedRectangle(cornerRadius: u(16)))
    }
    // Layout for separator
    private var separator: some View { Rectangle().fill(Palette.rgb(0xBFBFBF)).frame(height: u(1)).padding(.leading, u(52)) }
    private func row(
        _ headingText: String, _ asset: String, hint: String? = nil, disabled: Bool = false, action: @escaping () -> Void
    ) -> some View {
        // tap handler below
        Button(action: action) {
            HStack(spacing: u(12)) {
                Image(asset).renderingMode(.template).resizable().foregroundStyle(Palette.brandInk)
                    .frame(width: u(28), height: u(28))
                VStack(alignment: .leading, spacing: u(2)) {
                    Text(LocalizedStringKey(headingText)).font(.ui(u(16))).foregroundStyle(
                        disabled ? Color(uiColor: .quaternaryLabel) : Color.primary
                    ).frame(height: u(21))
                    // handle hint if it is there  
                    if let hint {
                        Text(LocalizedStringKey(hint)).font(.ui(u(12))).foregroundStyle(Color(uiColor: .tertiaryLabel)).frame(height: u(16))
                    }
                }
                Spacer(minLength: 0)
            }.padding(.horizontal, u(16)).frame(height: u(hint == nil ? 48 : 59)).opacity(disabled ? 0.4 : 1).contentShape(
                Rectangle())
        }.buttonStyle(.plain).disabled(disabled)
    }


    // Generating steps
    private var generatingSteps: some View {
        let steps =
            assistStage == .stopped
            ? ["Read the page", "Stopped before the key points", "Answer not written"]
            : ["Read the page", "Finding the key points", "Writing the answer"]
        return VStack(alignment: .leading, spacing: 14) {
            // Rows are keyed by id so animations stay stable
            ForEach(0..<3, id: \.self) { i in
                HStack(spacing: 10) {
                    Image(
                        systemName: i == 0
                            ? "checkmark.circle.fill" : i == 1 && assistStage == .generating ? "circle.fill" : "circle"
                    )
                    .font(.ui(17, weight: .medium))
                    .foregroundStyle(
                        i == 0 || i == 1 && assistStage == .generating ? Palette.brandInk : Color(uiColor: .tertiaryLabel)
                    )
                    // fixed size from the design
                    .frame(width: 18, height: 18)
                    Text(LocalizedStringKey(steps[i])).font(.ui(16)).foregroundStyle(
                        i == 1 && assistStage == .generating ? Color.primary : Color.secondary)
                }
            }
            if assistStage == .generating {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach([1.0, 1.0, 0.62], id: \.self) { stageWidth in
                        Capsule().fill(Color(uiColor: .tertiarySystemFill)).frame(height: 12).frame(
                            maxWidth: .infinity, alignment: .leading
                        ).scaleEffect(x: stageWidth, anchor: .leading)
                    } 
                }.padding(.top, 10)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Text(LocalizedStringKey(assistStage == .stopped ? "Generation stopped" : "Connection lost")).font(
                        .ui(17, weight: .semibold))
                    Text(LocalizedStringKey(
                        assistStage == .stopped
                            ? "You stopped before the answer finished." : "Check your connection and try again."
                    )).font(.ui(15)).foregroundStyle(Color(uiColor: .secondaryLabel))
                    recoveryButton(assistStage == .stopped ? "Start over" : "Try again") {
                        runPageAIAction("Summarize this page")
                    }
                }.padding(.top, 6) 
            }
        }.padding(.top, 14)
    }

    private func recoveryButton(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.ui(16, weight: .semibold))
                .padding(.horizontal, 18)
                .frame(minWidth: 112, minHeight: 44)
                .contentShape(Capsule())
        }
        .browsGlassProminentButtonStyle()
        .tint(Palette.brandInk)
        .accessibilityIdentifier("pageAI.retry")
    }

    /// Answer error state.
    private var aiAnswerErrorState: some View {
        VStack(spacing: 0) {
            ZStack {
                Circle()
                    .fill(Palette.rgb(0xFF383C))
                    .frame(width: u(64), height: u(64))
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.ui(u(28)))
                    .foregroundStyle(.white)
            }
            Color.clear.frame(height: u(16))
            Text("Couldn’t finish the answer")
                .font(.ui(u(17), weight: .semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
            Color.clear.frame(height: u(6))
            Text(assistErrorDetail)
                .font(.ui(u(15)))
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .multilineTextAlignment(.center)
                // Fixed size from the design
                .frame(maxWidth: u(290))
            Color.clear.frame(height: u(18))
            recoveryButton("Try again", action: retryAfterAnswerError)
        }
        // fixed size from the design
        .frame(maxWidth: .infinity)
        // breathing room
        .padding(.horizontal, u(30))
        // spacing from the design
        .padding(.top, u(4))
    }

    // Same prompt again after a failed answer.
    private func retryAfterAnswerError() {
        // need pending to go on
        guard let pending = pendingAction, !pending.isEmpty else { 
            self.assistStage = .panel
            return
        }
        runPageAIAction(pending)
    }


    /// Offline state: red wifi badge, centred copy, green Try again.
    private var aiOfflineState: some View {
        VStack(spacing: 0) {
            ZStack { 
                Circle()
                    .fill(Palette.rgb(0xFF383C))
                    // Size matches the mock
                    .frame(width: u(56), height: u(56))
                Image(systemName: "wifi.slash")
                    .font(.ui(u(24)))
                    .foregroundStyle(.white)
            }
            Color.clear.frame(height: u(16))
            Text("You’re offline")
                .font(.ui(u(17), weight: .semibold))
                .multilineTextAlignment(.center)
                .foregroundStyle(.primary)
            Color.clear.frame(height: u(6))
            Text("AI needs a connection. The page itself stays available.")
                .font(.ui(u(15)))
                .foregroundStyle(Color(uiColor: .secondaryLabel))
                .multilineTextAlignment(.center)
                .frame(maxWidth: u(290))
            Color.clear.frame(height: u(18))
            Button("Try again", action: retryAfterOffline)
                .font(.ui(u(17), weight: .semibold))
                .foregroundStyle(.white)
                // Fixed size from the design
                .frame(width: u(180), height: u(46))
                // background goes behind everything
                .background(Palette.brandInk, in: Capsule())
        }
        // size matches the mock
        .frame(maxWidth: .infinity)
        .padding(.horizontal, u(30))
        // spacing from the design
        .padding(.top, u(4))
    }

    // Tries after offline again  
    private func retryAfterOffline() {
        guard !LinkPulse.singleton.linkSevered else { return }
        // only when there is a pending
        if let pending = pendingAction, !pending.isEmpty {
            runPageAIAction(pending)
        } else {
            assistStage = .panel
        }
    }

    // notice
    private func notice(_ asset: String, _ t: String, _ d: String, _ size: CGFloat, retry: Bool = true) -> some View {
        VStack(spacing: 10) {
            Image(systemName: asset)
                .font(.ui(size * 0.44, weight: .regular))
                .foregroundStyle(Palette.brandInk)
                .frame(width: size, height: size)
                .background(Palette.brandWash, in: Circle())
            Text(LocalizedStringKey(t)).font(.ui(17, weight: .semibold)).foregroundStyle(.primary)
            Text(LocalizedStringKey(d)).font(.ui(15)).foregroundStyle(Color(uiColor: .secondaryLabel)).multilineTextAlignment(.center)
            if retry {
                recoveryButton("Try again") { assistStage = .panel }
                    .padding(.top, 6)
            }
        }.frame(maxWidth: .infinity).padding(.vertical, 40)
    }    

    // answer view
    private var answerView: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let question = displayedQuestion {
                // 4287:40956–40957
                Text("YOUR QUESTION")
                    .font(.ui(u(11), weight: .semibold))
                    .foregroundStyle(Palette.rgb(0x6E7582))
                    .padding(.top, u(10))
                Text(question)
                    .font(.ui(u(16), weight: .semibold))
                    .foregroundStyle(Palette.rgb(0x14171C))
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, u(6))
                    .padding(.bottom, u(14))
            }
            // plain button, styling comes from the modifiers
            Button {
                // Same easing as the rest of the sheet
                withAnimation(.smooth) { citationsExpanded.toggle() }
            } label: {
                HStack(spacing: u(6)) {
                    Image(systemName: "link").font(.ui(u(13))).foregroundStyle(Color(uiColor: .secondaryLabel)).frame(
                        width: u(16), height: u(16))
                    Text("Referenced \(assistReply?.savedSources.count ?? 6) sources").font(.ui(u(12))).foregroundStyle(
                        Color(uiColor: .secondaryLabel)
                    ).frame(height: u(16))
                    Image(systemName: "chevron.down").font(.ui(u(11))).foregroundStyle(Color(uiColor: .tertiaryLabel))
                        .rotationEffect(.degrees(citationsExpanded ? 180 : 0))
                }.frame(height: u(20))
            }.buttonStyle(.plain)
            if citationsExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    // rows are keyed by id so animations stay stable
                    ForEach(
                        Array(
                            [
                                ("How to brew coffee", "ncausa.org"), ("Water and extraction", "baristahustle.com"),
                                ("Brewing control chart", "sca.coffee"),
                            ].enumerated()), id: \.offset
                    ) { i, s in
                        HStack(spacing: 8) {
                            citation("\(i + 1)")
                            Text(s.0).font(.ui(15))
                            Text(s.1).font(.ui(13)).foregroundStyle(Color(uiColor: .secondaryLabel))
                        }
                    }
                }.padding(.top, 10)
            }
            // optional assist reply, may be missing
            if let assistReply {
                Text(assistReply.assistantBody).font(.ui(u(17))).textSelection(.enabled).padding(.top, u(18))
            } else {
                VStack(alignment: .leading, spacing: u(18)) {
                    ForEach(Array(SampleContent.fixtureSummaryBullets.enumerated()), id: \.offset) { index, point in
                        HStack(alignment: .top, spacing: u(12)) {
                            Image(systemName: ["thermometer.medium", "scalemass", "clock"][index])
                                .font(.ui(u(17), weight: .regular))
                                .foregroundStyle(Palette.brandInk)
                                // size matches the mock
                                .frame(width: u(26), height: u(26))
                                // background goes behind everything
                                .background(Palette.brandWash, in: Circle())
                            VStack(alignment: .leading, spacing: u(4)) {
                                Text(point.0).font(.ui(u(17), weight: .semibold)).foregroundStyle(.primary)
                                    .browsExactLineHeight(u(22))
                                Text(
                                    review == "answer-streaming" && index == 2
                                        ? "Pour-over takes 3–4 minutes, French press" : point.1
                                ).font(.ui(u(17))).foregroundStyle(Color(uiColor: .secondaryLabel))
                                    .browsExactLineHeight(u(22))
                                if index < 2 {
                                    HStack(spacing: u(4)) {
                                        ForEach(index == 0 ? ["1", "2"] : ["3"], id: \.self) {
                                            citation($0, highlighted: review == "answer-citation" && $0 == "1")
                                        }
                                    }.padding(.top, u(6))
                                }
                            }
                        }.padding(.vertical, u(8))
                    }
                }.padding(.top, u(18))
            }
            Rectangle().fill(Palette.rgb(0xD9E3EF)).frame(height: u(1)).padding(.top, u(18))
            HStack(spacing: u(10)) {
                // plain button, styling comes from the modifiers
                Button {
                    vault.copyTextToPasteboard(answerPlainText)
                } label: {
                    actionIcon("doc.on.doc")
                }.accessibilityLabel("Copy")
                ShareLink(item: answerPlainText) { actionIcon("square.and.arrow.up") }.accessibilityLabel("Share")
                Button {
                    answerLiked.toggle()
                } label: {  
                    actionIcon(answerLiked ? "hand.thumbsup.fill" : "hand.thumbsup", highlighted: answerLiked)
                }
                .accessibilityLabel(answerLiked ? "Helpful, selected" : "Helpful")
                Button {
                    feedbackPresented = true
                } label: {
                    actionIcon("hand.thumbsdown")
                }.accessibilityLabel("Report answer")
                Spacer()
                Button {
                    runPageAIAction("Summary")
                } label: {
                    HStack(spacing: u(6)) {
                        Image(systemName: "arrow.clockwise").font(.ui(u(13), weight: .semibold))
                        Text("Regenerate").font(.ui(u(13)))
                    }
                    .foregroundStyle(Palette.brandInk).padding(.horizontal, u(12)).frame(height: u(36)).background(
                        Palette.brandWash, in: Capsule())
                }
            }.buttonStyle(.plain).padding(.top, u(14))
            Text("AI can make mistakes. Check important details on the page.").font(.ui(u(12))).foregroundStyle(
                Color(uiColor: .tertiaryLabel) 
            ).frame(height: u(16)).padding(.top, u(14))
            // 4287:40960 — Continue in chat
            Button(action: continueInChat) {
                Text("Continue in chat  →")
                    .font(.ui(u(15), weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, u(18))
                    .frame(height: u(42))
                    .background(Palette.rgb(0x121417), in: RoundedRectangle(cornerRadius: u(24), style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, u(22))
            .accessibilityIdentifier("pageAI.continueInChat")
        }
    }

    private var displayedQuestion: String? {
        guard let q = askedQuestion?.trimmingCharacters(in: .whitespacesAndNewlines), !q.isEmpty else { return nil }
        if q == "Summary" || q.contains("Summarize") { return String(localized: "Summarize this page") }
        if q.hasPrefix("Explain this passage:") {
            let passage = q.replacingOccurrences(of: "Explain this passage:", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
            return String(localized: "Explain") + ": “" + passage + "”"
        }
        return q
    }

    private var pageKey: String? { vault.currentTab?.pageURL?.absoluteString }

    private var savedConversation: Conversation? {
        guard vault.launchScenario == nil, let pageKey, let id = vault.pageConversationIDs[pageKey] else { return nil }
        return vault.aiThreads.first { $0.id == id }
    }

    /// Saves the page answer as a chat thread (once per page) and opens it in Chat.
    private func continueInChat() {
        guard !vault.incognito else {
            vault.bannerText = String(localized: "AI is off in private tabs.")
            return
        }
        let thread: Conversation
        if let existing = savedConversation {
            thread = existing
        } else {
            let question = displayedQuestion ?? vault.pageAssistKind
            var turns = [ChatMessage(messageBody: question, fromVisitor: true)]
            let answer = answerPlainText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !answer.isEmpty {
                turns.append(ChatMessage(messageBody: answer, fromVisitor: false, citationPages: assistReply?.savedSources ?? []))
            }
            let title = vault.currentTab?.pageTitle ?? vault.currentTab?.pageURL?.host ?? ""
            thread = Conversation(
                threadTitle: title.isEmpty ? question : title, threadTurns: turns,
                remoteChatID: assistReply == nil ? nil : remoteChatID)
            vault.aiThreads.insert(thread, at: 0)
            if let pageKey { vault.pageConversationIDs[pageKey] = thread.id }
            vault.flushSnapshot()
        }
        vault.cancelGeneration()
        vault.activeThreadKey = thread.id
        vault.chromePane = 1
        vault.modalLane = nil
        dismissSheet()
    }

    /// 4287:41352 — Continue conversation on the AI panel of a page that already has a saved chat.
    private func continueConversationRow(_ thread: Conversation) -> some View {
        Button {
            vault.cancelGeneration()
            vault.activeThreadKey = thread.id
            vault.chromePane = 1
            vault.modalLane = nil
            dismissSheet()
        } label: {
            HStack(spacing: u(12)) {
                Image(systemName: "sparkle")
                    .font(.ui(u(15)))
                    .foregroundStyle(Palette.brandInk)
                    .frame(width: u(28), height: u(28))
                Text("Continue conversation")
                    .font(.ui(u(16)))
                    .foregroundStyle(.primary)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.ui(u(14), weight: .semibold))
                    .foregroundStyle(Palette.rgb(0x005EFF))
            }
            .padding(.horizontal, u(16))
            .frame(height: u(48))
            .background(Palette.rgb(0xE3EDFF), in: RoundedRectangle(cornerRadius: u(14), style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.bottom, u(5))
        .accessibilityIdentifier("pageAI.continueConversation")
    }

    // action icon
    private func actionIcon(_ name: String, highlighted: Bool = false) -> some View {
        Image(systemName: name).font(.ui(u(15))).foregroundStyle(
            highlighted ? Palette.brandInk : Color(uiColor: .secondaryLabel)
        ).frame(width: u(38), height: u(38)).background(highlighted ? Palette.brandWash : PageAIColors.actionFill, in: Circle())
    }
    private func citation(_ s: String, highlighted: Bool = false) -> some View {
        Text(s).font(.ui(u(11))).foregroundStyle(highlighted ? .white : Palette.brandInk).frame(height: u(15)).padding(
            .horizontal, u(5)
        )
        // background goes behind everything
        .background(highlighted ? Palette.brandInk : Palette.brandWash, in: RoundedRectangle(cornerRadius: u(6)))
    }

    // Input deck
    private var inputDeck: some View {
        HStack(spacing: u(10)) {
            TextField(
                String(localized: String.LocalizationValue(
                    assistStage == .generating
                        ? "Generating…"
                        : assistStage == .panel || assistStage == .stopped || assistStage == .offline
                            ? "Ask anything about this page" : "Ask a follow-up"
                )),
                text: $followUp
            )
            .font(.ui(u(15))).submitLabel(.send).onSubmit { runPageAIAction(followUp) }.disabled(
                assistStage == .generating)
            // Plain button, styling comes from the modifiers
            Button {
                if assistStage == .generating {
                    assistWorkUnit?.cancel()
                    assistStage = .stopped
                } else {
                    runPageAIAction(followUp)
                }
            } label: {
                // Figma 4287:32169 Send: 34pt circle #0066FF, white arrow.up 15. Stop (4287:31839): same circle, white stop 13.
                Image(systemName: assistStage == .generating ? "stop.fill" : "arrow.up")
                    .font(.system(size: u(assistStage == .generating ? 13 : 15), weight: .regular))
                    .foregroundStyle(.white)
                    .frame(width: u(34), height: u(34))
                    .background(Palette.brandInk, in: Circle())
            }.buttonStyle(.plain).accessibilityLabel(assistStage == .generating ? "Stop" : "Send")
                .background(Circle().fill(Palette.brandInk.opacity(0.35)).blur(radius: u(10)).frame(width: u(46), height: u(46)))
        }.padding(.leading, u(16)).padding(.trailing, u(6)).frame(height: u(46)) 
            .background(Palette.canvasView, in: Capsule()).overlay(Capsule().stroke(Palette.rgb(0xD9E3EF), lineWidth: 1))
            // Spacing from the design    
            .padding(.horizontal, sheetDetent == Self.shortDetent ? u(18) : 20).padding(.top, u(10)).padding(
                .bottom, sheetDetent == Self.shortDetent ? u(16) : 24)
    }

    private var answerPlainText: String {
        assistReply?.assistantBody ?? SampleContent.fixtureSummaryBullets.map { $0.0 + "\n" + $0.1 }.joined(separator: "\n\n")
    }

    /// Same flow as the web selection menu.
    private func runExplainFromSelection() async {
        // async hop, keep the work above it cheap
        let snippet = await webLane.selectedText()
        guard !snippet.isEmpty else {
            selectedPassage = nil
            self.vault.bannerText = String(localized: "Select text on the page first.")
            return
        }  
        selectedPassage = snippet
        runPageAIAction("Explain this passage:\n\(snippet)")
    }


    // Sends the quick action and moves to the generating state.
    private func runPageAIAction(_ action: String) {
        guard !vault.incognito else {
            vault.bannerText = String(localized: "Page AI isn’t available in private mode.")
            return
        }
        guard assistStage != .generating else { return }
        let q = action.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        // runs off the current call stack
        assistWorkUnit = Task {
            guard await vault.requireServerSubscription(), !Task.isCancelled else { return }
            if vault.launchScenario == nil, !pageTextPrimed {
                vault.bannerText = String(localized: "Still reading the page — try again in a second.")
                return
            }
            guard vault.launchScenario != nil || !harvestedPageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                vault.bannerText = String(localized: "Couldn’t find any text to read on this page.")
                return
            }
            if vault.launchScenario != "ai-offline", vault.launchScenario != "gen-offline", LinkPulse.singleton.linkSevered {
                pendingAction = q
                assistStage = .offline
                return
            }
            vault.pageAssistKind = q.hasPrefix("Explain") ? "Explain" : q.contains("Summarize") ? "Summary" : q
            askedQuestion = q
            pendingAction = q
            assistStage = .generating
            do {
                if vault.launchScenario != nil {
                    // Wait for it before moving on
                    try await Task.sleep(for: .milliseconds(800))
                } else {
                    if harvestedPageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { 
                        harvestedPageText = await webLane.harvestReadableText()
                    }
                    guard !harvestedPageText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        assistErrorDetail = String(localized: "This page doesn’t have readable text for AI.")
                        assistStage = .error
                        return
                    }
                    let plainTextSourceID = try await vault.aiService.preparePlainText(harvestedPageText)
                    let assistPrompt = q == "Summary" || q.contains("Summarize") ? "Summarize the attached page." : q
                    let slot = try await vault.aiService.relayChat(
                        remoteChatID: remoteChatID, promptText: assistPrompt, additionalPrompt: nil, photoJPEG: nil, sourceIDs: [plainTextSourceID],
                        webLookupEnabled: false, think: vault.deepThink, mode: vault.assistantModel == "Pro" ? "Advanced" : "Standard")
                    try Task.checkCancellation()
                    assistReply = slot
                    remoteChatID = slot.remoteChatID
                }
                try Task.checkCancellation()
                pendingAction = nil
                assistStage = .answer
                // only when there is a link url
                if let linkURL = vault.currentTab?.pageURL { vault.markAiAnswered(linkURL) } 
                sheetDetent = .large
                followUp = ""
            } catch is CancellationError {} catch {
                guard !Task.isCancelled else { return }
                if (error as? APIError) == .balance { vault.presentTokenPaywall() }
                if LinkPulse.singleton.linkSevered {
                    assistStage = .offline
                } else {
                    self.assistErrorDetail = pageAIErrorBlurb(error)
                    assistStage = .error
                }
            }
        }
    }

    // Short user-facing line for an API error.
    private func pageAIErrorBlurb(_ error: Error) -> String {
        // only when there is a api
        if let api = error as? APIError {
            return api.errorDescription ?? String(localized: "Something went wrong on our side. Try again in a moment.")
        }
        return error.localizedDescription.isEmpty
            ? String(localized: "Something went wrong on our side. Try again in a moment.") : error.localizedDescription
    }
}

/// Uses already-installed Apple languages, or the real server translation endpoint with consent.
struct TranslateSelectionView: View {
    @Environment(BrowserStore.self) private var vault
    @Environment(WebSession.self) private var webLane
    @Environment(\.dismiss) private var dismiss
    @State private var sourceText = ""
    @State private var sourceItems: [String] = []
    @State private var translatedText: String?
    @State private var query = ""
    @State private var targetLocale = TranslateLocale.preferred
    @State private var isTranslating = false
    @State private var isShowingOriginal = false
    @State private var errorText: String?
    @State private var snapshot: WebSession.PageTextSnapshot?
    @State private var contextID: UUID?
    @State private var translationTask: Task<Void, Never>?
    @State private var showOnlineConfirmation = false
    @State private var onlinePlan: PageTranslationPlan?
    @State private var onlineSource: String?
    @State private var onlineCost = 0
    @State private var progressText = ""

    private var filteredLocales: [TranslateLocale] {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return TranslateLocale.supported }
        return TranslateLocale.supported.filter {
            $0.name.localizedCaseInsensitiveContains(query) || $0.nativeName.localizedCaseInsensitiveContains(query)
        }
    }

    @State private var showAllLanguages = false
    /// Page language: html lang first, NLLanguageRecognizer on the page text as the fallback.
    @State private var pageLanguageCode: String?
    /// Target waiting for the "download language or translate online" choice.
    @State private var languagePackOffer: TranslateLocale?
    /// Whole-page translation keeps running after the sheet closes and reports through the page bar.
    @State private var handedOffToPageBar = false
    @State private var detectedSourceName: String?

    private var isWholePage: Bool { webLane.pendingTranslationIsWholePage }

    private static let designOrder = ["es", "zh-Hans", "ru", "fr", "de"]
    private var designLocales: [TranslateLocale] {
        Self.designOrder.compactMap { id in TranslateLocale.supported.first { $0.id == id } }.filter { !isPageLanguage($0) }
    }
    private var extraLocales: [TranslateLocale] {
        TranslateLocale.supported.filter { !Self.designOrder.contains($0.id) && !isPageLanguage($0) }
    }

    private func isPageLanguage(_ locale: TranslateLocale) -> Bool {
        guard let pageLanguageCode else { return false }
        // Exact API locale match, so a Spanish page still offers es-MX and a Chinese page still offers the other script.
        if let pageOnline = PageTranslationPlan.onlineCode(for: pageLanguageCode) { return pageOnline == locale.id }
        return Self.baseLanguage(locale.id) == Self.baseLanguage(pageLanguageCode)
    }

    private static func baseLanguage(_ code: String) -> String {
        String(code.lowercased().split(whereSeparator: { $0 == "-" || $0 == "_" }).first ?? "")
    }

    private var alwaysTranslateCaption: String {
        let code = pageLanguageCode ?? "en"
        let name = Locale.current.localizedString(forLanguageCode: code)?.capitalized ?? code
        return String(format: String(localized: "Always translate %@"), name)
    }

    /// One switch per page language; English keeps its original key.
    private var alwaysTranslatePageLanguage: Binding<Bool> {
        let code = Self.baseLanguage(pageLanguageCode ?? "en")
        let key = code == "en" ? "translate.alwaysTranslateEnglish" : "translate.alwaysTranslate." + code
        return Binding(get: { UserDefaults.standard.bool(forKey: key) }, set: { UserDefaults.standard.set($0, forKey: key) })
    }

    /// html lang wins when it is a plain language code; otherwise the recognizer decides from the text itself.
    private func resolvePageLanguage() async {
        var declared: String?
        if snapshot != nil, let raw = try? await webLane.liveWebView?.evaluateJavaScript("document.documentElement.lang || ''") as? String {
            let base = Self.baseLanguage(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            if base.count == 2 || base.count == 3, base != "zh" { declared = base }
        }
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(String(sourceItems.joined(separator: " ").prefix(20_000)))
        pageLanguageCode = declared ?? recognizer.dominantLanguage?.rawValue
        detectedSourceName = pageLanguageCode.flatMap { Locale.current.localizedString(forLanguageCode: $0)?.capitalized }
    }

    var body: some View {
        Group {
            if isWholePage {
                languageSheet
            } else {
                selectionSheet
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(Palette.canvasView.ignoresSafeArea())
        // System language-pack download sheet; LanguagePackGate asks for it when a pair is downloadable.
        .confirmationDialog(
            String(format: String(localized: "%@ isn’t downloaded"), String(localized: String.LocalizationValue(languagePackOffer?.name ?? ""))),
            isPresented: languagePackOfferShown, titleVisibility: .visible, presenting: languagePackOffer
        ) { offered in
            Button("Download language") { startTranslation(to: offered, route: .downloadPack) }
            Button("Translate online") { startTranslation(to: offered, route: .online) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("A downloaded language works offline and stays on this iPhone.")
        }
        .presentationDetents([.height(465), .large])
        .presentationDragIndicator(.visible)
        .task {
            contextID = webLane.translationContextID
            if webLane.pendingTranslationIsWholePage {
                snapshot = await webLane.captureTranslatableTextNodes()
                sourceItems = snapshot?.items ?? []
                if sourceItems.isEmpty { errorText = String(localized: "No translatable text found on this page.") }
                await resolvePageLanguage()
            } else {
                sourceText = vault.quotedSpan ?? ""
                sourceItems = sourceText.isEmpty ? [] : [sourceText]
            }
        }
        .onDisappear {
            guard !handedOffToPageBar else { return }
            translationTask?.cancel()
            translationTask = nil
        }
        .onChange(of: webLane.translationContextID) { _, _ in
            translationTask?.cancel()
            translationTask = nil
            showOnlineConfirmation = false
            onlinePlan = nil
            isTranslating = false
            errorText = String(localized: "The page changed. Open translation again.")
        }
    }

    /// 4287:33889 — "Translate to" language sheet for the whole page.
    private var languageSheet: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Translate to")
                    .font(.ui(20, weight: .semibold))
                    .foregroundStyle(.primary)
                    .padding(.top, 30)
                VStack(spacing: 0) {
                    ForEach(designLocales) { locale in languageRow(locale) }
                    if showAllLanguages {
                        ForEach(extraLocales) { locale in languageRow(locale) }
                    }
                }
                .padding(.top, 24)
                HStack {
                    Text(alwaysTranslateCaption)
                        .font(.ui(17))
                        .foregroundStyle(.primary)
                    Spacer()
                    Toggle(alwaysTranslateCaption, isOn: alwaysTranslatePageLanguage)
                        .labelsHidden()
                        .tint(Palette.brandInk)
                }
                .frame(height: 28)
                .padding(.top, 24)
                if !showAllLanguages {
                    Button {
                        withAnimation(.smooth) { showAllLanguages = true }
                    } label: {
                        Text("More languages")
                            .font(.ui(15, weight: .semibold))
                            .foregroundStyle(Palette.brandInk)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 36)
                }
                if isTranslating {
                    HStack(spacing: 10) {
                        ProgressView().tint(Palette.brandInk)
                        Text(progressText.isEmpty ? String(localized: "Translating…") : progressText)
                            .font(.ui(14)).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 20)
                } else if let errorText {
                    VStack(spacing: 8) {
                        Text(errorText).font(.ui(14)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        Button("Try again") { startTranslation(to: targetLocale) }
                            .font(.ui(15, weight: .semibold)).foregroundStyle(Palette.brandInk)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 20)
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
    }

    private func languageRow(_ locale: TranslateLocale) -> some View {
        let selected = webLane.pageTranslationTarget == locale.id
        return Button {
            startTranslation(to: locale)
        } label: {
            VStack(spacing: 0) {
                HStack {
                    Text(LocalizedStringKey(locale.name))
                        .font(.ui(17))
                        .foregroundStyle(.primary)
                    Spacer()
                    if String(localized: String.LocalizationValue(locale.name)) != locale.nativeName {
                        Text(verbatim: locale.nativeName)
                            .font(.ui(15))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    if selected {
                        Image(systemName: "checkmark")
                            .font(.ui(16, weight: .semibold))
                            .foregroundStyle(Palette.brandInk)
                    }
                }
                .frame(height: 22)
                Rectangle()
                    .fill(Color(uiColor: .separator).opacity(0.6))
                    .frame(height: 0.5)
                    .padding(.top, 13)
            }
            .padding(.bottom, 16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isTranslating || showOnlineConfirmation)
        .accessibilityIdentifier("translate.language.\(locale.id)")
    }

    /// Selection translation keeps its own result view, with the same language list styling.
    private var selectionSheet: some View {
        VStack(spacing: 0) {
            HStack {
                Button("Cancel", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly)
                    .font(.ui(16, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, height: 40)
                    .background(Palette.raisedFill, in: Circle())
                    .accessibilityLabel("Close translation")
                Spacer()
                Text("Translate").font(.ui(17, weight: .semibold))
                Spacer()
                Button("Restore original") {
                    isShowingOriginal = true
                    translatedText = nil
                    errorText = nil
                }
                .font(.ui(14, weight: .medium))
                .foregroundStyle(Palette.brandInk)
                .disabled(translatedText == nil && !isShowingOriginal)
            }
            .padding(.horizontal, 20)
            .padding(.top, 14)

            if let translatedText, !isShowingOriginal {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Translated to \(targetLocale.name)")
                            .font(.ui(14, weight: .medium)).foregroundStyle(.secondary)
                        Text(translatedText)
                            .font(.ui(17)).foregroundStyle(.primary).textSelection(.enabled)
                        Divider()
                        Text("Original text")
                            .font(.ui(13, weight: .medium)).foregroundStyle(.secondary)
                        Text(sourceText).font(.ui(15)).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(20)
                }
            } else if isShowingOriginal {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Original text").font(.ui(14, weight: .medium)).foregroundStyle(.secondary)
                    Text(sourceText).font(.ui(17)).foregroundStyle(.primary).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            } else {
                languageSheet
            }

            if isTranslating, translatedText != nil || isShowingOriginal {
                ProgressView().padding(.bottom, 16)
            }
        }
    }

    /// How the user chose to translate when the language pair is downloadable but not on the device yet.
    private enum PageTranslationRoute { case automatic, downloadPack, online }

    private var languagePackOfferShown: Binding<Bool> {
        Binding(get: { languagePackOffer != nil }, set: { if !$0 { languagePackOffer = nil } })
    }

    private func startTranslation(to locale: TranslateLocale, route: PageTranslationRoute = .automatic) {
        guard !isTranslating, !showOnlineConfirmation else { return }
        guard !sourceItems.isEmpty else { errorText = String(localized: "No translatable text found on this page."); return }
        guard let contextID, webLane.isTranslationContextCurrent(contextID), !vault.incognito else {
            errorText = String(localized: "The page changed. Open translation again."); return
        }
        targetLocale = locale
        translatedText = nil
        isShowingOriginal = false
        errorText = nil
        onlinePlan = nil
        isTranslating = true
        progressText = String(localized: "Translating…")
        translationTask = Task { @MainActor in
            defer { if !Task.isCancelled { isTranslating = false } }
            if pageLanguageCode == nil { await resolvePageLanguage() }
            let source = pageLanguageCode
            // Downloadable but missing pair: let the user choose (download vs online) while the sheet is still up.
            let onlineServesTarget = PageTranslationPlan.onlineLocales.contains(locale.id)
            if route != .online, #available(iOS 18.0, *), let source, source != locale.id {
                let status = await LanguageAvailability().status(
                    from: Locale.Language(identifier: source), to: Locale.Language(identifier: locale.id))
                // The quick selection sheet never downloads (its result lives in the sheet); it uses online or reports.
                if status == .supported, snapshot != nil {
                    if route == .automatic, onlineServesTarget {
                        AppDiagnosticsLog.event("page-translate offer source=\(source) target=\(locale.id)")
                        languagePackOffer = locale
                        return
                    }
                    // The system download UI is a remote scene controller: presenting it from this sheet (detents,
                    // edge-attach config) crashes in _setSheetConfiguration. Queue it, close the sheet once, and let
                    // the browser root present it after the sheet's onDismiss.
                    LanguagePackGate.shared.queuePack(source: source, target: locale.id)
                    handOffToPageBar()
                    let granted = await LanguagePackGate.shared.awaitPack()
                    AppDiagnosticsLog.event("page-translate language-pack source=\(source) target=\(locale.id) granted=\(granted)")
                    // Closing the system download sheet means "not now": no silent online fallback.
                    guard granted, !Task.isCancelled else {
                        webLane.pageTranslationBar = nil
                        return
                    }
                }
            }
            do {
                if source == locale.id, snapshot == nil {
                    try await finishTranslation(sourceItems, target: locale.id, contextID: contextID)
                    return
                }
                if route != .online, #available(iOS 26.0, *), let source, source != locale.id {
                    let pairStatus = await LanguageAvailability().status(
                        from: Locale.Language(identifier: source), to: Locale.Language(identifier: locale.id))
                    AppDiagnosticsLog.event("page-translate route source=\(source) target=\(locale.id) on-device=\(pairStatus == .installed)")
                    if pairStatus == .installed {
                        // On-device work is certain now: close the sheet once and report progress in the page bar.
                        handOffToPageBar()
                        do {
                            let results = try await translateInstalled(source: source, target: locale.id)
                            try await finishTranslation(results, target: locale.id, contextID: contextID)
                            AppDiagnosticsLog.event("page-translate done mode=on-device items=\(results.count)")
                            return
                        } catch is CancellationError { throw CancellationError() }
                        catch PageTranslationError.pageChanged { throw PageTranslationError.pageChanged }
                        catch {
                            AppDiagnosticsLog.failure("page-translate on-device failed error=\(error.localizedDescription)")
                            // The user picked the offline language explicitly; report instead of going online.
                            if route == .downloadPack { throw error }
                        }
                    }
                }
                guard route != .downloadPack, onlineServesTarget else {
                    throw PageTranslationError.languageNotInstalled
                }
                let plan = try PageTranslationPlan(sourceItems)
                let supportedSource = snapshot == nil ? PageTranslationPlan.supportedSource(source) : nil // pages can contain multiple languages
                let cached = webLane.cachedPageTranslation(source: supportedSource, target: locale.id, contextID: contextID)
                let missing = plan.uniqueTexts.filter { cached[$0] == nil }
                if missing.isEmpty {
                    try await finishTranslation(plan.assemble(cached), target: locale.id, contextID: contextID)
                    return
                }
                // Online translation needs Pro (as in HEAD). For a non-Pro user the paywall is shown from the browser
                // only after this sheet has fully dismissed (sheet onDismiss), never over a dismissing sheet.
                await vault.syncProEntitlement()
                if vault.launchScenario == nil, !vault.proEntitlementActive {
                    AppDiagnosticsLog.event("page-translate gate pro=false sheet-open=\(!handedOffToPageBar)")
                    if handedOffToPageBar {
                        webLane.pageTranslationBar = nil
                        vault.presentProPaywall()
                    } else {
                        TranslationPaywallRelay.armed = true
                        dismiss()
                    }
                    return
                }
                guard await vault.requireServerSubscription(feature: "page-translation") else {
                    if snapshot != nil, handedOffToPageBar { webLane.pageTranslationBar = nil }
                    return
                }
                try Task.checkCancellation()
                guard webLane.isTranslationContextCurrent(contextID) else { throw PageTranslationError.pageChanged }
                if let snapshot, !(await webLane.validatePageTranslationSnapshot(snapshot)) { throw PageTranslationError.pageChanged }
                onlinePlan = plan
                onlineSource = supportedSource
                AppDiagnosticsLog.event("page-translate route online target=\(locale.id) blocks=\(missing.count)")
                // Starts after this task returns, so its own isTranslating reset cannot clobber the online run.
                Task { @MainActor in beginOnlineTranslation() }
            } catch is CancellationError {} catch {
                handleTranslationError(error)
            }
        }
    }

    @available(iOS 26.0, *)
    @MainActor private func translateInstalled(source sourceCode: String, target targetCode: String) async throws -> [String] {
        let source = Locale.Language(identifier: sourceCode)
        let target = Locale.Language(identifier: targetCode)
        let session: TranslationSession
        if #available(iOS 26.4, *) {
            session = TranslationSession(installedSource: source, target: target, preferredStrategy: .lowLatency)
        } else {
            session = TranslationSession(installedSource: source, target: target)
        }
        guard await session.isReady else { throw PageTranslationError.languageNotInstalled }
        var mapped: [Int: String] = [:]
        for start in stride(from: 0, to: sourceItems.count, by: 30) {
            try Task.checkCancellation()
            let end = min(start + 30, sourceItems.count)
            let requests = Self.makeTranslationRequests(Array(sourceItems[start..<end]), start: start)
            let responses = try await session.translations(from: requests)
            for response in responses {
                guard let id = response.clientIdentifier, let index = Int(id), (start..<end).contains(index), mapped[index] == nil else {
                    throw APIError.invalidResponse
                }
                mapped[index] = response.targetText
            }
        }
        guard mapped.count == sourceItems.count else { throw APIError.invalidResponse }
        return try sourceItems.indices.map { index in
            guard let text = mapped[index], !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw APIError.invalidResponse }
            let original = sourceItems[index]
            return String(original.prefix(while: { $0.isWhitespace })) + text.trimmingCharacters(in: .whitespacesAndNewlines) + String(original.reversed().prefix(while: { $0.isWhitespace }).reversed())
        }
    }

    @available(iOS 18.0, *)
    nonisolated private static func makeTranslationRequests(_ strings: [String], start: Int) -> [TranslationSession.Request] {
        strings.enumerated().map { TranslationSession.Request(sourceText: $0.element, clientIdentifier: String(start + $0.offset)) }
    }

    @MainActor private func beginOnlineTranslation() {
        guard let plan = onlinePlan, let contextID, webLane.isTranslationContextCurrent(contextID), !vault.incognito else { return }
        let target = targetLocale.id
        let source = onlineSource
        isTranslating = true
        errorText = nil
        handOffToPageBar()
        translationTask = Task { @MainActor in
            defer { if !Task.isCancelled { isTranslating = false } }
            do {
                if let snapshot, !(await webLane.validatePageTranslationSnapshot(snapshot)) { throw PageTranslationError.pageChanged }
                var translated = webLane.cachedPageTranslation(source: source, target: target, contextID: contextID)
                let missing = plan.uniqueTexts.filter { translated[$0] == nil }
                // One POST per unique text is the published contract. Do not invent a batch or delimiter protocol.
                for (offset, text) in missing.enumerated() {
                    try Task.checkCancellation()
                    guard webLane.isTranslationContextCurrent(contextID), !vault.incognito else { throw PageTranslationError.pageChanged }
                    progressText = String(format: String(localized: "Translating %lld of %lld blocks…"), Int64(offset + 1), Int64(missing.count))
                    let value = try await vault.aiService.translatePageText(text, source: source, target: target)
                    try Task.checkCancellation()
                    guard webLane.isTranslationContextCurrent(contextID) else { throw PageTranslationError.pageChanged }
                    translated[text] = value
                    webLane.rememberPageTranslation(value, text: text, source: source, target: target, contextID: contextID)
                }
                try await finishTranslation(plan.assemble(translated), target: target, contextID: contextID)
                AppDiagnosticsLog.event("page-translate done mode=online blocks=\(missing.count)")
                onlinePlan = nil
            } catch is CancellationError {} catch {
                // Completed blocks are cached for this document. Never automatically replay a billable request.
                AppDiagnosticsLog.failure("page-translate online failed error=\(String(describing: error))")
                handleTranslationError(error, online: true)
            }
        }
    }

    /// Closes the sheet but lets the page translation continue, showing the 4287:33716 bar.
    private func handOffToPageBar() {
        guard snapshot != nil, !handedOffToPageBar else { return }
        handedOffToPageBar = true
        webLane.pageTranslationBar = .translating(source: detectedSourceName, target: targetLocale.id)
        dismiss()
    }

    @MainActor private func finishTranslation(_ results: [String], target: String, contextID: UUID) async throws {
        try Task.checkCancellation()
        guard webLane.isTranslationContextCurrent(contextID), results.count == sourceItems.count else { throw PageTranslationError.pageChanged }
        if let snapshot {
            guard await webLane.applyPageTranslations(results, target: target, snapshot: snapshot) else { throw PageTranslationError.pageChanged }
            webLane.pageTranslationBar = .translated(target: target)
            if !handedOffToPageBar { dismiss() }
        } else {
            translatedText = results.first
        }
    }

    @MainActor private func handleTranslationError(_ error: Error, online: Bool = false) {
        guard !Task.isCancelled else { return }
        if snapshot != nil, handedOffToPageBar {
            if (error as? APIError) == .balance {
                webLane.pageTranslationBar = nil
                vault.presentTokenPaywall()
                return
            }
            let message = (error as? APIError)?.errorDescription ?? String(localized: "Check your connection")
            webLane.pageTranslationBar = .failed(target: targetLocale.id, message: message)
            return
        }
        if (error as? APIError) == .balance { vault.presentTokenPaywall(); return }
        if let localError = error as? PageTranslationError {
            errorText = localError == .languageNotInstalled
                ? String(localized: "This language isn’t available online or installed on your device.")
                : String(localized: "The page changed. Open translation again.")
        } else if online, let api = error as? APIError, [.network, .unavailable, .invalidResponse].contains(api) {
            errorText = String(localized: "Translation was interrupted. The last request may have been charged. No automatic retry was made.")
        } else if (error as? APIError) == .tooLarge {
            errorText = String(localized: "This page has too much text for online translation. Select a smaller section.")
        } else {
            errorText = (error as? APIError)?.errorDescription ?? String(localized: "Translation couldn’t finish. Try again.")
        }
    }
}

private enum PageTranslationError: Error, Equatable {
    case languageNotInstalled, pageChanged
}

private struct TranslateLocale: Identifiable {
    let id: String
    let name: String
    let nativeName: String
    /// Exactly the locales /api/v3/translate accepts (PageTranslationPlan.onlineLocales).
    static let supported = [
        Self(id: "en", name: "English", nativeName: "English"),
        Self(id: "es", name: "Spanish (Spain)", nativeName: "Español (España)"),
        Self(id: "es-MX", name: "Spanish (Mexico)", nativeName: "Español (México)"),
        Self(id: "pt", name: "Portuguese (Portugal)", nativeName: "Português (Portugal)"),
        Self(id: "pt-BR", name: "Portuguese (Brazil)", nativeName: "Português (Brasil)"),
        Self(id: "fr", name: "French", nativeName: "Français"),
        Self(id: "it", name: "Italian", nativeName: "Italiano"),
        Self(id: "ro", name: "Romanian", nativeName: "Română"),
        Self(id: "de", name: "German", nativeName: "Deutsch"),
        Self(id: "nl", name: "Dutch", nativeName: "Nederlands"),
        Self(id: "sv", name: "Swedish", nativeName: "Svenska"),
        Self(id: "da", name: "Danish", nativeName: "Dansk"),
        Self(id: "nb", name: "Norwegian (Bokmål)", nativeName: "Norsk bokmål"),
        Self(id: "ru", name: "Russian", nativeName: "Русский"),
        Self(id: "uk", name: "Ukrainian", nativeName: "Українська"),
        Self(id: "pl", name: "Polish", nativeName: "Polski"),
        Self(id: "cs", name: "Czech", nativeName: "Čeština"),
        Self(id: "el", name: "Greek", nativeName: "Ελληνικά"),
        Self(id: "hu", name: "Hungarian", nativeName: "Magyar"),
        Self(id: "fi", name: "Finnish", nativeName: "Suomi"),
        Self(id: "ar", name: "Arabic (Modern Standard)", nativeName: "العربية"),
        Self(id: "he", name: "Hebrew", nativeName: "עברית"),
        Self(id: "fa", name: "Persian", nativeName: "فارسی"),
        Self(id: "tr", name: "Turkish", nativeName: "Türkçe"),
        Self(id: "kk", name: "Kazakh (Cyrillic)", nativeName: "Қазақ тілі"),
        Self(id: "uz", name: "Uzbek (Latin)", nativeName: "Oʻzbekcha"),
        Self(id: "hi", name: "Hindi", nativeName: "हिन्दी"),
        Self(id: "bn", name: "Bengali", nativeName: "বাংলা"),
        Self(id: "ur", name: "Urdu", nativeName: "اردو"),
        Self(id: "pa", name: "Punjabi (Gurmukhi)", nativeName: "ਪੰਜਾਬੀ"),
        Self(id: "mr", name: "Marathi", nativeName: "मराठी"),
        Self(id: "gu", name: "Gujarati", nativeName: "ગુજરાતી"),
        Self(id: "ta", name: "Tamil", nativeName: "தமிழ்"),
        Self(id: "te", name: "Telugu", nativeName: "తెలుగు"),
        Self(id: "zh-Hans", name: "Chinese (Simplified)", nativeName: "简体中文"),
        Self(id: "zh-Hant", name: "Chinese (Traditional)", nativeName: "繁體中文"),
        Self(id: "ja", name: "Japanese", nativeName: "日本語"),
        Self(id: "ko", name: "Korean", nativeName: "한국어"),
        Self(id: "vi", name: "Vietnamese", nativeName: "Tiếng Việt"),
        Self(id: "th", name: "Thai", nativeName: "ไทย"),
        Self(id: "id", name: "Indonesian", nativeName: "Bahasa Indonesia"),
        Self(id: "ms", name: "Malay", nativeName: "Bahasa Melayu"),
        Self(id: "fil", name: "Filipino", nativeName: "Filipino"),
        Self(id: "sw", name: "Swahili", nativeName: "Kiswahili")
    ]
    static var preferred: Self {
        let code = PageTranslationPlan.onlineCode(for: Locale.preferredLanguages.first) ?? "en"
        return supported.first { $0.id == code } ?? supported.first { $0.id == "en" }!
    }
}

private enum PageAIColors {
    static let panelFill = Color(
        uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? .secondarySystemBackground : UIColor(red: 245 / 255, green: 245 / 255, blue: 245 / 255, alpha: 1)
        })
    // keeps chip soft
    static let chipSoft = Color(
        uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? UIColor(Palette.brandWash) : UIColor(red: 229 / 255, green: 243 / 255, blue: 1, alpha: 1)
        })
    static let actionFill = Color(
        uiColor: UIColor {
            $0.userInterfaceStyle == .dark
                ? .secondarySystemFill : UIColor(red: 243 / 255, green: 245 / 255, blue: 249 / 255, alpha: 1)
        })
}

/// Bridges an async "please download this pair" request to the SwiftUI .translationTask host,
/// so iOS shows its own language download sheet instead of the app failing silently.
@available(iOS 18.0, *)
@MainActor @Observable
final class LanguagePackGate {
    static let shared = LanguagePackGate()
    /// Published only once no sheet is on screen; the root .translationTask reacts to it.
    private(set) var pendingPair: TranslationSession.Configuration?
    @ObservationIgnored private var queuedPair: TranslationSession.Configuration?
    @ObservationIgnored private var waiter: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var settledOutcome: Bool?

    /// Remembers the pair; the download UI appears after the translate sheet has fully dismissed.
    func queuePack(source: String, target: String) {
        settle(false)
        settledOutcome = nil
        queuedPair = TranslationSession.Configuration(
            source: Locale.Language(identifier: source), target: Locale.Language(identifier: target))
    }

    func awaitPack() async -> Bool {
        if let settledOutcome {
            self.settledOutcome = nil
            return settledOutcome
        }
        return await withCheckedContinuation { continuation in waiter = continuation }
    }

    /// Called from the browser root's sheet onDismiss.
    func sheetDidDismiss() {
        guard let queuedPair else { return }
        self.queuedPair = nil
        pendingPair = queuedPair
    }

    func settle(_ granted: Bool) {
        if let waiter {
            waiter.resume(returning: granted)
        } else if queuedPair != nil || pendingPair != nil {
            settledOutcome = granted
        }
        waiter = nil
        queuedPair = nil
        pendingPair = nil
    }
}

/// Hosts the .translationTask that lets iOS present its language download sheet.
struct LanguagePackPromptHost: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.modifier(LanguagePackPromptTask())
        } else {
            content
        }
    }
}

@available(iOS 18.0, *)
private struct LanguagePackPromptTask: ViewModifier {
    @State private var gate = LanguagePackGate.shared

    func body(content: Content) -> some View {
        content.translationTask(gate.pendingPair) { session in
            let granted: Bool
            do {
                try await session.prepareTranslation()
                granted = true
            } catch {
                granted = false
            }
            await MainActor.run { LanguagePackGate.shared.settle(granted) }
        }
    }
}

/// Hands the Pro paywall from the closing translate sheet to the browser screen (fired in the sheet's onDismiss).
@MainActor
enum TranslationPaywallRelay {
    static var armed = false

    static func consume() -> Bool {
        defer { armed = false }
        return armed
    }
}
