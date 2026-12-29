//
//  PaywallView.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 28/10/26.
//

import SwiftUI
import StoreKit

/// Plan picker and purchase button; purchasing lives in PurchaseStore.
struct PaywallView: View {
    let dismissHandler: () -> Void
    // view state
    @State private var purchase: PurchaseStore
    @State private var closeVisible = true

    init(placementID: String = AppMetadata.apphudPaywallPlacementID, dismissHandler: @escaping () -> Void) {
        self.dismissHandler = dismissHandler
        _purchase = State(initialValue: PurchaseStore(placementID: placementID))
    }
    @Environment(BrowserStore.self) private var vault
    @Environment(\.colorScheme) private var interfaceScheme
    private var usesSampleData: Bool { vault.launchScenario != nil && !isLiveReview }
    private var isLiveReview: Bool {
        #if DEBUG
            vault.launchScenario?.hasPrefix("paywall-live-") == true
        #else
            false
        #endif
    }
    private var form: PurchaseStore.Form { usesSampleData ? .subscriptions : purchase.form }
    private var selectedProduct: Product? { purchase.chosenProduct }
    private var headline: LocalizedStringKey { form == .lifetimeOnly ? "Pay once.\nKeep exploring." : "Ask anything.\nExplore with AI." }
    private var subtitle: LocalizedStringKey {
        switch form {
        case .lifetimeOnly: "One payment for lifetime Pro access. No subscription."
        case .mixedLifetime:
            purchase.displayedProducts.contains(where: { $0.subscription?.subscriptionPeriod.unit == .month }) && purchase.displayedProducts.count == 2
                ? "Subscribe monthly or get lifetime Pro access with one payment."
                : "Choose a subscription or get lifetime Pro access with one payment."
        default: "Find answers, explore photos and understand pages faster."
        }
    }
    private var paymentNote: LocalizedStringKey {
        if form == .lifetimeOnly { return "Secure payment · One-time purchase, no renewals" }
        if form == .mixedLifetime { return "Secure payment · Cancel subscription anytime" }
        return "Secure payment · Cancel anytime"
    }

    var body: some View {
        ZStack {
            PaywallGradientBackdrop()
            VStack(spacing: 0) {
                HStack {
                    ZStack {
                        Color.clear.frame(width: 44, height: 44)
                        if closeVisible {
                            Button(action: dismissHandler) {
                                Image(systemName: "xmark")
                                    .font(.ui(17, weight: .semibold))
                                    .frame(width: 44, height: 44)
                                    .contentShape(Circle())
                            }
                                .foregroundStyle(Color.primary)
                                .buttonStyle(.plain)
                                .browsGlassCircle()
                                .accessibilityLabel("Close")
                                .accessibilityIdentifier("paywall.close")
                                .transition(.opacity)
                                .offset(y: 6)
                        }
                    }
                    Spacer()
                    Button {
                        if !isLiveReview { Task { await purchase.restoreEntitlements() } }
                    } label: {
                        Text("Restore")
                            .font(.ui(15, weight: .semibold))
                            .padding(.horizontal, 16)
                            .frame(width: 104, height: 44)
                            .contentShape(Capsule())
                    }
                        .buttonStyle(.plain)
                        .browsGlassCapsule()
                        .foregroundStyle(interfaceScheme == .dark ? Color.white : Color.primary)
                        .accessibilityIdentifier("paywall.restore")
                        .disabled(purchase.busy)
                        .offset(y: 7)
                }
                .padding(.horizontal, 22)
                .padding(.top, 6)
                .frame(height: 56) 

                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(headline)
                            .font(.ui(30, weight: .semibold))
                            .tracking(0.38)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(subtitle)
                            .font(.ui(15))
                            .browsExactLineHeight(20)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)
                            .fixedSize(horizontal: false, vertical: true)
                        perksPanel.padding(.top, form == .lifetimeOnly ? 29 : 18)
                        VStack(spacing: 8) {
                            if usesSampleData {
                                paywallPlanTile("yearly", headingText: "Yearly", price: "$29.99")
                                paywallPlanTile("weekly", headingText: "Weekly", price: "$3.99")
                            } else if purchase.busy && purchase.displayedProducts.isEmpty {
                                ProgressView("Loading plans…").frame(maxWidth: .infinity, minHeight: 92)
                            } else if purchase.displayedProducts.isEmpty {
                                VStack(spacing: 10) {
                                    Text("Plans are not available right now.").font(.ui(15)).foregroundStyle(.secondary)
                                    Button("Try again") { Task { await purchase.fetchProducts() } }
                                }.frame(maxWidth: .infinity, minHeight: 92)
                            } else {
                                ForEach(purchase.displayedProducts, id: \.id) { product in
                                    if form == .lifetimeOnly && purchase.displayedProducts.count == 1 {
                                        lifetimeTile(product)
                                    } else {
                                        paywallProductTile(product)
                                    }
                                }
                            }
                        }
                        .padding(.top, form == .lifetimeOnly ? 30 : 18)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 24)
                    .padding(.bottom, 8)
                    .frame(maxWidth: 500)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
                footer
                    .padding(.horizontal, 18)
                    .frame(maxWidth: 500)
                    .frame(maxWidth: .infinity)
            }
        }
        // runs every time the view shows up
        .onAppear {
            PaywallLog.paywallPresented(scenario: vault.launchScenario)
            closeVisible = true
        }
        .task {
            if !usesSampleData {
                await purchase.fetchProducts()
                #if DEBUG
                // Test real StoreKit products with alternate sets without changing an Apphud assignment.
                if vault.launchScenario == "paywall-live-lifetime" {
                    purchase.storeKitOffers = purchase.storeKitOffers.filter { $0.type == .nonConsumable }
                    purchase.selectAvailableDefault()
                } else if vault.launchScenario == "paywall-live-month-year" {
                    purchase.storeKitOffers = (try? await Product.products(for: ["month_14.99", "year_29.99"])) ?? []
                    purchase.selectAvailableDefault()
                }
                #endif
            }
        }
        .onChange(of: purchase.entitlementActive) { _, slot in
            if slot {
                self.vault.proEntitlementActive = true
                dismissHandler()
            }
        }
        .alert(
            "Subscription",
            isPresented: Binding(get: { purchase.checkoutNotice != nil }, set: { if !$0 { purchase.checkoutNotice = nil } })
        ) {
            Button("OK", role: .cancel) { purchase.checkoutNotice = nil }
            Button("Try again") { Task { await purchase.fetchProducts() } }
        } message: {
            Text(purchase.checkoutNotice ?? "")
        }
        .preferredColorScheme(.light)
    }

    private var purchaseCTALabel: LocalizedStringKey {
        form == .lifetimeOnly ? "Get lifetime access" : "Continue"
    }

    private var footer: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Image("paywall_tick").renderingMode(.original).resizable().frame(width: 16, height: 16).accessibilityHidden(true)
                Text(paymentNote).font(.ui(12)).foregroundStyle(.tertiary)
            }.frame(maxWidth: .infinity)
            Button {
                guard !isLiveReview, !usesSampleData else { return }
                Task { await purchase.commitPurchase() }
            } label: {
                Text(purchase.busy ? "Please wait…" : purchaseCTALabel)
                    .font(.ui(17, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.horizontal, 16).frame(minHeight: 52)
                    .contentShape(Capsule())
            }
            .foregroundStyle(.white).background(Color.black, in: Capsule()).buttonStyle(.plain)
            .disabled(purchase.busy || (!usesSampleData && selectedProduct == nil))
            .opacity(!usesSampleData && selectedProduct == nil ? 0.4 : 1)
            .accessibilityIdentifier("paywall.purchase")
            HStack(spacing: 4) {
                Button("Privacy Policy") { vault.openLegal(.privacy) }
                Text("·")
                Button("Restore") { if !isLiveReview { Task { await purchase.restoreEntitlements() } } }.disabled(purchase.busy)
                Text("·")
                Button("Terms of Use") { vault.openLegal(.terms) }
            }
            .font(.ui(12)).foregroundStyle(.tertiary).frame(maxWidth: .infinity)
            .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 4)
        }.padding(.top, 8)
    }

    // the perks panel block
    private var perksPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            benefitRow("Get AI answers", "Get answers whenever you need them.", "bubble.left.fill")
            benefitRow("Find it by photo", "Point your camera to identify or explore.", "camera.fill")
            benefitRow("Understand pages", "Get to the important parts faster.", "doc.text.fill")
            benefitRow("Wait less", "Get faster responses when it matters.", "bolt.fill")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            interfaceScheme == .dark ? Color(uiColor: .secondarySystemGroupedBackground) : Color.white,
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .shadow(color: Color.black.opacity(0.06), radius: 8, y: 2)
        .shadow(color: Color.black.opacity(0.05), radius: 30, y: 14)
    }
}

// MARK: - Private helpers
extension PaywallView {
    // benefit row
    private func benefitRow(_ headingText: LocalizedStringKey, _ subtitle: LocalizedStringKey, _ iconName: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: iconName)
                .font(.ui(14))
                .foregroundStyle(Palette.brandInk)
                .frame(width: 28, height: 28)
                // background goes behind everything
                .background(Palette.brandWash, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(headingText)
                    .font(.ui(15, weight: .semibold))
                Text(subtitle)
                    .font(.ui(12))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.top, 2)
        }
    }


    // paywall plan tile
    private func paywallPlanTile(_ id: String, headingText: LocalizedStringKey, price: String) -> some View {
        let planActive = purchase.pickedPlanID == id
        return Button {
            self.purchase.pickedPlanID = id
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(planActive ? Palette.brandInk : Color(uiColor: .tertiarySystemFill))
                    if planActive {
                        Circle().fill(Color.white).frame(width: 8, height: 8)
                    }
                }
                .frame(width: 22, height: 22)
                Text(headingText)
                    .font(.ui(17, weight: .semibold))
                Spacer(minLength: 4)
                if id == "weekly" {
                    Text("Best value")
                        .font(.ui(10, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Palette.brandInk, in: Capsule())
                }
                Text(usesSampleData ? price : purchase.storeProduct(forPlanID: id)?.displayPrice ?? "—")
                    .font(.ui(17, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(planActive ? Palette.brandWash : Palette.paywallUnselected, in: RoundedRectangle(cornerRadius: 20))
            .overlay(
                RoundedRectangle(cornerRadius: 20)
                    .strokeBorder(planActive ? Palette.brandInk : Palette.paywallUnselectedStroke, lineWidth: planActive ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall.\(id)")
        .accessibilityAddTraits(planActive ? .isSelected : [])
    }

    private func paywallProductTile(_ product: Product) -> some View {
        let selectionID = purchase.selectionID(for: product)
        let planActive = purchase.pickedPlanID == selectionID
        return Button {
            purchase.pickedPlanID = selectionID
        } label: {
            HStack(spacing: 12) {
                ZStack {
                    Circle().fill(planActive ? Palette.brandInk : Color(uiColor: .tertiarySystemFill))
                    if planActive { Circle().fill(Color.white).frame(width: 8, height: 8) }
                }
                .frame(width: 22, height: 22)
                Text(product.type == .nonConsumable ? String(localized: "Lifetime · pay once") : purchase.planTitle(for: product))
                    .font(.ui(17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                if purchase.bestValueSKU == product.id {
                    Text("Best value").font(.ui(10, weight: .semibold)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3).background(Palette.brandInk, in: Capsule())
                }
                Text(product.subscription?.subscriptionPeriod.unit == .month && product.subscription?.subscriptionPeriod.value == 1 ? String(format: String(localized: "%@ / mo"), product.displayPrice) : product.displayPrice)
                    .font(.ui(17, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.8)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(planActive ? Palette.brandWash : Palette.paywallUnselected, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(
                planActive ? Palette.brandInk : Palette.paywallUnselectedStroke, lineWidth: planActive ? 2 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("paywall.product.\(product.id)")
        .accessibilityAddTraits(planActive ? .isSelected : [])
    }

    private func lifetimeTile(_ product: Product) -> some View {
        Button { purchase.pickedPlanID = product.id } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Lifetime access").font(.ui(17, weight: .semibold))
                    Text("One-time payment").font(.ui(13)).foregroundStyle(.secondary)
                }
                Spacer()
                Text(product.displayPrice).font(.ui(24, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(.primary).padding(.horizontal, 20).frame(minHeight: 86)
            .background(Palette.brandWash, in: RoundedRectangle(cornerRadius: 20))
            .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Palette.brandInk, lineWidth: 2))
        }.buttonStyle(.plain)
        .accessibilityIdentifier("paywall.product.\(product.id)")
        .accessibilityAddTraits(.isSelected)
    }

}

// Shared animated Figma background for every real offer combination.
struct PaywallGradientBackdrop: View {
    @Environment(\.colorScheme) private var interfaceScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var gradientMotion = false
    @ViewBuilder
    private var gradient: some View {
        if interfaceScheme == .dark {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                RadialGradient(
                    colors: [Palette.rgb(0x126BE8).opacity(0.34), Palette.rgb(0x081629).opacity(0.08), .clear],
                    center: .topLeading,
                    startRadius: 12,
                    endRadius: 380
                )
                .ignoresSafeArea()
                    Circle()
                        .fill(Palette.rgb(0x168DFF).opacity(0.22))
                        .frame(width: geometry.size.width * 1.15, height: geometry.size.width * 1.15)
                        .blur(radius: 72)
                        .offset(
                            x: gradientMotion ? geometry.size.width * 0.22 : -geometry.size.width * 0.22,
                            y: gradientMotion ? -geometry.size.height * 0.08 : geometry.size.height * 0.06
                        )
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
            }
            .ignoresSafeArea()
        } else {
            GeometryReader { geometry in
                ZStack(alignment: .topLeading) {
                    LinearGradient(
                        stops: [
                            .init(color: Palette.rgb(0x168DFF), location: 0),
                            .init(color: Palette.rgb(0xAED3FA), location: 0.26),
                            .init(color: Color.white, location: 0.58),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    Circle()
                        .fill(Palette.rgb(0x168DFF).opacity(0.22))
                        .frame(width: geometry.size.width * 1.15, height: geometry.size.width * 1.15)
                        .blur(radius: 72)
                        .offset(
                            x: gradientMotion ? geometry.size.width * 0.22 : -geometry.size.width * 0.22,
                            y: gradientMotion ? -geometry.size.height * 0.08 : geometry.size.height * 0.06
                        )
                }
                .frame(width: geometry.size.width, height: geometry.size.height)
                .clipped()
            }
            .ignoresSafeArea()
        }
    }

    var body: some View {
        gradient.onAppear {
            if !reduceMotion { withAnimation(.easeInOut(duration: 8).repeatForever(autoreverses: true)) { gradientMotion = true } }
        }
    }
}
