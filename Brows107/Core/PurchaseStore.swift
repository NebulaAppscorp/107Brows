//
//  PurchaseStore.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 26/10/26.
//

import ApphudSDK
import Observation
import StoreKit

/// Apphud paywall + StoreKit. On a non-shipping bundle (local test) falls back to `SubscriptionProductIDs` + StoreKit Configuration.
@Observable @MainActor final class PurchaseStore {
    let placementID: String
    var storeKitOffers: [Product] = []
    var busy = false
    var checkoutNotice: String?
    var entitlementActive = false
    var pickedPlanID = "weekly"
    var purchaseCompleted = false

    // keeps apphud product by sku
    private var apphudProductBySKU: [String: ApphudProduct] = [:]
    private var storeKitFallback = false
    private var loadedPaywall: ApphudPaywall?

    init(placementID: String = AppMetadata.apphudPaywallPlacementID) {
        self.placementID = placementID
    }

    var chosenProduct: Product? { displayedProducts.first { $0.id == pickedPlanID } }
    var isTokenPlacement: Bool { placementID.caseInsensitiveCompare(AppMetadata.apphudTokenPaywallPlacementID) == .orderedSame }

    enum Form: Equatable { case subscriptions, mixedLifetime, lifetimeOnly, tokens }
    var form: Form {
        if isTokenPlacement { return .tokens }
        let hasLifetime = displayedProducts.contains { $0.type == .nonConsumable }
        let hasSubscription = displayedProducts.contains { $0.type == .autoRenewable || $0.type == .nonRenewable }
        return hasLifetime ? (hasSubscription ? .mixedLifetime : .lifetimeOnly) : .subscriptions
    }

    // Price comparisons use the actual non-trial StoreKit price in the same currency.
    var bestValueSKU: String? {
        let comparable: [(Product, Decimal)]
        if isTokenPlacement {
            comparable = displayedProducts.compactMap { product in
                guard let quantity = tokenQuantity(for: product), quantity > 0 else { return nil }
                return (product, product.price / Decimal(quantity))
            }
        } else {
            comparable = displayedProducts.compactMap { product in
                guard let period = product.subscription?.subscriptionPeriod, period.value > 0 else { return nil }
                let days: Decimal
                switch period.unit {
                case .day: days = 1
                case .week: days = 7
                case .month: days = 365 / 12
                case .year: days = 365
                @unknown default: return nil
                }
                return (product, product.price / (days * Decimal(period.value)))
            }
        }
        guard comparable.count > 1, Set(comparable.map { $0.0.priceFormatStyle.currencyCode }).count == 1,
              let cheapest = comparable.min(by: { $0.1 < $1.1 }),
              comparable.contains(where: { $0.1 > cheapest.1 }) else { return nil }
        return cheapest.0.id
    }

    func tokenQuantity(for product: Product) -> Int? {
        let components = product.id.lowercased().split(separator: "_")
        guard let index = components.firstIndex(where: { $0 == "tokens" || $0 == "token" }), components.indices.contains(index + 1), let value = Int(components[index + 1]), value > 0 else { return nil }
        return value
    }

    func tokenTitle(for product: Product) -> String {
        guard let quantity = tokenQuantity(for: product) else { return product.displayName }
        return String(format: String(localized: "%@ tokens"), quantity.formatted())
    }

    func selectAvailableDefault() {
        guard chosenProduct == nil else { return }
        if isTokenPlacement {
            pickedPlanID = bestValueSKU ?? displayedProducts.last?.id ?? ""
        } else {
            // Figma defaults: Weekly for week/year; Monthly for month/lifetime. Other combinations use actual available plans.
            let preferred = (pickedPlanID == "weekly" ? storeProduct(forPlanID: "weekly") : nil)
                ?? storeProduct(forPlanID: "monthly") ?? storeProduct(forPlanID: "yearly")
                ?? displayedProducts.first
            pickedPlanID = preferred?.id ?? ""
        }
    }


    // keeps product
    func storeProduct(forPlanID planID: String) -> Product? {
        let normalizedPlan = planID.lowercased()
        if let exactSKU = displayedProducts.first(where: { $0.id == planID }) { return exactSKU }
        if let periodMatch = displayedProducts.first(where: { product in
            guard let period = product.subscription?.subscriptionPeriod else { return false }
            // map the state to what we show
            switch normalizedPlan {
            case "yearly": return period.unit == .year
            case "weekly": return period.unit == .week || (period.unit == .day && period.value == 7)
            case "monthly": return period.unit == .month || (period.unit == .day && period.value == 30)
            default: return false
            }
        }) {
            return periodMatch
        }
        if normalizedPlan == "lifetime" {
            return displayedProducts.first { $0.type == .nonConsumable }
        }
        if normalizedPlan == "tokens" {
            return displayedProducts.first { $0.type == .consumable }
        }
        return displayedProducts.first { $0.id.lowercased().contains(normalizedPlan) }
    }

    var displayedProducts: [Product] {
        let filtered = storeKitOffers.filter { product in
            if isTokenPlacement { return product.type == .consumable }
            return product.type == .autoRenewable || product.type == .nonConsumable || product.type == .nonRenewable
        }
        var seen = Set<String>()
        return filtered.filter { seen.insert($0.id).inserted }.sorted { lhs, rhs in
            if isTokenPlacement { return (tokenQuantity(for: lhs) ?? Int.max, lhs.id) < (tokenQuantity(for: rhs) ?? Int.max, rhs.id) }
            return (planSortOrder(lhs), lhs.id) < (planSortOrder(rhs), rhs.id)
        }
    }

    func planTitle(for product: Product) -> String {
        if product.type == .consumable { return tokenTitle(for: product) }
        if product.type == .nonConsumable { return String(localized: "Lifetime") }
        guard let period = product.subscription?.subscriptionPeriod else { return product.displayName }
        if period.unit == .month && period.value == 1 || (period.unit == .day && period.value == 30) { return String(localized: "Monthly") }
        if period.unit == .year && period.value == 1 { return String(localized: "Yearly") }
        if period.unit == .week && period.value == 1 || (period.unit == .day && period.value == 7) { return String(localized: "Weekly") }
        return product.displayName
    }

    func selectionID(for product: Product) -> String { product.id }

    private func planSortOrder(_ product: Product) -> Int {
        if product.type == .consumable { return 4 }
        if product.type == .nonConsumable { return 3 }
        guard let period = product.subscription?.subscriptionPeriod else { return 5 }
        if period.unit == .year { return 0 }
        if period.unit == .month || (period.unit == .day && period.value == 30) { return 1 }
        if period.unit == .week || (period.unit == .day && period.value == 7) { return 2 }
        return 5
    }

    // Loads offers from Apphud, falling back to the StoreKit file.
    func fetchProducts() async {
        guard !busy else { return }    
        busy = true
        defer { busy = false }
        self.checkoutNotice = nil
        storeKitOffers = []
        self.apphudProductBySKU = [:]
        storeKitFallback = false
        loadedPaywall = nil

        let placementKey = placementID
        PaywallLog.fetchStarted(placementID: placementKey)
        // suspends here
        if !ApphudBootstrap.isRunningAlternateBundle {
            await ApphudBootstrap.awaitApphudBootstrapped()
            PaywallLog.apphudBootstrapped(
                started: ApphudBootstrap.apphudUserID() != "",
                userRef: ApphudBootstrap.apphudUserID()
            )
            await loadFromApphud()
        }
        if displayedProducts.isEmpty, ApphudBootstrap.isRunningAlternateBundle || storeKitFallbackEligible {
            // suspends here 
            await loadFromStoreKitConfiguration()
        }
        if displayedProducts.isEmpty {
            checkoutNotice = String(localized: "Plans are not available right now. Please try again later.")
            PaywallLog.emit(.warning, "fetch finished with zero eligible offers placement=\(placementKey)")
        } else {
            selectAvailableDefault()
        }
    }


    private var storeKitFallbackEligible: Bool {
        ApphudBootstrap.isRunningAlternateBundle
    } 
}

// MARK: - PurchaseStore helpers
extension PurchaseStore {
    #if DEBUG
    /// Read-only QA of the currently assigned Apphud placements, and the actual StoreKit catalogue.
    static func auditLiveCatalog() async {
        let placements = await Apphud.placements()
        let names = placements.map(\.identifier).joined(separator: ", ")
        PaywallLog.emit(.info, "QA all available placements=[\(names)]")
        var ids = Set(AppMetadata.subscriptionProductIDs)
        for placement in placements {
            let paywall = placement.paywall
            let products = paywall?.products.map(\.productId) ?? []
            PaywallLog.placementResolved(placementID: placement.identifier, paywallID: paywall?.identifier, productIDs: products)
            ids.formUnion(products)
        }
        do {
            let products = try await Product.products(for: Array(ids).sorted())
            PaywallLog.storeKitLoaded(source: "QA-all-placement-products", offers: products.map { (id: $0.id, price: $0.displayPrice) })
            for product in products {
                let period: String
                if let p = product.subscription?.subscriptionPeriod { period = "\(p.value) \(p.unit)" } else { period = "—" }
                PaywallLog.emit(.info, "QA product=\(product.id) type=\(product.type) period=\(period) price=\(product.displayPrice)")
            }
            let missing = ids.subtracting(products.map(\.id)).sorted()
            PaywallLog.emit(.info, "QA StoreKit missing SKU identifiers=[\(missing.joined(separator: ", "))]")
        } catch { PaywallLog.emit(.warning, "QA catalogue lookup failed: \(error.localizedDescription)") }
    }
    #endif

    // loads from apphud
    private func loadFromApphud() async {
        let placementKey = placementID
        let placementBatch = await Apphud.placements()
        let requested = placementBatch.first(where: {
            $0.identifier.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(placementKey) == .orderedSame
        })
        let mayFallback = ["OnBoard", "Settings"].contains(placementKey)
        let resolvedPlacement = requested ?? (mayFallback ? placementBatch.first { $0.identifier.caseInsensitiveCompare(AppMetadata.apphudPaywallPlacementID) == .orderedSame } : nil)
        guard let resolvedPlacement else {
            PaywallLog.placementUnavailable(requested: placementKey, available: placementBatch.map(\.identifier))
            return
        }
        // resolved paywall
        let resolvedPaywall = resolvedPlacement.paywall
        // local apphud skulist
        let apphudSKUList = resolvedPaywall?.products.map(\.productId) ?? []
        PaywallLog.placementResolved(
            placementID: placementKey,
            paywallID: resolvedPaywall?.identifier,
            productIDs: apphudSKUList
        )
        // resolved paywall must exist here
        guard let resolvedPaywall, !resolvedPaywall.products.isEmpty else { return }
        self.loadedPaywall = resolvedPaywall
        Apphud.paywallShown(resolvedPaywall)

        var storeKitBatch: [Product] = []
        var apphudSKUMap: [String: ApphudProduct] = [:]
        // Go through each apphud product
        for apphudProduct in resolvedPaywall.products {
            apphudSKUMap[apphudProduct.productId] = apphudProduct
            do {
                if let storeProduct = try await apphudProduct.product() {
                    storeKitBatch.append(storeProduct)
                }
            } catch {
                PaywallLog.emit(.warning, "storekit product lookup failed: \(error.localizedDescription)")
            }
        }
        let missingSKUList = resolvedPaywall.products.map(\.productId).filter { sku in
            !storeKitBatch.contains(where: { $0.id == sku })
        }
        var fallbackBatch: [Product] = []
        if !missingSKUList.isEmpty {
            do {
                fallbackBatch = try await Product.products(for: missingSKUList)
                PaywallLog.storeKitLoaded(source: "direct-lookup-\(placementKey)", offers: fallbackBatch.map { (id: $0.id, price: $0.displayPrice) })
            } catch {
                PaywallLog.emit(.warning, "storekit fallback fetch failed: \(error.localizedDescription)")
            }
        }
        if !fallbackBatch.isEmpty {
            storeKitBatch.append(contentsOf: fallbackBatch)
            storeKitFallback = true
        }
        apphudProductBySKU = apphudSKUMap
        storeKitOffers = storeKitBatch
        let offerRows = storeKitBatch.map { (id: $0.id, price: $0.displayPrice) }
        PaywallLog.storeKitLoaded(
            source: storeKitFallback ? "apphud+storekit-fallback" : "apphud",
            offers: offerRows
        )
        for product in storeKitBatch {
            let period: String
            if let subscriptionPeriod = product.subscription?.subscriptionPeriod {
                period = "\(subscriptionPeriod.value) \(subscriptionPeriod.unit)"
            } else {
                period = "—"
            }
            PaywallLog.emit(.info, "placement=\(placementKey) product=\(product.id) type=\(product.type) period=\(period) price=\(product.displayPrice)")
        }

    }

    // loads from store kit configuration
    private func loadFromStoreKitConfiguration() async {
        let productSKUList = isTokenPlacement
            ? AppMetadata.tokenProductIDs : AppMetadata.subscriptionProductIDs
        guard !productSKUList.isEmpty else { return }
        do {
            storeKitOffers = try await Product.products(for: productSKUList)
            self.storeKitFallback = true
            PaywallLog.storeKitLoaded(
                source: "storekit-config",
                offers: storeKitOffers.map { (id: $0.id, price: $0.displayPrice) }
            )
        } catch {
            self.checkoutNotice = String(localized: "Prices could not be loaded from StoreKit. Please try again.")
            PaywallLog.emit(.failure, "storekit-config \(error.localizedDescription)")
        }
    }

    // Starts the purchase for the picked plan. 
    func commitPurchase() async {
        // skip when the input is unusable
        guard !busy else { return }
        guard let chosenProduct else {
            checkoutNotice = String(localized: "Plans are not available right now. Please try again later.")
            return
        }
        AppDiagnosticsLog.event(
            "purchase route=\(ApphudBootstrap.isRunningAlternateBundle ? "storekit" : "apphud-or-storekit") product=\(chosenProduct.id) bundle=\(Bundle.main.bundleIdentifier ?? "unknown")"
        )
        busy = true
        purchaseCompleted = false
        defer { busy = false }
        if let apphudProduct = apphudProductBySKU[chosenProduct.id],
            !storeKitFallback,
            !ApphudBootstrap.isRunningAlternateBundle
        {
            PaywallLog.purchaseStarted(productID: chosenProduct.id, viaApphud: true)
            // suspends here until the result is back
            let apphudOutcome = await Apphud.purchase(apphudProduct)
            if apphudOutcome.success {
                purchaseCompleted = true
                if chosenProduct.type == .consumable {
                    entitlementActive = false
                } else {
                    entitlementActive = await ProEntitlement.isSubscribed()
                }
                PaywallLog.purchaseOutcome(success: entitlementActive, detail: "apphud entitlement=\(entitlementActive)")
                if chosenProduct.type == .consumable { checkoutNotice = String(localized: "Tokens purchased.") }
                else if !entitlementActive { checkoutNotice = String(localized: "Your purchase is being confirmed. Try Restore if needed.") }
            } else if let purchaseError = apphudOutcome.error {
                checkoutNotice = purchaseError.localizedDescription
                PaywallLog.purchaseOutcome(success: false, detail: purchaseError.localizedDescription)
            }
            return
        }
        PaywallLog.purchaseStarted(productID: chosenProduct.id, viaApphud: false)    
        do {
            switch try await chosenProduct.purchase() {
            // When success
            case .success(let verificationPayload):
                if case .verified(let transaction) = verificationPayload {
                    await transaction.finish()
                    purchaseCompleted = true
                    entitlementActive = transaction.productType != .consumable
                    AppDiagnosticsLog.event(
                        "purchase transaction verified product=\(transaction.productID) type=\(transaction.productType) expires=\(transaction.expirationDate != nil)"
                    )
                    let entitlementNow = await ProEntitlement.isSubscribed()
                    AppDiagnosticsLog.event("purchase entitlement-after-transaction active=\(entitlementNow)")
                    PaywallLog.purchaseOutcome(success: true, detail: "storekit verified")
                } else {
                    checkoutNotice = String(localized: "The purchase could not be verified.")
                    PaywallLog.purchaseOutcome(success: false, detail: "storekit unverified")
                } 
            // When pending
            case .pending:
                checkoutNotice = String(localized: "Your purchase is pending approval.")
                PaywallLog.emit(.info, "purchase pending")
            case .userCancelled:
                PaywallLog.emit(.info, "purchase cancelled")
            @unknown default:
                break
            }
        } catch {
            self.checkoutNotice = String(localized: "The purchase could not be completed. Please try again.")
            PaywallLog.purchaseOutcome(success: false, detail: error.localizedDescription)
        } 
    }

    // Restore purchases button.
    func restoreEntitlements() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            // Wait for it before moving on
            AppDiagnosticsLog.event("purchase restore started bundle=\(Bundle.main.bundleIdentifier ?? "unknown")")
            try await AppStore.sync()
            if !ApphudBootstrap.isRunningAlternateBundle {
                _ = await Apphud.restorePurchases()
            }
            let isActive = await ProEntitlement.isSubscribed()
            AppDiagnosticsLog.event("purchase restore entitlement active=\(isActive)")
            if isActive {
                entitlementActive = true
                PaywallLog.restoreOutcome(active: true, detail: "entitlement found")
                return
            }
            checkoutNotice = String(localized: "No active subscription was found.")
            PaywallLog.restoreOutcome(active: false, detail: "no subscription")
        } catch {
            self.checkoutNotice = String(localized: "Purchases could not be restored. Please try again.")
            PaywallLog.restoreOutcome(active: false, detail: error.localizedDescription)
        }
    }
}
