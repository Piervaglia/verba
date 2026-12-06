# How Verba works

A menu bar app (no Dock icon) written in Swift. AppKit owns the windows and panels, SwiftUI
draws their content. About 15,000 lines, one dependency (FluidAudio, only for the optional
Parakeet engine).

## The journey of one dictation

1. **Key down.** `Input/PushToTalk.swift` runs a system-wide event tap (this is why Verba needs
   Accessibility). `Input/HoldKey.swift` decides whether a held modifier is a dictation or part
   of an ordinary shortcut: it is a small pure state machine, covered by `make check`.
2. **Context.** `Context/FocusContext.swift` reads the frontmost app through the Accessibility
   API: which app, the text around the cursor, the page URL in a browser.
3. **Listening.** `Audio/AudioCapture.swift` records 16 kHz mono and feeds it as it arrives to
   `Audio/LocalTranscriber.swift`, Apple's on-device recogniser. So by the time the key comes up
   the text is nearly ready (about 0.2 s from key up to text).
   - When the user has a dictionary, a second Apple recogniser listens alongside, told the
     user's words, and `Context/TermRescue.swift` takes only those words from it. The main one
     is steadier on ordinary speech; the second gets names right.
4. **Key up.** `DictationController.swift` finishes the recognition and polishes the text:
   - learned fixes (`Context/Replacements.swift`);
   - dictionary spellings (`Context/Vocabulary.swift`);
   - spoken numbers;
   - capitals after pauses;
   - a closing full stop.
5. **Optional rewrite.** With a Groq key, `Groq/GroqClient.swift` rewrites the text with the
   style for that app (`Context/StyleRules.swift`, edited in Settings › Styles). If it fails,
   the text as heard is inserted anyway.
6. **Insert.** `Output/TextInserter.swift` writes at the cursor through Accessibility, or
   pastes with ⌘V and restores the clipboard. `Output/Delivery.swift` checks that the text
   really arrived; if not, the ball shows a yellow chip and the text waits in History.
7. **Learning.** `Context/CorrectionLearner.swift` reads the field again a little later. If the
   user fixed a misheard name, the spelling joins the dictionary and the fix is applied from
   the next dictation on.

## Where things are

| Folder | What is in it |
|---|---|
| `Sources/Verba/VerbaApp.swift` | Entry point, menu bar icon and menu, command-line test modes |
| `Sources/Verba/DictationController.swift` | The state of a dictation, start to finish |
| `Sources/Verba/Audio/` | Microphone, engines (Apple, Parakeet, Groq Whisper, ElevenLabs), sounds |
| `Sources/Verba/Input/` | The key tap and the hold-key logic |
| `Sources/Verba/Context/` | What the app knows: focus, dictionary, learned fixes, styles, languages |
| `Sources/Verba/Output/` | Inserting text, spacing, full stops, delivery check |
| `Sources/Verba/UI/` | The floating ball, its round menu, the edge glow, the menu bar glyph |
| `Sources/Verba/Settings/` | Settings window, welcome guide (`Onboarding.swift`), updater, history, export |
| `Sources/Verba/Stats/` | Time saved and the activity chart |
| `Tests/main.swift` | The self-check: pure logic only, no test framework |
| `scripts/` | Build, install, release, installer for friends |
| `site/` | The one-page website that hands Verba out |

## Data on disk

`~/Library/Application Support/<app name>/`, so a build under another name keeps its own:

- `vocabulary.json`: the dictionary, one word per entry;
- `replacements.json`: learned fixes, heard → written;
- `style-rules.json`: styles per app and per web page;
- `runs.jsonl`: one line per launch and per dictation. It holds what was said, so it never
  leaves the Mac. Read it to find out what happened.
- `stats.json`: the numbers behind Stats.

API keys live in the keychain under the bundle identifier, never in a file.

## Seeing screens without a screen

Every screen can be drawn to a picture, which is how changes get reviewed:

```sh
Verba --snapshot general out.png [--dark] [--height 760]   # any settings pane
Verba --snapshot-onboarding <folder>                       # every page of the welcome guide
Verba --snapshot-ui <folder>                               # the round menu and the menu bar icon
Verba --transcribe file.wav it Word,Other                  # Apple's hearing, without and with words
```

## Building

Command Line Tools with Swift 6.2 or later, macOS 26 SDK. If the default SDK is newer and
SwiftUI fails with "plugin for module 'SwiftUIMacros' not found", point at the 26 SDK:

```sh
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk make install
```

The build is signed ad hoc with a designated requirement of the bundle identifier alone, so
Microphone and Accessibility survive rebuilds (`scripts/build_app.sh` explains the trade-off).
