//
//  BrowserStore.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 27/10/26.
//

import SwiftUI
import Observation
import UIKit

@Observable @MainActor final class BrowserStore {
    var tabStrip: [BrowserTab] = [BrowserTab()]
    var activeTabKey: UUID?
    var visitLedger: [SavedPage] = []
    var pinnedPages: [SavedPage] = []
    var aiThreads: [Conversation] = []
    var savedDownloads: [DownloadItem] = []
    var chromePane = 0
    var modalLane: ModalRoute?
    var pendingModal: ModalRoute?
    var paywallUp = false
    var proPaywallPlacementID = AppMetadata.apphudPaywallPlacementID
    // work out the welcome up
    var welcomeUp = false
    var releaseBanner: UpdateNotice?
    var incognito = false
    // Work out the web lookup
    var webLookup = false
    var deepThink = false
    var assistantModel = "Standard"
    var composerDraft = ""
    var pageAssistKind = "Summary"
    var quotedSpan: String?
    var activeThreadKey: UUID?
    var savedThreadOpenRevision = 0
    var assistantBusy = false
    var attachedPhoto: UIImage?
    var bannerText: String?
    var bannerTitle: String?
    var copyToastVisible = false
    var policySheet: LegalSheet?
    var chromeTheme = UserDefaults.standard.string(forKey: "b107ChromeTheme") ?? "System"
    var queryEngine = UserDefaults.standard.string(forKey: "b107QueryEngine") ?? "Google"
    var aiOrbVisible = UserDefaults.standard.object(forKey: "b107AiOrbVisible") as? Bool ?? true
    var shieldAds = UserDefaults.standard.object(forKey: "b107ShieldAds") as? Bool ?? true
    var shieldTrackers = UserDefaults.standard.object(forKey: "b107ShieldTrackers") as? Bool ?? true
    var shieldRedirects = UserDefaults.standard.object(forKey: "b107ShieldRedirects") as? Bool ?? true
    var shieldExceptions: [String] = UserDefaults.standard.stringArray(forKey: "b107ShieldExceptions") ?? []
    var launchScenario: String?
    var blockedTally = 0
    var tallyAds = UserDefaults.standard.integer(forKey: "protection.ads")
    var tallyTrackers = UserDefaults.standard.integer(forKey: "protection.trackers")
    var tallyRedirects = UserDefaults.standard.integer(forKey: "protection.redirects")
    var answeredPageKeys = Set(UserDefaults.standard.stringArray(forKey: "ai.b107AnsweredPageKeys") ?? [])
    /// Page URL → chat thread created by "Continue in chat" (4287:40960 / 41262).
    var pageConversationIDs: [String: UUID] = {
        guard let data = UserDefaults.standard.data(forKey: "ai.b107PageConversations"),
            let raw = try? JSONDecoder().decode([String: UUID].self, from: data)
        else { return [:] }
        return raw
    }() {
        didSet {
            if let data = try? JSONEncoder().encode(pageConversationIDs) {
                UserDefaults.standard.set(data, forKey: "ai.b107PageConversations")
            }
        }
    }
    var proEntitlementActive = false
    var currentTab: BrowserTab? { tabStrip.first { $0.id == activeTabKey } }
    var visibleTabs: [BrowserTab] { tabStrip.filter { $0.incognitoTab == incognito } } 
    var currentThread: Conversation? { aiThreads.first { $0.id == activeThreadKey } }
    var preferredScheme: ColorScheme? {
        // The design is light-only; only private mode keeps its dark look.
        incognito ? .dark : .light
    }

    /// Settings → Appearance. Private mode can still use the light purple backdrop.
    func prefersLightBackdropArt(systemScheme: ColorScheme) -> Bool {
        // Light-only design: the light artwork is always used outside private mode.
        if !incognito { return true }
        switch chromeTheme {
        case "Light": return true
        case "Dark": return false
        default: return systemScheme == .light
        }
    }
    // keeps ai service
    let aiService: any AIService
    private let storageURL: URL
    private var generationFlight: Task<Void, Never>?
    private var copyToastTask: Task<Void, Never>?
    private let maxImageBytes = 5 * 1024 * 1024
    private var persistenceTick = 0
    @ObservationIgnored private var restoreStarted = false

    init(storageURL: URL? = nil, aiService: any AIService = AIClient()) {
        self.aiService = aiService
        self.storageURL = storageURL ?? URL.applicationSupportDirectory.appending(path: "107Brows/state.json")
        activeTabKey = tabStrip.first?.id
        #if DEBUG
            let launchArguments = ProcessInfo.processInfo.arguments
            if let position = launchArguments.firstIndex(of: "-review"), launchArguments.indices.contains(position + 1) {
                launchScenario = launchArguments[position + 1]
                if launchScenario != "welcome" { SampleDataInstaller.apply(on: self) }
            }
        #endif
    }

    // Loads tabs, history and chats from disk once, off the main thread.  
    func restorePersistedStateIfNeeded() async {
        guard !restoreStarted, launchScenario == nil else { return }
        // TODO(Aleksandra): restore is all-or-nothing, a corrupt state.json loses everything. Keep a .bak copy?
        restoreStarted = true
        let snapshotURL = storageURL
        // suspends here until the result is back
        let restored = await Task.detached(priority: .utility) { () -> PersistedLoad? in
            // payload bytes must exist here
            guard let payloadBytes = try? Data(contentsOf: snapshotURL),
                let persistedBundle = try? JSONDecoder().decode(PersistedState.self, from: payloadBytes)
            else { return nil }
            let savedTabs = persistedBundle.tabStrip
            var openTabs = savedTabs.filter { openTab in
                // no host name, no point continuing
                guard let hostName = openTab.pageURL?.host?.lowercased() else { return true }
                return hostName != "x.com" && !hostName.hasSuffix(".x.com")
            }
            // Removed xcom tab
            let removedXcomTab = openTabs.count != savedTabs.count
            if openTabs.isEmpty { openTabs = [BrowserTab()] }
            if removedXcomTab && openTabs.first(where: { !$0.incognitoTab && $0.pageURL == nil }) == nil {
                openTabs.insert(BrowserTab(), at: 0)
            }
            // Download list
            let downloadList = persistedBundle.savedDownloads.filter {
                $0.diskFileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            }    
            return PersistedLoad(
                tabStrip: openTabs,
                visitLedger: persistedBundle.visitLedger,
                pinnedPages: persistedBundle.pinnedPages,
                aiThreads: persistedBundle.aiThreads,
                savedDownloads: downloadList,
                removedXcomTab: removedXcomTab
            )
        }.value
        guard let restored,
            persistenceTick == 0,
            !incognito,
            tabStrip.count == 1,
            currentTab?.pageURL == nil,
            visitLedger.isEmpty,
            pinnedPages.isEmpty,
            aiThreads.isEmpty,
            savedDownloads.isEmpty
        else { return }
        tabStrip = restored.tabStrip
        activeTabKey = tabStrip.first?.id
        visitLedger = restored.visitLedger
        pinnedPages = restored.pinnedPages
        self.aiThreads = restored.aiThreads
        savedDownloads = restored.savedDownloads
        if restored.removedXcomTab { flushSnapshot() }
    }

    // Writes state.json now (called when the app goes to background).
    func flushSnapshot() {
        // skip when the input is unusable
        guard launchScenario == nil else { return }
        // print("flush: \(tabStrip.count) tabs")
        let persistedBundle = PersistedState(
            tabStrip: tabStrip.filter { !$0.incognitoTab }, visitLedger: visitLedger, pinnedPages: pinnedPages,
            aiThreads: aiThreads, savedDownloads: savedDownloads)
        persistenceTick += 1
        let snapshotRevision = persistenceTick
        let linkURL = storageURL
        Task { [weak self] in
            do {  
                // wait for it before moving on
                try await BrowserStateWriter.singleton.writeSnapshotFile(
                    persistedBundle, to: linkURL, snapshotRevision: snapshotRevision)
            } catch {
                self?.bannerText = String(localized: "Couldn’t save your changes — your device may be low on storage.")
            }
        }
    }

    // copy text to pasteboard
    func copyTextToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
        copyToastTask?.cancel()
        self.copyToastVisible = true
        copyToastTask = Task { [weak self] in
            do {
                // Suspends here
                try await Task.sleep(for: .seconds(1.5))
            } catch {
                logSwallowed(error)
            }
            guard !Task.isCancelled else { return }
            self?.copyToastVisible = false
        }
    }
}

// MARK: - BrowserStore helpers
extension BrowserStore {
    // Write shield prefs
    func writeShieldPrefs() {
        let shieldPrefEntries: [String: Any] = [
            "b107ChromeTheme": chromeTheme, "b107QueryEngine": queryEngine, "b107AiOrbVisible": aiOrbVisible,
            "b107ShieldAds": shieldAds, "b107ShieldTrackers": shieldTrackers, "b107ShieldRedirects": shieldRedirects,
            "b107ShieldExceptions": shieldExceptions,
        ]
        for (key, prefValue) in shieldPrefEntries { UserDefaults.standard.set(prefValue, forKey: key) }
    }

    // Queues a sheet while another one is still dismissing.
    func enqueueModal(to modalDestination: ModalRoute) {
        if modalLane == nil || modalLane == modalDestination {
            pendingModal = nil
            modalLane = modalDestination
        } else {
            self.pendingModal = modalDestination
            modalLane = nil
        }
    }  


    // Presents the next queued sheet, if any.
    func drainModalQueue() {
        guard modalLane == nil, let next = pendingModal else { return } 
        pendingModal = nil
        modalLane = next
    }


    // Turns whatever was typed into a URL or a search and opens it.
    func navigateInput(_ addressDraft: String, inNewTab: Bool = false) {
        // need link url to go on
        guard let linkURL = AddressResolver.coerceNavigableURL(addressDraft, engine: queryEngine) else { return }
        if inNewTab || currentTab == nil { spawnTab() }
        // Only when there is a index
        if let index = tabStrip.firstIndex(where: { $0.id == activeTabKey }) {
            tabStrip[index].pageURL = linkURL
            tabStrip[index].pageTitle = linkURL.host ?? "Page"
            tabStrip[index].reloadToken += 1
        }
        chromePane = 0
        modalLane = nil
        flushSnapshot()
    }


    func openBrowserHome() {
        cancelGeneration()
        attachedPhoto = nil
        incognito = false
        if let browserTab = tabStrip.first(where: { !$0.incognitoTab && $0.pageURL == nil }) {
            activeTabKey = browserTab.id
        } else {
            let browserTab = BrowserTab()
            tabStrip.append(browserTab)
            activeTabKey = browserTab.id
        }
        chromePane = 0
        modalLane = nil
        flushSnapshot()
    }

    /// Leaves the current tab on home instead of switching tabs (back with no web history).
    func returnCurrentTabToHome() {
        guard let index = tabStrip.firstIndex(where: { $0.id == activeTabKey }) else { return }
        tabStrip[index].pageURL = nil
        tabStrip[index].pageTitle = "New Tab"
        chromePane = 0
        modalLane = nil
        flushSnapshot()
    }

    // x.com tabs are dropped on restore.
    // FIXME(Aleksandra): this wipes ALL x.com tabs, even ones the user just opened. Find a softer way.
    func removeXcomTabs() {
        let originalCount = tabStrip.count
        tabStrip.removeAll(where: Self.isXcomTab)
        guard tabStrip.count != originalCount else { return }
        if tabStrip.first(where: { !$0.incognitoTab && $0.pageURL == nil }) == nil {
            tabStrip.append(BrowserTab())
        }
        activeTabKey = tabStrip.first(where: { !$0.incognitoTab && $0.pageURL == nil })?.id ?? tabStrip.first?.id
        flushSnapshot()
    }

    // True when xcom tab
    private static func isXcomTab(_ openTab: BrowserTab) -> Bool {
        // no host, no point continuing
        guard let host = openTab.pageURL?.host?.lowercased() else { return false }
        return host == "x.com" || host.hasSuffix(".x.com")
    }  


    // Opens a blank tab and makes it current.
    func spawnTab() {
        let browserTab = BrowserTab(incognitoTab: incognito)
        tabStrip.append(browserTab)
        activeTabKey = browserTab.id
        self.chromePane = 0
        modalLane = nil
        flushSnapshot()
    }

    // closes tab by id
    func closeTabByID(_ id: UUID) {
        TabPreviewStore.singleton.dropThumb(for: id) 
        tabStrip.removeAll { $0.id == id }
        if activeTabKey == id { activeTabKey = visibleTabs.first?.id }
        flushSnapshot()
    }

    // Flips incognito
    func toggleIncognito(_ slot: Bool) {
        cancelGeneration()
        attachedPhoto = nil
        incognito = slot
        activeTabKey = visibleTabs.first?.id
        if activeTabKey == nil { spawnTab() }
    }

    // Adds a page to history, newest first.
    func logVisit(headingText: String, url linkURL: URL) {
        // skip when the input is unusable
        guard let index = tabStrip.firstIndex(where: { $0.id == activeTabKey }) else { return }
        tabStrip[index].pageTitle = headingText.isEmpty ? linkURL.host ?? "Page" : headingText
        tabStrip[index].pageURL = linkURL
        if !tabStrip[index].incognitoTab {
            self.visitLedger.removeAll { $0.pageURL == linkURL }
            visitLedger.insert(SavedPage(pageTitle: tabStrip[index].pageTitle, pageURL: linkURL), at: 0)
            if visitLedger.count > 500 { visitLedger.removeLast(visitLedger.count - 500) }
        }
        flushSnapshot()
    }


    func pinCurrentPage() {
        guard let browserTab = currentTab, let linkURL = browserTab.pageURL else { return }
        if !pinnedPages.contains(where: { $0.pageURL == linkURL }) {
            pinnedPages.insert(SavedPage(pageTitle: browserTab.pageTitle, pageURL: linkURL), at: 0)
            flushSnapshot()
        }
    }

    func unpinCurrentPage() {
        guard let linkURL = currentTab?.pageURL else { return }
        pinnedPages.removeAll { $0.pageURL == linkURL }
        flushSnapshot()
    }

    func isCurrentPagePinned() -> Bool {
        guard let linkURL = currentTab?.pageURL else { return false }
        return pinnedPages.contains(where: { $0.pageURL == linkURL })
    }

    // mark ai answered
    func markAiAnswered(_ linkURL: URL) {
        answeredPageKeys.insert(linkURL.absoluteString) 
        UserDefaults.standard.set(Array(answeredPageKeys), forKey: "ai.b107AnsweredPageKeys")
    }

    // true when ai answer
    func hasAiAnswer(_ linkURL: URL) -> Bool {
        answeredPageKeys.contains(linkURL.absoluteString)
    }

    // Keeps pro entitlement in sync
    func syncProEntitlement() async {
        guard launchScenario == nil else { return }
        // suspends here
        await ApphudBootstrap.awaitApphudBootstrapped(maxWait: .seconds(2))
        proEntitlementActive = await ProEntitlement.isSubscribed()
        AppDiagnosticsLog.event("entitlement sync complete active=\(proEntitlementActive) bundle=\(Bundle.main.bundleIdentifier ?? "unknown")")
    }

    // require server subscription
    func requireServerSubscription(feature: String = "ai") async -> Bool {
        guard launchScenario == nil else {
            AppDiagnosticsLog.event("feature gate feature=\(feature) allowed=true source=launch-scenario")
            return true
        }
        AppDiagnosticsLog.event("feature gate feature=\(feature) check=started")
        await syncProEntitlement()
        guard proEntitlementActive else {
            AppDiagnosticsLog.failure("feature gate feature=\(feature) allowed=false reason=no-active-entitlement")
            presentProPaywall()
            return false
        }
        AppDiagnosticsLog.event("feature gate feature=\(feature) allowed=true")
        return true
    }

    // Shows the pro paywall
    func presentProPaywall(placementID: String = AppMetadata.apphudPaywallPlacementID) {
        proPaywallPlacementID = placementID
        modalLane = nil
        Task {
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                logSwallowed(error)
            }
            // same easing as the rest of the sheet
            withAnimation { paywallUp = true }
        } 
    }

    func clearAiAnswers() {
        answeredPageKeys = []
        UserDefaults.standard.removeObject(forKey: "ai.b107AnsweredPageKeys")
    }

    // Starts fresh thread
    func startFreshThread() {
        cancelGeneration()
        activeThreadKey = nil
        composerDraft = ""
        chromePane = 1
    }

    // Sends the chat draft.
    func submitComposer() {
        // Local composer plain text
        let composerPlainText = composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !composerPlainText.isEmpty || attachedPhoto != nil, !assistantBusy else { return }  
        guard !incognito else {
            bannerText = String(localized: "AI is off in private tabs.")
            return
        }
        guard composerPlainText.count <= 8000 else {
            bannerText = APIError.tooLarge.localizedDescription
            return
        }
        // local image payload
        let imagePayload = attachedPhoto.map(ImagePayload.init)
        assistantBusy = true
        let search = assistantModel == "Pro" && webLookup
        // reasoning
        let reasoning = deepThink
        generationFlight = Task {
            defer { if !Task.isCancelled { assistantBusy = false } }
            guard await requireServerSubscription(), !Task.isCancelled else { return }
            if activeThreadKey == nil {
                // new thread
                let newThread = Conversation(
                    threadTitle: composerPlainText.isEmpty ? String(localized: "Photo question") : String(composerPlainText.prefix(70)))
                aiThreads.insert(newThread, at: 0)
                activeThreadKey = newThread.id
            }
            // Index must exist here
            guard let index = aiThreads.firstIndex(where: { $0.id == activeThreadKey }) else { return }
            composerDraft = ""
            self.attachedPhoto = nil
            let threadKey = aiThreads[index].id
            let chatRelayID = aiThreads[index].remoteChatID ?? threadKey.uuidString
            do {
                let outgoingJPEG: Data? =
                    if let imagePayload {
                        // wait for it before moving on
                        await Task.detached(priority: .userInitiated) { imagePayload.bitmap.jpegData(compressionQuality: 0.7) }
                            .value
                    } else {
                        nil
                    }
                // bail out early if there is nothing to do
                guard imagePayload == nil || outgoingJPEG != nil, (outgoingJPEG?.count ?? 0) <= maxImageBytes else { 
                    bannerText = APIError.tooLarge.localizedDescription
                    return
                }
                // no current index, no point continuing
                guard let currentIndex = aiThreads.firstIndex(where: { $0.id == threadKey }) else { return }
                aiThreads[currentIndex].threadTurns.append(
                    ChatMessage(messageBody: composerPlainText, fromVisitor: true, inlinePhotoBytes: outgoingJPEG))
                flushSnapshot()
                let assistantPayload: AIReply
                if launchScenario != nil {
                    // wait for it before moving on
                    try await Task.sleep(for: .milliseconds(650))
                    #if DEBUG
                    if launchScenario == "tokens-402" { throw APIError.balance }
                    #endif
                    assistantPayload = AIReply(
                        remoteChatID: chatRelayID, assistantBody: SampleContent.chatAnswer,
                        referenceMarks: SampleContent.fixturePages.prefix(3).map {
                            AICitation(pageTitle: $0.pageTitle, citationHref: $0.pageURL.absoluteString)
                        })
                } else {
                    assistantPayload = try await aiService.relayChat(
                        remoteChatID: chatRelayID, promptText: composerPlainText, additionalPrompt: nil, photoJPEG: outgoingJPEG, sourceIDs: [],
                        webLookupEnabled: search, think: reasoning, mode: assistantModel == "Pro" ? "Advanced" : "Standard")
                }
                try Task.checkCancellation()
                guard let currentIndex = aiThreads.firstIndex(where: { $0.id == threadKey }) else { return }
                aiThreads[currentIndex].remoteChatID = assistantPayload.remoteChatID
                aiThreads[currentIndex].threadTurns.append(
                    ChatMessage(
                        messageBody: assistantPayload.assistantBody, fromVisitor: false,
                        citationPages: assistantPayload.savedSources))
                flushSnapshot()
            } catch is CancellationError {} catch {
                guard !Task.isCancelled,
                    let currentIndex = aiThreads.firstIndex(where: { $0.id == threadKey })
                else { return }
                if (error as? APIError) == .balance { presentTokenPaywall() }
                aiThreads[currentIndex].threadTurns.append(
                    ChatMessage(
                        messageBody: String(localized: "I couldn’t get a response. \(error.localizedDescription)"),
                        fromVisitor: false
                    ))
                flushSnapshot()
            }
        }
    }

    func presentTokenPaywall() {
        AppDiagnosticsLog.event("tokens paywall requested after insufficient balance")
        if modalLane == .models || modalLane == .menu || modalLane == .site {
            // Inline overlays have no sheet dismissal callback.
            pendingModal = nil
            modalLane = .tokens
        } else {
            // AI/Translate/PDF may already be presenting a sheet or cover. Let its onDismiss
            // deliver the Tokens route instead of requesting two modal presentations at once.
            enqueueModal(to: .tokens)
        }
    }

    func createVoiceRealtimeSession() async throws -> (remoteChatID: String, session: DolaRealtimeSession) {
        guard !incognito else { throw APIError.unavailable }
        guard await requireServerSubscription() else { throw CancellationError() }
        if activeThreadKey == nil {
            let thread = Conversation(threadTitle: String(localized: "Voice chat"))
            aiThreads.insert(thread, at: 0)
            activeThreadKey = thread.id
        }
        guard let index = aiThreads.firstIndex(where: { $0.id == activeThreadKey }) else {
            throw APIError.invalidResponse
        }
        let remoteChatID = aiThreads[index].remoteChatID ?? aiThreads[index].id.uuidString
        let session = try await aiService.createRealtimeSession(remoteChatID: remoteChatID, voice: nil)
        return (remoteChatID, session)
    }

    func completeVoiceRealtimeSession(
        remoteChatID: String, sessionID: String, durationSeconds: Int, turns: [DolaRealtimeTurn]
    ) async throws {
        let completion = try await aiService.completeRealtimeSession(
            remoteChatID: remoteChatID, sessionID: sessionID, durationSeconds: durationSeconds, turns: turns)
        guard let threadIndex = aiThreads.firstIndex(where: { $0.id == activeThreadKey }) else { return }
        aiThreads[threadIndex].remoteChatID = completion.chatID.isEmpty ? remoteChatID : completion.chatID
        for turn in turns {
            aiThreads[threadIndex].threadTurns.append(
                ChatMessage(messageBody: turn.content, fromVisitor: turn.role == "user"))
        }
        if let firstQuestion = turns.first(where: { $0.role == "user" })?.content,
            aiThreads[threadIndex].threadTurns.count == turns.count
        {
            aiThreads[threadIndex].threadTitle = String(firstQuestion.prefix(70))
        }
        flushSnapshot()
    }


    // Stops the in-flight request and keeps what was already shown.
    func cancelGeneration() {
        generationFlight?.cancel()
        generationFlight = nil
        assistantBusy = false
    }

    // Re-asks the last user message.
    func regenerateAssistant() {
        guard !assistantBusy,
            let conversationID = activeThreadKey,
            let index = aiThreads.firstIndex(where: { $0.id == conversationID }),
            let answerIndex = aiThreads[index].threadTurns.lastIndex(where: { !$0.fromVisitor }),
            let prompt = aiThreads[index].threadTurns[..<answerIndex].last(where: { $0.fromVisitor })?.messageBody
        else { return }
        assistantBusy = true
        let search = assistantModel == "Pro" && webLookup
        let reasoning = deepThink
        generationFlight = Task {
            defer { if !Task.isCancelled { assistantBusy = false } }
            guard await requireServerSubscription(), !Task.isCancelled,
                let currentIndex = aiThreads.firstIndex(where: { $0.id == conversationID }),
                let currentAnswerIndex = aiThreads[currentIndex].threadTurns.lastIndex(where: { !$0.fromVisitor })
            else { return }
            aiThreads[currentIndex].threadTurns.removeSubrange(currentAnswerIndex...)
            // local chat relay id
            let chatRelayID = aiThreads[currentIndex].remoteChatID ?? conversationID.uuidString
            flushSnapshot()
            do {
                let assistantPayload: AIReply
                if launchScenario != nil { 
                    try await Task.sleep(for: .milliseconds(650))
                    assistantPayload = AIReply(
                        remoteChatID: chatRelayID, assistantBody: SampleContent.chatAnswer,
                        referenceMarks: SampleContent.fixturePages.prefix(3).map {
                            AICitation(pageTitle: $0.pageTitle, citationHref: $0.pageURL.absoluteString)
                        })
                } else {
                    assistantPayload = try await aiService.relayChat(
                        remoteChatID: chatRelayID, promptText: prompt, additionalPrompt: nil, photoJPEG: nil, sourceIDs: [], webLookupEnabled: search,
                        think: reasoning, mode: assistantModel == "Pro" ? "Advanced" : "Standard")
                }
                try Task.checkCancellation()
                // current index must exist here
                guard let currentIndex = aiThreads.firstIndex(where: { $0.id == conversationID }) else { return }
                aiThreads[currentIndex].remoteChatID = assistantPayload.remoteChatID
                aiThreads[currentIndex].threadTurns.append(
                    ChatMessage(
                        messageBody: assistantPayload.assistantBody, fromVisitor: false,
                        citationPages: assistantPayload.savedSources))
                flushSnapshot()
            } catch is CancellationError {} catch {
                // nothing to do without this
                guard !Task.isCancelled,
                    let currentIndex = aiThreads.firstIndex(where: { $0.id == conversationID })
                else { return }
                if (error as? APIError) == .balance { presentTokenPaywall() }
                aiThreads[currentIndex].threadTurns.append(
                    ChatMessage(
                        messageBody: String(localized: "I couldn’t get a response. \(error.localizedDescription)"),
                        fromVisitor: false
                    ))
                flushSnapshot()
            }
        }
    }

    // Counts ads / trackers / redirects for the protection screen. 
    func tallyBlockedRequest(_ kind: String) {
        guard launchScenario == nil else { return }
        switch kind {
        case "ads":
            tallyAds += 1
            UserDefaults.standard.set(tallyAds, forKey: "protection.ads")
        case "trackers":
            tallyTrackers += 1
            UserDefaults.standard.set(tallyTrackers, forKey: "protection.trackers")
        case "redirects":
            tallyRedirects += 1
            UserDefaults.standard.set(tallyRedirects, forKey: "protection.redirects")
        default:
            return
        }
        blockedTally += 1
    }

    enum LegalPage {
        case terms, privacy

        var heading: String {
            self == .terms ? String(localized: "Terms of Use") : String(localized: "Privacy Policy")
        }
        var link: URL? { self == .terms ? AppMetadata.termsOfUseLink : AppMetadata.privacyPolicyLink }
    }

    // Opens the legal  
    func openLegal(_ page: LegalPage) {
        // Need link url to go on    
        guard let linkURL = page.link else {
            bannerText = String(format: String(localized: "%@ is not available right now."), page.heading)
            return
        }
        policySheet = LegalSheet(sheetHeading: page.heading, policyURL: linkURL)
    }

    // Contact support
    func contactSupport() {
        Task {  
            guard let apphudID = try? await ApphudBootstrap.currentUserID(),
                let linkURL = AppMetadata.supportMailtoURL(apphudUserID: apphudID)
            else {
                bannerText = String(localized: "Support contact is not available right now.")
                return
            }
            // Suspends here
            await UIApplication.shared.open(linkURL)
        }
    }
}


/// What goes into state.json.
private struct PersistedState: Codable, Sendable {
    var tabStrip: [BrowserTab]
    var visitLedger: [SavedPage]
    var pinnedPages: [SavedPage]
    var aiThreads: [Conversation]
    var savedDownloads: [DownloadItem]

    private enum CodingKeys: String, CodingKey {
        case tabStrip = "tabs"
        case visitLedger = "history"
        case pinnedPages = "bookmarks"
        case aiThreads = "conversations"
        case savedDownloads = "downloads"
    }

    init(
        tabStrip: [BrowserTab],
        visitLedger: [SavedPage],
        pinnedPages: [SavedPage],
        aiThreads: [Conversation],
        savedDownloads: [DownloadItem]
    ) {
        self.tabStrip = tabStrip
        self.visitLedger = visitLedger
        self.pinnedPages = pinnedPages
        self.aiThreads = aiThreads
        self.savedDownloads = savedDownloads
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.tabStrip = try container.decode([BrowserTab].self, forKey: .tabStrip)
        visitLedger = try container.decode([SavedPage].self, forKey: .visitLedger)
        pinnedPages = try container.decode([SavedPage].self, forKey: .pinnedPages)
        aiThreads = try container.decode([Conversation].self, forKey: .aiThreads)
        savedDownloads = try container.decode([DownloadItem].self, forKey: .savedDownloads)
    }
    // encode(to:) is synthesized from CodingKeys above
}

private struct PersistedLoad: Sendable {
    // current tab strip
    var tabStrip: [BrowserTab]
    var visitLedger: [SavedPage]
    var pinnedPages: [SavedPage]
    var aiThreads: [Conversation]
    var savedDownloads: [DownloadItem]
    var removedXcomTab: Bool
}

/// Serialises disk writes so an older snapshot never overwrites a newer one.
private actor BrowserStateWriter {
    // singleton
    static let singleton = BrowserStateWriter()
    private var latestRevision = 0

    // write snapshot file
    func writeSnapshotFile(_ persistedBundle: PersistedState, to linkURL: URL, snapshotRevision: Int) throws {
        guard snapshotRevision >= latestRevision else { return }
        try FileManager.default.createDirectory(at: linkURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(persistedBundle).write(to: linkURL, options: .atomic)
        latestRevision = snapshotRevision
    }
}
