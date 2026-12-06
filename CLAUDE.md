# Verba

macOS push-to-talk dictation (Swift/SwiftUI). Called Detta until November 2026. Sources live in `Sources/Verba`. A few things keep the old name on purpose, so installed copies keep their permissions, data and updates: the bundle id (`com.pierluigivagliante.detta`), the Info.plist keys `DettaUpdateURL` and `DettaUpdateKey`, and the move of the old `Detta` data folder in `AppSupport.swift`. Docs: `README.md` (users), `docs/ARCHITECTURE.md`
(code map), `docs/CUSTOMIZING.md`, `docs/DISTRIBUTING.md` (release and website). If a `CLAUDE.local.md`
exists, read it too: it holds the notes of whoever owns this copy.

## Building

- No Xcode needed: Command Line Tools with Swift 6.2 or later, macOS 26, Apple silicon. To use Xcode anyway, open `Package.swift`.
- If the default SDK's SwiftUI fails with "plugin for module 'SwiftUIMacros' not found", build against
  the macOS 26 SDK: `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk make install`.
- `make check` runs the pure-logic self-check (no test target). Run it before every install.
- `make install` builds with SwiftPM, assembles `build/Verba.app` (`scripts/build_app.sh`),
  copies it to `/Applications` and relaunches it.
- The bundle id is set in `scripts/build_app.sh` (`BUNDLE_ID`). Another copy of Verba with a different
  id must never run at the same time: both listen to the same keys.
- The build is signed ad hoc with a designated requirement of the bundle id alone, so the
  Microphone and Accessibility grants survive rebuilds. If Accessibility shows on but the app
  says not granted, the record is stale: remove Verba with − and add it again with + in
  System Settings. Changing permissions and system settings is the user's job, not the agent's.

## Finding out what happened

- Every launch and dictation writes a JSON line to
  `~/Library/Application Support/Verba/runs.jsonl`: build, permissions, engine, timings,
  whether the text arrived (`delivered`), corrections learned. Read it instead of asking the
  user to describe a problem. It holds dictated text: never ask anyone to send it.
- `Verba --snapshot <pane> <file.png> [--dark] [--height N]` draws a settings pane;
  `Verba --snapshot-onboarding <dir>` draws the welcome guide; `Verba --transcribe f.wav it A,B` compares
  Apple's hearing without and with dictionary words (TTS clips: `say -v Alice -o f.wav --data-format=LEI16@16000 "…"`);
  `Verba --list-menu` lists the ball's menu; `Verba --glow-demo 5` shows the edge light;
  `Verba --export/--import <file>` carry vocabulary, learned fixes and settings between Macs.
- Screens cannot be seen directly: check UI by rendering (the snapshot flags), and behaviour from the run log.

## Principles

- Speed matters most (key-up to text ≈ 0.2–0.3 s with the on-device engine). No AI rewrite in
  the default path.
- The floating control and the edge light must be minimal and smooth: no flashes, no stepped
  updates, nothing that lags the voice. The edge light follows `AudioCapture.loudnessNow` every frame.
- The yellow recovery chip appears only on evidence that text did not arrive, never because an
  app did not answer.
- API keys are entered by the user in Settings, never handled by an agent.
- Test data uses invented names only. `scripts/check_private.sh` runs before every release.

## Sharing

- First launch shows the welcome guide (`Settings/Onboarding.swift`); it is skipped when `runs.jsonl` already
  exists. It can be reopened from the menu (Welcome Guide…). The data folder follows `CFBundleName`.
- `scripts/release.sh` (needs `SITE_URL`) fills `dist/site/` for a static host.
- Apple's dictation recogniser runs beside the main one only when the dictionary is non-empty; `TermRescue` takes
  listed words from it. Kill switch: `defaults write <bundle id> appleListensForWords -bool false`.
