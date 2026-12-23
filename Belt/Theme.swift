import SwiftUI
import UIKit
import BeltCore

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    static let night = Color(hex: 0x17122B)
    static let panel = Color(hex: 0x261E44)
    static let chalk = Color(hex: 0xF6F0E6)
    static let dim = Color(hex: 0xA79CC6)
    static let voice = Color(hex: 0xFF6B4A)
    static let hit = Color(hex: 0x5FE3B0)
    static let close = Color(hex: 0xFFC24B)
    static let ahead = Color(hex: 0x5B4F86)
}

extension Font {
    static func score(_ size: CGFloat) -> Font { .system(size: size, weight: .black, design: .rounded) }
}

extension Grade {
    var color: Color {
        switch self {
        case .s, .a: return .hit
        case .b, .c: return .close
        case .d, .f: return .voice
        }
    }

    var line: String {
        switch self {
        case .s: return "Nothing left to teach you."
        case .a: return "People would pay for that."
        case .b: return "Good. Not finished."
        case .c: return "The tune survived."
        case .d: return "Parts of that were the song."
        case .f: return "The song would like a word."
        }
    }
}

extension NoteGrade.Verdict {
    var color: Color {
        switch self {
        case .hit: return .hit
        case .close: return .close
        case .off, .missed: return .voice
        }
    }
}

@MainActor
enum Haptic {
    static func tap() { UIImpactFeedbackGenerator(style: .rigid).impactOccurred() }
    static func slam() { UIImpactFeedbackGenerator(style: .heavy).impactOccurred(intensity: 1) }
}

struct BigButton: ButtonStyle {
    var fill: Color = .voice
    var text: Color = .night

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 18, weight: .bold, design: .rounded))
            .foregroundStyle(text)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(fill, in: RoundedRectangle(cornerRadius: 16))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

extension View {
    func card() -> some View {
        padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 16))
    }

    func stageBackground() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.night.ignoresSafeArea())
            .foregroundStyle(Color.chalk)
    }
}
