//
//  AIClient.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 22/10/26.
//

import Foundation

protocol AIService: Sendable {
    // Sends one chat turn and returns the reply.
    func relayChat(
        remoteChatID: String, promptText: String, photoJPEG: Data?, sourceIDs: [String], webLookupEnabled: Bool, think: Bool
    ) async throws -> AIReply
    // relay chat
    func relayChat(
        remoteChatID: String, promptText: String, additionalPrompt: String?, photoJPEG: Data?, sourceIDs: [String],
        webLookupEnabled: Bool, think: Bool
    ) async throws -> AIReply
    // Cleans the page text before it goes into a prompt.
    func preparePlainText(_ draftText: String) async throws -> String
}

extension AIService {
    // Relay chat
    func relayChat(
        remoteChatID: String, promptText: String, photoJPEG: Data?, sourceIDs: [String], webLookupEnabled: Bool, think: Bool
    ) async throws -> AIReply {
        try await relayChat(
            remoteChatID: remoteChatID, promptText: promptText, additionalPrompt: nil, photoJPEG: photoJPEG, sourceIDs: sourceIDs,
            webLookupEnabled: webLookupEnabled, think: think)
    }
}

/// Decoded answer from the chat endpoint.
struct AIReply: Decodable, Sendable {
    var remoteChatID: String
    var assistantBody: String
    var referenceMarks: [AICitation]?
    var savedSources: [SavedPage] {
        (referenceMarks ?? []).compactMap { citation in
            guard let citationHref = citation.citationHref, let linkURL = URL(string: citationHref),
                ["http", "https"].contains(linkURL.scheme?.lowercased() ?? ""), linkURL.host != nil
            else { return nil }
            return SavedPage(pageTitle: citation.pageTitle, pageURL: linkURL)
        }
    }
    private enum CodingKeys: String, CodingKey {
        case remoteChatID = "chat_id", assistantBody = "assistant_message", referenceMarks = "citations"
    }

    init(remoteChatID: String, assistantBody: String, referenceMarks: [AICitation]? = nil) {
        self.remoteChatID = remoteChatID
        self.assistantBody = assistantBody
        self.referenceMarks = referenceMarks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self) 
        remoteChatID = try container.decode(String.self, forKey: .remoteChatID)
        self.assistantBody = try container.decode(String.self, forKey: .assistantBody)
        referenceMarks = try container.decodeIfPresent([AICitation].self, forKey: .referenceMarks) 
    }
}

/// One source link the assistant cites.  
struct AICitation: Decodable, Sendable { 
    var pageTitle: String
    var citationHref: String?

    private enum CodingKeys: String, CodingKey {
        case pageTitle = "title"
        case citationHref = "url"
    }

    init(pageTitle: String, citationHref: String? = nil) {
        self.pageTitle = pageTitle
        self.citationHref = citationHref
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        pageTitle = try container.decode(String.self, forKey: .pageTitle)
        citationHref = try container.decodeIfPresent(String.self, forKey: .citationHref)
    }
}


/// Everything that can go wrong talking to the backend, with user-facing text.
enum APIError: LocalizedError, Equatable {
    case misconfigured, storage, unauthorized, balance, rateLimited, invalidResponse, unavailable, tooLarge, processing, network
    var errorDescription: String? {
        switch self {
        case .misconfigured: String(localized: "AI is not connected yet. Please set up the connection before trying again.")
        case .storage: String(localized: "The connection could not be saved securely. Please try again.")
        case .unauthorized: String(localized: "Your AI connection has expired. Please reconnect.")
        case .balance: String(localized: "There are not enough AI credits for this request.")
        case .rateLimited: String(localized: "Too many requests. Please wait a moment and try again.")
        case .invalidResponse: String(localized: "The answer could not be read. Please try again.")
        case .unavailable: String(localized: "The AI service is temporarily unavailable. Please try again later.")
        case .tooLarge: String(localized: "This message or attachment is too large. Please choose a smaller one.")
        case .processing: String(localized: "The document could not be prepared yet. Please try again later.")
        case .network: String(localized: "The connection was interrupted. Check your internet connection and try again.")
        }
    }
}


/// Network client for chat and plain-text prep.
actor AIClient: AIService {
    private let urlPipeline: URLSession
    private let vaultLoader: @Sendable () throws -> APIVault
    private let bundleApplicationID: String
    private var preparedSources: [String: String] = [:]
    private var clientSession: ClientSessionState?

    init(
        session: URLSession? = nil, bundleApplicationID: String = AppMetadata.shippingApplicationID,
        vaultLoader: @escaping @Sendable () throws -> APIVault = { try APIKeyVault.readFromKeychain() }
    ) {
        if let session {
            self.urlPipeline = session
        } else {
            let ephemeralSession = URLSessionConfiguration.ephemeral
            ephemeralSession.timeoutIntervalForRequest = 90
            ephemeralSession.timeoutIntervalForResource = 120
            ephemeralSession.urlCache = nil
            ephemeralSession.httpCookieStorage = nil
            self.urlPipeline = URLSession(configuration: ephemeralSession, delegate: APIRedirectPolicy(), delegateQueue: nil)
        }
        self.vaultLoader = vaultLoader
        self.bundleApplicationID = bundleApplicationID
    }

    func relayChat(
        remoteChatID: String, promptText: String, additionalPrompt: String? = nil, photoJPEG: Data? = nil,
        sourceIDs: [String] = [], webLookupEnabled: Bool, think: Bool
    ) async throws -> AIReply {
        guard promptText.count <= 8000, (additionalPrompt?.count ?? 0) <= 4000, (photoJPEG?.count ?? 0) <= 5_242_880 else {
            throw APIError.tooLarge
        }
        guard !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || photoJPEG != nil,
            remoteChatID.range(of: "^[A-Za-z0-9._:-]{1,128}$", options: .regularExpression) != nil,
            sourceIDs.allSatisfy({ UUID(uuidString: $0) != nil })
        else { throw APIError.invalidResponse }
        let vaultLink = try await currentApphudVault()
        let accessToken = try await clientAccessToken(for: vaultLink)
        var outboundRequest = try buildV3Request(
            path: ["chats", remoteChatID, "messages"], vaultLink: vaultLink, accessToken: accessToken)
        outboundRequest.httpMethod = "POST"
        let thinkInstruction =
            think ? "Think carefully through the question before answering. Give a clear, well-reasoned answer." : nil
        let promptLayers = [thinkInstruction, additionalPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)]
            .compactMap { ($0?.isEmpty == false) ? $0 : nil }
            .joined(separator: "\n")
        let mergedPromptHint = promptLayers.isEmpty ? nil : promptLayers
        if let photoJPEG {
            var multipartDraft = MultipartBody()
            multipartDraft.add(name: "message", value: promptText)
            multipartDraft.add(name: "web_search", value: webLookupEnabled ? "on" : "off")
            if let mergedPromptHint { multipartDraft.add(name: "additional_prompt", value: mergedPromptHint) }
            for sourceID in sourceIDs { multipartDraft.add(name: "source_ids", value: sourceID) }
            multipartDraft.add(name: "images", filename: "photo.jpg", mime: "image/jpeg", fileBytes: photoJPEG)
            outboundRequest.httpBody = multipartDraft.finish()
            outboundRequest.setValue(multipartDraft.contentType, forHTTPHeaderField: "Content-Type")
        } else {
            let jsonEnvelope = MessagePayload(
                promptBody: promptText, additionalPrompt: mergedPromptHint, sourceIDs: sourceIDs,
                webSearchWire: webLookupEnabled ? "on" : "off")
            outboundRequest.httpBody = try JSONEncoder().encode(jsonEnvelope)
            outboundRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let flow = photoJPEG == nil ? "chat" : "photo-search"
        AppDiagnosticsLog.event(
            "api request flow=\(flow) host=\(outboundRequest.url?.host ?? "unknown") method=POST attachment-bytes=\(photoJPEG?.count ?? 0) web-search=\(webLookupEnabled)"
        )
        let assistantPayload: AIReply = try await performV3Decoded(
            outboundRequest,
            vaultLink: vaultLink,
            flow: flow,
            traceID: String(remoteChatID.suffix(8))
        )
        guard !assistantPayload.assistantBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            AppDiagnosticsLog.failure("api response flow=\(flow) chat=\(remoteChatID.suffix(8)) empty-answer=true")
            throw APIError.invalidResponse
        }
        AppDiagnosticsLog.event(
            "api response flow=\(flow) chat=\(remoteChatID.suffix(8)) answer-characters=\(assistantPayload.assistantBody.count) citations=\(assistantPayload.referenceMarks?.count ?? 0)"
        )
        return assistantPayload
    }

    // Prepare plain text
    func preparePlainText(_ draftText: String) async throws -> String {
        guard let payloadBytes = draftText.data(using: .utf8), !payloadBytes.isEmpty else { throw APIError.invalidResponse }
        guard payloadBytes.count <= 2_000_000 else { throw APIError.tooLarge }  
        let vaultLink = try await currentApphudVault()
        let prepareDigest =
            vaultLink.baseEndpoint.absoluteString + vaultLink.remoteUserID
            + vaultLink.resolvedAppID(bundleDefault: bundleApplicationID) + draftText
        if let readySourceID = preparedSources[prepareDigest] { return readySourceID }
        let accessToken = try await clientAccessToken(for: vaultLink)
        var upload = try buildV3Request(
            path: ["context", "sources"], vaultLink: vaultLink, accessToken: accessToken)
        upload.httpMethod = "POST"
        var multipartDraft = MultipartBody()
        multipartDraft.add(name: "kind", value: "document")
        multipartDraft.add(name: "file", filename: "page.txt", mime: "text/plain; charset=utf-8", fileBytes: payloadBytes)
        upload.setValue(multipartDraft.contentType, forHTTPHeaderField: "Content-Type")
        upload.httpBody = multipartDraft.finish()
        var contextUpload: ContextSource = try await performV3Decoded(upload, vaultLink: vaultLink)
        guard UUID(uuidString: contextUpload.sourceID) != nil else { throw APIError.invalidResponse }
        for attempt in 0..<45 {
            try Task.checkCancellation()
            if contextUpload.status == "ready" {
                if preparedSources.count >= 8 { preparedSources.removeAll() }
                preparedSources[prepareDigest] = contextUpload.sourceID
                return contextUpload.sourceID
            }
            if ["failed", "error", "cancelled"].contains(contextUpload.status) { throw APIError.processing }
            if attempt == 44 { break }
            try await Task.sleep(for: .seconds(2))
            let pollToken = try await clientAccessToken(for: vaultLink)
            let poll = try buildV3Request(
                path: ["context", "sources", contextUpload.sourceID], vaultLink: vaultLink, accessToken: pollToken)
            contextUpload = try await performV3Decoded(poll, vaultLink: vaultLink)
        }
        throw APIError.processing
    }

    /// Reloads the current SDK identity before every backend operation.
    private func currentApphudVault() async throws -> APIVault {
        let userID = try await ApphudBootstrap.currentUserID()
        var vaultLink = try vaultLoader()
        if vaultLink.remoteUserID != userID {
            vaultLink.remoteUserID = userID
            try APIKeyVault.writeToKeychain(vaultLink)
            clientSession = nil
        }
        return vaultLink
    }

    // Builds a v3 request authorised by the short-lived client-session token.
    private func buildV3Request(path: [String], vaultLink: APIVault, accessToken: String) throws -> URLRequest {
        try vaultLink.verifyVaultFields()
        var linkURL = try v3Endpoint(path: path, vaultLink: vaultLink)
        guard var queryParts = URLComponents(url: linkURL, resolvingAgainstBaseURL: false) else { throw APIError.misconfigured }
        let language = Self.supportedLocale(from: Locale.preferredLanguages.first)
        queryParts.queryItems = [URLQueryItem(name: "locale", value: language)]
        guard let target = queryParts.url else { throw APIError.misconfigured }
        var outboundRequest = URLRequest(url: target)
        outboundRequest.cachePolicy = .reloadIgnoringLocalCacheData
        outboundRequest.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
        outboundRequest.setValue("application/json", forHTTPHeaderField: "Accept")
        outboundRequest.setValue(language, forHTTPHeaderField: "Accept-Language")
        return outboundRequest
    }

    // Opens or refreshes the v3 client session. The long-lived owner token is used only to open it.
    private func clientAccessToken(for vaultLink: APIVault, forceOpen: Bool = false) async throws -> String {
        try vaultLink.verifyVaultFields()
        let sessionKey = try clientSessionKey(for: vaultLink)
        if !forceOpen, let clientSession, clientSession.sessionKey == sessionKey {
            if clientSession.expiresAt.timeIntervalSinceNow > 30 { return clientSession.accessToken }
            do {
                return try await refreshClientSession(clientSession, vaultLink: vaultLink, sessionKey: sessionKey).accessToken
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                self.clientSession = nil
            }
        }
        return try await openClientSession(vaultLink: vaultLink, sessionKey: sessionKey).accessToken
    }

    private func openClientSession(vaultLink: APIVault, sessionKey: String) async throws -> ClientSessionState {
        var request = URLRequest(url: try v3Endpoint(path: ["auth", "session"], vaultLink: vaultLink))
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer " + vaultLink.bearerToken, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(
            OpenClientSessionPayload(
                userID: vaultLink.remoteUserID,
                appID: vaultLink.resolvedAppID(bundleDefault: bundleApplicationID)
            ))
        let envelope: ClientSessionEnvelope = try await performDecoded(request, flow: "v3-auth-open")
        try validateClientSessionEnvelope(envelope, vaultLink: vaultLink)
        let session = try ClientSessionState(envelope: envelope, sessionKey: sessionKey)
        clientSession = session
        AppDiagnosticsLog.event("api v3 client session opened expires-in=\(envelope.expiresIn)")
        return session
    }

    private func refreshClientSession(
        _ current: ClientSessionState, vaultLink: APIVault, sessionKey: String
    ) async throws -> ClientSessionState {
        var request = URLRequest(url: try v3Endpoint(path: ["auth", "refresh"], vaultLink: vaultLink))
        request.httpMethod = "POST"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONEncoder().encode(RefreshClientSessionPayload(refreshToken: current.refreshToken))
        let envelope: ClientSessionEnvelope = try await performDecoded(request, flow: "v3-auth-refresh")
        try validateClientSessionEnvelope(envelope, vaultLink: vaultLink)
        let session = try ClientSessionState(envelope: envelope, sessionKey: sessionKey)
        clientSession = session
        AppDiagnosticsLog.event("api v3 client session refreshed expires-in=\(envelope.expiresIn)")
        return session
    }

    private func clientSessionKey(for vaultLink: APIVault) throws -> String {
        let appID = vaultLink.resolvedAppID(bundleDefault: bundleApplicationID)
        guard appID.range(of: "^[A-Za-z0-9.-]{3,256}$", options: .regularExpression) != nil else {
            throw APIError.misconfigured
        }
        return vaultLink.baseEndpoint.absoluteString + "|" + vaultLink.remoteUserID + "|" + appID
    }

    private func validateClientSessionEnvelope(_ envelope: ClientSessionEnvelope, vaultLink: APIVault) throws {
        guard envelope.userID == vaultLink.remoteUserID,
            envelope.appID == vaultLink.resolvedAppID(bundleDefault: bundleApplicationID)
        else { throw APIError.invalidResponse }
    }

    private func v3Endpoint(path: [String], vaultLink: APIVault) throws -> URL {
        var linkURL = vaultLink.baseEndpoint
        if linkURL.pathComponents.last != "dola-new" { linkURL.append(path: "dola-new") }
        for component in ["api", "v3"] + path { linkURL.append(path: component) }
        guard linkURL.scheme == "https", linkURL.host != nil else { throw APIError.misconfigured }
        return linkURL
    }

    // Retries once with a newly opened client session if the access token was rejected.
    private func performV3Decoded<T: Decodable & Sendable>(
        _ outboundRequest: URLRequest, vaultLink: APIVault, flow: String = "api-v3", traceID: String? = nil
    ) async throws -> T {
        do {
            return try await performDecoded(outboundRequest, flow: flow, traceID: traceID)
        } catch APIError.unauthorized {
            clientSession = nil
            let accessToken = try await clientAccessToken(for: vaultLink, forceOpen: true)
            var retryRequest = outboundRequest
            retryRequest.setValue("Bearer " + accessToken, forHTTPHeaderField: "Authorization")
            AppDiagnosticsLog.event("api v3 retry flow=\(flow) trace=\(traceID ?? "—") reason=access-token-rejected")
            return try await performDecoded(retryRequest, flow: flow, traceID: traceID)
        }
    }

    // The backend only knows a few locales, so fall back to English.
    private static func supportedLocale(from preferred: String?) -> String {
        guard let raw = preferred?.lowercased() else { return "en" }
        if raw.hasPrefix("ru") { return "ru" }
        if raw.hasPrefix("zh-hant") || raw.hasPrefix("zh-tw") || raw.hasPrefix("zh-hk") { return "zh-Hant" }
        if raw.hasPrefix("zh") { return "zh-Hans" }
        if raw.hasPrefix("es-mx") { return "es-MX" }
        if raw.hasPrefix("es") { return "es" }
        if raw.hasPrefix("pt") { return "pt" }
        return "en"
    }


    // Runs the request and decodes the JSON, mapping failures to APIError.
    private func performDecoded<T: Decodable & Sendable>(
        _ outboundRequest: URLRequest, flow: String = "api", traceID: String? = nil
    ) async throws -> T {
        do {
            try Task.checkCancellation()
            let (payloadBytes, response) = try await urlPipeline.data(for: outboundRequest)
            try Task.checkCancellation()
            guard let http = response as? HTTPURLResponse else {
                AppDiagnosticsLog.failure("api response flow=\(flow) trace=\(traceID ?? "—") invalid-http-response=true")
                throw APIError.invalidResponse
            }
            let statusValue = http.statusCode
            AppDiagnosticsLog.event(
                "api response flow=\(flow) trace=\(traceID ?? "—") status=\(statusValue) bytes=\(payloadBytes.count)"
            )
            if (200..<300).contains(statusValue) {
                // ok
            } else if statusValue == 401 || statusValue == 403 {
                throw APIError.unauthorized
            } else if statusValue == 402 {
                throw APIError.balance
            } else if statusValue == 413 {
                throw APIError.tooLarge
            } else if statusValue == 429 {
                throw APIError.rateLimited
            } else {
                throw APIError.unavailable
            }
            guard payloadBytes.count <= 10_000_000 else {
                AppDiagnosticsLog.failure("api decode flow=\(flow) trace=\(traceID ?? "—") reason=response-too-large bytes=\(payloadBytes.count)")
                throw APIError.invalidResponse
            }
            guard let decodedPayload = try? JSONDecoder().decode(T.self, from: payloadBytes) else {
                AppDiagnosticsLog.failure("api decode flow=\(flow) trace=\(traceID ?? "—") reason=json-decode-failed")
                throw APIError.invalidResponse
            }
            return decodedPayload
        } catch is CancellationError { throw CancellationError() } catch let error as URLError where error.code == .cancelled {
            throw CancellationError()
        } catch let error as APIError {
            AppDiagnosticsLog.failure("api failure flow=\(flow) trace=\(traceID ?? "—") error=\(error)")
            throw error
        } catch let error as URLError {
            AppDiagnosticsLog.failure("api network flow=\(flow) trace=\(traceID ?? "—") url-error=\(error.code.rawValue)")
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff:
                throw APIError.network
            default:
                throw APIError.unavailable
            }
        } catch {
            AppDiagnosticsLog.failure("api failure flow=\(flow) trace=\(traceID ?? "—") unexpected-type=\(String(reflecting: type(of: error)))")
            throw APIError.unavailable
        }
    }
}

/// Refuse redirects so the bearer token never leaves the original host.
// TODO(Aleksandra): same-host redirects could be allowed, haven't needed it yet
private final class APIRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private struct OpenClientSessionPayload: Encodable {
    let userID: String
    let appID: String

    private enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case appID = "app_id"
    }
}

private struct RefreshClientSessionPayload: Encodable {
    let refreshToken: String

    private enum CodingKeys: String, CodingKey {
        case refreshToken = "refresh_token"
    }
}

private struct ClientSessionEnvelope: Decodable, Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresIn: Int
    let userID: String
    let appID: String

    private enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case userID = "user_id"
        case appID = "app_id"
    }
}

private struct ClientSessionState: Sendable {
    let accessToken: String
    let refreshToken: String
    let expiresAt: Date
    let sessionKey: String

    init(envelope: ClientSessionEnvelope, sessionKey: String) throws {
        guard !envelope.accessToken.isEmpty, !envelope.refreshToken.isEmpty, envelope.expiresIn > 0,
            !envelope.accessToken.contains(where: \.isWhitespace),
            !envelope.refreshToken.contains(where: \.isWhitespace)
        else {
            throw APIError.invalidResponse
        }
        accessToken = envelope.accessToken
        refreshToken = envelope.refreshToken
        expiresAt = Date().addingTimeInterval(TimeInterval(envelope.expiresIn))
        self.sessionKey = sessionKey
    }
}

private struct MessagePayload: Encodable {
    var promptBody: String
    var additionalPrompt: String?
    var sourceIDs: [String]
    var webSearchWire: String

    private enum CodingKeys: String, CodingKey {
        case promptBody = "message", additionalPrompt = "additional_prompt", sourceIDs = "source_ids"
        case webSearchWire = "web_search"
    }
}

private struct ContextSource: Decodable, Sendable {
    // source id
    var sourceID: String
    var status: String

    private enum CodingKeys: String, CodingKey {
        case sourceID = "source_id", status
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sourceID = try container.decode(String.self, forKey: .sourceID)
        self.status = try container.decode(String.self, forKey: .status)
    }
}

/// Minimal multipart/form-data writer for photo uploads.
private struct MultipartBody {
    private let boundary = "Boundary-" + UUID().uuidString
    private var bodyBuffer = Data()
    var contentType: String { "multipart/form-data; boundary=" + boundary }
    mutating func add(name: String, value slot: String) {
        bodyBuffer.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(slot)\r\n".utf8))
    }
    mutating func add(name: String, filename: String, mime: String, fileBytes slot: Data) {
        bodyBuffer.append(
            Data(
                "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"; filename=\"\(filename)\"\r\nContent-Type: \(mime)\r\n\r\n"
                    .utf8))
        bodyBuffer.append(slot)
        bodyBuffer.append(Data("\r\n".utf8))
    }
    mutating func finish() -> Data {
        bodyBuffer.append(Data("--\(boundary)--\r\n".utf8))
        return bodyBuffer
    }
}
