//
//  WebSession.swift
//  Brows107
//  
//  Created by Aleksandra Savchuk on 29/10/26.
//

import SwiftUI
@preconcurrency import WebKit
import Observation
import UIKit

@Observable @MainActor
final class WebSession: NSObject, WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, UIScrollViewDelegate,
    WKScriptMessageHandler
{
    var navPending = false
    var isScrolled = false
    var pageError: PageLoadError?
    var canStepBack = false
    var canGoForward = false
    var readerActive = false
    var desktopSiteEnabled = false
    var pendingTranslationIsWholePage = false
    var pageTranslationTarget: String?
    /// Translate status bar over the page (4287:33716 translating, 33802 translated).
    var pageTranslationBar: PageTranslationBarState?
    enum PageTranslationBarState: Equatable {
        case translating(source: String?, target: String)
        case translated(target: String)
        case failed(target: String, message: String)
    }
    private(set) var translationContextID = UUID()
    @ObservationIgnored private var translatedTargets: [UUID: String] = [:]
    @ObservationIgnored private var pageTranslationCache: [String: [String: String]] = [:]
    var findText = ""
    var pageText = ""
    var showFind = false
    var findMatchIndex = 0
    var findMatchCount = 0
    /// True when the loaded page’s own background is light, so the status-bar icons stay readable on it.
    var pageUsesLightBackground = false
    /// Actual background color under the status bar and bottom browser chrome.
    var pageTopBackgroundColor: UIColor?
    @ObservationIgnored var vaultRef: BrowserStore?
    @ObservationIgnored private var pageSurfaces: [UUID: WKWebView] = [:]
    @ObservationIgnored private var focusedTabKey: UUID?
    @ObservationIgnored private var appliedLoadRevision: [UUID: Int] = [:]
    @ObservationIgnored private var downloadDestinations: [ObjectIdentifier: URL] = [:]
    @ObservationIgnored private var lastTopColorCapture: CFAbsoluteTime = 0
    @ObservationIgnored private var findRevision = 0
    @ObservationIgnored private var findSavedKeyboardDismissMode: UIScrollView.KeyboardDismissMode?
    let selectedTextSpeech = NativeSpeechPlayer()

    @ObservationIgnored private var shieldRulesRefresh: Task<Void, Never>?
    var liveWebView: WKWebView? { focusedTabKey.flatMap { pageSurfaces[$0] } }

    // Returns the web view for a tab, creating it on first use.
    func hostedWebView(for tab: BrowserTab) -> WKWebView {
        if focusedTabKey != tab.id {
            translationContextID = UUID()
            pageTranslationCache.removeAll()
            pageTranslationTarget = translatedTargets[tab.id]
        }
        focusedTabKey = tab.id
        if let hostName = pageSurfaces[tab.id] {
            isScrolled = hostName.scrollView.contentOffset.y + hostName.scrollView.adjustedContentInset.top > 12
            if let linkURL = tab.pageURL, appliedLoadRevision[tab.id] != tab.reloadToken {
                appliedLoadRevision[tab.id] = tab.reloadToken
                if !hostName.isLoading { applyURLToWebView(linkURL, in: hostName) }
            }
            refreshNavigationState(from: hostName)
            hideScrollEdges(hostName.scrollView)
            syncTopScrollInsets(for: hostName)
            return hostName
        }
        let webConfig = WKWebViewConfiguration()
        if tab.incognitoTab { webConfig.websiteDataStore = .nonPersistent() }
        ContentBlockerEngine.installSelectionAppearance(to: webConfig.userContentController)
        webConfig.userContentController.add(self, name: "browsProtection")
        let hostName = BrowsWebView(frame: .zero, configuration: webConfig)
        hostName.allowsExplain = { [weak self] in self?.vaultRef?.incognito != true }
        hostName.listenHandler = { [weak self] in self?.listenToSelection() }
        hostName.explainHandler = { [weak self] in self?.queueExplainFromSelection() }
        hostName.translateHandler = { [weak self] in self?.queueTranslateFromSelection() }
        hostName.lookUpHandler = { [weak self] in self?.queueLookupFromSelection() }
        hostName.navigationDelegate = self
        hostName.uiDelegate = self
        hostName.scrollView.delegate = self
        hostName.scrollView.contentInsetAdjustmentBehavior = .never
        hostName.isOpaque = false
        hostName.backgroundColor = .clear
        hostName.tintColor = UIColor(Palette.brandInk)
        hostName.customUserAgent = desktopSiteEnabled ? Self.desktopUserAgent : nil
        hostName.scrollView.backgroundColor = .clear
        hostName.scrollView.isDirectionalLockEnabled = true
        hideScrollEdges(hostName.scrollView)
        syncTopScrollInsets(for: hostName)
        hostName.allowsBackForwardNavigationGestures = false
        hostName.isInspectable = false
        isScrolled = false
        pageSurfaces[tab.id] = hostName
        if let linkURL = tab.pageURL {
            appliedLoadRevision[tab.id] = tab.reloadToken
            refreshShieldScripts(hostName) { [weak self, weak hostName] in
                guard let self, let hostName, self.pageSurfaces[tab.id] === hostName else { return }
                self.applyURLToWebView(linkURL, in: hostName)
            }
        } else {
            refreshShieldScripts(hostName)
        }
        refreshNavigationState(from: hostName)
        return hostName
    }

    // Step history back
    private static let desktopUserAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

    func toggleDesktopSite() {
        desktopSiteEnabled.toggle()
        guard let hostName = liveWebView else { return }
        hostName.customUserAgent = desktopSiteEnabled ? Self.desktopUserAgent : nil
        hostName.reload()
    }

    func stepHistoryBack() {
        guard let hostName = liveWebView, hostName.canGoBack else { return }
        hostName.goBack()
        refreshNavigationState(from: hostName)
    }

    func stepHistoryForward() {
        guard let hostName = liveWebView, hostName.canGoForward else { return }
        hostName.goForward()
        refreshNavigationState(from: hostName)
    }

    func stepBackOrHome() {
        if let hostName = liveWebView, hostName.canGoBack {
            hostName.goBack()
            refreshNavigationState(from: hostName)
            return
        }
        vaultRef?.returnCurrentTabToHome()
        pageError = nil
        navPending = false
        readerActive = false
        canStepBack = false
        canGoForward = false
    }


    // refreshes navigation state
    private func refreshNavigationState(from hostName: WKWebView) {
        guard hostName == liveWebView else { return }
        canStepBack = hostName.canGoBack
        canGoForward = hostName.canGoForward
    }

    // applies url to web view
    private func applyURLToWebView(_ linkURL: URL, in hostName: WKWebView) {
        guard vaultRef?.launchScenario.flatMap(PageLoadError.sampleFailure) == nil else { return }
        if LinkPulse.singleton.linkSevered, !linkURL.isFileURL {
            self.navPending = false
            pageError = .offline
            return
        }
        if linkURL.isFileURL {
            hostName.loadFileURL(linkURL, allowingReadAccessTo: linkURL.deletingLastPathComponent())
        } else {
            hostName.load(URLRequest(url: linkURL))
        }
    }

    // Releases web views of tabs that no longer exist.
    func purgeOrphanWebViews() {
        guard let vaultRef else { return }
        for id in Array(pageSurfaces.keys) where !vaultRef.tabStrip.contains(where: { $0.id == id }) {
            pageSurfaces[id]?.stopLoading()
            pageSurfaces[id]?.navigationDelegate = nil
            pageSurfaces[id]?.uiDelegate = nil
            self.pageSurfaces.removeValue(forKey: id)
            appliedLoadRevision.removeValue(forKey: id)
        }
    }

    // Re-applies the blocking rules after settings change.
    func refreshShieldScripts(_ hostName: WKWebView? = nil, completion: (() -> Void)? = nil) {
        // A settings change (no explicit web view) must also reload the visible page so the rules take effect.
        let reloadsVisiblePage = hostName == nil
        guard let vaultRef else {
            completion?()
            return
        }
        let webViewBatch = hostName.map { [$0] } ?? Array(pageSurfaces.values)    
        let blockAds = vaultRef.shieldAds
        let blockTrackers = vaultRef.shieldTrackers
        let blockRedirects = vaultRef.shieldRedirects
        let exceptions = vaultRef.shieldExceptions
        shieldRulesRefresh?.cancel()
        shieldRulesRefresh = Task {
            for hostedWebView in webViewBatch {
                let pageHost = hostedWebView.url?.host ?? ""
                let shieldEngaged = !exceptions.contains(pageHost) && !ContentBlockerEngine.isPageSafelisted(pageHost)
                await ContentBlockerEngine.installBlockRules(
                    to: hostedWebView.configuration.userContentController,
                    blockAds: blockAds,
                    blockTrackers: blockTrackers,
                    blockRedirects: blockRedirects,
                    shieldEngaged: shieldEngaged
                )
            }
            if reloadsVisiblePage, !Task.isCancelled, let visiblePage = liveWebView, visiblePage.url != nil {
                AppDiagnosticsLog.event("adshield reload ads=\(blockAds) trackers=\(blockTrackers)")
                visiblePage.reload()
            }
            completion?()
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        navPending = true
        if let id = pageSurfaces.first(where: { $0.value === webView })?.key {
            translatedTargets[id] = nil
        }
        if webView === liveWebView {
            pageTranslationBar = nil
            translationContextID = UUID()
            pageTranslationCache.removeAll()
            pageTranslationTarget = nil
        }
        selectedTextSpeech.closeListening()
        if vaultRef?.launchScenario.flatMap(PageLoadError.sampleFailure) == nil {
            pageError = nil
        }
        pageText = ""
        readerActive = false
        (webView as? BrowsWebView)?.sampledPageColor = nil
        pageUsesLightBackground = false
        pageTopBackgroundColor = nil
        if vaultRef?.launchScenario == nil { vaultRef?.blockedTally = 0 }
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive scriptEnvelope: WKScriptMessage) {
        guard scriptEnvelope.name == "browsProtection", let shieldPayload = scriptEnvelope.body as? String else { return }
        vaultRef?.tallyBlockedRequest(shieldPayload)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        refreshNavigationState(from: webView)
        capturePageColor(webView)
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard let webView = liveWebView, scrollView == webView.scrollView else { return }
        hideScrollEdges(scrollView)
        let topEdge = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
        let pastScrollThreshold = topEdge > 12
        if isScrolled != pastScrollThreshold { isScrolled = pastScrollThreshold }
        let sampleInstant = CFAbsoluteTimeGetCurrent()
        guard sampleInstant - lastTopColorCapture > 0.3 else { return }
        lastTopColorCapture = sampleInstant
        capturePageColor(webView)
    }

    // hide scroll edges
    private func hideScrollEdges(_ scrollView: UIScrollView) {
        guard #available(iOS 26.0, *) else { return }
        scrollView.topEdgeEffect.isHidden = true
        scrollView.bottomEdgeEffect.isHidden = true
        scrollView.leftEdgeEffect.isHidden = true
        scrollView.rightEdgeEffect.isHidden = true
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView == liveWebView else { return }
        navPending = false
        pageError = nil
        refreshNavigationState(from: webView)
        if vaultRef?.launchScenario == "page-scroll" { webView.evaluateJavaScript("window.scrollTo(0, 240)") }
        if let linkURL = webView.url { vaultRef?.logVisit(headingText: webView.title ?? "", url: linkURL) }
        syncTopScrollInsets(for: webView)
        capturePageColor(webView)
        if showFind, !findText.isEmpty { searchInPage(findText) }
    }

    // Snapshot for the tab switcher.
    func capturePreview(for tabID: UUID) {
        guard let hostName = pageSurfaces[tabID], hostName.url != nil else { return }
        captureTabPreview(for: hostName, tabID: tabID)
    }

    // refreshes visible tab previews
    func refreshVisibleTabPreviews(_ tabs: [BrowserTab]) {
        for tab in tabs where tab.pageURL != nil {
            capturePreview(for: tab.id)
        }
    }

    private func scrollSafeTop(for webView: WKWebView) -> CGFloat {
        webView.window?.safeAreaInsets.top ?? 0
    }

    /// Keep a resting inset below the island; scrolling lets the page reach the physical screen edge.
    func syncTopScrollInsets(for webView: WKWebView) {
        let scroll = webView.scrollView
        let bottomChrome: CGFloat = 96
        if abs(scroll.contentInset.bottom - bottomChrome) > 0.5 {
            scroll.contentInset.bottom = bottomChrome
        }
        if abs(scroll.verticalScrollIndicatorInsets.bottom - bottomChrome) > 0.5 {
            scroll.verticalScrollIndicatorInsets.bottom = bottomChrome
        }
        let safeTop = scrollSafeTop(for: webView)
        if abs(scroll.verticalScrollIndicatorInsets.top - safeTop) > 0.5 {
            scroll.verticalScrollIndicatorInsets.top = safeTop
        }
        let delta = safeTop - scroll.contentInset.top
        guard abs(delta) > 0.5 else { return }
        UIView.performWithoutAnimation {
            scroll.contentInset.top = safeTop
            scroll.contentOffset.y -= delta
        }
    }

    // captures tab preview
    private func captureTabPreview(for webView: WKWebView, tabID: UUID? = nil) {
        let id = tabID ?? focusedTabKey
        guard let id, webView.url != nil else { return }
        let snapshotConfig = WKSnapshotConfiguration()
        snapshotConfig.snapshotWidth = NSNumber(value: 480)
        webView.takeSnapshot(with: snapshotConfig) { image, _ in
            guard let image else { return }
            Task {
                TabPreviewStore.singleton.storeThumb(image, for: id)
            }
        }
    }

    /// Bleed under the status bar follows the pixel row actually visible at the top, not `body` (many sites use a dark header on a white page).
    private func capturePageColor(_ webView: WKWebView) {
        let pageColorProbeJS = """
            (() => {
              const opaque = (value) => {
                if (!value || value === 'transparent' || value === 'rgba(0, 0, 0, 0)') return false;
                const m = value.match(/rgba?\\(([^)]+)\\)/);
                if (!m) return true;
                const parts = m[1].split(',').map((part) => parseFloat(part.trim()));
                return parts.length < 4 || parts[3] > 0.05;
              };
              const resolve = (el) => {
                let node = el;
                while (node && node !== document.documentElement.parentElement) {
                  const value = getComputedStyle(node).backgroundColor;
                  if (opaque(value)) return value;
                  node = node.parentElement;
                }
                return '';
              };
              const x = Math.max(1, Math.floor(window.innerWidth / 2));
              const sampleY = 2;
              const top = resolve(document.elementFromPoint(x, sampleY));
              if (top) return top;
              return resolve(document.body) || resolve(document.documentElement);
            })()
            """
        Task {
            // guard first, work after
            guard let slot = try? await webView.evaluateJavaScript(pageColorProbeJS), let draftText = slot as? String,
                let color = UIColorProbe.fromCSSRGB(draftText)
            else { return }
            guard webView == liveWebView else { return }
            (webView as? BrowsWebView)?.sampledPageColor = color
            pageTopBackgroundColor = color
            webView.underPageBackgroundColor = color
            webView.scrollView.backgroundColor = color
            pageUsesLightBackground = UIColorProbe.isLightBackground(color)
            webView.superview?.setNeedsLayout()
        }
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled else { return }
        navPending = false
        guard webView == liveWebView else { return }
        if vaultRef?.launchScenario.flatMap(PageLoadError.sampleFailure) != nil { return }
        pageError = PageLoadError.mapURLError(error, url: webView.url ?? vaultRef?.currentTab?.pageURL)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        self.webView(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        guard let linkURL = navigationAction.request.url else {  
            decisionHandler(.cancel)
            return
        }
        let redirectHostKind = ContentBlockerEngine.hostShieldKind(forHost: linkURL.host ?? "")
        guard ["https", "http", "about", "file"].contains(linkURL.scheme ?? "") else {
            decisionHandler(.cancel)
            return
        }
        if redirectHostKind == "redirects", vaultRef?.shieldRedirects == true {
            vaultRef?.tallyBlockedRequest("redirects")
            decisionHandler(.cancel)
            return
        }
        if navigationAction.shouldPerformDownload { decisionHandler(.download) } else { decisionHandler(.allow) }
    }

    func webView(
        _ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }


    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil, let linkURL = navigationAction.request.url,
            ["http", "https"].contains(linkURL.scheme ?? "")
        {
            vaultRef?.navigateInput(linkURL.absoluteString, inNewTab: true)
        }
        return nil
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(
        _ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String,
        completionHandler: @escaping @MainActor @Sendable (URL?) -> Void
    ) {
        let downloadScratchDir = URL.applicationSupportDirectory.appending(
            path: "107Brows/downloads/" + UUID().uuidString, directoryHint: .isDirectory)
        do {
            try FileManager.default.createDirectory(at: downloadScratchDir, withIntermediateDirectories: true)
            let name = (suggestedFilename as NSString).lastPathComponent
            let destination = downloadScratchDir.appending(path: name.isEmpty ? "Download" : name)
            downloadDestinations[ObjectIdentifier(download)] = destination
            completionHandler(destination)
        } catch {
            completionHandler(nil)
            vaultRef?.bannerText = String(localized: "There is not enough space to save this file.")
        }
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let linkURL = downloadDestinations.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let bytes = (try? linkURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        vaultRef?.savedDownloads.insert(
            DownloadItem(
                assetLabel: linkURL.lastPathComponent, diskFileURL: linkURL,
                byteSizeLabel: ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)), at: 0)
        vaultRef?.flushSnapshot()
        vaultRef?.modalLane = .downloads
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {  
        downloadDestinations.removeValue(forKey: ObjectIdentifier(download))
        vaultRef?.bannerText = String(localized: "Download failed — tap the link again to retry.")
    }


    func queueExplainFromSelection() {
        guard let vaultRef, !vaultRef.incognito, let liveWebView else { return }
        Task {
            let selection = await selectedText(in: liveWebView)
            guard !selection.isEmpty else { return }
            vaultRef.quotedSpan = selection
            vaultRef.pageAssistKind = "Explain"
            vaultRef.modalLane = .ai
        }
    }

    func listenToSelection() {
        guard let liveWebView else { return }
        let hostName = liveWebView
        Task {
            let selection = await selectedText(in: hostName)
            selectedTextSpeech.closeListening()
            if !selection.isEmpty {
                selectedTextSpeech.startListening(selection, fromSelection: true)
            } else {
                // Nothing selected: read the page text instead.
                let page = await harvestReadableText()
                selectedTextSpeech.startListening(page, fromSelection: false)
            }
        }
    }

    func queueTranslateFromSelection() {
        guard let vaultRef, !vaultRef.incognito, let liveWebView else { return }
        pendingTranslationIsWholePage = false
        let hostName = liveWebView
        Task {
            let selection = await selectedText(in: hostName)
            guard !selection.isEmpty else { return }
            vaultRef.quotedSpan = selection
            vaultRef.modalLane = .translate
        }
    }

    func queueTranslatePage() {
        guard let vaultRef, !vaultRef.incognito, liveWebView != nil else { return }
        pendingTranslationIsWholePage = true
        vaultRef.modalLane = .translate
    }

    struct PageTextSnapshot {
        let contextID: UUID
        let captureID: String
        let items: [String]
    }

    func isTranslationContextCurrent(_ contextID: UUID) -> Bool {
        translationContextID == contextID && vaultRef?.incognito != true && vaultRef?.activeTabKey == focusedTabKey && liveWebView != nil && !navPending
    }

    func cachedPageTranslation(source: String?, target: String, contextID: UUID) -> [String: String] {
        guard isTranslationContextCurrent(contextID) else { return [:] }
        return pageTranslationCache[(source ?? "auto") + "|" + target] ?? [:]
    }

    func rememberPageTranslation(_ value: String, text: String, source: String?, target: String, contextID: UUID) {
        guard isTranslationContextCurrent(contextID) else { return }
        let key = (source ?? "auto") + "|" + target
        if pageTranslationCache.count >= 4, pageTranslationCache[key] == nil { pageTranslationCache.removeAll() }
        pageTranslationCache[key, default: [:]][text] = value
    }

    func captureTranslatableTextNodes() async -> PageTextSnapshot? {
        let contextID = translationContextID
        guard isTranslationContextCurrent(contextID), let webView = liveWebView else { return nil }
        let captureID = UUID().uuidString
        // The isolated WebKit world protects the snapshot and mapping from page scripts.
        let script = """
        const ignored = 'SCRIPT,STYLE,NOSCRIPT,TEMPLATE,SVG,CANVAS,FORM,INPUT,TEXTAREA,SELECT,OPTION,[contenteditable],[hidden],[aria-hidden="true"]';
        const walker = document.createTreeWalker(document.body || document.documentElement, NodeFilter.SHOW_TEXT);
        const nodes = [];
        let node;
        while ((node = walker.nextNode())) {
          const parent = node.parentElement;
          if (!parent || parent.closest(ignored) || parent.isContentEditable || !parent.getClientRects().length) continue;
          const style = getComputedStyle(parent);
          if (style.visibility === 'hidden' || style.display === 'none') continue;
          const text = node.nodeValue || '';
          if (text.trim().length < 2) continue;
          nodes.push(node);
        }
        window.__browsTranslationCapture = { id: captureID, nodes, originals: nodes.map(node => node.nodeValue || ''), applied: null };
        return window.__browsTranslationCapture.originals;
        """
        let result = try? await webView.callAsyncJavaScript(script, arguments: ["captureID": captureID], in: nil, contentWorld: .defaultClient)
        guard isTranslationContextCurrent(contextID), webView === liveWebView, let items = result as? [String], !items.isEmpty else { return nil }
        return PageTextSnapshot(contextID: contextID, captureID: captureID, items: items)
    }

    func validatePageTranslationSnapshot(_ snapshot: PageTextSnapshot) async -> Bool {
        guard isTranslationContextCurrent(snapshot.contextID), let webView = liveWebView else { return false }
        let script = """
        const snapshot = window.__browsTranslationCapture;
        return !!snapshot && snapshot.id === captureID && !snapshot.applied && snapshot.nodes.every((node, i) => node.isConnected && node.nodeValue === snapshot.originals[i]);
        """
        let result = try? await webView.callAsyncJavaScript(script, arguments: ["captureID": snapshot.captureID], in: nil, contentWorld: .defaultClient)
        return result as? Bool == true && webView === liveWebView && isTranslationContextCurrent(snapshot.contextID)
    }

    /// Apply only to the same live document, with a complete one-to-one mapping. Never insert HTML or JS from the server.
    func applyPageTranslations(_ strings: [String], target: String, snapshot: PageTextSnapshot) async -> Bool {
        guard isTranslationContextCurrent(snapshot.contextID), strings.count == snapshot.items.count,
              let webView = liveWebView, let tabID = focusedTabKey else { return false }
        let script = """
        const snapshot = window.__browsTranslationCapture;
        if (!snapshot || snapshot.id !== captureID || snapshot.nodes.length !== translated.length || snapshot.applied) return false;
        for (let i = 0; i < snapshot.nodes.length; i++) {
          if (!snapshot.nodes[i].isConnected || snapshot.nodes[i].nodeValue !== snapshot.originals[i] || typeof translated[i] !== 'string') return false;
        }
        for (let i = 0; i < snapshot.nodes.length; i++) snapshot.nodes[i].nodeValue = translated[i];
        snapshot.applied = translated;
        return true;
        """
        let result = try? await webView.callAsyncJavaScript(script, arguments: ["captureID": snapshot.captureID, "translated": strings], in: nil, contentWorld: .defaultClient)
        guard result as? Bool == true, isTranslationContextCurrent(snapshot.contextID), webView === liveWebView else { return false }
        translatedTargets[tabID] = target
        pageTranslationTarget = target
        return true
    }

    func restorePageOriginal() async {
        guard let webView = liveWebView, let tabID = focusedTabKey else { return }
        let contextID = translationContextID
        let script = """
        const snapshot = window.__browsTranslationCapture;
        if (!snapshot || !snapshot.applied) return false;
        for (let i = 0; i < snapshot.nodes.length; i++) {
          if (snapshot.nodes[i].isConnected && snapshot.nodes[i].nodeValue === snapshot.applied[i]) snapshot.nodes[i].nodeValue = snapshot.originals[i];
        }
        delete window.__browsTranslationCapture;
        return true;
        """
        let result = try? await webView.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)
        guard isTranslationContextCurrent(contextID), webView === liveWebView else { return }
        if result as? Bool == true {
            translatedTargets[tabID] = nil
            pageTranslationTarget = nil
        }
    }

    // queue lookup from selection
    func queueLookupFromSelection() {
        guard let vaultRef, let liveWebView else { return }
        let hostName = liveWebView
        Task {
            let picked = await selectedText(in: hostName)
            guard !picked.isEmpty,
                let lookupLink = AddressResolver.coerceNavigableURL(picked, engine: vaultRef.queryEngine)
            else { return }
            hostName.load(URLRequest(url: lookupLink))
        }
    }

    func selectedText(in hostName: WKWebView? = nil) async -> String {
        guard let hostName = hostName ?? liveWebView else { return "" }
        let selectionSnippet = try? await hostName.evaluateJavaScript("window.getSelection().toString()")
        return String((selectionSnippet as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(4000))
    }


    func harvestReadableText() async -> String {
        guard vaultRef?.incognito != true, let liveWebView else { return "" }
        let bodyPlainText = try? await liveWebView.evaluateJavaScript("document.body.innerText")
        pageText = String((bodyPlainText as? String ?? "").prefix(60000))
        return pageText
    }

    enum InPageFindDirection { case forward, backward }

    // Find in page: highlights all matches and the active one.
    func searchInPage(_ query: String) {
        findText = query
        findMatchIndex = 0
        self.findMatchCount = 0
        findRevision += 1
        let revisionNumber = findRevision
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            clearInPageFind()
            return
        }
        guard let liveWebView else { return }
        if findSavedKeyboardDismissMode == nil {
            findSavedKeyboardDismissMode = liveWebView.scrollView.keyboardDismissMode
        }
        liveWebView.scrollView.keyboardDismissMode = .none
        let encodedQuery =
            (try? JSONSerialization.data(withJSONObject: [query])).flatMap { String(data: $0, encoding: .utf8) } ?? "[\"\"]"
        let queryLiteral = String(encodedQuery.dropFirst().dropLast())
        let findScript = """
            (() => {
              const requestRevision = \(revisionNumber);
              const currentRevision = Number(window.__findRequestRevision || 0);
              if (requestRevision < currentRevision) return { stale: true, count: 0, index: 0 };
              window.__findRequestRevision = requestRevision;
              const query = \(queryLiteral).toLocaleLowerCase();
              if (!query) return { count: 0, index: 0 };
              const walker = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
              const matches = [];
              const matchRects = [];
              const isVisible = (element) => {
                if (!element || element.closest('script,style,noscript,svg,template,[hidden],[inert],[aria-hidden="true"]')) return false;
                if (typeof element.checkVisibility === 'function' && !element.checkVisibility({ checkOpacity: true, checkVisibilityCSS: true })) return false;
                for (let current = element; current; current = current.parentElement) {
                  if (current.hidden || current.getAttribute('aria-hidden') === 'true') return false;
                  const style = getComputedStyle(current);
                  if (style.display === 'none' || style.visibility === 'hidden' || style.visibility === 'collapse' || Number(style.opacity) === 0) return false;
                  if (current === document.body) break;
                }
                return true;
              };
              const visibleRect = (range) => {
                const pieces = Array.from(range.getClientRects()).filter(rect => rect.width > 0.5 && rect.height > 0.5);
                if (!pieces.length) return null;
                let rect = range.getBoundingClientRect();
                let clipped = { left: rect.left, top: rect.top, right: rect.right, bottom: rect.bottom };
                let ancestor = range.startContainer.parentElement;
                while (ancestor && ancestor !== document.body && ancestor !== document.documentElement) {
                  const style = getComputedStyle(ancestor);
                  const clipsX = /(hidden|clip|scroll|auto)/.test(style.overflowX);
                  const clipsY = /(hidden|clip|scroll|auto)/.test(style.overflowY);
                  if (clipsX || clipsY) {
                    const bounds = ancestor.getBoundingClientRect();
                    if (clipsX) {
                      clipped.left = Math.max(clipped.left, bounds.left);
                      clipped.right = Math.min(clipped.right, bounds.right);
                    }
                    if (clipsY) {
                      clipped.top = Math.max(clipped.top, bounds.top);
                      clipped.bottom = Math.min(clipped.bottom, bounds.bottom);
                    }
                    if (clipped.right - clipped.left <= 0.5 || clipped.bottom - clipped.top <= 0.5) return null;
                  }
                  ancestor = ancestor.parentElement;
                }
                return clipped;
              };
              const duplicatesVisibleMatch = (candidate) => matchRects.some(existing => {
                const width = Math.max(0, Math.min(candidate.right, existing.right) - Math.max(candidate.left, existing.left));
                const height = Math.max(0, Math.min(candidate.bottom, existing.bottom) - Math.max(candidate.top, existing.top));
                const overlap = width * height;
                const candidateArea = Math.max(1, (candidate.right - candidate.left) * (candidate.bottom - candidate.top));
                const existingArea = Math.max(1, (existing.right - existing.left) * (existing.bottom - existing.top));
                return overlap / Math.min(candidateArea, existingArea) >= 0.82;
              });
              let node;
              while ((node = walker.nextNode())) {
                if (!node.nodeValue || !node.nodeValue.trim() || node.parentElement?.closest('script,style,noscript,svg,template,[aria-hidden="true"]')) continue;
                const text = node.nodeValue.toLocaleLowerCase();
                if (!text.includes(query) || !isVisible(node.parentElement)) continue;
                let start = 0;
                let position;
                while ((position = text.indexOf(query, start)) !== -1) {
                  const range = document.createRange();
                  range.setStart(node, position);
                  range.setEnd(node, position + query.length);
                  const rect = visibleRect(range);
                  if (rect && !duplicatesVisibleMatch(rect)) {
                    matches.push(range);
                    matchRects.push(rect);
                  }
                  start = position + query.length;
                }
              }
              window.__findMatches = matches;
              window.__findIndex = matches.length ? 0 : -1;
              const styleId = 'find-highlight-style';
              let style = document.getElementById(styleId);
              if (!style) {
                style = document.createElement('style');
                style.id = styleId;
                document.head.appendChild(style);
              }
              style.textContent = '::highlight(find-all){background:#ffe45c;color:#111}::highlight(find-active){background:#41c99b;color:#111}';
              if (window.CSS?.highlights && window.Highlight) {
                CSS.highlights.delete('find-all');
                CSS.highlights.delete('find-active');
                if (matches.length) {
                  if (matches.length > 1) CSS.highlights.set('find-all', new Highlight(...matches.slice(1)));
                  CSS.highlights.set('find-active', new Highlight(matches[0]));
                }
              }
              if (matches.length) {
                const rect = matches[0].getBoundingClientRect();
                window.scrollTo({ top: window.scrollY + rect.top - window.innerHeight * 0.42, behavior: 'smooth' });
              }
              return { count: matches.length, index: matches.length ? 1 : 0 };
            })()
            """
        Task {
            do {
                try await Task.sleep(for: .milliseconds(110))
            } catch {
                logSwallowed(error)
            }
            guard self.findRevision == revisionNumber, self.findText == query else { return }
            let searchResult = try? await liveWebView.evaluateJavaScript(findScript) as? [String: Any]
            guard self.findRevision == revisionNumber, self.findText == query, searchResult?["stale"] as? Bool != true else {
                return
            }
            self.findMatchCount = searchResult?["count"] as? Int ?? 0
            self.findMatchIndex = searchResult?["index"] as? Int ?? 0
        }
    }

    // Moves on to find
    func advanceFind(direction: InPageFindDirection = .forward) {
        guard !findText.isEmpty else { return }
        guard let liveWebView else { return }
        if findSavedKeyboardDismissMode == nil {
            findSavedKeyboardDismissMode = liveWebView.scrollView.keyboardDismissMode
        }
        liveWebView.scrollView.keyboardDismissMode = .none
        let searchQuery = findText
        let revisionNumber = findRevision
        let step = direction == .forward ? 1 : -1
        let moveScript = """
            (() => {
              if (Number(window.__findRequestRevision || 0) !== \(revisionNumber)) return { stale: true, count: 0, index: 0 };
              const matches = window.__findMatches || [];
              if (!matches.length) return { count: 0, index: 0 };
              const current = Number.isInteger(window.__findIndex) ? window.__findIndex : 0;
              const index = (current + (\(step)) + matches.length) % matches.length;
              window.__findIndex = index;
              if (window.CSS?.highlights && window.Highlight) {
                CSS.highlights.delete('find-all');
                CSS.highlights.delete('find-active');
                const otherMatches = matches.filter((_, matchIndex) => matchIndex !== index);
                if (otherMatches.length) CSS.highlights.set('find-all', new Highlight(...otherMatches));
                CSS.highlights.set('find-active', new Highlight(matches[index]));
              }
              const activeRange = matches[index];
              const rect = activeRange.getBoundingClientRect();
              const startNode = activeRange.startContainer;
              let scrollParent = startNode.nodeType === Node.ELEMENT_NODE ? startNode : startNode.parentElement;
              while (scrollParent && scrollParent !== document.body && scrollParent !== document.documentElement) {
                const style = getComputedStyle(scrollParent);
                if (scrollParent.scrollHeight > scrollParent.clientHeight && /(auto|scroll|overlay)/.test(style.overflowY)) break;
                scrollParent = scrollParent.parentElement;
              }
              if (scrollParent && scrollParent !== document.body && scrollParent !== document.documentElement) {
                const parentRect = scrollParent.getBoundingClientRect();
                scrollParent.scrollTo({ top: scrollParent.scrollTop + rect.top - parentRect.top - scrollParent.clientHeight * 0.42, behavior: 'smooth' });
              } else {
                window.scrollTo({ top: window.scrollY + rect.top - window.innerHeight * 0.42, behavior: 'smooth' });
              }
              return { count: matches.length, index: index + 1 };
            })()
            """
        Task {
            let moveResult = try? await liveWebView.evaluateJavaScript(moveScript) as? [String: Any]
            guard self.findText == searchQuery, self.findRevision == revisionNumber, moveResult?["stale"] as? Bool != true else {
                return
            }
            self.findMatchCount = moveResult?["count"] as? Int ?? self.findMatchCount
            self.findMatchIndex = moveResult?["index"] as? Int ?? self.findMatchIndex
        }
    }

    // clears in page find
    func clearInPageFind() {
        findRevision += 1
        let clearRevision = findRevision
        if let liveWebView, let findSavedKeyboardDismissMode {
            liveWebView.scrollView.keyboardDismissMode = findSavedKeyboardDismissMode
            self.findSavedKeyboardDismissMode = nil
        }
        if let liveWebView {
            Task {
                _ = try? await liveWebView.evaluateJavaScript(
                    """
                    (() => {
                      window.__findRequestRevision = Math.max(Number(window.__findRequestRevision || 0), \(clearRevision));
                      if (window.CSS?.highlights) {
                        CSS.highlights.delete('find-all');
                        CSS.highlights.delete('find-active');
                      }
                      window.__findMatches = [];
                      window.__findIndex = -1;
                      document.getElementById('find-highlight-style')?.remove();
                      return true;
                    })()
                    """)
            }
        }
    }

    // Wipes cookies, cache and storage.
    func clearWebData() async {
        let defaultWebsiteStore = WKWebsiteDataStore.default()
        await defaultWebsiteStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }
}

extension CGRect {
    // almost equal
    func almostEqual(to other: CGRect) -> Bool {
        abs(minX - other.minX) < 0.5 && abs(minY - other.minY) < 0.5 && abs(width - other.width) < 0.5
            && abs(height - other.height) < 0.5
    }
}
