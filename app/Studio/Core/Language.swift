import Foundation
import Observation

enum AppLanguage: String, CaseIterable {
    case system, chinese = "zh-Hans", english = "en"

    func usesEnglish(preferred: [String] = Locale.preferredLanguages) -> Bool {
        switch self {
        case .system: return !(preferred.first ?? "zh").hasPrefix("zh")
        case .chinese: return false
        case .english: return true
        }
    }
}

// Views and background work read the same preference. UserDefaults also keeps it across launches.
final class LanguagePreferences: Observable, Sendable {
    static let shared = LanguagePreferences()
    private let registrar = ObservationRegistrar()
    private let key = "PCInterfaceLanguage"

    var selection: AppLanguage {
        get {
            registrar.access(self, keyPath: \.selection)
            return AppLanguage(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .system
        }
        set {
            guard selection != newValue else { return }
            registrar.withMutation(of: self, keyPath: \.selection) {
                UserDefaults.standard.set(newValue.rawValue, forKey: key)
            }
        }
    }

    var english: Bool { selection.usesEnglish() }
    var locale: Locale { Locale(identifier: english ? "en" : "zh-Hans") }
}

func tr(_ chinese: @autoclosure () -> String, _ english: @autoclosure () -> String) -> String {
    LanguagePreferences.shared.english ? english() : chinese()
}

extension String.StringInterpolation {
    mutating func appendInterpolation(_ count: Int, noun: String) {
        appendInterpolation(count)
        appendLiteral(" ")
        appendLiteral(count == 1 ? noun : (noun == "entry" ? "entries" : noun + "s"))
    }
}
