import SwiftUI
import UIKit

/// The Chrome extension's look on the phone: near black, one grey for what matters less, a dot.
enum Theme {
    static let bg = Color(red: 0.039, green: 0.039, blue: 0.039)      // #0a0a0a
    static let raise = Color(red: 0.067, green: 0.067, blue: 0.067)   // #111111
    static let field = Color(red: 0.086, green: 0.086, blue: 0.086)   // #161616
    static let line = Color(red: 0.129, green: 0.129, blue: 0.129)    // #212121
    static let line2 = Color(red: 0.184, green: 0.184, blue: 0.184)   // #2f2f2f
    static let fg = Color(red: 0.929, green: 0.929, blue: 0.929)      // #ededed
    static let dim = Color(red: 0.627, green: 0.627, blue: 0.627)     // #a0a0a0
    static let faint = Color(red: 0.4, green: 0.4, blue: 0.4)         // #666666
    static let uiBg = UIColor(red: 0.039, green: 0.039, blue: 0.039, alpha: 1)

    static func mono(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

/// Hollow while nothing is decided, filled when something was stopped.
struct Dot: View {
    var filled = false
    var size: CGFloat = 10

    var body: some View {
        Group {
            if filled {
                Circle().fill(Theme.fg)
            } else {
                Circle().strokeBorder(Theme.dim, lineWidth: 1.5)
            }
        }
        .frame(width: size, height: size)
    }
}

struct PrimaryButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Theme.bg)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 15)
            .background(Theme.fg.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(configuration.isPressed ? Theme.fg : Theme.dim)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line2, lineWidth: 1))
    }
}
