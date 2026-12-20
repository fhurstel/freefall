import SwiftUI

public enum CaptionPreset: String, CaseIterable, Sendable {
    case system = "Automatic", dark = "White on black", bright = "Black on white"
    case yellow = "Yellow on black", blue = "White on blue"

    public var ink: Color? {
        switch self {
        case .system: return nil
        case .yellow: return .yellow
        case .bright: return .black
        default: return .white
        }
    }

    public var surface: Color? {
        switch self {
        case .system: return nil
        case .bright: return .white
        case .blue: return Color(red: 0.06, green: 0.18, blue: 0.43)
        default: return .black
        }
    }

    /// Only explicit, complete user requests can change a local preference.
    public static func command(_ text: String) -> Self? {
        var request = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)).lowercased()
        for prefix in ["set captions to ", "make captions ", "change captions to ", "captions "] where request.hasPrefix(prefix) {
            request.removeFirst(prefix.count)
            return allCases.first { $0.rawValue.lowercased() == request }
        }
        return request == "reset captions" ? .system : nil
    }
}
