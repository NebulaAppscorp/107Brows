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
    @State private var purchase = PurchaseStore()
    @State private var closeVisible = true
    @State private var gradientMotion = false
    @Environment(BrowserStore.self) private var vault
    @Environment(\.colorScheme) private var interfaceScheme
    private var usesSampleData: Bool { vault.launchScenario != nil }

    var body: some View {
        ZStack {
            paywallBackdrop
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
                        Task { await purchase.restoreEntitlements() }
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
                        Text("Ask anything.\nExplore with AI.")
                            .font(.ui(30, weight: .semibold))
                            .tracking(0.38)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                        Text("Find answers, explore photos and understand pages faster.")
                            .font(.ui(15))
                            .browsExactLineHeight(20)
                            .foregroundStyle(.secondary)
                            .padding(.top, 8)

                self.perksPanel.padding(.top, 18)

                        VStack(spacing: 8) {
                            if usesSampleData {
                                paywallPlanTile("yearly", headingText: "Yearly", price: "$29.99")
                                paywallPlanTile("weekly", headingText: "Weekly", price: "$3.99")
                            } else {
                                ForEach(purchase.displayedProducts, id: \.id) { product in
                                    paywallProductTile(product)
                                }
                            }
                        }
                        .padding(.top, 18)

                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                Image("paywall_tick")
                                    .renderingMode(.original)
                                    .resizable()
                                    .frame(width: 16, height: 16)
                                    .accessibilityHidden(true)
                                Text("Secure payment · Cancel anytime")
                                    .font(.ui(12))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.bottom, 0)

                            Button {
                                Task { await purchase.commitPurchase() }
                            } label: {
                                Text(purchase.busy ? "Please wait…" : purchaseCTALabel)
                                    .font(.ui(17, weight: .semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.horizontal, 16)
                                    .frame(minHeight: 52)
                                    .contentShape(Capsule())
                            }
                            .foregroundStyle(.white)
                            .background(Color.black, in: Capsule())
                            .buttonStyle(.plain)
                            .controlSize(.large)
                            .disabled(purchase.busy)
                            .accessibilityIdentifier("paywall.purchase")

                            HStack(spacing: 4) {
                                Button("Privacy Policy") { vault.openLegal(.privacy) }
                                Text("·")
                                Button("Restore") { Task { await purchase.restoreEntitlements() } }
                                    .disabled(purchase.busy)
                                Text("·")
                                Button("Terms of Use") { vault.openLegal(.terms) }
                            }
                            .font(.ui(12))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity)
                            .padding(.horizontal, 16)
                            .padding(.top, 8)
                            .padding(.bottom, 4)
                        }
                        .padding(.top, 18)
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 24)
                    .frame(maxWidth: 500)
                    .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
            }
        }
        // runs every time the view shows up
        .onAppear {
            PaywallLog.paywallPresented(scenario: vault.launchScenario)
            closeVisible = true
            withAnimation(.easeInOut(duration: 8).repeatForever(autoreverses: true)) {
                gradientMotion = true
            }
        }
        .task { if !usesSampleData { await purchase.fetchProducts() } }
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
        guard purchase.pickedPlanID == "yearly", !usesSampleData else { return "Continue" }
        if purchase.chosenProduct?.subscription?.introductoryOffer != nil {
            return "Start 3-day free trial"
        }
        return "Continue"
    }

    @ViewBuilder
    private var paywallBackdrop: some View {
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
                Text(purchase.planTitle(for: product)).font(.ui(17, weight: .semibold))
                Spacer(minLength: 4)
                Text(product.displayPrice).font(.ui(17, weight: .semibold))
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
}
