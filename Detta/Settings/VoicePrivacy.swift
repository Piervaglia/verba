import Foundation

/// Whether a recording may leave this Mac when the chosen engine runs on it.
///
/// Picking Apple or Parakeet reads as "my voice stays here", and with a Groq key stored that
/// was not quite true: the audio was still uploaded when this Mac heard nothing, when a
/// sentence looked like another language and was tried again in it, and in Verbatim, which
/// prefers Groq. On by default: those three then stay on this Mac too, and the only way a
/// recording leaves is to choose Groq or ElevenLabs as the engine, which says so by name.
enum VoicePrivacy {
    private static let key = "keepRecordingsOnThisMac"

    static var keepsRecordingsOnThisMac: Bool {
        get { UserDefaults.standard.object(forKey: key) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
}
