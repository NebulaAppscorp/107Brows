//
//  ProEntitlement.swift
//  Brows107 
//
//  Created by Aleksandra Savchuk on 23/10/26.
//  

import ApphudSDK
import StoreKit

enum ProEntitlement {
    /// Pro comes only from an active Apphud subscription or a verified StoreKit purchase.
    /// QA escape hatch: a Debug build skips the check only with the explicit launch argument
    /// `-bypass-pro-check`. Release builds never skip it.
    static var bypassSubscriptionCheck: Bool {
        #if DEBUG
            return ProcessInfo.processInfo.arguments.contains("-bypass-pro-check")
        #else
            return false
        #endif
    }

    @MainActor
    static func isSubscribed() async -> Bool {
        if bypassSubscriptionCheck {
            AppDiagnosticsLog.event("entitlement bypassed (launch arg -bypass-pro-check)")
            return true
        }
        let bundleID = Bundle.main.bundleIdentifier ?? "unknown"
        if !ApphudBootstrap.isRunningAlternateBundle {
            let apphudActive = Apphud.hasActiveSubscription()
            AppDiagnosticsLog.event("entitlement source=apphud active=\(apphudActive) bundle=\(bundleID)")
            if apphudActive { return true }
        } else {
            AppDiagnosticsLog.event("entitlement source=apphud skipped bundle=\(bundleID)")
        }

        var inspected = 0
        var hasActiveStoreKitEntitlement = false
        for await entitlementEvent in Transaction.currentEntitlements {
            inspected += 1
            switch entitlementEvent {
            case .verified(let transaction):
                let notRevoked = transaction.revocationDate == nil
                let notExpired = transaction.expirationDate.map { $0 > Date() } ?? true
                let grantsPro = transaction.productType == .autoRenewable || transaction.productType == .nonConsumable
                let isActive = notRevoked && notExpired && grantsPro
                AppDiagnosticsLog.event(
                    "entitlement source=storekit verified=true product=\(transaction.productID) type=\(transaction.productType) revoked=\(!notRevoked) expired=\(!notExpired) active=\(isActive)"
                )
                hasActiveStoreKitEntitlement = hasActiveStoreKitEntitlement || isActive
            case .unverified(let transaction, _):
                AppDiagnosticsLog.failure(
                    "entitlement source=storekit verified=false product=\(transaction.productID)"
                )
            }
        }
        AppDiagnosticsLog.event(
            "entitlement result active=\(hasActiveStoreKitEntitlement) source=storekit inspected=\(inspected) bundle=\(bundleID)"
        )
        return hasActiveStoreKitEntitlement
    }
}
