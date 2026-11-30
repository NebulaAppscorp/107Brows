//
//  ApphudBootstrap.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 26/10/26.
//

import Foundation
import ApphudSDK
import UIKit

@MainActor
enum ApphudBootstrap {
    private static var apphudLaunched = false
    private static var sdkBooted = false

    // current is running alternate bundle
    static var isRunningAlternateBundle: Bool {
        let runtimeBundleID = Bundle.main.bundleIdentifier ?? ""
        return !runtimeBundleID.isEmpty && runtimeBundleID != AppMetadata.shippingBundleID
    }


    // Starts the SDK once at launch.
    static func launchApphud() {
        guard !apphudLaunched else { return }
        guard let apiKey = AppMetadata.apphudPublicKey?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            PaywallLog.emit(.warning, "apphud start skipped: missing ApphudAPIKey")
            return
        }
        apphudLaunched = true
        PaywallLog.emit(.info, "apphud start bundle=\(Bundle.main.bundleIdentifier ?? "—")")
        Apphud.start(apiKey: apiKey, userID: sharedUserID(), observerMode: false) { _ in
            Task {
                sdkBooted = true
                if let userID = noteApphudUserID() {
                    try? APIBootstrap.syncApphudIdentity(userID)
                }
            }
        }
    }
}

// MARK: - ApphudBootstrap helpers
extension ApphudBootstrap {
    /// Paywall / restore only — UI must never block on this at launch.
    static func awaitApphudBootstrapped(maxWait: Duration = .seconds(2)) async {
        launchApphud()
        guard apphudLaunched else { return }
        if sdkBooted {
            if let userID = noteApphudUserID() {
                try? APIBootstrap.syncApphudIdentity(userID)
            }
            return
        }
        let readyDeadline = ContinuousClock.now + maxWait
        while !sdkBooted, ContinuousClock.now < readyDeadline { 
            do {
                try await Task.sleep(for: .milliseconds(50))
            } catch {
                logSwallowed(error)
            }
        }
        if let userID = noteApphudUserID() {
            try? APIBootstrap.syncApphudIdentity(userID)
        }
    }

    /// Returns the identity reported by the running Apphud SDK.
    static func currentUserID(maxWait: Duration = .seconds(2)) async throws -> String {
        await awaitApphudBootstrapped(maxWait: maxWait)
        let userID = Apphud.userID().trimmingCharacters(in: .whitespacesAndNewlines)
        guard APIBootstrap.isValidApphudUserID(userID) else { throw APIError.misconfigured }
        UserDefaults.standard.set(userID, forKey: "apphudUserID")
        try APIBootstrap.syncApphudIdentity(userID)
        return userID
    }

    // apphud user id
    static func apphudUserID() -> String {
        launchApphud()
        guard apphudLaunched else { return "" }
        return Apphud.userID().trimmingCharacters(in: .whitespacesAndNewlines) 
    }

    // note apphud user id
    @discardableResult
    private static func noteApphudUserID() -> String? {
        let slot = apphudUserID()
        guard APIBootstrap.isValidApphudUserID(slot) else { return nil }
        UserDefaults.standard.set(slot, forKey: "apphudUserID")
        return slot
    }


    // shared user id
    private static func sharedUserID() -> String? {
        if let storedID = UserDefaults.standard.string(forKey: "apphudUserID")?.trimmingCharacters(in: .whitespacesAndNewlines),
            APIBootstrap.isValidApphudUserID(storedID)
        {
            return storedID
        }
        if let vendorID = UIDevice.current.identifierForVendor?.uuidString { return vendorID }
        return nil
    }    

}
