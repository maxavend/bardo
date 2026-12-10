import Foundation

enum TranscriptionLanguage {
    static let defaultsKey = "bardo.transcription.language"
    static let choices: [String] = [
        "ar", "ca", "cs", "da", "de", "el", "en", "es", "fi", "fr", "he", "hi", "hu", "id",
        "it", "ja", "ko", "nl", "no", "pl", "pt", "ro", "ru", "sv", "th", "tr", "uk", "vi", "zh"
    ]

    static func preferred() -> String? {
        guard let code = UserDefaults.standard.string(forKey: defaultsKey), choices.contains(code) else {
            return nil
        }
        return code
    }

    static func displayName(_ code: String) -> String {
        Locale.current.localizedString(forLanguageCode: code) ?? code
    }
}

enum TranscriptionLanguageFeedback: Equatable, Sendable {
    case detected(String)
    case selected(String)
    case system(String)

    var title: String {
        switch self {
        case .detected(let code):
            String(localized: "Idioma detectado: \(TranscriptionLanguage.displayName(code))")
        case .selected(let code):
            String(localized: "Transcribiendo en \(TranscriptionLanguage.displayName(code))")
        case .system(let code):
            String(localized: "Idioma del Mac: \(TranscriptionLanguage.displayName(code))")
        }
    }
}
