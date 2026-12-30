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

    /// One row of the token store. The list comes from the Apphud placement right away;
    /// `storeProduct` (price) is filled in once StoreKit answers for that SKU.
    struct TokenPack: Identifiable, Equatable {
        let id: String
        let quantity: Int?
        var storeProduct: Product?
    }
    var tokenPacks: [TokenPack] = []
    var tokenPricesLoading = false
    var chosenTokenPack: TokenPack? { tokenPacks.first { $0.id == pickedPlanID } }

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

    func tokenQuantity(for product: Product) -> Int? { tokenQuantity(forSKU: product.id) }

    /// "tokens_200_1.99" → 200. Only the number right after "tokens_"/"token_" counts; the price suffix is ignored.
    func tokenQuantity(forSKU sku: String) -> Int? {
        guard let match = sku.lowercased().firstMatch(of: /tokens?[_.\-](\d+)/), let value = Int(match.1), value > 0 else { return nil }
        return value
    }

    /// Fallback while StoreKit has no product (not approved yet): "tokens_200_1.99" → "$1.99".
    func fallbackTokenPrice(forSKU sku: String) -> String? {
        guard let match = sku.lowercased().firstMatch(of: /tokens_\d+_(\d+(?:\.\d+)?)$/),
            let amount = Decimal(string: String(match.1), locale: Locale(identifier: "en_US"))
        else { return nil }
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.locale = Locale(identifier: "en_US")
        formatter.currencyCode = "USD"
        return formatter.string(from: amount as NSDecimalNumber)
    }

    /// StoreKit's localized price once loaded, otherwise the USD price from the SKU suffix.
    func tokenPriceLabel(for pack: TokenPack) -> String? {
        pack.storeProduct?.displayPrice ?? fallbackTokenPrice(forSKU: pack.id)
    }

    func tokenTitle(for pack: TokenPack) -> String {
        if let quantity = pack.quantity { return String(format: String(localized: "%@ tokens"), quantity.formatted()) }
        return pack.storeProduct.map { tokenTitle(for: $0) } ?? pack.id
    }

    /// Builds the visible rows from Apphud SKUs (sorted by token amount) and keeps any prices already loaded.
    private func publishTokenPacks(skus: [String]) {
        var seen = Set<String>()
        tokenPacks = skus.filter { seen.insert($0).inserted }.map { sku in
            TokenPack(id: sku, quantity: tokenQuantity(forSKU: sku), storeProduct: storeKitOffers.first { $0.id == sku })
        }.sorted { ($0.quantity ?? Int.max, $0.id) < ($1.quantity ?? Int.max, $1.id) }
        if chosenTokenPack == nil {
            pickedPlanID = bestValueSKU ?? tokenPacks.last?.id ?? ""
        }
    }

    func tokenTitle(for product: Product) -> String {
        guard let quantity = tokenQuantity(for: product) else { return product.displayName }
        return String(format: String(localized: "%@ tokens"), quantity.formatted())
    }

    func selectAvailableDefault() {
        guard chosenProduct == nil else { return }
        if isTokenPlacement {
            pickedPlanID = bestValueSKU ?? displayedProducts.last?.id ?? tokenPacks.last?.id ?? ""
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
        tokenPacks = []
        tokenPricesLoading = false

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
        if isTokenPlacement, tokenPacks.isEmpty, !displayedProducts.isEmpty {
            publishTokenPacks(skus: displayedProducts.map(\.id))
        }
        if isTokenPlacement, !tokenPacks.isEmpty {
            // Packs are listed even when StoreKit has no price yet; a purchase goes through Apphud.
            if chosenTokenPack == nil { selectAvailableDefault() }
            return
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
        var requested = placementBatch.first(where: {
            $0.identifier.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(placementKey) == .orderedSame
        })
        if requested == nil, isTokenPlacement {
            // Fallback: any placement whose paywall is the "Tokens" paywall.
            requested = placementBatch.first { $0.paywall?.identifier.caseInsensitiveCompare(placementKey) == .orderedSame }
            AppDiagnosticsLog.event("token-store placement \(placementKey) missing, paywall fallback=\(requested?.identifier ?? "nil")")
        }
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
        if isTokenPlacement {
            apphudProductBySKU = Dictionary(resolvedPaywall.products.map { ($0.productId, $0) }, uniquingKeysWith: { first, _ in first })
            publishTokenPacks(skus: apphudSKUList)
            tokenPricesLoading = true
            AppDiagnosticsLog.event("token-store packs from apphud placement=\(placementKey) skus=[\(apphudSKUList.joined(separator: ", "))] amounts=[\(tokenPacks.map { $0.quantity.map(String.init) ?? "?" }.joined(separator: ", "))]")
        }
        defer { tokenPricesLoading = false }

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
        if isTokenPlacement {
            publishTokenPacks(skus: apphudSKUList)
            for sku in apphudSKUList {
                if let product = storeKitBatch.first(where: { $0.id == sku }) {
                    AppDiagnosticsLog.event("token-store sk id=\(sku) loaded=true type=\(product.type) price=\(product.displayPrice)")
                    if product.type != .consumable {
                        AppDiagnosticsLog.failure("token-store sk id=\(sku) is \(product.type), expected consumable — check App Store Connect")
                    }
                } else {
                    AppDiagnosticsLog.failure("token-store sk id=\(sku) loaded=false (StoreKit returned nothing)")
                }
            }
            if storeKitBatch.isEmpty {
                AppDiagnosticsLog.failure(
                    "token-store StoreKit returned no products for [\(apphudSKUList.joined(separator: ", "))] — check App Store Connect status/metadata, Paid Apps agreement, sandbox storefront"
                )
            }
        }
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
        if isTokenPlacement, let pack = chosenTokenPack, let apphudProduct = apphudProductBySKU[pack.id],
            !ApphudBootstrap.isRunningAlternateBundle
        {
            await purchaseTokenPack(pack, apphudProduct: apphudProduct)
            return
        }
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

    /// Consumable token pack through Apphud. Tokens are credited by the existing server flow
    /// (Apphud → backend); the app only completes the purchase and closes the store.
    private func purchaseTokenPack(_ pack: TokenPack, apphudProduct: ApphudProduct) async {
        busy = true
        purchaseCompleted = false
        defer { busy = false }
        AppDiagnosticsLog.event("token-store purchase start id=\(pack.id) skLoaded=\(pack.storeProduct != nil)")
        PaywallLog.purchaseStarted(productID: pack.id, viaApphud: true)
        let outcome = await Apphud.purchase(apphudProduct)
        if outcome.success {
            purchaseCompleted = true
            entitlementActive = false
            AppDiagnosticsLog.event("token-store purchase ok id=\(pack.id)")
            PaywallLog.purchaseOutcome(success: true, detail: "apphud tokens \(pack.id)")
            checkoutNotice = String(localized: "Tokens purchased.")
        } else {
            let detail = outcome.error?.localizedDescription ?? "cancelled"
            AppDiagnosticsLog.failure("token-store purchase failed id=\(pack.id) error=\(detail)")
            PaywallLog.purchaseOutcome(success: false, detail: detail)
            if let error = outcome.error { checkoutNotice = error.localizedDescription }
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
