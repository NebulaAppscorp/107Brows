//
//  BrowserRootView.swift
//  Brows107
//    
//  Created by Aleksandra Savchuk on 11/11/26.
//

import SwiftUI
import WebKit

/// Owns the page, the chrome and every modal route.
struct BrowserRootView: View {
    // view state
    @Environment(BrowserStore.self) private var vault
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var webLane = WebSession()
    @State private var omniboxDraft = ""
    @State private var keyboardVisible = false


    private var hasPage: Bool { vault.currentTab?.pageURL != nil }
    private var showTopChrome: Bool { vault.chromePane == 1 || (vault.chromePane == 0 && !hasPage) }
    private var showBrowserBottom: Bool { vault.chromePane == 0 && !webLane.readerActive }
    private var showsAIOnBar: Bool { hasPage && vault.aiOrbVisible && !vault.incognito }
    private var isBrowserMenuPresented: Bool { vault.modalLane == .menu }
    private var pageTopUsesLightColor: Bool { (vault.preferredScheme ?? systemColorScheme) == .light }
    private var pageTopColor: Color {
        if let pageColor = webLane.pageTopBackgroundColor { return Color(uiColor: pageColor) }
        return pageTopUsesLightColor ? .white : .black
    }

    var body: some View {
        @Bindable var vault = vault
        ZStack {
            backdrop.ignoresSafeArea()
            NavigationStack {
                surfacePages
                .background(Color.clear)
                .navigationBarTitleDisplayMode(.inline)
                // Chat text must not show through the navigation controls while scrolling.
                .toolbarBackground(.hidden, for: .navigationBar)
                .toolbar(showTopChrome && !webLane.readerActive ? .visible : .hidden, for: .navigationBar)
                .safeAreaPadding(.top, 0)
                .toolbarColorScheme(
                    hasPage && !webLane.readerActive ? (pageTopUsesLightColor ? .light : .dark) : nil,
                    for: .navigationBar
                )
                .background {
                    if hasPage && !webLane.readerActive {
                        PageStatusBar(lightBackground: pageTopUsesLightColor).frame(width: 0, height: 0)
                    }
                }
                .toolbar { browserNavBar }
            }
            .overlay(alignment: .bottom) {
                if vault.chromePane == 0, hasPage, !webLane.readerActive, vault.modalLane != .menu {
                    PageAssistBars(speech: webLane.selectedTextSpeech, webLane: webLane)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 114)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(3)
                }
                if showBrowserBottom, vault.modalLane != .menu, webLane.showFind, hasPage {
                    findControl
                    .padding(.bottom, keyboardVisible ? 8 : 88)
                    .zIndex(2)
                }
                // Site panel: a plain rounded card floating above the toolbar, no dim and no popover tail.
                ZStack(alignment: .bottom) {
                    if vault.modalLane == .site {
                        // A tap anywhere outside the card closes it, like the popover did.
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture { vault.modalLane = nil }
                        SitePanelView(webLane: webLane)
                            .modifier(SiteShieldCardSurface())
                            // Same spot the popover card used to occupy.
                            .padding(.bottom, 84)
                            .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)))
                    }
                }
                .animation(.smooth(duration: 0.22), value: vault.modalLane == .site)
            }
            .onChange(of: webLane.showFind) { _, isShown in
                if !isShown {
                    self.keyboardVisible = false
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) {
                notification in
                // frame must exist here
                guard let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect else { return }
                let keyWindow = UIApplication.shared.connectedScenes
                    .compactMap { $0 as? UIWindowScene }
                    .flatMap(\.windows)
                    .first(where: \.isKeyWindow)
                let inset: CGFloat
                // Only when there is a key window
                if let keyWindow {
                    let keyboardFrame = keyWindow.convert(frame, from: keyWindow.screen.coordinateSpace)
                    inset = max(0, keyWindow.bounds.maxY - keyboardFrame.minY)
                } else {  
                    inset = max(0, UIScreen.main.bounds.maxY - frame.minY)
                }
                let isKeyboardVisible = inset > 20
                if keyboardVisible != isKeyboardVisible { keyboardVisible = isKeyboardVisible }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                if !webLane.showFind { keyboardVisible = false }
            }
            // Apple language download UI is presented from here, never from inside a sheet.
            .modifier(LanguagePackPromptHost())
            // full screen on purpose, it has its own chrome
            .fullScreenCover(isPresented: searchCover, onDismiss: { vault.drainModalQueue() }) {
                AddressSearchView(initialText: omniboxDraft)
            }
            .fullScreenCover(isPresented: cameraCover, onDismiss: { vault.drainModalQueue() }) {
                PhotoSearchView()
            }
            .fullScreenCover(isPresented: tabsCover, onDismiss: { vault.drainModalQueue() }) { 
                TabsView()
            }
            .fullScreenCover(item: fullScreenPresentation, onDismiss: { vault.drainModalQueue() }) { item in
                switch item {
                // Library case
                case .library: LibraryView()
                // settings case
                case .settings: SettingsView(webLane: webLane)
                case .downloads: DownloadsView()
                case .protection: ProtectionView(webLane: webLane)
                case .tokens: TokenStoreView()
                default: EmptyView()
                }
            }
            // full screen on purpose, it has its own chrome
            .fullScreenCover(isPresented: pdfCover, onDismiss: { vault.drainModalQueue() }) {
                DocumentView()
            }
            // presented as a sheet
            .sheet(item: sheetPresentation, onDismiss: {
                vault.drainModalQueue()
                if #available(iOS 18.0, *) { LanguagePackGate.shared.sheetDidDismiss() }
                if TranslationPaywallRelay.consume() { vault.presentProPaywall() }
            }) { item in
                switch item {
                // tabs
                case .tabs: TabsView()
                // Library case
                case .library: LibraryView()
                // When settings
                case .settings: SettingsView(webLane: webLane)
                case .camera: PhotoSearchView()
                // visual matches
                case .visualMatches:
                    VisualMatchesView(
                        searchPhase: vault.launchScenario == "matches-empty"
                            ? .empty
                            : vault.launchScenario == "matches-unreadable"
                                ? .unreadable : vault.launchScenario == "matches-offline" ? .offline : .results)
                case .downloads: DownloadsView()
                // when protection
                case .protection: ProtectionView(webLane: webLane)
                // site
                case .site: EmptyView()
                // ai
                case .ai: PageAIView(webLane: webLane) 
                case .translate:
                    TranslateSelectionView()
                case .tokens: EmptyView() // full-screen cover
                case .menu: EmptyView()
                case .chats: ConversationsView()
                case .models: EmptyView()
                // pdf case
                case .pdf: DocumentView()
                // when search
                case .search: EmptyView()
                }
            }
            // react to the change here
            .onChange(of: vault.tabStrip) { _, _ in webLane.purgeOrphanWebViews() }
            // react to the change here
            .onChange(of: vault.shieldAds) { _, _ in
                webLane.refreshShieldScripts()
                vault.writeShieldPrefs()
            }
            .onChange(of: vault.shieldRedirects) { _, _ in
                webLane.refreshShieldScripts()
                vault.writeShieldPrefs()
            }
            .onChange(of: vault.shieldTrackers) { _, _ in
                webLane.refreshShieldScripts()
                vault.writeShieldPrefs()
            }
            // react to the change here
            .onChange(of: vault.shieldExceptions) { _, _ in
                webLane.refreshShieldScripts()
                vault.writeShieldPrefs() 
            }
            .task { await applyLaunchScenario() }
            .environment(webLane)
        }
        .overlay {
            GeometryReader { geometry in
                ZStack(alignment: .bottom) {
                    browserMenuScrim
                        .opacity(isBrowserMenuPresented ? 1 : 0)
                        .allowsHitTesting(isBrowserMenuPresented)
                        .accessibilityHidden(!isBrowserMenuPresented)
                    browserMenuOverlay
                        .compositingGroup()
                        .offset(y: isBrowserMenuPresented ? 0 : geometry.size.height)
                        .allowsHitTesting(isBrowserMenuPresented)
                        .accessibilityHidden(!isBrowserMenuPresented)
                }
                // size matches the mock
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                // animate only on this value
                .animation(.spring(response: 0.42, dampingFraction: 0.9), value: isBrowserMenuPresented)
            }
            .ignoresSafeArea()
        }
        .onAppear {
            if ["menu", "menu-dark"].contains(vault.launchScenario ?? "") { vault.modalLane = .menu }
        }
    } 
}

// MARK: - BrowserRootView helpers
extension BrowserRootView {
    @ViewBuilder
    private var surfacePages: some View {
        if hasPage {
            if vault.chromePane == 1 {
                ChatView()
            } else {
                browserPage
            }
        } else {
            TabView(selection: surfaceBinding) {
                browserPage.tag(0)
                ChatView().tag(1)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
        }
    }

    private var browserPage: some View {
        browser
            .browsBrowserBottomToolbar(shows: showBrowserBottom && !webLane.showFind) {
                browserBottomBar
                    .animation(nil, value: vault.modalLane)
        }
            .browsScrollEdgeEffectHidden(.bottom)
            .ignoresSafeArea(.container, edges: .top)
    }

    private var findControl: some View {
        FindOnPageBar(
            draftText: $webLane.findText,
            matchIndex: webLane.findMatchIndex,
            matchCount: webLane.findMatchCount,
            autoFocus: vault.launchScenario != "find-no-keyboard" && vault.launchScenario != "find-live-no-keyboard",
            onQueryChange: { webLane.searchInPage($0) },
            onSubmit: { webLane.advanceFind(direction: .forward) },
            onPrev: { webLane.advanceFind(direction: .backward) },
            onNext: { webLane.advanceFind(direction: .forward) },
            onDone: {
                webLane.clearInPageFind()
                webLane.showFind = false
                webLane.findText = ""
                webLane.findMatchIndex = 0
                webLane.findMatchCount = 0
            }
        )
    }

    // browser nav bar
    @ToolbarContentBuilder private var browserNavBar: some ToolbarContent {
        if showTopChrome {
            IsolatedToolbarItem {
                ToolbarItem(placement: .principal) {
                    SurfaceSwitch(chromePaneIndex: surfaceBinding, isPrivate: vault.incognito)
                }
            }
            if vault.chromePane == 1 {
                IsolatedToolbarItem {
                    ToolbarItem(placement: .topBarLeading) {
                        HamburgerGlassButton(a11yTitle: "Chats", onTap: presentChats)
                    }
                }
            } else {
                ToolbarItem(placement: .topBarTrailing) {
                    // tap handler below
                    Button(action: revealCameraSheet) {
                        Image(systemName: "camera.viewfinder")
                            .foregroundStyle(.primary)
                    }
                    .tint(.primary)
                    .accessibilityLabel("Search by photo")
                }
            }
        }
    }

    private var surfaceBinding: Binding<Int> {
        Binding(get: { vault.chromePane }, set: { vault.chromePane = $0 })
    }

    // reveal camera sheet
    private func revealCameraSheet() { 
        vault.modalLane = .camera
    }

    // shows the chats
    private func presentChats() { vault.modalLane = .chats }

    private var pdfCover: Binding<Bool> {
        Binding(
            get: { vault.modalLane == .pdf },
            set: { if !$0, vault.modalLane == .pdf { vault.modalLane = nil } }  
        )
    }


    private var cameraCover: Binding<Bool> {
        Binding(
            get: { vault.modalLane == .camera },
            set: { if !$0, vault.modalLane == .camera { vault.modalLane = nil } }
        )
    }


    private var tabsCover: Binding<Bool> {
        Binding(
            get: { vault.modalLane == .tabs },
            set: { if !$0, vault.modalLane == .tabs { vault.modalLane = nil } }
        )
    }


    /// Sample data only: pretend there is history so the back chevron is active on the site panel.
    private var reviewShowsBackEnabled: Bool {
        #if DEBUG
            return vault.launchScenario == "site"
        #else
            return false
        #endif
    }

    private var siteCover: Binding<Bool> {
        Binding(
            get: { vault.modalLane == .site },
            set: { if !$0, vault.modalLane == .site { vault.modalLane = nil } }    
        )
    }

    private var searchCover: Binding<Bool> {
        Binding(
            get: { vault.modalLane == .search },
            set: { if !$0, vault.modalLane == .search { vault.modalLane = nil } }
        )
    }

    private var sheetPresentation: Binding<ModalRoute?> {
        Binding(
            get: {
                switch vault.modalLane {
                // search
                case .search, .pdf, .camera, .tabs, .settings, .downloads, .protection, .models, .site, .menu, .tokens: nil
                default: vault.modalLane
                }
            }, set: { vault.modalLane = $0 })
    }

    private var fullScreenPresentation: Binding<ModalRoute?> {
        Binding(
            get: {
                switch vault.modalLane {
                case .settings, .downloads, .protection, .tokens: vault.modalLane
                default: nil
                }
            }, set: { vault.modalLane = $0 })
    }


    // Layout for browser menu scrim
    private var browserMenuScrim: some View {
        Color.clear
            // background goes behind everything
            .background(.ultraThinMaterial.opacity(0.12))
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { vault.modalLane = nil }
            .accessibilityLabel("Dismiss menu")
            .accessibilityAddTraits(.isButton)
    }

    // browser menu overlay row    
    private var browserMenuOverlay: some View {
        VStack(spacing: 0) {
            Capsule()
                .fill(Color(uiColor: .tertiaryLabel))
                // size matches the mock
                .frame(width: 36, height: 5)
                .padding(.top, 8)
                .padding(.bottom, 6) 
            browserMenuPanel
        }
        // Fixed size from the design
        .frame(maxWidth: .infinity)
        .background {
            Palette.canvasView
                .ignoresSafeArea(edges: .bottom)
        }
        .clipShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 38,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 38,
                style: .continuous
            )
        )
        .shadow(color: .black.opacity(0.08), radius: 16, y: -4)
        .contentShape(
            UnevenRoundedRectangle(
                topLeadingRadius: 38,
                bottomLeadingRadius: 0,
                bottomTrailingRadius: 0,
                topTrailingRadius: 38,
                style: .continuous
            )
        )
        .accessibilityAddTraits(.isModal) 
    }

    // the browser menu panel block
    private var browserMenuPanel: some View {
        // local actions
        let actions = menuActions
        let actionRows = stride(from: 0, to: actions.count, by: 5).map { start in
            Array(actions[start..<min(start + 5, actions.count)])
        }
        return
            VStack(spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: vault.currentTab?.pageURL == nil ? "safari" : "globe")
                        .font(.ui(19, weight: .medium))
                        .foregroundStyle(Palette.brandInk)
                        // fixed size from the design
                        .frame(width: 42, height: 42)
                        .browsGlassBackground(radius: 14)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(vault.currentTab?.pageURL?.host ?? String(localized: "New tab"))
                            .font(.ui(16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if vault.currentTab?.pageURL?.scheme?.lowercased() == "https" {
                            HStack(spacing: 4) {
                                Image("browser_menu_lock").renderingMode(.template)
                                    .foregroundStyle(Palette.brandInk)
                                Text("Connection is secure").font(.ui(11)).foregroundStyle(.secondary)
                            }
                        } else if let headingText = vault.currentTab?.pageTitle, vault.currentTab?.pageURL != nil {
                            Text(LocalizedStringKey(headingText)).font(.ui(11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 8)
                    Button("Done") { vault.modalLane = nil }
                        .font(.ui(14, weight: .medium))
                        .padding(.horizontal, 14)
                        // Size matches the mock
                        .frame(height: 40)
                        .browsGlassCapsule()
                }
                .padding(.horizontal, 4)

                VStack(spacing: 18) {
                    // One row per element
                    ForEach(Array(actionRows.enumerated()), id: \.offset) { _, row in
                        HStack(spacing: 8) {
                            // one row per element
                            ForEach(row) { action in
                                menuActionTile(action)
                            }
                        }
                    }
                }

                VStack(spacing: 0) {
                    menuSettingRow("Settings", menuGlyph: "gearshape") { vault.modalLane = .settings }
                    menuRowSeparator
                    menuSettingRow("Desktop site", menuGlyph: "globe") {
                        webLane.toggleDesktopSite()
                        vault.modalLane = nil
                    }
                }
                .padding(.horizontal, 14)
                .browsGlassBackground(radius: 24)
            }
            // Breathing room
            .padding(.horizontal, 20)
            // Spacing from the design
            .padding(.top, 2)
            // Breathing room
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .top)
    }

    private var menuActions: [BrowserMenuAction] {
        guard vault.currentTab?.pageURL != nil else {
            return [
                BrowserMenuAction(headingText: "New tab", menuGlyph: "plus", action: { vault.spawnTab() }),
                BrowserMenuAction(headingText: "Tabs", menuGlyph: "square.on.square", action: { vault.modalLane = .tabs }),
                BrowserMenuAction(headingText: "Library", menuGlyph: "book", action: { vault.modalLane = .library }),
                BrowserMenuAction(headingText: "Downloads", menuGlyph: "arrow.down.circle", action: { vault.modalLane = .downloads }),
                BrowserMenuAction(headingText: "Open PDF", menuGlyph: "doc.richtext", action: { vault.modalLane = .pdf }),
            ]
        }
        let linkURL = vault.currentTab!.pageURL!
        let saved = vault.isCurrentPagePinned()
        let translationAction: BrowserMenuAction
        if webLane.pageTranslationTarget != nil {
            translationAction = BrowserMenuAction(headingText: "Show original", menuGlyph: "character.book.closed", action: {
                Task {
                    await webLane.restorePageOriginal()
                    vault.modalLane = nil
                }
            })
        } else {
            translationAction = BrowserMenuAction(headingText: "Translate", menuGlyph: "character.book.closed", action: {
                webLane.queueTranslatePage()
            })
        }
        return [
            BrowserMenuAction(headingText: "Forward", menuGlyph: "chevron.right", isDisabled: !webLane.canGoForward, action: {
                webLane.stepHistoryForward()
                vault.modalLane = nil
            }),
            BrowserMenuAction(headingText: "Reload", menuGlyph: "arrow.clockwise", action: {
                webLane.liveWebView?.reload()
                vault.modalLane = nil
            }),
            BrowserMenuAction(headingText: "Reader", menuGlyph: "doc.plaintext", action: {
                Task {
                    _ = await webLane.harvestReadableText()
                    webLane.readerActive = true
                    vault.modalLane = nil
                }
            }),
            BrowserMenuAction(headingText: "Find", menuGlyph: "doc.text.magnifyingglass", action: {
                webLane.clearInPageFind()
                webLane.showFind = true
                webLane.findText = ""
                webLane.findMatchIndex = 0
                webLane.findMatchCount = 0
                vault.modalLane = nil
            }),
            translationAction,
            BrowserMenuAction(headingText: "Share", menuGlyph: "square.and.arrow.up", shareURL: linkURL),
            BrowserMenuAction(headingText: "History", menuGlyph: "clock", action: { vault.modalLane = .library }),
            BrowserMenuAction(headingText: "Bookmark", menuGlyph: saved ? "bookmark.fill" : "bookmark", pinActive: saved, action: {
                if saved { vault.unpinCurrentPage() } else { vault.pinCurrentPage() }
                vault.modalLane = nil
            }),
            BrowserMenuAction(headingText: "Downloads", menuGlyph: "arrow.down.circle", action: { vault.modalLane = .downloads }),
            BrowserMenuAction(headingText: "Private", menuGlyph: "hand.raised", action: {
                vault.toggleIncognito(!vault.incognito)
                vault.modalLane = nil
            }),
        ]
    }

    // menu action tile
    @ViewBuilder private func menuActionTile(_ action: BrowserMenuAction) -> some View {
        if let linkURL = action.shareURL {
            ShareLink(item: linkURL) { menuActionLabel(action) }
                .buttonStyle(.plain)
        } else {
            // tap handler below
            Button {
                action.action?()
            } label: {
                menuActionLabel(action)
            }
            .buttonStyle(.plain)
            .disabled(action.isDisabled)
        }  
    }


    // Exact glyph exports from Figma 4287:33672. Template rendering preserves theme contrast.
    private func menuAsset(for glyph: String) -> String? {
        switch glyph {
        case "chevron.right": "browser_menu_forward"
        case "arrow.clockwise": "browser_menu_reload"
        case "doc.plaintext": "browser_menu_reader"
        case "doc.text.magnifyingglass": "browser_menu_find"
        case "character.book.closed": "browser_menu_translate"
        case "square.and.arrow.up": "browser_menu_share"
        case "clock": "browser_menu_history"
        case "bookmark", "bookmark.fill": "browser_menu_bookmark"
        case "arrow.down.circle": "browser_menu_downloads"
        case "hand.raised": "browser_menu_private"
        case "gearshape": "browser_menu_settings"
        case "globe": "browser_menu_desktop"
        default: nil
        }
    }

    @ViewBuilder private func menuIcon(_ glyph: String) -> some View {
        if let asset = menuAsset(for: glyph) {
            Image(asset).renderingMode(.template)
        } else {
            Image(systemName: glyph).font(.ui(20, weight: .regular))
        }
    }

    private func menuActionLabel(_ action: BrowserMenuAction) -> some View {
        VStack(spacing: 6) {
            menuIcon(action.menuGlyph)
                .foregroundStyle(action.pinActive ? Color.white : action.isDisabled ? Color(uiColor: .tertiaryLabel) : Color(uiColor: .label))
                .frame(maxWidth: 58, minHeight: 52, maxHeight: 52)
                .background {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(action.pinActive ? Palette.brandInk : Palette.raisedFill)
                }
            Text(LocalizedStringKey(action.headingText))
                .font(.ui(11, weight: .regular))
                .foregroundStyle(action.isDisabled ? Color(uiColor: .tertiaryLabel) : Color(uiColor: .secondaryLabel))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 13, maxHeight: 26)
        }
        .frame(maxWidth: .infinity, minHeight: 71, alignment: .top)
        .contentShape(Rectangle())
    }


    // Menu row separator
    private var menuRowSeparator: some View {
        Rectangle().fill(Color(uiColor: .separator).opacity(0.35)).frame(height: 0.5).padding(.leading, 48)
    }

    // menu setting row
    private func menuSettingRow(_ headingText: String, menuGlyph: String, action: @escaping () -> Void) -> some View {
        // Plain button, styling comes from the modifiers
        Button(action: action) {
            HStack(spacing: 12) {
                menuIcon(menuGlyph)
                    .foregroundStyle(Color(uiColor: .label))
                    // size matches the mock
                    .frame(width: 24)
                Text(LocalizedStringKey(headingText))
                    .font(.ui(16))
                    .foregroundStyle(Color(uiColor: .label))
                Spacer(minLength: 0)
                Image("browser_menu_chevron").renderingMode(.template)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            // fixed size from the design
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // the backdrop block
    @ViewBuilder private var backdrop: some View {
        let browserHome = vault.chromePane == 0 && vault.currentTab?.pageURL == nil
        let chatPane = vault.chromePane == 1
        if browserHome || chatPane {
            ShellBackdrop()
        } else {
            self.pageTopColor.ignoresSafeArea()
        }
    }

    // the browser block
    @ViewBuilder private var browser: some View {
        if let tab = vault.currentTab, tab.pageURL != nil {
            ZStack {
                if webLane.readerActive {
                    ReaderChromeView(headingText: tab.pageTitle, pageText: webLane.pageText) {
                        webLane.readerActive = false
                    }
                } else if vault.launchScenario != nil,
                    ![
                        "live", "find-live", "find-live-no-keyboard", "xcom", "xcom-unshielded", "page-scroll", "page-edges", "page-offline",
                        "page-not-responding", "page-not-found", "offline", "not-responding", "not-found",
                    ].contains(vault.launchScenario ?? "")
                {
                    SampleArticleView(highlight: webLane.showFind ? webLane.findText : nil)
                } else {
                    WebPageView(tab: tab, webSession: webLane).id(tab.id).ignoresSafeArea()
                }
                // optional page error, may be missing
                if let pageError = webLane.pageError {
                    pageTopColor
                        .ignoresSafeArea()
                    PageErrorStateView(loadFault: pageError) {
                        resolvePageErrorPrimary(pageError)
                    }
                    // fixed size from the design
                    .frame(maxWidth: .infinity, maxHeight: .infinity)  
                }
            }
            .ignoresSafeArea(.container, edges: .top)
        } else {
            BrowserHomeView()  
        }
    }

    // browser bottom bar
    private var browserBottomBar: some View {
        BrowserBottomBar(
            canStepBack: hasPage || reviewShowsBackEnabled,
            canStepForward: webLane.canGoForward,
            isPrivate: vault.incognito,
            addressTitle: hasPage ? (vault.currentTab?.pageURL?.host ?? "") : "",
            addressSpinner: webLane.navPending,
            showsAI: showsAIOnBar,
            showsAdBlock: hasPage && !vault.incognito && vault.shieldAds && vault.blockedTally > 0,
            onBack: { webLane.stepBackOrHome() },
            onForward: { webLane.stepHistoryForward() },
            onMenu: { vault.modalLane = .menu },
            onAddress: {
                omniboxDraft = vault.currentTab?.pageURL?.absoluteString ?? ""
                vault.modalLane = .search
            },
            onAI: presentAI,
            onTabs: { vault.modalLane = .tabs },
            onProtection: { vault.modalLane = .site }
        )
    }

    // shows the ai
    private func presentAI() {
        guard !vault.incognito else {
            vault.bannerText = "AI is off in private tabs."
            return
        }  
        guard vault.currentTab?.pageURL != nil else {
            vault.chromePane = 1
            return
        } 
        vault.modalLane = .ai
    }

    private func applyLaunchScenario() async {
        webLane.vaultRef = vault
        guard let review = vault.launchScenario else { return }
        let sheets: [String: ModalRoute] = [
            "tabs": .tabs, "library": .library, "settings": .settings, "camera": .camera,
            "matches": .visualMatches, "matches-empty": .visualMatches, "matches-unreadable": .visualMatches,
            "matches-offline": .visualMatches,
            "downloads": .downloads, "downloads-active": .downloads, "downloads-paused": .downloads,
            "protection": .protection, "ai": .ai, "answer": .ai,
            "chats": .chats, "models": .models, "pdf": .pdf, "pdf-error": .pdf, "site": .site, "menu": .menu,
        ]
        if review == "private" {
            vault.toggleIncognito(true)
            vault.modalLane = nil
        } else if review == "search" {
            #if DEBUG
                self.omniboxDraft = "how to brew coffee"
            #endif
            vault.modalLane = .search
        } else {
            vault.modalLane = SampleDataInstaller.pageAIScenarios.contains(review) ? .ai : sheets[review]
        }
        if review == "reader" {
            webLane.pageText = SampleContent.readerBody
            webLane.readerActive = true
        }
        if review == "find" || review == "find-keyboard" || review == "find-no-keyboard" || review == "find-live"
            || review == "find-live-no-keyboard"
        {
            webLane.showFind = true
            webLane.findText = ""
            webLane.findMatchIndex = 0
            webLane.findMatchCount = 0
        }
        #if DEBUG
            if review == "tokens-402", vault.aiThreads.isEmpty, !vault.assistantBusy {
                vault.composerDraft = "QA: insufficient balance"
                vault.submitComposer()
            }
        #endif
        if let fixture = PageLoadError.sampleFailure(review) {
            webLane.pageError = fixture
            webLane.navPending = false
        }
    }

    // Primary button on the page error screen (retry / edit address).
    private func resolvePageErrorPrimary(_ error: PageLoadError) {
        switch error {
        // when not found
        case .notFound:
            omniboxDraft = vault.currentTab?.pageURL?.absoluteString ?? ""
            vault.modalLane = .search
        // Offline case
        case .offline, .notResponding:
            webLane.pageError = nil
            if LinkPulse.singleton.linkSevered {
                webLane.pageError = .offline
                return
            }
            webLane.liveWebView?.reload()
        }
    }
}

// MARK: - Listen player and translate bars over the page

/// 4287:33228 playing, 33319 paused, 33410 speed, 33508 error.
struct ListenPlayerBar: View {
    @ObservedObject var speech: NativeSpeechPlayer
    @State private var speedMenuOpen = false

    private let ink = Color(red: 0x18 / 255, green: 0x19 / 255, blue: 0x1B / 255)

    var body: some View {
        Group {
            if speech.listenState == .failed {
                errorCard
            } else {
                player
            }
        }
        .overlay(alignment: .topTrailing) {
            if speedMenuOpen, speech.listenState != .failed {
                speedMenu
                    .offset(x: -16, y: -232)
                    .transition(.opacity.combined(with: .scale(scale: 0.95, anchor: .bottomTrailing)))
            }
        }
        .animation(.smooth(duration: 0.2), value: speedMenuOpen)
    }

    private var player: some View {
        let paused = speech.listenState != .playing
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .fill(Color.white)
                .shadow(color: Color(red: 0, green: 0x1A / 255, blue: 0x4D / 255).opacity(0.12), radius: 10, y: 6)
            Button {
                if paused { speech.resumeListening() } else { speech.pauseListening() }
            } label: {
                Image(systemName: paused ? "play.fill" : "pause.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Palette.brandInk, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(paused ? "Play" : "Pause")
            .offset(x: 8, y: 8)

            Text(LocalizedStringKey(speech.listenTitle.isEmpty ? "Selected text" : speech.listenTitle))
                .font(.ui(15, weight: .semibold))
                .foregroundStyle(.black)
                .lineLimit(1)
                .offset(x: 64, y: 11)
            Text(speech.timeLabel)
                .font(.ui(12))
                .foregroundStyle(Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.6))
                .offset(x: 64, y: 31)

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button {
                    speedMenuOpen.toggle()
                } label: {
                    Text(Self.speedLabel(speech.speed))
                        .font(.ui(13, weight: .semibold))
                        .foregroundStyle(Palette.brandInk)
                        .frame(width: 50, height: 34)
                        .background(Palette.brandInk.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Playback speed")
                Button {
                    speedMenuOpen = false
                    speech.closeListening()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.6))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close Listen")
            }
            .padding(.trailing, 14)
            .offset(y: 13)

            GeometryReader { geo in
                let width = max(0, geo.size.width - 64 - 118)
                ZStack(alignment: .leading) {
                    Capsule().fill(Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.3))
                    Capsule().fill(Palette.brandInk).frame(width: width * speech.progress)
                }
                .frame(width: width, height: 3)
                .offset(x: 64, y: 50)
            }
        }
        .frame(height: 60)
    }

    private var speedMenu: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(NativeSpeechPlayer.speeds, id: \.self) { value in
                let selected = value == speech.speed
                Button {
                    speech.setSpeed(value)
                    speedMenuOpen = false
                } label: {
                    Text(Self.speedLabel(value))
                        .font(.ui(15, weight: selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Palette.brandInk : Color.black)
                        .padding(.leading, 16)
                        .frame(width: 134, height: 40, alignment: .leading)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.brandInk.opacity(0.10))
                            }
                        }
                        .frame(width: 150, height: 44)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 0)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.white)
                .shadow(color: Color(red: 0, green: 0x1A / 255, blue: 0x4D / 255).opacity(0.12), radius: 10, y: 6)
        )
    }

    private var errorCard: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Couldn’t play audio")
                    .font(.ui(15, weight: .semibold))
                    .foregroundStyle(.black)
                Text(speech.listenFromSelection ? "Select some text and try again" : "This page has no text to read")
                    .font(.ui(12))
                    .foregroundStyle(Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.6))
            }
            Spacer(minLength: 4)
            Button {
                speech.retryListening()
            } label: {
                Text("Try again")
                    .font(.ui(13, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 96, height: 36)
                    .background(ink, in: Capsule())
            }
            .buttonStyle(.plain)
            Button {
                speech.closeListening()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.6))
                    .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close Listen")
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .frame(height: 68)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.white)
                .shadow(color: Color(red: 0, green: 0x1A / 255, blue: 0x4D / 255).opacity(0.12), radius: 10, y: 6)
        )
    }

    static func speedLabel(_ value: Float) -> String {
        let text = value == value.rounded() ? String(Int(value)) : String(format: "%g", value)
        return text + "×"
    }
}

/// 4287:33716 translating, 33802 translated.
struct PageTranslationBar: View {
    let webLane: WebSession
    @Environment(BrowserStore.self) private var vault
    @State private var pulse = false

    private let secondary = Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255).opacity(0.6)

    static func languageName(_ id: String) -> String {
        switch id {
        case "zh-Hans": return String(localized: "Chinese (Simplified)")
        case "zh-Hant": return String(localized: "Chinese (Traditional)")
        case "es-MX": return String(localized: "Spanish (Mexico)")
        default: return Locale.current.localizedString(forLanguageCode: id)?.capitalized ?? id
        }
    }

    var body: some View {
        if let state = webLane.pageTranslationBar {
            HStack(spacing: 12) {
                Image(systemName: "translate")
                    .font(.system(size: 20))
                    .foregroundStyle(Palette.brandInk)
                    .frame(width: 24, height: 24)
                switch state {
                case .translating(let source, let target):
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Translating…").font(.ui(15, weight: .semibold)).foregroundStyle(.black)
                        Text(source.map { "\($0) → \(Self.languageName(target))" } ?? Self.languageName(target))
                            .font(.ui(12)).foregroundStyle(secondary)
                    }
                    Spacer(minLength: 4)
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.brandInk.opacity(0.18))
                        Capsule().fill(Palette.brandInk).frame(width: 56).offset(x: pulse ? 68 : 0)
                    }
                    .frame(width: 124, height: 4)
                    .clipShape(Capsule())
                    .onAppear {
                        withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { pulse = true }
                    }
                case .translated(let target):
                    Button {
                        vault.modalLane = .translate
                    } label: {
                        HStack(spacing: 3) {
                            Text(Self.languageName(target)).font(.ui(15, weight: .semibold)).foregroundStyle(.black)
                            Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold)).foregroundStyle(.black)
                        }
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 4)
                    Button {
                        Task {
                            await webLane.restorePageOriginal()
                            webLane.pageTranslationBar = nil
                        }
                    } label: {
                        Text("Show original")
                            .font(.ui(13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 124, height: 36)
                            .background(Color(red: 0x18 / 255, green: 0x19 / 255, blue: 0x1B / 255), in: Capsule())
                    }
                    .buttonStyle(.plain)
                case .failed(_, let message):
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Couldn’t translate").font(.ui(15, weight: .semibold)).foregroundStyle(.black)
                        Text(message).font(.ui(12)).foregroundStyle(secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Button {
                        webLane.pageTranslationBar = nil
                        vault.modalLane = .translate
                    } label: {
                        Text("Try again")
                            .font(.ui(13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 96, height: 36)
                            .background(Color(red: 0x18 / 255, green: 0x19 / 255, blue: 0x1B / 255), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    webLane.pageTranslationBar = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(secondary)
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close translation bar")
            }
            .padding(.leading, 18)
            .padding(.trailing, 8)
            .frame(height: 64)
            .background(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(Color.white)
                    .shadow(color: Color(red: 0, green: 0x1A / 255, blue: 0x4D / 255).opacity(0.12), radius: 10, y: 6)
            )
        }
    }
}

/// Hosts the Listen player and the translate bar; observes the speech player directly.
struct PageAssistBars: View {
    @ObservedObject var speech: NativeSpeechPlayer
    let webLane: WebSession

    var body: some View {
        VStack(spacing: 8) {
            if speech.listenVisible {
                ListenPlayerBar(speech: speech)
            } else if webLane.pageTranslationBar != nil {
                PageTranslationBar(webLane: webLane)
            }
        }
        .animation(.smooth(duration: 0.25), value: speech.listenState)
    }
}

/// Rounded glass card for the site shield panel (replaces the native popover and its arrow).
private struct SiteShieldCardSurface: ViewModifier {
    private let cardShape = RoundedRectangle(cornerRadius: 26, style: .continuous)

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
                .clipShape(cardShape)
                .glassEffect(.regular, in: cardShape)
                .shadow(color: Color.black.opacity(0.12), radius: 18, y: 6)
        } else {
            content
                .background(.regularMaterial, in: cardShape)
                .clipShape(cardShape)
                .shadow(color: Color.black.opacity(0.12), radius: 18, y: 6)
        }
    }
}
