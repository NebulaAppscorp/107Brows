// 
//  Palette.swift 
//  Brows107
//
//  Created by Aleksandra Savchuk on 28/10/26.
//

import SwiftUI

enum Palette {
    // dynamic: rgb
    static func rgb(_ slot: Int) -> Color {
        Color(
            red: Double((slot >> 16) & 255) / 255,
            green: Double((slot >> 8) & 255) / 255,
            blue: Double(slot & 255) / 255
        )
    }


    // used for brand ink
    static let brandInk = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 77 / 255, green: 155 / 255, blue: 1, alpha: 1)
                : UIColor(red: 0, green: 102 / 255, blue: 1, alpha: 1)
        })
    // current brand wash
    static let brandWash = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 16 / 255, green: 43 / 255, blue: 79 / 255, alpha: 1)
                : UIColor(red: 230 / 255, green: 241 / 255, blue: 1, alpha: 1)
        })
    // visitor ink
    static let visitorInk = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? .white : .label
        })
    // used for grouped fill
    static let groupedFill = Color(uiColor: .systemGroupedBackground)
    // current canvas view
    static let canvasView = Color(uiColor: .systemBackground)
    // raised fill
    static let raisedFill = Color(uiColor: .secondarySystemBackground)
}

// Paywall + chrome surfaces
extension Palette {
    // current paywall unselected
    static let paywallUnselected = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .secondarySystemBackground
                : UIColor(red: 244 / 255, green: 247 / 255, blue: 251 / 255, alpha: 1)
        })
    // paywall unselected stroke
    static let paywallUnselectedStroke = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? .separator
                : UIColor(red: 217 / 255, green: 227 / 255, blue: 239 / 255, alpha: 1)
        })
    // used for chrome track  
    static let chromeTrack = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.tertiarySystemFill
                : UIColor(red: 238 / 255, green: 244 / 255, blue: 252 / 255, alpha: 0.5)
        })
    // dynamic: toolbar fade
    static let toolbarFade = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor.systemBackground.withAlphaComponent(0.72)
                : UIColor.white.withAlphaComponent(0.18)
        })
    // dynamic: reader chrome
    static let readerChrome = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 28 / 255, green: 30 / 255, blue: 29 / 255, alpha: 1)
                : UIColor(red: 244 / 255, green: 247 / 255, blue: 251 / 255, alpha: 1)
        })
    // dynamic: muted label
    static let mutedLabel = Color(uiColor: .secondaryLabel)
    // surface chip selected
    static let surfaceChipSelected = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 58 / 255, green: 58 / 255, blue: 60 / 255, alpha: 1)
                : .white
        })
    // composer chip
    static let composerChip = Color(
        uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? .tertiarySystemFill : .white
        }) 
}
