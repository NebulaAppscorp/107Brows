//
//  ConnectionSettingsView.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 29/10/26.
//

#if DEBUG
    import SwiftUI

    /// Debug: edit the backend connection stored in the Keychain.
    struct ConnectionSettingsView: View {
        // local UI state
        @State private var endpointDraft = AppMetadata.nebulaBaseURL.absoluteString
        @State private var bearerDraft = ""
        @State private var userIDDraft = ""
        @State private var appIDDraft = AppMetadata.shippingApplicationID
        @State private var linkEstablished = false
        @State private var settingsToast: String?
        var body: some View {
            Form {
                Section("Test connection") {
                    TextField("HTTPS base URL", text: $endpointDraft).keyboardType(.URL).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().privacySensitive()
                    SecureField("Bearer token", text: $bearerDraft).textInputAutocapitalization(.never).autocorrectionDisabled()
                        .privacySensitive()
                    LabeledContent("Apphud User ID", value: userIDDraft.isEmpty ? "—" : userIDDraft)
                        .privacySensitive()
                    LabeledContent("App ID", value: AppMetadata.shippingApplicationID)
                }
                Section {
                    Button("Restore default (from app)") {
                        Task {
                            do {
                                let currentUserID = try await ApphudBootstrap.currentUserID()
                                try APIKeyVault.deleteFromKeychain()
                                try APIBootstrap.primeAPIVault(apphudUserID: currentUserID)
                                reloadForm()
                                linkEstablished = true
                                settingsToast = String(localized: "Default Nebula connection restored.")
                            } catch {
                                settingsToast = error.localizedDescription
                            }
                        }
                    }
                    Button("Save connection") {
                        Task {
                            do {
                                guard let linkURL = URL(string: endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                                    throw APIError.misconfigured
                                }
                                let currentUserID = try await ApphudBootstrap.currentUserID()
                                let vaultDraft = APIVault(
                                    baseEndpoint: linkURL,
                                    bearerToken: bearerDraft.trimmingCharacters(in: .whitespacesAndNewlines),
                                    remoteUserID: currentUserID,
                                    optionalAppID: AppMetadata.shippingApplicationID
                                )
                                try APIKeyVault.writeToKeychain(vaultDraft)
                                userIDDraft = currentUserID
                                bearerDraft = ""
                                linkEstablished = true
                                settingsToast = String(localized: "Connection saved securely. You can now send a message from Chat.")
                            } catch { settingsToast = error.localizedDescription }
                        }
                    }.disabled(endpointDraft.isEmpty || bearerDraft.isEmpty)
                    if linkEstablished {
                        Button("Remove connection", role: .destructive) {
                            do {
                                try APIKeyVault.deleteFromKeychain()
                                linkEstablished = false
                                bearerDraft = ""
                                settingsToast = String(localized: "Connection removed.")
                            } catch { settingsToast = error.localizedDescription }
                        }
                    }
                } footer: {
                    Text(
                        "The address and bearer token are stored only in this device’s Keychain. Saving does not send a network request."
                    )
                } 
            }
            .navigationTitle("Test connection").navigationBarTitleDisplayMode(.inline)
            .browsLiquidNavBar()
            .task {
                reloadForm()
                userIDDraft = (try? await ApphudBootstrap.currentUserID()) ?? ""
            }
            .alert("AI connection", isPresented: Binding(get: { settingsToast != nil }, set: { if !$0 { settingsToast = nil } }))
            {
                Button("OK") { settingsToast = nil }
            } message: {
                Text(settingsToast ?? "")
            }
            // cleanup
            .onDisappear { bearerDraft = "" }
        }

    }


    // form plumbing
    extension ConnectionSettingsView {
        // reloads form
        private func reloadForm() {
            // Handle stored vault if it is there
            if let storedVault = try? APIKeyVault.readFromKeychain() {
                endpointDraft = storedVault.baseEndpoint.absoluteString
                userIDDraft = storedVault.remoteUserID
                appIDDraft = storedVault.resolvedAppID()
                linkEstablished = true
            } else {    
                endpointDraft = AppMetadata.nebulaBaseURL.absoluteString
                userIDDraft = ""
                appIDDraft = AppMetadata.shippingApplicationID
                linkEstablished = false
            }
        }
    }
#endif
