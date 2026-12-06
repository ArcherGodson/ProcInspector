import SwiftUI
import Combine

/// Hardcore utilitarian phosphor-on-black theme.
enum Theme {
    static let bg = Color(red: 0x0A/255, green: 0x0A/255, blue: 0x0A/255)
    static let panel = Color(red: 0x10/255, green: 0x10/255, blue: 0x10/255)
    static let grid = Color(red: 0x1A/255, green: 0x33/255, blue: 0x1A/255)
    static let fg = Color(red: 0xCC/255, green: 0xFF/255, blue: 0xCC/255)
    static let dim = Color(red: 0x55/255, green: 0x88/255, blue: 0x55/255)

    static let cpuUser = Color(red: 0x00/255, green: 1.0, blue: 0x00/255)
    static let cpuKernel = Color(red: 1.0, green: 0x20, blue: 0x20)
    static let memory = Color(red: 1.0, green: 0.84, blue: 0x00)
    static let disk = Color(red: 0x00, green: 1.0, blue: 1.0)
    static let network = Color(red: 1.0, green: 0x00, blue: 1.0)
    static let gpu = Color(red: 1.0, green: 0.53, blue: 0x00)

    static let newProc = Color(red: 0x00/255, green: 0x44/255, blue: 0x00/255)
    static let deadProc = Color(red: 0x44/255, green: 0x00/255, blue: 0x00/255)
    static let rootTint = Color.white.opacity(0.04)

    static func mono(_ size: CGFloat = 10) -> Font {
        .system(size: size, design: .monospaced).monospacedDigit()
    }
}
