//
//  APIBootstrap.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 12/11/26.
//

import Foundation

enum APIBootstrap {
    // First launch: seed the Keychain connection if nothing is there yet.
    static func primeAPIVault(apphudUserID: String) throws {
        guard isValidApphudUserID(apphudUserID) else { throw APIError.misconfigured }
        APIKeyVault.pinShippingAppID()
        if (try? APIKeyVault.readFromKeychain()) == nil {
            try APIKeyVault.writeToKeychain(APIVault.defaultProduction(userRef: apphudUserID))
        } else {
            try syncApphudIdentity(apphudUserID)
        }
    }

    static func isValidApphudUserID(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.range(of: "^[A-Za-z0-9._:-]{1,36}$", options: .regularExpression) != nil
    }


    // Keeps the API user id aligned with the Apphud one.
    static func syncApphudIdentity(_ currentUserID: String) throws {
        let userRef = currentUserID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidApphudUserID(userRef) else { throw APIError.misconfigured }
        guard var vaultDraft = try? APIKeyVault.readFromKeychain() else {
            try APIKeyVault.writeToKeychain(APIVault.defaultProduction(userRef: userRef))
            return
        }
        let needsUserSync = vaultDraft.remoteUserID != userRef
        let pinnedVault = vaultDraft.pinningShippingAppID()
        let needsAppIDSync = pinnedVault.optionalAppID != vaultDraft.optionalAppID
        if !needsUserSync, !needsAppIDSync { return }
        if needsUserSync { vaultDraft.remoteUserID = userRef }
        if needsAppIDSync { vaultDraft.optionalAppID = pinnedVault.optionalAppID }
        try APIKeyVault.writeToKeychain(vaultDraft.pinningShippingAppID())
    }
}
