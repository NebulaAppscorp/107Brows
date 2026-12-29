//
//  WebViews.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 08/11/26. 
//

import SwiftUI
@preconcurrency import WebKit
import Observation
import UIKit


struct WebPageView: UIViewRepresentable {
    let tab: BrowserTab
    let webSession: WebSession
    func makeUIView(context: Context) -> PageBleedBox {
        let box = PageBleedBox()
        box.webSessionRef = webSession
        box.attach(webSession.hostedWebView(for: tab))
        return box
    }

    func updateUIView(_ box: PageBleedBox, context: Context) {
        box.webSessionRef = webSession
        box.attach(webSession.hostedWebView(for: tab))
    }
}

/// Full-bleed web view. The initial content inset starts below the island; scrolling can reach the screen edge.
final class PageBleedBox: UIView {
    weak var webSessionRef: WebSession?
    private weak var webLane: WKWebView?
    private var observed: WKWebView?
    private var didUnclip = false

    func attach(_ hostName: WKWebView) {
        let replaced = webLane !== hostName
        if replaced {
            webLane?.removeFromSuperview()
            webLane = hostName
            hostName.translatesAutoresizingMaskIntoConstraints = true
            hostName.autoresizingMask = []
            addSubview(hostName)
        }
        if observed !== hostName {
            observed?.removeObserver(self, forKeyPath: "underPageBackgroundColor")
            hostName.addObserver(self, forKeyPath: "underPageBackgroundColor", options: [.new], context: nil)
            observed = hostName
        }
        clipsToBounds = false
        if replaced { setNeedsLayout() }
    }

    override func observeValue(
        forKeyPath keyPath: String?, of object: Any?, change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?
    ) {
        Task { @MainActor [weak self] in self?.setNeedsLayout() }
    }

    deinit {
        observed?.removeObserver(self, forKeyPath: "underPageBackgroundColor")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        backgroundColor = .clear
        clipsToBounds = false
        guard let webLane, let hostWindow = window else { return }
        unclipToWindowIfNeeded(hostWindow)
        stretchWebLaneToWindow(webLane, hostWindow)
        clearWebLaneChrome(webLane)
        webSessionRef?.syncTopScrollInsets(for: webLane)
    }

    private func unclipToWindowIfNeeded(_ hostWindow: UIWindow) {
        guard !didUnclip else { return }
        didUnclip = true
        var ancestor: UIView? = self
        while let walkView = ancestor, walkView !== hostWindow {
            walkView.clipsToBounds = false
            walkView.layer.masksToBounds = false
            ancestor = walkView.superview
        }
    }

    private func stretchWebLaneToWindow(_ webLane: WKWebView, _ hostWindow: UIWindow) {
        let target = convert(hostWindow.bounds, from: hostWindow)
        if !webLane.frame.almostEqual(to: target) { webLane.frame = target }
    }

    private func clearWebLaneChrome(_ webLane: WKWebView) {
        if webLane.insetsLayoutMarginsFromSafeArea { webLane.insetsLayoutMarginsFromSafeArea = false }
        let scroll = webLane.scrollView
        if scroll.insetsLayoutMarginsFromSafeArea { scroll.insetsLayoutMarginsFromSafeArea = false }
        if scroll.contentInsetAdjustmentBehavior != .never { scroll.contentInsetAdjustmentBehavior = .never }
        if webLane.backgroundColor != .clear {
            webLane.backgroundColor = .clear
            webLane.isOpaque = false
        }
        if scroll.backgroundColor != .clear { scroll.backgroundColor = .clear }
    }
}

/// Text selection menu. Explain stays third, after Copy and Look Up.
final class BrowsWebView: WKWebView {
    var listenHandler: (() -> Void)?
    var explainHandler: (() -> Void)?
    var translateHandler: (() -> Void)?
    var lookUpHandler: (() -> Void)?
    var allowsExplain: (() -> Bool)?
    var sampledPageColor: UIColor?

    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard builder.system == .context else { return }
        let canExplain = allowsExplain?() != false
        let listen = UIAction(title: String(localized: "Listen"), image: UIImage(systemName: "speaker.wave.2")) { [weak self] _ in
            self?.listenHandler?()
        }
        let lookUp = UIAction(title: "Look Up", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            self?.lookUpHandler?()
        }
        let explain = UIAction(title: "Explain", image: UIImage(named: "ai_explain")) { [weak self] _ in self?.explainHandler?() }
        let translate = UIAction(title: String(localized: "Translate"), image: UIImage(systemName: "translate")) { [weak self] _ in
            self?.translateHandler?()
        }
        if builder.menu(for: .root) != nil {
            builder.replaceChildren(ofMenu: .root) { elements in
                self.filteringContextActions(from: elements)
            }
        }
        if builder.menu(for: .standardEdit) != nil {
            builder.replaceChildren(ofMenu: .standardEdit) { elements in
                self.filteringContextActions(from: elements)
            }
        }
        if builder.menu(for: .lookup) != nil {
            builder.replaceChildren(ofMenu: .lookup) { elements in self.filteringContextActions(from: elements) }
        }
        var customActions = [lookUp, translate]
        if canExplain { customActions.append(explain) }
        let customActionMenu = UIMenu(options: .displayInline, children: customActions)
        if builder.menu(for: .standardEdit) != nil {
            builder.insertChild(UIMenu(options: .displayInline, children: [listen]), atStartOfMenu: .standardEdit)
            builder.insertChild(customActionMenu, atEndOfMenu: .standardEdit)
        } else if builder.menu(for: .root) != nil {
            builder.insertChild(UIMenu(options: .displayInline, children: [listen]), atStartOfMenu: .root)
            builder.insertChild(customActionMenu, atEndOfMenu: .root)
        }
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        let actionName = NSStringFromSelector(action).lowercased()
        if actionName.contains("lookup") || (actionName.contains("search") && actionName.contains("web"))
            || actionName.contains("copylinkwithhighlight")
        {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }


    // filtering context actions
    private func filteringContextActions(from elements: [UIMenuElement]) -> [UIMenuElement] {
        elements.compactMap { element in
            let title = element.title.lowercased()
            if title.contains("look up") || title.contains("lookup") || title.contains("copy link with highlight")
                || title.contains("copy link with highlights") || title.contains("ссылку с выделением")
                || (title.contains("search") && title.contains("web")) || title.contains("искать в интернете")
            {
                return nil
            }
            guard let menu = element as? UIMenu else { return element }
            return menu.replacingChildren(filteringContextActions(from: menu.children))
        }
    }
}

/// Status-bar icons follow the browser canvas above the bounded page.
struct PageStatusBar: UIViewControllerRepresentable {
    var lightBackground: Bool

    func makeUIViewController(context: Context) -> Controller { Controller() }


    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.lightBackground = lightBackground
        controller.refresh()
    }

    final class Controller: UIViewController {  
        var lightBackground = false
        override var preferredStatusBarStyle: UIStatusBarStyle { lightBackground ? .darkContent : .lightContent }
        override func didMove(toParent parent: UIViewController?) { refresh() }
        // refreshes it
        func refresh() {
            setNeedsStatusBarAppearanceUpdate()
            parent?.setNeedsStatusBarAppearanceUpdate()
            navigationController?.setNeedsStatusBarAppearanceUpdate()
        }
    }  
}
