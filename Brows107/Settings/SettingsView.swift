//
//  SettingsView.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 03/11/26.  
//

import SwiftUI
import StoreKit
import WebKit
import ApphudSDK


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
    @State private var usage = UsageBalanceModel()
    var body: some View {
        @Bindable var vault = vault
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 22) {
                        if vault.proEntitlementActive {
                            settingsSection("Usage") { usageCard }
                        } else {
                            proMiniBanner
                        }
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
                                        // 4287:35618 / 35519: "Subscription" with its status.
                                        Text("Subscription").font(.ui(17)).browsExactLineHeight(22).foregroundStyle(.primary)
                                        Spacer(minLength: 8)
                                        Text(subscriptionStatusCaption)
                                            .font(.ui(17)).browsExactLineHeight(22)
                                            .foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.75)
                                        if true {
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
                        if !vault.proEntitlementActive {
                            settingsSection("AI tokens") {
                                Button { showTokenStore = true } label: {
                                    settingsRowContent("Buy tokens", iconName: "sparkles", trailing: true)
                                }
                                .buttonStyle(.plain)
                            }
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
                                settingsDivider
                                // Same switch as the browser shield sheet: both bind to vault.shieldAds.
                                Toggle(isOn: $vault.shieldAds) {
                                    HStack(spacing: 10) {
                                        settingsIcon("shield.lefthalf.filled")
                                        Text("Block ads").font(.ui(17)).browsExactLineHeight(22).foregroundStyle(.primary)
                                    }
                                }
                                .tint(Palette.brandInk)
                                .padding(.horizontal, 16).frame(height: 54)
                                .accessibilityIdentifier("settings.adblock")
                            }
                        }
                        // Appearance is hidden in the design (4287:35675–35677); the app stays light.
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
                (interfaceScheme == .dark ? Color(uiColor: .systemGroupedBackground) : Palette.rgb(0xF4F7FB)).ignoresSafeArea()    
            )
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showTokenStore, onDismiss: { Task { await usage.refresh() } }) { TokenStoreView() }
            .task { await usage.refresh() }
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
            .onChange(of: vault.shieldAds) { _, _ in
                vault.writeShieldPrefs()
                webLane.refreshShieldScripts()
            }
            .sheet(item: Binding(get: { vault.policySheet }, set: { vault.policySheet = $0 })) { sheet in
                LegalWebSheet(sheetHeading: sheet.sheetHeading, policyURL: sheet.policyURL)
            }
        }
        .presentationDetents([.large])
    }
}


// MARK: Helpers
extension SettingsView {
    private func openProPaywall() {
        dismissSheet()
        Task {
            try? await Task.sleep(for: .milliseconds(250))
            vault.proPaywallPlacementID = "Settings"
            withAnimation { vault.paywallUp = true }
        }
    }

    /// 4287:35519 — no subscription.
    private var proMiniBanner: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Get more with Pro")
                    .font(.ui(20, weight: .semibold))
                    .browsExactLineHeight(25)
                    .foregroundStyle(.white)
                Text("Upgrade to Pro and unlock more")
                    .font(.ui(12))
                    .browsExactLineHeight(16)
                    .foregroundStyle(Palette.rgb(0xDCEBFF))
            }
            Spacer(minLength: 0)
            Button(action: openProPaywall) {
                Text("See Pro")
                    .font(.ui(17, weight: .semibold))
                    .foregroundStyle(Palette.brandInk)
                    .padding(.horizontal, 17)
                    .frame(height: 40)
                    .background(Color.white, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("settings.seePro")
        }
        .padding(.horizontal, 16)
        .frame(height: 93)
        .background(
            LinearGradient(colors: [Palette.rgb(0x0066FF), Palette.rgb(0x2894FF)], startPoint: .leading, endPoint: .trailing),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
        .contentShape(Rectangle())
        .onTapGesture(perform: openProPaywall)
    }

    /// 4287:35618 — Pro · usage: "3,250 of 4,000 tokens left", Pro chip, progress bar, Buy tokens.
    /// The server reports only what is left, so "of Y" is the largest balance seen for this user.
    private var usageCard: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(usage.balance.map { $0.formatted() } ?? "—")
                        .font(.ui(28, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                    Text(usageCaption)
                        .font(.ui(14))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    Spacer(minLength: 4)
                    Text("Pro")
                        .font(.ui(12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(Palette.brandInk, in: Capsule())
                }
                .frame(minHeight: 33)
                GeometryReader { proxy in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.rgb(0xF4F7FB))
                        Capsule().fill(Palette.brandInk)
                            .frame(width: proxy.size.width * usageFraction)
                    }
                }
                .frame(height: 8)
                .accessibilityHidden(true)
            }
            Button {
                showTokenStore = true
            } label: {
                Text("Buy tokens")
                    .font(.ui(17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 54)
                    .background(Color(red: 0x18 / 255, green: 0x19 / 255, blue: 0x1B / 255), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(16)
        .background(
            interfaceScheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : .white,
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
    }

    private var usageCaption: String {
        guard let balance = usage.balance else { return String(localized: "tokens left") }
        if let total = usage.peak, total > 0, total >= balance {
            return String(format: String(localized: "of %@ tokens left"), total.formatted())
        }
        return String(localized: "tokens left")
    }

    private var usageFraction: CGFloat {
        guard let balance = usage.balance, let total = usage.peak, total > 0 else { return 0 }
        return CGFloat(min(max(Double(balance) / Double(total), 0), 1))
    }

    /// 4287:35650 — "Active until Mar 12" for an active subscription with a known expiry.
    private var subscriptionStatusCaption: String {
        guard vault.proEntitlementActive else { return String(localized: "Not active") }
        guard let until = Self.activeSubscriptionExpiry() else { return String(localized: "Active") }
        return String(format: String(localized: "Active until %@"), until.formatted(.dateTime.month(.abbreviated).day()))
    }

    @MainActor
    private static func activeSubscriptionExpiry() -> Date? {
        guard !ApphudBootstrap.isRunningAlternateBundle else { return nil }
        let candidates = (Apphud.subscriptions() ?? []) + [Apphud.subscription()].compactMap { $0 }
        return candidates.filter { $0.isActive() && $0.expiresDate > Date() }.map(\.expiresDate).max()
    }

}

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
        Rectangle().fill(Palette.rgb(0xD9E3EF)).frame(height: 1).padding(.leading, 56)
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
        guard let quantity = purchase.chosenTokenPack?.quantity else { return String(localized: "Buy tokens") }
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
                            if purchase.busy && purchase.tokenPacks.isEmpty {
                                ProgressView("Loading tokens…").frame(maxWidth: .infinity, minHeight: 140)
                            } else if purchase.tokenPacks.isEmpty {
                                VStack(spacing: 12) {
                                    ContentUnavailableView("Tokens unavailable", systemImage: "sparkles", description: Text("No token packs are available right now."))
                                    Button("Try again") { Task { await purchase.fetchProducts() } }
                                }.frame(maxWidth: .infinity).padding(.vertical, 16)
                            } else {
                                ForEach(purchase.tokenPacks) { pack in
                                    let selected = purchase.pickedPlanID == pack.id
                                    Button { purchase.pickedPlanID = pack.id } label: {
                                        HStack(spacing: 12) {
                                            ZStack {
                                                Circle().fill(selected ? Palette.brandInk : Color(uiColor: .tertiarySystemFill))
                                                if selected { Circle().fill(.white).frame(width: 8, height: 8) }
                                            }.frame(width: 22, height: 22)
                                            Text(purchase.tokenTitle(for: pack)).font(.ui(17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                                            Spacer(minLength: 4)
                                            if purchase.bestValueSKU == pack.id {
                                                Text("Best value").font(.ui(10, weight: .semibold)).foregroundStyle(.white)
                                                    .padding(.horizontal, 8).padding(.vertical, 3).background(Palette.brandInk, in: Capsule())
                                            }
                                            if let price = pack.storeProduct?.displayPrice {
                                                Text(price).font(.ui(17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                                            } else if purchase.tokenPricesLoading {
                                                ProgressView().controlSize(.small)
                                            } else if let fallback = purchase.tokenPriceLabel(for: pack) {
                                                Text(verbatim: fallback).font(.ui(17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                                            } else {
                                                Text("—").font(.ui(17, weight: .semibold)).foregroundStyle(.secondary)
                                            }
                                        }.foregroundStyle(.primary).padding(.horizontal, 16).frame(minHeight: 69)
                                            .background(selected ? Palette.brandWash : Palette.paywallUnselected, in: RoundedRectangle(cornerRadius: 20))
                                            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(selected ? Palette.brandInk : Palette.paywallUnselectedStroke, lineWidth: selected ? 2 : 1))
                                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                                        .accessibilityIdentifier("tokens.product.\(pack.id)")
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
                    }.buttonStyle(.plain).disabled(purchase.busy || purchase.chosenTokenPack == nil)
                        .opacity(purchase.chosenTokenPack == nil ? 0.4 : 1).accessibilityIdentifier("tokens.purchase")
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
            get: { purchase.checkoutNotice != nil && !purchase.tokenPacks.isEmpty }, set: { if !$0 { purchase.checkoutNotice = nil } })) {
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


/// Reads the shared token balance from `v1/billing/balance` with the owner key the app uses to open sessions.
@MainActor
@Observable
final class UsageBalanceModel {
    struct Payload: Decodable, Sendable {
        let balance: Int?
        let totalSpendable: Int?
        enum CodingKeys: String, CodingKey {
            case balance
            case totalSpendable = "total_spendable"
        }
        var spendable: Int? { totalSpendable ?? balance }
    }

    /// Last successfully read balance; nil while loading or after a failed read.
    private(set) var balance: Int?
    /// Largest balance seen for this user, used as the "of Y" total.
    private(set) var peak: Int?

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    func refresh() async {
        do {
            let userID = try await ApphudBootstrap.currentUserID()
            let stored = try? APIKeyVault.readFromKeychain()
            let base = stored?.baseEndpoint ?? AppMetadata.nebulaBaseURL
            let ownerToken = stored?.bearerToken ?? AppMetadata.nebulaBearerToken
            let appID = stored?.resolvedAppID() ?? AppMetadata.shippingApplicationID
            guard var parts = URLComponents(url: base, resolvingAgainstBaseURL: false), let host = parts.host else {
                throw APIError.misconfigured
            }
            // v1 lives at the host root, without the /dola-new prefix used by v3.
            parts.path = "/v1/billing/balance"
            parts.queryItems = [
                URLQueryItem(name: "user_id", value: userID),
                URLQueryItem(name: "app_id", value: appID),
            ]
            guard parts.scheme == "https", !host.isEmpty, let url = parts.url else { throw APIError.misconfigured }
            var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
            request.setValue("Bearer " + ownerToken, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
            let (data, response) = try await Self.session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                throw APIError.invalidResponse
            }
            guard let value = try JSONDecoder().decode(Payload.self, from: data).spendable else {
                throw APIError.invalidResponse
            }
            balance = value
            peak = Self.recordPeak(value, userID: userID)
            AppDiagnosticsLog.event("settings usage balance=\(value)")
        } catch {
            balance = nil
            peak = nil
            AppDiagnosticsLog.failure("settings usage balance failed: \(error.localizedDescription)")
        }
    }

    private static func recordPeak(_ value: Int, userID: String) -> Int {
        let key = "brows107.usagePeak." + userID
        let peak = max(UserDefaults.standard.integer(forKey: key), value)
        UserDefaults.standard.set(peak, forKey: key)
        return peak
    }
}
