//
//  SettingsView.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 03/11/26.  
//

import SwiftUI
import StoreKit
import WebKit


/// Settings sheet.
struct SettingsView: View {
    // current web lane
    let webLane: WebSession
    @Environment(BrowserStore.self) private var vault
    @Environment(\.dismiss) private var dismissSheet
    @Environment(\.requestReview) private var requestStoreReview
    @Environment(\.colorScheme) private var interfaceScheme
    @State private var checkoutStore = PurchaseStore()
    @State private var showTokenStore = false
    var body: some View {
        @Bindable var vault = vault
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        settingsSection("Pro") {
                            VStack(spacing: 0) {
                                Button {
                                    dismissSheet()
                                    Task {
                                        do {
                                            // Suspends here
                                            try await Task.sleep(for: .milliseconds(250))
                                        } catch {
                                            logSwallowed(error)
                                        }
                                        // animate the change
                                        vault.proPaywallPlacementID = "Settings"
                                        withAnimation { vault.paywallUp = true }
                                    }
                                } label: {
                                    HStack(spacing: 10) {
                                        settingsIcon("sparkles")
                                        if vault.launchScenario == nil, !vault.proEntitlementActive {
                                            VStack(alignment: .leading, spacing: 2) { 
                                                Text("Get Pro").font(.ui(17)).foregroundStyle(Palette.brandInk)
                                                Text("Unlimited answers and photo search").font(.ui(14))
                                                    .foregroundStyle(Palette.brandInk.opacity(0.58)).lineLimit(1)
                                                    .minimumScaleFactor(0.8)
                                            }
                                        } else if vault.launchScenario == nil, vault.proEntitlementActive {
                                            VStack(alignment: .leading, spacing: 2) {
                                                Text("Pro active").font(.ui(17)).foregroundStyle(.primary)
                                                Text("Page AI, chat, and photo search unlocked").font(.ui(14))
                                                    .foregroundStyle(.secondary).lineLimit(2)
                                            }
                                        } else {
                                            Text("Subscription").font(.ui(17)).browsExactLineHeight(22).foregroundStyle(
                                                .primary)
                                            Spacer(minLength: 8)
                                            // FIXME(Aleksandra): hard-coded date, read the real expiry from the entitlement
                                            Text("Active until Mar 12").font(.ui(17)).browsExactLineHeight(22)
                                                .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                                        }
                                        Spacer(minLength: 0)
                                        if vault.launchScenario != nil {
                                            Image(systemName: "chevron.right").font(.ui(13, weight: .regular))
                                                .foregroundStyle(Color(uiColor: .tertiaryLabel))
                                        }
                                    }.padding(.horizontal, 16).frame(height: 54)
                                }.buttonStyle(.plain)
                                settingsDivider
                                // plain button, styling comes from the modifiers
                                Button {
                                    Task {
                                        // wait for it before moving on
                                        await checkoutStore.restoreEntitlements()
                                        if let checkoutNotice = checkoutStore.checkoutNotice { vault.bannerText = checkoutNotice }
                                    }
                                } label: {
                                    settingsRowContent("Restore purchases", iconName: "arrow.clockwise", trailing: false)
                                }.buttonStyle(.plain)
                            }
                        }
                        settingsSection("AI tokens") {
                            Button { showTokenStore = true } label: {
                                settingsRowContent("Buy tokens", iconName: "sparkles", trailing: true)
                            }
                            .buttonStyle(.plain)
                        }
                        settingsSection("General") {
                            VStack(spacing: 0) {
                                // Tap handler below
                                Button {
                                    // optional link url, may be missing
                                    if let linkURL = URL(string: BrowsSystemSettings.defaultBrowserOrAppSettings) {
                                        UIApplication.shared.open(linkURL)
                                    }
                                } label: {
                                    settingsRowContent("Default browser", iconName: "globe", trailing: true)
                                }.buttonStyle(.plain)
                                settingsDivider
                                NavigationLink {
                                    AIAssistantSettingsView()    
                                } label: {
                                    settingsRowContent("AI assistant", iconName: "bubble.left", trailing: true)
                                }.buttonStyle(.plain)
                            }
                        }
                        settingsSection("Appearance") {
                            Menu {
                                Button("System") { vault.chromeTheme = "System" }
                                Button("Light") { vault.chromeTheme = "Light" }
                                Button("Dark") { vault.chromeTheme = "Dark" }
                            } label: {
                                HStack(spacing: 10) {
                                    settingsIcon("circle.lefthalf.filled")
                                    Text("Theme").font(.ui(17)).browsExactLineHeight(22).foregroundStyle(.primary)
                                    Spacer()
                                    Text(LocalizedStringKey(vault.chromeTheme)).font(.ui(17)).browsExactLineHeight(22).foregroundStyle(
                                        .secondary)
                                    Image(systemName: "chevron.right").font(.ui(13, weight: .regular)).foregroundStyle(
                                        Color(uiColor: .tertiaryLabel))
                                }.padding(.horizontal, 16).frame(height: 54)
                            }.buttonStyle(.plain)
                        }
                        settingsSection("Data") {
                            NavigationLink {
                                ClearDataView(webLane: webLane)
                            } label: {
                                settingsRowContent("Clear browsing data", iconName: "trash", trailing: true)
                            }.buttonStyle(.plain)
                        }
                        settingsSection("About") {
                            VStack(spacing: 0) {
                                // plain button, styling comes from the modifiers
                                Button(action: jumpToStoreReview) {
                                    settingsRowContent("Rate the app", iconName: "star", trailing: true)
                                }
                                .buttonStyle(.plain)
                                settingsDivider
                                ShareLink(
                                    item: AppMetadata.shareBlurb, subject: Text(AppMetadata.marketingTitle),
                                    message: Text(AppMetadata.shareBlurb)
                                ) {
                                    settingsRowContent("Share the app", iconName: "square.and.arrow.up", trailing: true)
                                } 
                                .buttonStyle(.plain)
                                settingsDivider
                                Button {
                                    vault.contactSupport()
                                } label: {
                                    settingsRowContent("Support", iconName: "questionmark.circle", trailing: true)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        HStack(spacing: 5) {
                            Text(AppMetadata.versionCaption + " ·")
                            Button("Terms of Use") { vault.openLegal(.terms) }
                                .buttonStyle(.plain)
                            Text("·")
                            Button("Privacy Policy") { vault.openLegal(.privacy) }
                                .buttonStyle(.plain)
                        }
                        .font(.ui(12))
                        .foregroundStyle(.secondary)
                        // size matches the mock
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                    }
                    // breathing room
                    .padding(.horizontal, 20)
                    // breathing room
                    .padding(.top, 12)
                    // spacing from the design
                    .padding(.bottom, 28)
                }
            }
            // background fill
            .background(
                (interfaceScheme == .dark ? Color(uiColor: .systemGroupedBackground) : Palette.rgb(0xF2F5F3)).ignoresSafeArea()    
            )
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showTokenStore) { TokenStoreView() }
            .browsLiquidNavBar()
            // native toolbar, so the glass comes for free
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismissSheet() }
                        .labelStyle(.iconOnly)  
                }
            }
            .onChange(of: vault.chromeTheme) { _, _ in vault.writeShieldPrefs() }
            // follow the value, not the action
            .onChange(of: vault.queryEngine) { _, _ in vault.writeShieldPrefs() }
            .sheet(item: Binding(get: { vault.policySheet }, set: { vault.policySheet = $0 })) { sheet in
                LegalWebSheet(sheetHeading: sheet.sheetHeading, policyURL: sheet.policyURL)
            }
        }
        .presentationDetents([.large])
    }
}


// MARK: Helpers
extension SettingsView {
    // Opens the App Store review page, or the app page if the link is missing.
    private func jumpToStoreReview() {
        // handle link url if it is there
        if let linkURL = AppMetadata.appStoreReviewListingURL {
            Task { await UIApplication.shared.open(linkURL) }
            return
        }
        requestStoreReview()
    }

    private var settingsDivider: some View {
        Rectangle().fill(Palette.rgb(0xD6E2DC)).frame(height: 1).padding(.leading, 56)
    }

    private func settingsIcon(_ iconName: String) -> some View {
        Image(systemName: iconName).font(.ui(14, weight: .regular)).foregroundStyle(Palette.brandInk).frame(
            width: 28, height: 28
        ).background(Palette.brandWash, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    // Settings row content
    private func settingsRowContent(_ headingText: String, iconName: String, trailing: Bool) -> some View {
        HStack(spacing: 10) {
            settingsIcon(iconName)
            Text(LocalizedStringKey(headingText)).font(.ui(17)).browsExactLineHeight(22).foregroundStyle(.primary)
            Spacer(minLength: 0)
            if trailing {
                Image(systemName: "chevron.right").font(.ui(13, weight: .regular)).foregroundStyle(
                    Color(uiColor: .tertiaryLabel))
            }
        }.padding(.horizontal, 16).frame(height: 54).contentShape(Rectangle())
    }

    // settings section
    private func settingsSection<Content: View>(_ headingText: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(headingText)).font(.ui(13, weight: .semibold)).browsExactLineHeight(18).foregroundStyle(
                Color(uiColor: .tertiaryLabel))
            VStack(spacing: 0, content: content)
                // background goes behind everything
                .background(
                    interfaceScheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : .white,
                    in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }
}

/// Apphud's `Tokens` placement contains consumable credit packs only.
struct TokenStoreView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var purchase = PurchaseStore(placementID: AppMetadata.apphudTokenPaywallPlacementID)
    @State private var legalSheet: LegalSheet?

    private var cta: String {
        guard let product = purchase.chosenProduct, let quantity = purchase.tokenQuantity(for: product) else { return String(localized: "Buy tokens") }
        return String(format: String(localized: "Buy %@ tokens"), quantity.formatted())
    }

    var body: some View {
        ZStack {
            PaywallGradientBackdrop()
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    Button { dismiss() } label: {
                        Image(systemName: "xmark").font(.ui(17, weight: .semibold)).frame(width: 44, height: 44).contentShape(Circle())
                    }.buttonStyle(.plain).browsGlassCircle().foregroundStyle(.primary)
                        .accessibilityLabel("Close").accessibilityIdentifier("tokens.close")
                    Spacer()
                }.padding(.horizontal, 22).padding(.top, 6).frame(height: 56)
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text("You’re out of tokens.\nTop up to continue.")
                            .font(.ui(30, weight: .semibold)).tracking(0.38).fixedSize(horizontal: false, vertical: true)
                        Text("Buy a pack to keep asking.")
                            .font(.ui(15)).foregroundStyle(.secondary).padding(.top, 8)
                        VStack(spacing: 8) {
                            if purchase.busy && purchase.displayedProducts.isEmpty {
                                ProgressView("Loading tokens…").frame(maxWidth: .infinity, minHeight: 140)
                            } else if purchase.displayedProducts.isEmpty {
                                VStack(spacing: 12) {
                                    ContentUnavailableView("Tokens unavailable", systemImage: "sparkles", description: Text("No token packs are available right now."))
                                    Button("Try again") { Task { await purchase.fetchProducts() } }
                                }.frame(maxWidth: .infinity).padding(.vertical, 16)
                            } else {
                                ForEach(purchase.displayedProducts, id: \.id) { product in
                                    let selected = purchase.pickedPlanID == product.id
                                    Button { purchase.pickedPlanID = product.id } label: {
                                        HStack(spacing: 12) {
                                            ZStack {
                                                Circle().fill(selected ? Palette.brandInk : Color(uiColor: .tertiarySystemFill))
                                                if selected { Circle().fill(.white).frame(width: 8, height: 8) }
                                            }.frame(width: 22, height: 22)
                                            Text(purchase.tokenTitle(for: product)).font(.ui(17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                                            Spacer(minLength: 4)
                                            if purchase.bestValueSKU == product.id {
                                                Text("Best value").font(.ui(10, weight: .semibold)).foregroundStyle(.white)
                                                    .padding(.horizontal, 8).padding(.vertical, 3).background(Palette.brandInk, in: Capsule())
                                            }
                                            Text(product.displayPrice).font(.ui(17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                                        }.foregroundStyle(.primary).padding(.horizontal, 16).frame(minHeight: 69)
                                            .background(selected ? Palette.brandWash : Palette.paywallUnselected, in: RoundedRectangle(cornerRadius: 20))
                                            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(selected ? Palette.brandInk : Palette.paywallUnselectedStroke, lineWidth: selected ? 2 : 1))
                                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                                        .accessibilityIdentifier("tokens.product.\(product.id)")
                                }
                            }
                        }.padding(.top, 34)
                    }.padding(.horizontal, 16).padding(.top, 24).padding(.bottom, 8).frame(maxWidth: 500).frame(maxWidth: .infinity, alignment: .center)
                }.scrollIndicators(.hidden)
                VStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image("paywall_tick").renderingMode(.original).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                        Text("Secure payment · One-time purchase").font(.ui(12)).foregroundStyle(.tertiary)
                    }.frame(maxWidth: .infinity)
                    Button { Task { await purchase.commitPurchase() } } label: {
                        Text(purchase.busy ? String(localized: "Please wait…") : cta).font(.ui(17, weight: .semibold))
                            .foregroundStyle(.white).frame(maxWidth: .infinity).frame(minHeight: 52).background(.black, in: Capsule())
                    }.buttonStyle(.plain).disabled(purchase.busy || purchase.chosenProduct == nil)
                        .opacity(purchase.chosenProduct == nil ? 0.4 : 1).accessibilityIdentifier("tokens.purchase")
                    HStack(spacing: 6) {
                        Button("Privacy Policy") { if let url = AppMetadata.privacyPolicyLink { legalSheet = LegalSheet(sheetHeading: String(localized: "Privacy Policy"), policyURL: url) } }
                        Text("·")
                        Button("Terms of Use") { if let url = AppMetadata.termsOfUseLink { legalSheet = LegalSheet(sheetHeading: String(localized: "Terms of Use"), policyURL: url) } }
                    }.font(.ui(12)).foregroundStyle(.tertiary).padding(.top, 8).padding(.bottom, 4)
                }.padding(.horizontal, 16).padding(.top, 8).frame(maxWidth: 500).frame(maxWidth: .infinity)
            }
        }
        .preferredColorScheme(.light)
            .task {
                await purchase.fetchProducts()
                #if DEBUG
                if ProcessInfo.processInfo.arguments.contains("tokens-402") {
                    let storefront = await Storefront.current
                    PaywallLog.emit(.info, "QA storefront=\(storefront?.countryCode ?? "unknown")")
                    do {
                        let control = try await Product.products(for: AppMetadata.subscriptionProductIDs)
                        PaywallLog.storeKitLoaded(source: "QA-control-subscriptions", offers: control.map { (id: $0.id, price: $0.displayPrice) })
                    } catch { PaywallLog.emit(.warning, "QA subscription lookup failed: \(error.localizedDescription)") }
                    await PurchaseStore.auditLiveCatalog()
                }
                #endif
            }
        .onChange(of: purchase.purchaseCompleted) { _, completed in if completed { dismiss() } }
        .alert("Purchase", isPresented: Binding(
            get: { purchase.checkoutNotice != nil && !purchase.displayedProducts.isEmpty }, set: { if !$0 { purchase.checkoutNotice = nil } })) {
            Button("OK", role: .cancel) { purchase.checkoutNotice = nil }
        } message: { Text(purchase.checkoutNotice ?? "") }
        .sheet(item: $legalSheet) { item in LegalWebSheet(sheetHeading: item.sheetHeading, policyURL: item.policyURL) }
    }
}

/// AI toolbar toggle.
struct AIAssistantSettingsView: View {
    // injected state
    @Environment(BrowserStore.self) private var vault
    @State private var clear = false
    var body: some View {
        @Bindable var vault = vault
        Form {
            Section {    
                Toggle("Show AI button in toolbar", isOn: $vault.aiOrbVisible)
            } footer: {
                Text("Turn off if you rarely ask about pages — the toolbar gets one button shorter.")
            }
            Section {
                Button("Clear AI data", role: .destructive) { clear = true }
            } footer: {
                Text("Saved answers are removed from your history. Pages themselves stay.")
            }
        }
        .navigationTitle("AI assistant").navigationBarTitleDisplayMode(.inline)
        .browsLiquidNavBar()  
        // follow the value, not the action
        .onChange(of: vault.aiOrbVisible) { _, _ in vault.writeShieldPrefs() }
        .alert("Clear AI data?", isPresented: $clear) {
            Button("Clear AI data", role: .destructive) {
                vault.cancelGeneration() 
                vault.aiThreads.removeAll()
                vault.activeThreadKey = nil
                vault.clearAiAnswers()
                vault.flushSnapshot()
            }
            Button("Cancel", role: .cancel) {}
        }
    }
}
