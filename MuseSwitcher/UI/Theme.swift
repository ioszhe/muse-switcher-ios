import SwiftUI

enum MuseColors {
    static let bgStart = Color(red: 0.965, green: 0.969, blue: 1.00)
    static let bgEnd = Color(red: 0.925, green: 0.937, blue: 1.00)
    static let cardBg = Color.white.opacity(0.92)
    static let selectedCardBg = Color(red: 0.941, green: 0.969, blue: 1.00)
    static let accentBlue = Color(red: 0.00, green: 0.51, blue: 0.98)
    static let accentBlueSoft = Color(red: 0.00, green: 0.51, blue: 0.98).opacity(0.10)
    static let textPrimary = Color(red: 0.122, green: 0.161, blue: 0.216)
    static let textMuted = Color(red: 0.420, green: 0.447, blue: 0.502)
    static let statusGreen = Color(red: 0.086, green: 0.639, blue: 0.290)
    static let statusGreenSoft = Color(red: 0.086, green: 0.639, blue: 0.290).opacity(0.11)
    static let statusAmber = Color(red: 0.851, green: 0.467, blue: 0.024)
    static let statusAmberSoft = Color(red: 0.851, green: 0.467, blue: 0.024).opacity(0.11)
    static let statusRed = Color(red: 0.820, green: 0.220, blue: 0.180)
    static let dotIdle = Color(red: 0.796, green: 0.835, blue: 0.882)
}

func formatExpiryShort(_ date: Date) -> String {
    let f = DateFormatter()
    f.dateFormat = "MM-dd"
    f.locale = Locale(identifier: "en_US_POSIX")
    return f.string(from: date)
}
