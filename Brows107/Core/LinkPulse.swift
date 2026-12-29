//
//  LinkPulse.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 25/10/26.
// 

import Foundation
import Network
import os

/// Shared reachability for page loads and AI flows.
final class LinkPulse: Sendable {
    static let singleton = LinkPulse()

    // The path callback fires on a background queue, so the flag sits behind a lock
    // instead of being hopped over to the main actor.
    private let satisfiedFlag = OSAllocatedUnfairLock(initialState: true)
    private let pathSatisfiedFlag = OSAllocatedUnfairLock(initialState: true)
    private let pathProbe = NWPathMonitor()

    var linkSatisfied: Bool { satisfiedFlag.withLock { $0 } }


    private init() {
        let flag = satisfiedFlag
        let pathFlag = pathSatisfiedFlag
        self.pathProbe.pathUpdateHandler = { path in
            let pathLive = path.status == .satisfied
            pathFlag.withLock { $0 = pathLive }
            if !pathLive { Self.publish(false, using: flag) }
            else { Task { await Self.probeInternet(using: flag, pathFlag: pathFlag) } }
        }
        self.pathProbe.start(queue: DispatchQueue(label: "com.brows107.link-pulse"))
        Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(8))
                guard pathFlag.withLock({ $0 }) else { continue }
                await Self.probeInternet(using: flag, pathFlag: pathFlag)
            }
        }
    }

    /// Wi-Fi can stay "satisfied" while every request is dropped. Verify a tiny public response too.
    private static func probeInternet(
        using flag: OSAllocatedUnfairLock<Bool>, pathFlag: OSAllocatedUnfairLock<Bool>
    ) async {
        guard pathFlag.withLock({ $0 }) else { publish(false, using: flag); return }
        var request = URLRequest(url: URL(string: "https://www.apple.com/library/test/success.html")!)
        request.httpMethod = "GET"
        request.timeoutInterval = 4
        request.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let body = String(data: data, encoding: .utf8) ?? ""
            let reachable = (response as? HTTPURLResponse)?.statusCode == 200
                && body.localizedCaseInsensitiveContains("success")
            publish(reachable && pathFlag.withLock({ $0 }), using: flag)
        } catch {
            publish(false, using: flag)
        }
    }

    private static func publish(_ nextValue: Bool, using flag: OSAllocatedUnfairLock<Bool>) {
        let changed = flag.withLock { currentValue -> Bool in
            guard currentValue != nextValue else { return false }
            currentValue = nextValue
            return true
        }
        guard changed else { return }
        DispatchQueue.main.async {
            NotificationCenter.default.post(
                name: .linkPulseConnectivityChanged,
                object: nil,
                userInfo: ["linkSatisfied": nextValue])
        }
    }
}    

extension LinkPulse {
    // reads nicer at call sites than !linkSatisfied
    var linkSevered: Bool { !linkSatisfied }
}

extension Notification.Name {
    static let linkPulseConnectivityChanged = Notification.Name("linkPulseConnectivityChanged")
}
