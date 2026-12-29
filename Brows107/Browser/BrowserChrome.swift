//
//  BrowserChrome.swift
//  Brows107
//
//  Created by Aleksandra Savchuk on 08/11/26.
//

import SwiftUI
import UIKit

/// UIKit button so the iOS 26 glass configuration is used.
struct NativeAddressField: UIViewRepresentable {
    let headingText: String
    let addressSpinner: Bool
    var isPrivate = false
    var isDark = false
    /// While the site panel is up the pill shows the protection shield instead of the magnifier.
    var showsShield = false
    var usesOpaqueFill = false
    let activate: () -> Void
    func makeUIView(context: Context) -> UIButton {
        let addressControl = UIButton(type: .system)
        addressControl.contentHorizontalAlignment = .leading
        addressControl.accessibilityIdentifier = "browser.address"
        addressControl.accessibilityLabel = String(localized: "Search or enter address")
        addressControl.addAction(UIAction { _ in context.coordinator.activate() }, for: .touchUpInside)
        return addressControl
    }  
    func updateUIView(_ addressControl: UIButton, context: Context) {
        context.coordinator.activate = activate
        var buttonChrome: UIButton.Configuration = {
            if #available(iOS 26.0, *) {
                if usesOpaqueFill {
                    var solid = UIButton.Configuration.plain()
                    solid.background.backgroundColor = .clear
                    solid.background.cornerRadius = 24
                    return solid
                }
                if isDark {
                    return UIButton.Configuration.plain()
                }
                return UIButton.Configuration.glass()
            }
            var plainChromeConfig = UIButton.Configuration.plain()
            plainChromeConfig.background.backgroundColor =
                isDark ? UIColor.white.withAlphaComponent(0.16) : UIColor.secondarySystemFill
            plainChromeConfig.background.cornerRadius = 18
            return plainChromeConfig
        }()
        buttonChrome.title = headingText.isEmpty ? String(localized: "Search") : headingText
        buttonChrome.image =
            showsShield
            ? UIImage(systemName: "shield.lefthalf.filled")?.withTintColor(
                UIColor(Palette.brandInk), renderingMode: .alwaysOriginal)
            : UIImage(systemName: "magnifyingglass")
        buttonChrome.imagePadding = 5
        if isDark {
            buttonChrome.baseForegroundColor = .white
            if !showsShield {
                buttonChrome.image = UIImage(systemName: "magnifyingglass")?
                    .withTintColor(.white, renderingMode: .alwaysOriginal)
            }
        } else if isPrivate {
            buttonChrome.baseForegroundColor =
                headingText.isEmpty
                ? UIColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0.7)
                : UIColor(red: 235 / 255, green: 235 / 255, blue: 245 / 255, alpha: 0.7)
            if !showsShield {
                buttonChrome.image = UIImage(systemName: "magnifyingglass")?
                    .withTintColor(
                        UIColor(red: 245 / 255, green: 245 / 255, blue: 245 / 255, alpha: 1), renderingMode: .alwaysOriginal)
            }
        } else {
            buttonChrome.baseForegroundColor =
                headingText.isEmpty
                ? UIColor(red: 60 / 255, green: 60 / 255, blue: 67 / 255, alpha: 0.6)
                : UIColor(red: 26 / 255, green: 26 / 255, blue: 26 / 255, alpha: 1)
        }
        buttonChrome.contentInsets = usesOpaqueFill
            ? NSDirectionalEdgeInsets(top: 8, leading: 3, bottom: 8, trailing: 5)
            : NSDirectionalEdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12)
        buttonChrome.cornerStyle = .capsule
        buttonChrome.titleLineBreakMode = .byTruncatingMiddle
        buttonChrome.showsActivityIndicator = addressSpinner
        buttonChrome.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { input in
            var styledField = input
            styledField.font = UIFont.systemFont(ofSize: 15, weight: .regular)
            return styledField
        }
        addressControl.configuration = buttonChrome
        // Keep a long host on one line inside the available address field.
        addressControl.titleLabel?.numberOfLines = 1
        addressControl.titleLabel?.lineBreakMode = .byTruncatingMiddle
        addressControl.clipsToBounds = true
    }
    func makeCoordinator() -> AddressFieldRelay { AddressFieldRelay(activate: activate) }
    final class AddressFieldRelay {
        var activate: () -> Void
        init(activate: @escaping () -> Void) { self.activate = activate }
    }
}


struct GlassCircleButton: View {
    var sfGlyph: String
    var diameter: CGFloat = 50
    var disabled = false
    var prominentStyle = false
    var iconTint: Color = Palette.brandInk
    var a11yIdentifier: String = ""
    let onTap: () -> Void

    var body: some View {
        Group {
            if prominentStyle {
                Button(action: onTap) {
                    iconLayer
                }
                .browsGlassProminentButtonStyle()
                .buttonBorderShape(.circle)
                .tint(iconTint)
            } else {
                Button(action: onTap) {
                    iconLayer
                }
                .browsGlassButtonStyle()
                .buttonBorderShape(.circle)
            }
        }
        .disabled(disabled)
        .accessibilityIdentifier(a11yIdentifier)
    }

    // Icon layer, built seperately to keep body short
    private var iconLayer: some View {
        Image(systemName: sfGlyph)
            .font(.ui(diameter >= 50 ? 19 : 15, weight: .semibold))
            .foregroundStyle(prominentStyle ? Color.white : (disabled ? Palette.mutedLabel : Color.primary)) 
            .frame(width: diameter, height: diameter)
    }
}

/// The Browse / Chat switch in the top bar.
struct SurfaceSwitch: View {
    // keeps chrome pane index
    @Binding var chromePaneIndex: Int
    var isPrivate = false

    var body: some View {
        HStack(spacing: 0) {
            surfaceModeChip(tag: 0, menuGlyph: "globe", headingText: "Browser", width: 116)
            surfaceModeChip(tag: 1, menuGlyph: "message", headingText: "Chat", width: 90)
        }
        .padding(3)
        .frame(width: 214, height: 42)
        .background {
            Capsule()
                .fill(isPrivate ? Color.white.opacity(0.14) : Palette.chromeTrack)
                .shadow(color: Palette.rgb(0x000F0A).opacity(isPrivate ? 0 : 0.1), radius: 6, y: 2)
                .shadow(color: Palette.rgb(0x000F0A).opacity(isPrivate ? 0 : 0.06), radius: 18, y: 8)
        }
        .offset(x: -1)
        .accessibilityIdentifier("browser.surface")
    }
}

// MARK: - Actions
extension SurfaceSwitch {
    // Surface mode chip
    private func surfaceModeChip(tag: Int, menuGlyph: String, headingText: String, width: CGFloat) -> some View {
        let chipActive = chromePaneIndex == tag
        return Button {
            withAnimation(.smooth(duration: 0.3)) { chromePaneIndex = tag }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: menuGlyph)
                    .font(.ui(13, weight: .regular))
                    .foregroundStyle(chipSymbolColor(chipActive: chipActive))
                    .frame(width: tag == 0 ? 16 : 17, height: 16)
                Text(LocalizedStringKey(headingText))
                    .font(.ui(15, weight: chipActive ? .semibold : .regular))
                    .tracking(-0.23)
                    .foregroundStyle(chipTitleColor(chipActive: chipActive))
            }
            .padding(.leading, 16)
            .padding(.trailing, 18)
            .frame(width: width, height: 36, alignment: .leading)
            // background goes behind everything
            .background(chipBackground(chipActive: chipActive), in: Capsule())
            .shadow(color: chipActive && !isPrivate ? Color.black.opacity(0.1) : .clear, radius: 3, y: 1)
        }
        .buttonStyle(.plain)
    }

    // Chip symbol color
    private func chipSymbolColor(chipActive: Bool) -> Color {
        if isPrivate { return chipActive ? Palette.rgb(0x4A86E8) : Color.white.opacity(0.45) }
        return chipActive ? Palette.brandInk : Palette.mutedLabel.opacity(0.65)
    }

    // chip title color
    private func chipTitleColor(chipActive: Bool) -> Color {
        if isPrivate { return chipActive ? .white : Color.white.opacity(0.55) }
        return chipActive ? Color.primary : Palette.mutedLabel
    }

    // chip background
    private func chipBackground(chipActive: Bool) -> Color {
        if isPrivate { return chipActive ? Palette.rgb(0x060B16) : .clear }
        return chipActive ? Palette.surfaceChipSelected : .clear
    }
}

/// Three-line menu button.
struct HamburgerGlassButton: View {
    let a11yTitle: String
    let onTap: () -> Void
    @Environment(\.colorScheme) private var interfaceScheme

    var body: some View {
        Button(action: onTap) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.08))
                    .modifier(HamburgerGlassStyle())
                VStack(alignment: .leading, spacing: 4) {
                    Capsule().frame(width: 24, height: 2)
                    Capsule().frame(width: 24, height: 2)
                    Capsule().frame(width: 20, height: 2)
                }
                .foregroundStyle(interfaceScheme == .dark ? Color.white : Color.black)
            }
            .frame(width: 50, height: 50)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(a11yTitle)
    }
}

struct HamburgerGlassStyle: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular, in: .circle)
        } else {
            content
                .background(.ultraThinMaterial, in: Circle())
                // drawn on top of the content
                .overlay(Circle().strokeBorder(Color.white.opacity(0.42), lineWidth: 0.75))  
        }
    }
}


/// Hamburger, address pill and the surface switch.
struct BrowserTopChrome: View {
    // local UI state
    @Binding var chromePaneIndex: Int
    var isPrivate = false
    var lensChipVisible: Bool
    var tapViewfinder: () -> Void
    var onChats: (() -> Void)? = nil
    var onNewChat: (() -> Void)? = nil

    var body: some View {
        ZStack {
            SurfaceSwitch(chromePaneIndex: $chromePaneIndex, isPrivate: isPrivate)
            HStack {
                if let onChats {
                    Button(action: onChats) {
                        Image(systemName: "text.line.first.and.arrowtriangle.forward")
                            .font(.ui(18, weight: .semibold))
                            .foregroundStyle(Color(uiColor: .label))
                            .frame(width: 50, height: 50)
                    }
                    .browsGlassButtonStyle()
                    .buttonBorderShape(.circle)
                    .accessibilityLabel("Chats")
                } else {
                    Color.clear.frame(width: 48, height: 1).accessibilityHidden(true)
                }
                Spacer(minLength: 0)
                if lensChipVisible {
                    Button {
                        tapViewfinder()
                    } label: {
                        Image(systemName: "camera.viewfinder")
                            .font(.ui(19, weight: .semibold))
                            .foregroundStyle(isPrivate ? Color.white : Color.primary)
                            .frame(width: 40, height: 40)
                    }
                    .browsGlassButtonStyle()
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .offset(x: 5)
                    .accessibilityLabel("Search by photo")
                } else if let onNewChat {
                    Button(action: onNewChat) {
                        Image(systemName: "square.and.pencil")
                            .font(.ui(18, weight: .semibold))
                            .foregroundStyle(Color(uiColor: .label))
                            .frame(width: 50, height: 50)
                    }
                    .browsGlassButtonStyle()
                    .buttonBorderShape(.circle)
                    .controlSize(.small)
                    .accessibilityLabel("New chat")
                } else {
                    Spacer().frame(width: 50)
                }
            }
            .padding(.horizontal, 14)
        } 
        .frame(height: 56) 
        .frame(maxWidth: .infinity)
    }
}

/// Fixed bottom browser controls from the toolbar design.
struct BrowserBottomBar: View {
    var canStepBack: Bool
    var canStepForward: Bool
    var isPrivate = false
    var addressTitle: String
    var addressSpinner: Bool
    var showsShield = false
    var showsAI: Bool
    var showsAdBlock: Bool
    var onBack: () -> Void
    var onForward: () -> Void
    var onMenu: () -> Void
    var onAddress: () -> Void
    var onAI: () -> Void
    var onTabs: () -> Void
    var onProtection: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.ui(17, weight: .semibold))
                        .foregroundStyle(canStepBack ? (isPrivate ? Color.white : Color.black) : Palette.rgb(0xBFBFBF))
                        .frame(width: 45, height: 48)
                        .contentShape(Rectangle())
                }
                .disabled(!canStepBack)
                .accessibilityLabel("Back")

                Button(action: onForward) {
                    Image(systemName: "chevron.right")
                        .font(.ui(17, weight: .semibold))
                        .foregroundStyle(canStepForward ? (isPrivate ? Color.white : Color.black) : Palette.rgb(0xBFBFBF))
                        .frame(width: 45, height: 48)
                        .contentShape(Rectangle())
                }
                .disabled(!canStepForward)
                .accessibilityLabel("Forward")
            }
            .background(isPrivate ? Palette.rgb(0x999999).opacity(0.17) : Color.white, in: Capsule())
            .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
            .frame(width: 90, height: 48)

            Spacer().frame(width: 5)

            HStack(spacing: 0) {
                Button(action: onMenu) {
                    Image(systemName: "line.3.horizontal")
                        .font(.ui(16, weight: .medium))
                        .foregroundStyle(isPrivate ? Color.white : Color.black)
                        .frame(width: 34, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Menu")
                .accessibilityIdentifier("browser.menu")

                NativeAddressField(
                    headingText: addressTitle, addressSpinner: addressSpinner, isPrivate: isPrivate, isDark: false,
                    showsShield: false, usesOpaqueFill: true, activate: onAddress
                )
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .clipped()
            }
            .frame(maxWidth: .infinity)
            .frame(height: 50)
            .background(isPrivate ? Palette.rgb(0x999999).opacity(0.17) : Color.white, in: Capsule())
            .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)

            Spacer().frame(width: 5)

            if showsAI {
                Button(action: onAI) {
                    Image(systemName: "sparkles")
                        .font(.ui(16, weight: .semibold))
                        .symbolRenderingMode(.monochrome)
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .background(Palette.rgb(0x0066FF), in: Circle())
                .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
                .accessibilityLabel("Ask this page")
                .accessibilityIdentifier("browser.ai")
            }

            Spacer().frame(width: 5)

            Button(action: onTabs) {
                Image(systemName: "square.on.square")
                    .font(.ui(17, weight: .medium))
                    .foregroundStyle(isPrivate ? Color.white : Color.black)
                    .frame(width: 50, height: 50)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .background(isPrivate ? Palette.rgb(0x999999).opacity(0.17) : Color.white, in: Circle())
            .shadow(color: Color.black.opacity(0.10), radius: 8, y: 3)
            .accessibilityLabel("Tabs")
            .accessibilityIdentifier("browser.tabs")
        }
        .overlay(alignment: .topTrailing) {
            if showsAdBlock {
                Button(action: onProtection) {
                    Image(systemName: "shield")
                        .font(.ui(16, weight: .medium))
                        .foregroundStyle(Palette.brandInk)
                        .frame(width: 50, height: 50)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .background(isPrivate ? Palette.rgb(0x999999).opacity(0.17) : Color.white, in: Circle())
                .shadow(color: Color.black.opacity(0.12), radius: 8, y: 3)
                .accessibilityLabel("Ad blocking")
                .accessibilityIdentifier("browser.adblock")
                .offset(x: -16, y: -54)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .frame(maxWidth: .infinity)
    }
}


struct DarkBottomGlassModifier: ViewModifier {
    enum SurfaceShape {
        case circle
        case capsule
    }

    let shape: SurfaceShape
    var isEnabled = true

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled, #available(iOS 26.0, *) {
            switch shape {
            case .circle:
                content.glassEffect(.clear.tint(.black.opacity(0.32)).interactive(), in: .circle)
            case .capsule:
                content.glassEffect(.clear.tint(.black.opacity(0.32)).interactive(), in: .capsule)
            }
        } else if isEnabled {
            switch shape {
            case .circle:
                content
                    .background(.ultraThinMaterial, in: Circle())
                    .background(Color.black.opacity(0.22), in: Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.34), lineWidth: 0.7))
            case .capsule:
                content
                    // background fill
                    .background(.ultraThinMaterial, in: Capsule())
                    .background(Color.black.opacity(0.22), in: Capsule())
                    // drawn on top of the content
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.34), lineWidth: 0.7))
            }
        } else {
            content
        }
    }
}
