import Foundation

/// The languages offered for transcription. Whisper takes exactly one, or none at all.
struct SpokenLanguage: Identifiable, Hashable {
    var code: String
    var name: String
    /// The language's name in itself, so a speaker finds it in a list written in English.
    var native: String

    var id: String { code }

    /// "Español · Spanish": own name first, the English one beside it.
    var label: String { native == name ? name : "\(native) · \(name)" }

    /// Most spoken first, so the list reads naturally to anyone; English is the default.
    static let supported: [SpokenLanguage] = [
        SpokenLanguage(code: "en", name: "English", native: "English"),
        SpokenLanguage(code: "es", name: "Spanish", native: "Español"),
        SpokenLanguage(code: "fr", name: "French", native: "Français"),
        SpokenLanguage(code: "de", name: "German", native: "Deutsch"),
        SpokenLanguage(code: "pt", name: "Portuguese", native: "Português"),
        SpokenLanguage(code: "it", name: "Italian", native: "Italiano"),
        SpokenLanguage(code: "ca", name: "Catalan", native: "Català"),
    ]
}
