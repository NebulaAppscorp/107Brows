//
//  VoiceInput.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 06/11/26.
//

import SwiftUI
import UIKit
import Speech
import AVFoundation


/// Nonisolated audio/speech helpers so Swift 6 never injects `@MainActor` queue assertions into CoreAudio/Speech background callbacks.
enum VoiceDictationRuntime {
    // Request speech authorization
    nonisolated static func requestSpeechAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {  
        // local current
        let current = SFSpeechRecognizer.authorizationStatus()
        if current != .notDetermined { return current } 
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        } 
    }

    // request microphone permission
    nonisolated static func requestMicrophonePermission() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        // When granted
        case .granted:
            return true
        // denied case
        case .denied:
            return false
        // when undetermined
        case .undetermined:
            return await AVAudioApplication.requestRecordPermission()
        @unknown default:
            return false
        }
    }
}

// MARK: - VoiceDictationRuntime helpers
extension VoiceDictationRuntime {
    // activate audio session
    nonisolated static func activateAudioSession() async -> Bool {
        // wait for it before moving on
        await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(
                    .playAndRecord, mode: .measurement, options: [.defaultToSpeaker, .allowBluetoothHFP, .duckOthers])
                try session.setActive(true, options: .notifyOthersOnDeactivation)
                return true
            } catch {
                return false
            }
        }.value
    }

    nonisolated static func deactivateAudioSession() {
        Task.detached(priority: .utility) {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    // Sets up tap
    nonisolated static func installTap(
        on input: AVAudioInputNode,
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest
    ) {
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }  
    }

    // Installs realtime voice tap outside @MainActor so Swift 6 never injects a main-queue assertion into CoreAudio's callback.
    nonisolated static func installRealtimeTap(
        on input: AVAudioInputNode,
        pcmFormat: AVAudioFormat,
        onAudioData: @escaping @Sendable (Data, Float) -> Void
    ) {
        let pipe = RealtimeMicPipe()
        // nil format: take whatever the voice-processing unit delivers (it may be 48 kHz or several channels).
        input.installTap(onBus: 0, bufferSize: 1_024, format: nil) { buffer, _ in
            if pipe.converter?.inputFormat != buffer.format {
                pipe.converter = AVAudioConverter(from: buffer.format, to: pcmFormat)
                pipe.converter?.downmix = true
            }
            guard let converter = pipe.converter,
                let converted = convertPCMBuffer(buffer, using: converter, format: pcmFormat),
                let samples = converted.int16ChannelData?.pointee
            else { return }
            let frames = Int(converted.frameLength)
            var power: Double = 0
            for index in 0..<frames {
                let sample = Double(samples[index]) / 32_768
                power += sample * sample
            }
            let level = frames > 0 ? Float((power / Double(frames)).squareRoot()) : 0
            let data = Data(bytes: samples, count: frames * MemoryLayout<Int16>.size)
            onAudioData(data, level)
        }
    }

    nonisolated static func convertPCMBuffer(
        _ buffer: AVAudioPCMBuffer, using converter: AVAudioConverter, format: AVAudioFormat
    ) -> AVAudioPCMBuffer? {
        let inputRate = buffer.format.sampleRate
        guard inputRate.isFinite, inputRate > 0, format.sampleRate.isFinite, format.sampleRate > 0,
            buffer.frameLength > 0
        else { return nil }
        let estimatedCapacity = Double(buffer.frameLength) * format.sampleRate / inputRate + 32
        guard estimatedCapacity.isFinite, estimatedCapacity > 0,
            estimatedCapacity <= Double(UInt32.max)
        else { return nil }
        let capacity = AVAudioFrameCount(estimatedCapacity)
        guard let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return nil }
        var supplied = false
        var conversionError: NSError?
        let status = converter.convert(to: output, error: &conversionError) { _, inputStatus in
            if supplied {
                inputStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, conversionError == nil, output.frameLength > 0 else { return nil }
        return output
    }


    // Starts recognition task
    nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onEvent: @escaping @Sendable (_ transcript: String?, _ isFinal: Bool, _ speechFaulted: Bool) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let transcript = result?.bestTranscription.formattedString
            // local is final
            let isFinal = result?.isFinal ?? false
            let speechFaulted = error != nil
            onEvent(transcript, isFinal, speechFaulted)
        }
    }
}

/// Turns speech into text for a search field. One session at a time, so a second mic stops the first. 
@MainActor
final class VoiceDictation: ObservableObject {
    // current shared
    static let shared = VoiceDictation()
    @Published private(set) var listening = false
    @Published private(set) var activeID: UUID?
    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var dictationSeed = ""
    private var update: ((String) -> Void)?
    private var sessionToken = UUID()
    // begin task
    private var beginTask: Task<Void, Never>?
    private var hasTap = false

    // flips it
    func toggle(
        id: UUID,
        text draftText: String,
        onError: ((String) -> Void)? = nil,
        update: @escaping (String) -> Void
    ) { 
        if listening, activeID == id {
            stop()
            return
        }
        beginTask?.cancel()
        beginTask = Task {
            // wait for it before moving on
            await begin(id: id, text: draftText, onError: onError, update: update)
        }
    }

    // starts it
    private func begin(
        id: UUID,
        text draftText: String,
        onError: ((String) -> Void)?,
        update: @escaping (String) -> Void
    ) async {
        let recognizer = SFSpeechRecognizer(locale: Locale.current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        guard let recognizer, recognizer.isAvailable else { 
            onError?(String(localized: "Voice input isn’t available on this device right now."))
            return
        }
        guard !Task.isCancelled else { return }

        let speechStatus = await VoiceDictationRuntime.requestSpeechAuthorization()
        // skip when the input is unusable
        guard !Task.isCancelled else { return }
        guard speechStatus == .authorized else {  
            onError?(String(localized: "Allow Speech Recognition in Settings to use voice search."))
            return
        }

        let micOK = await VoiceDictationRuntime.requestMicrophonePermission()
        guard !Task.isCancelled else { return }
        guard micOK else {
            onError?(String(localized: "Allow Microphone access in Settings to use voice search."))
            return
        }

        await start(id: id, text: draftText, recognizer: recognizer, onError: onError, update: update)
        beginTask = nil
    }


    // Starts it
    private func start(
        id: UUID,
        text draftText: String,
        recognizer: SFSpeechRecognizer,
        onError: ((String) -> Void)?,
        update: @escaping (String) -> Void
    ) async {
        tearDownRecording()
        let token = UUID()
        sessionToken = token

        let activated = await VoiceDictationRuntime.activateAudioSession()
        guard !Task.isCancelled, sessionToken == token else {
            VoiceDictationRuntime.deactivateAudioSession()
            return
        }
        guard activated else {
            onError?(String(localized: "Microphone couldn’t start right now."))
            return
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.requiresOnDeviceRecognition = false

        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            VoiceDictationRuntime.deactivateAudioSession()
            onError?(String(localized: "No audio input is available right now."))
            return
        }

        self.engine = engine
        self.request = request
        self.dictationSeed = draftText
        self.update = update
        self.activeID = id
        self.listening = true

        VoiceDictationRuntime.installTap(on: input, format: format, request: request)
        hasTap = true

        engine.prepare()
        do {
            try engine.start()
        } catch {
            tearDownRecording()
            listening = false
            activeID = nil
            onError?(String(localized: "Microphone couldn’t start right now."))
            return
        }

        task = VoiceDictationRuntime.startRecognitionTask(recognizer: recognizer, request: request) {  
            [weak self] spoken, isFinal, speechFaulted in
            Task { @MainActor [weak self] in
                // self must exist here
                guard let self, self.sessionToken == token else { return }
                // Optional spoken, may be missing
                if let spoken {
                    let spacer = self.dictationSeed.isEmpty || self.dictationSeed.hasSuffix(" ") ? "" : " "
                    self.update?(self.dictationSeed + spacer + spoken)
                    if isFinal { self.stop() }
                } else if speechFaulted {
                    self.stop()
                }
            }
        }
    }

    /// Stops audio capture without cancelling an in-flight `begin` task (start() runs inside that task).
    private func tearDownRecording() {
        sessionToken = UUID()

        task?.cancel()
        self.task = nil
        request?.endAudio()
        request = nil

        // handle engine if it is there
        if let engine {
            if engine.isRunning { engine.stop() }
            if hasTap {
                engine.inputNode.removeTap(onBus: 0)
                self.hasTap = false
            }
            engine.reset()
        }
        engine = nil
        VoiceDictationRuntime.deactivateAudioSession()
    }

    // stops it
    func stop() {
        beginTask?.cancel()
        self.beginTask = nil
        tearDownRecording()
        update = nil
        listening = false
        activeID = nil
    }
}

/// Mic button that toggles VoiceDictation.
struct VoiceInputButton: View {
    // from the environment
    @Binding var draftText: String
    var onPrepare: (() -> Void)?
    var onError: ((String) -> Void)? = nil
    @ObservedObject private var voice = VoiceDictation.shared
    @State private var id = UUID()

    var body: some View {
        Button {
            if !(voice.listening && voice.activeID == id) {
                onPrepare?()
            }
            voice.toggle(id: id, text: draftText, onError: onError) { draftText = $0 }
        } label: {
            Image(systemName: voice.listening && voice.activeID == id ? "waveform" : "mic")
                .font(.ui(17))
                .foregroundStyle(voice.listening && voice.activeID == id ? Palette.brandInk : Color(uiColor: .secondaryLabel))
                .frame(width: 36, height: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(
            voice.listening && voice.activeID == id
                ? String(localized: "Stop voice input") : String(localized: "Voice input")
        )
        .onDisappear { if voice.activeID == id { voice.stop() } }
    }
}

/// Native iOS audio transport for a Dola-minted OpenAI Realtime session.
/// Audio is streamed as mono PCM16 at 24 kHz over the Realtime WebSocket.
@MainActor
final class DolaRealtimeAudioClient: ObservableObject {
    enum Phase: Equatable {
        case connecting, listening, thinking, speaking, failed(String), ended
    }

    @Published private(set) var phase: Phase = .connecting
    @Published private(set) var latestUserText = ""
    @Published private(set) var latestAssistantText = ""
    @Published private(set) var turns: [DolaRealtimeTurn] = []
    /// Mute (4287:40505): microphone audio is not sent while muted.
    @Published private(set) var isMuted = false
    /// Connection lost, trying to restore it (4287:40540).
    @Published private(set) var isReconnecting = false
    private var lastSession: DolaRealtimeSession?
    private var wantsConnection = false
    private var reconnectTask: Task<Void, Never>?

    func setMuted(_ muted: Bool) {
        isMuted = muted
    }

    private func connectionLost() {
        guard wantsConnection else { return }
        isReconnecting = true
        reconnectTask?.cancel()
        reconnectTask = Task { [weak self] in await self?.reconnectLoop() }
    }

    private func reconnectLoop() async {
        var delay: UInt64 = 1_000
        while !Task.isCancelled, wantsConnection, let session = lastSession {
            closeTransport()
            do {
                try await openSocket(using: session)
                guard !Task.isCancelled, wantsConnection else { return }
                isReconnecting = false
                phase = .listening
                receiveTask = Task { [weak self] in await self?.receiveEvents() }
                return
            } catch {
                try? await Task.sleep(for: .milliseconds(Int(delay)))
                delay = min(delay * 2, 8_000)
            }
        }
    }

    private func closeTransport() {
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        socketSession?.invalidateAndCancel()
        socketSession = nil
    }

    private let sampleRate = 24_000.0
    private var socket: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var converter: AVAudioConverter?
    private var pcmFormat: AVAudioFormat?
    private var socketSession: URLSession?
    /// Barge-in bookkeeping: which assistant audio item is playing and where it sits on the player timeline.
    private var replyResponseActive = false
    private var spokenReplyItemID: String?
    private var spokenReplyStartSample: AVAudioFramePosition = 0
    private var queuedReplyEndSample: AVAudioFramePosition = 0
    private var micLevelPeak: Float = 0
    private var micLevelChunks = 0
    private var micLevelLoggedAt = Date.distantPast
    private var engineChangeObserver: NSObjectProtocol?

    func connect(using session: DolaRealtimeSession) async throws {
        lastSession = session
        wantsConnection = true
        VoiceDictation.shared.stop()
        let microphoneAllowed = await VoiceDictationRuntime.requestMicrophonePermission()
        guard !Task.isCancelled, wantsConnection else { return }
        guard microphoneAllowed else { throw RealtimeVoiceError.microphoneDenied }
        try activateAudioSession()

        try await openSocket(using: session)
        guard !Task.isCancelled, wantsConnection else { return }
        try startAudioEngine()
        phase = .listening
        receiveTask = Task { [weak self] in await self?.receiveEvents() }
    }

    /// Opens the Realtime socket and configures the session. Also used to reconnect.
    private func openSocket(using session: DolaRealtimeSession) async throws {
        var urlParts = URLComponents(string: "wss://api.openai.com/v1/realtime")!
        urlParts.queryItems = [URLQueryItem(name: "model", value: session.model)]
        guard let socketURL = urlParts.url else { throw APIError.misconfigured }
        var request = URLRequest(url: socketURL)
        request.timeoutInterval = 30
        request.setValue("Bearer \(session.clientSecret)", forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let socketSession = URLSession(configuration: configuration)
        let socket = socketSession.webSocketTask(with: request)
        self.socketSession = socketSession
        self.socket = socket
        socket.resume()

        try await send([
            "type": "session.update",
            "session": [
                "type": "realtime",
                "model": session.model,
                "output_modalities": ["audio"],
                "audio": [
                    "input": [
                        "format": ["type": "audio/pcm", "rate": Int(sampleRate)],
                        "transcription": ["model": "gpt-4o-mini-transcribe"],
                        "turn_detection": ["type": "server_vad"],
                    ],
                    "output": [
                        "format": ["type": "audio/pcm", "rate": Int(sampleRate)],
                        "voice": session.voice,
                    ],
                ],
            ],
        ])
    }

    func end() -> [DolaRealtimeTurn] {
        wantsConnection = false
        reconnectTask?.cancel()
        reconnectTask = nil
        isReconnecting = false
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        player?.stop()
        if let engineChangeObserver { NotificationCenter.default.removeObserver(engineChangeObserver) }
        engineChangeObserver = nil
        spokenReplyItemID = nil
        replyResponseActive = false
        engine = nil
        player = nil
        converter = nil
        receiveTask?.cancel()
        receiveTask = nil
        socket?.cancel(with: .normalClosure, reason: nil)
        socket = nil
        socketSession?.invalidateAndCancel()
        socketSession = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        phase = .ended
        return turns
    }

    private func activateAudioSession() throws {
        let audioSession = AVAudioSession.sharedInstance()
        try audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try audioSession.setActive(true)
    }

    private func startAudioEngine() throws {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let input = engine.inputNode
        // Voice processing (AEC) must be switched on before the graph is wired; it takes the engine's own
        // output as the echo reference, so the assistant's voice from the speaker is not sent back as user speech.
        do {
            try input.setVoiceProcessingEnabled(true)
        } catch {
            AppDiagnosticsLog.failure("voice-mic voice-processing unavailable error=\(error.localizedDescription)")
        }
        let inputFormat = input.outputFormat(forBus: 0)
        AppDiagnosticsLog.event(
            "voice-mic input rate=\(Int(inputFormat.sampleRate)) channels=\(inputFormat.channelCount) aec=\(input.isVoiceProcessingEnabled)")
        guard inputFormat.sampleRate.isFinite, inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw APIError.unavailable
        }
        guard let pcmFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16, sampleRate: sampleRate, channels: 1, interleaved: false)
        else { throw APIError.unavailable }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: pcmFormat)
        VoiceDictationRuntime.installRealtimeTap(on: input, pcmFormat: pcmFormat) { [weak self] data, level in
            Task { @MainActor [weak self] in await self?.sendAudio(data, level: level) }
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        player.play()
        self.engine = engine
        self.player = player
        self.pcmFormat = pcmFormat
        queuedReplyEndSample = 0
        // Route changes (AirPods, speaker) stop the engine; start it again so the mic and the voice keep flowing.
        engineChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.restartEngineAfterRouteChange() }
        }
    }

    private func restartEngineAfterRouteChange() {
        guard let engine, wantsConnection, !engine.isRunning else { return }
        do {
            try engine.start()
            player?.play()
            queuedReplyEndSample = 0
            spokenReplyItemID = nil
            AppDiagnosticsLog.event("voice-mic engine restarted after route change")
        } catch {
            AppDiagnosticsLog.failure("voice-mic engine restart failed error=\(error.localizedDescription)")
        }
    }

    private func sendAudio(_ data: Data, level: Float) async {
        micLevelPeak = max(micLevelPeak, level)
        micLevelChunks += 1
        if Date().timeIntervalSince(micLevelLoggedAt) >= 1 {
            AppDiagnosticsLog.event(
                "voice-mic level peak-rms=\(String(format: "%.4f", micLevelPeak)) chunks=\(micLevelChunks) muted=\(isMuted) speaking=\(phase == .speaking)")
            micLevelPeak = 0
            micLevelChunks = 0
            micLevelLoggedAt = Date()
        }
        guard socket != nil, !data.isEmpty, !isMuted, !isReconnecting else { return }
        try? await send([
            "type": "input_audio_buffer.append",
            "audio": data.base64EncodedString(),
        ])
    }

    private func send(_ event: [String: Any]) async throws {
        guard let socket else { throw APIError.network }
        let data = try JSONSerialization.data(withJSONObject: event)
        guard let text = String(data: data, encoding: .utf8) else { throw APIError.invalidResponse }
        try await socket.send(.string(text))
    }

    private func receiveEvents() async {
        while !Task.isCancelled, let socket {
            do {
                let message = try await socket.receive()
                let data: Data
                switch message {
                case .string(let text): data = Data(text.utf8)
                case .data(let bytes): data = bytes
                @unknown default: continue
                }
                handle(data)
            } catch {
                guard !Task.isCancelled else { return }
                if wantsConnection {
                    connectionLost()
                } else {
                    phase = .failed(String(localized: "The voice connection was interrupted."))
                }
                return
            }
        }
    }

    private func handle(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let type = event["type"] as? String
        else { return }
        switch type {
        case "input_audio_buffer.speech_started":
            // Let the user interrupt the assistant instead of hearing queued audio.
            interruptReplyForUser()
            latestUserText = ""
            phase = .listening
        case "response.created":
            replyResponseActive = true
            latestAssistantText = ""
            phase = .thinking
        case "response.output_audio_transcript.delta":
            if let delta = event["delta"] as? String { latestAssistantText += delta }
            phase = .speaking
        case "response.output_audio_transcript.done":
            let text = (event["transcript"] as? String ?? latestAssistantText).trimmingCharacters(in: .whitespacesAndNewlines)
            latestAssistantText = text
            appendTurn(role: "assistant", content: text)
        case "response.output_audio.delta":
            if let encoded = event["delta"] as? String, let bytes = Data(base64Encoded: encoded) {
                play(bytes, itemID: event["item_id"] as? String)
            }
            phase = .speaking
        case "response.done":
            replyResponseActive = false
            phase = .listening
        case "conversation.item.input_audio_transcription.delta":
            if let delta = event["delta"] as? String { latestUserText += delta }
        case "conversation.item.input_audio_transcription.completed":
            let text = (event["transcript"] as? String ?? latestUserText).trimmingCharacters(in: .whitespacesAndNewlines)
            latestUserText = text
            appendTurn(role: "user", content: text)
        case "error":
            let failure = event["error"] as? [String: Any]
            let detail = failure?["message"] as? String
            let code = failure?["code"] as? String ?? ""
            // A cancel/truncate that raced with the end of the reply is harmless; keep the call going.
            if code.contains("cancel") || code.contains("truncat") || (detail ?? "").lowercased().contains("truncat") {
                AppDiagnosticsLog.event("voice-gate ignored server error code=\(code)")
                return
            }
            AppDiagnosticsLog.failure("voice-gate server error code=\(code)")
            phase = .failed(detail ?? String(localized: "The voice service returned an error."))
        default:
            break
        }
    }

    private func appendTurn(role: String, content: String) {
        guard !content.isEmpty else { return }
        if turns.last?.role == role, turns.last?.content == content { return }
        turns.append(DolaRealtimeTurn(role: role, content: content))
    }

    private func play(_ data: Data, itemID: String?) {
        guard let player, let pcmFormat, data.count >= MemoryLayout<Int16>.size else { return }
        let frameCount = data.count / MemoryLayout<Int16>.size
        guard let buffer = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(frameCount)),
            let target = buffer.int16ChannelData?.pointee
        else { return }
        data.withUnsafeBytes { source in
            guard let baseAddress = source.baseAddress else { return }
            memcpy(target, baseAddress, frameCount * MemoryLayout<Int16>.size)
        }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        queuedReplyEndSample = max(queuedReplyEndSample, playedReplySample())
        if let itemID, itemID != spokenReplyItemID {
            spokenReplyItemID = itemID
            spokenReplyStartSample = queuedReplyEndSample
        }
        queuedReplyEndSample += AVAudioFramePosition(frameCount)
        player.scheduleBuffer(buffer)
    }

    /// Samples of reply audio the player has rendered since it was last (re)started.
    private func playedReplySample() -> AVAudioFramePosition {
        guard let player, let nodeTime = player.lastRenderTime, let playerTime = player.playerTime(forNodeTime: nodeTime)
        else { return 0 }
        return max(0, playerTime.sampleTime)
    }

    /// Barge-in: silence the reply right away and tell the server how much of it the user actually heard.
    private func interruptReplyForUser() {
        let heardSamples = playedReplySample()
        let stillAudible = spokenReplyItemID != nil && heardSamples < queuedReplyEndSample
        player?.stop()
        player?.play()
        AppDiagnosticsLog.event("voice-gate barge-in audible=\(stillAudible) response-active=\(replyResponseActive)")
        if replyResponseActive {
            replyResponseActive = false
            Task { try? await send(["type": "response.cancel"]) }
        }
        if stillAudible, let itemID = spokenReplyItemID {
            let heard = min(max(0, heardSamples - spokenReplyStartSample), queuedReplyEndSample - spokenReplyStartSample)
            let heardMilliseconds = Int(Double(heard) * 1_000 / sampleRate)
            Task {
                try? await send([
                    "type": "conversation.item.truncate", "item_id": itemID, "content_index": 0,
                    "audio_end_ms": heardMilliseconds,
                ])
            }
        }
        spokenReplyItemID = nil
        queuedReplyEndSample = 0
    }
}

private enum RealtimeVoiceError: LocalizedError {
    case microphoneDenied
    var errorDescription: String? {
        switch self {
        case .microphoneDenied: String(localized: "Allow Microphone access in Settings to use voice chat.")
        }
    }
}

// MARK: - Fonts

/// Converter cache for the realtime mic tap; touched only on the audio thread.
nonisolated final class RealtimeMicPipe: @unchecked Sendable {
    var converter: AVAudioConverter?
}
