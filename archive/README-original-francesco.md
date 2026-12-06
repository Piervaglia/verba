# Detta

Push-to-talk dictation for macOS. Hold **⌃Space**, speak, release: the text lands at your
cursor, already rewritten in the style the app you are typing into calls for.

Transcription runs on [Groq](https://groq.com) (`whisper-large-v3-turbo`) or streams live to
ElevenLabs Scribe; the optional cleanup pass runs on Groq (`openai/gpt-oss-20b`). Italian setup
notes for a new Mac are in `LEGGIMI.md`. Settings › General › Transcribe can move the
transcription onto this Mac instead: Apple's speech analyzer, or Parakeet ultra through
[FluidAudio](https://github.com/FluidInference/FluidAudio) (about 600 MB, downloaded the first
time it is picked). Verbatim always transcribes on Groq.

## How it works

1. **Key down** captures the frontmost app through the Accessibility API: bundle identifier,
   selected text or the focused field's contents, and the page URL when the app is a browser.
   Recording starts in the same breath, so the lookup costs nothing in wall-clock time.
2. **Key up** stops the 16 kHz mono capture and uploads the WAV to Groq's Whisper endpoint.
3. The raw transcript goes to the chat endpoint with the system prompt mapped to that bundle id
   (or URL fragment), plus the surrounding text for tone and continuity.
4. The result is inserted through `AXUIElementSetAttributeValue` on `kAXSelectedTextAttribute`,
   which writes at the caret without touching the clipboard. Apps that refuse it fall back to a
   ⌘V paste with the previous clipboard restored afterwards.

If the style pass fails, the raw transcript is inserted anyway. Losing the words is worse than
losing the polish.

## Setup

```sh
make build          # or open Detta.xcodeproj
make run
make check          # self-check for the WAV header and prompt routing
```

Without Xcode, the Command Line Tools are enough:

```sh
make app            # build/Detta.app through SwiftPM (Package.swift, scripts/build_app.sh)
make install        # the same, then into /Applications and opened
```

That build is signed ad hoc unless `SIGN_IDENTITY` names a certificate. macOS ties the
Accessibility and Microphone grants to the signature's designated requirement, which ad hoc is
the hash of the binary, so `scripts/build_app.sh` states it as the bundle identifier instead and
the grants are meant to survive a rebuild (the script says what that costs). Its bundle
identifier is `com.pierluigivagliante.detta` (`BUNDLE_ID` overrides it), so its preferences and
keychain items stay apart from the notarized `io.tild.detta`.

Beside the ⌃Space chords there is one-key dictation: a modifier held on its own, Control by
default (`Detta/Input/HoldKey.swift`, Settings › General › Shortcut). Its logic is a pure state
machine covered by `make check`; the event tap that feeds it is not.

On first launch macOS asks for **Accessibility** (needed for the key tap, the context read and
the insert) and **Microphone**. Both are listed with their state in Settings › General.

A Groq API key is optional while this Mac transcribes (Apple's analyzer or Parakeet): without
one the words are inserted as heard, with no rewrite, and Scribe is off. Put it in Settings ›
General. It lives in the keychain, never in UserDefaults.

## Per-app styles

Settings › Prompts edits the rules. They resolve in this order:

1. longest matching **URL fragment** (`mail.google.com` beats `google.com`),
2. **bundle identifier** (`com.tinyspeck.slackmacgap`),
3. the default prompt (grammar, punctuation, filler removal, nothing else).

Rules are stored as JSON at
`~/Library/Application Support/Detta/style-rules.json` and can be edited by hand.

## Known sharp edge

macOS assigns ⌃Space to "Select the previous input source" by default. If the shortcut does
nothing, turn that off in System Settings › Keyboard › Keyboard Shortcuts › Input Sources, or
change `PushToTalk.keyCode`.

## Lineage

Rewritten from [watzon/pindrop](https://github.com/watzon/pindrop), which is a full meeting
recorder with local Whisper, notes, a library and an MCP server. None of that survived: this is
a dictation client, and it is about 1,200 lines.
