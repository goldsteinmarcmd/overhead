import SwiftUI
import simd

/// Colours shared with the website.
enum Palette {
    static let background = Color(hex: "#05080f")
    static let surface = Color(hex: "#0e1728")
    static let accent = Color(hex: "#4cc9f0")
    static let place = Color(hex: "#ffb703")
    static let placeLinear = SIMD3<Float>(linearHex: "#ffb703")
}

extension Color {
    init(hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0x888888
        self.init(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

extension SIMD3<Float> {
    /// The globe blends in linear light, so sRGB hex colours are converted first.
    init(linearHex hex: String) {
        let v = UInt32(hex.dropFirst(), radix: 16) ?? 0x888888
        func linear(_ byte: UInt32) -> Float {
            let c = Float(byte) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        self.init(linear(v >> 16 & 255), linear(v >> 8 & 255), linear(v & 255))
    }
}

extension View {
    /// Dark grouped list, used on every screen but the globe.
    func appList() -> some View {
        listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(Palette.background)
    }
}

/// "1 satellite", "13,420 satellites".
func satelliteCount(_ n: Int) -> String {
    "\(n.formatted()) \(n == 1 ? "satellite" : "satellites")"
}

struct Swatch: View {
    let hex: String

    var body: some View {
        Circle().fill(Color(hex: hex)).frame(width: 9, height: 9).accessibilityHidden(true)
    }
}
