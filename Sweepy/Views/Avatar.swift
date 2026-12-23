import SwiftUI

/// A round badge with the sender's initials, coloured by their address,
/// so the same sender always gets the same colour.
struct SenderAvatar: View {
    let name: String
    let address: String
    var size: CGFloat = 34

    var body: some View {
        let color = Self.color(for: address.isEmpty ? name : address)
        Circle()
            .fill(LinearGradient(colors: [color.opacity(0.85), color],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(
                Text(Self.initials(name: name, address: address))
                    .font(.system(size: size * 0.4, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
            )
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }

    /// "Anna Berg" -> "AB", "Anna Berg (via Shop)" -> "AB", "news@shop.com" -> "N".
    static func initials(name: String, address: String) -> String {
        // Leave out notes such as "(via Bob)" or "(über TUM)".
        var core = name
        if let open = core.firstIndex(of: "(") { core = String(core[..<open]) }
        let words = core
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if words.count >= 2, let a = words.first?.first, let b = words.last?.first {
            return String([a, b]).uppercased()
        }
        if let a = words.first?.first { return String(a).uppercased() }
        return address.first.map { String($0).uppercased() } ?? "?"
    }

    /// Soft colours that read well with white text in light and dark mode.
    private static let palette: [Color] = [
        Color(red: 0.24, green: 0.52, blue: 0.89), // blue
        Color(red: 0.16, green: 0.63, blue: 0.67), // teal
        Color(red: 0.30, green: 0.63, blue: 0.38), // green
        Color(red: 0.89, green: 0.55, blue: 0.20), // orange
        Color(red: 0.84, green: 0.36, blue: 0.40), // red
        Color(red: 0.60, green: 0.42, blue: 0.84), // purple
        Color(red: 0.84, green: 0.40, blue: 0.66), // pink
        Color(red: 0.45, green: 0.50, blue: 0.58), // slate
    ]

    /// A stable pick (Swift's own hashValue changes between launches).
    static func color(for key: String) -> Color {
        var hash: UInt32 = 5381
        for byte in key.lowercased().utf8 { hash = (hash &* 33) &+ UInt32(byte) }
        return palette[Int(hash % UInt32(palette.count))]
    }
}
