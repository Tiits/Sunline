import SwiftUI

/// The app's appearance override — independent of the system setting.
///
/// A cockpit can be flooded with sunlight or dark for hours while the phone follows its own
/// schedule, so the crew needs to pin the app to light or dark regardless of iOS. `.system`
/// (the default) defers to the device by resolving to no explicit `ColorScheme`.
enum AppearancePreference: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }

    /// The label shown in the appearance picker.
    var label: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    /// The scheme to force via `.preferredColorScheme`. `nil` for `.system`, which lets the
    /// device's setting through — the one value that means "don't override".
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}
