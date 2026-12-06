# Verba

![Verba: hold a key, talk, it's written](site/og.png)

**A small dictation toy for the Mac, shared as a gift.** Hold a key, talk, let go: your words
appear wherever the cursor is, in any app.

It is not a product, and it does not try to be the best. Plenty of good apps do the same thing:
the Mac's own Dictation (free, built in), [Wispr Flow](https://wisprflow.ai) and
[Superwhisper](https://superwhisper.com) (polished, paid), [VoiceInk](https://tryvoiceink.com)
and [Handy](https://github.com/cjpais/Handy) (open source too). Verba is one more: free, simple,
and easy to bend to your own taste. Page: [verba-talk.vercel.app](https://verba-talk.vercel.app).

## Download

Needs a Mac with Apple silicon (M1 or newer) and macOS 26 Tahoe.

- **Download:** get `Verba.zip` from the [latest release](https://github.com/Piervaglia/verba/releases/latest)
  or [the page](https://verba-talk.vercel.app), open it and drag Verba into Applications. The
  first time, macOS says it could not verify Verba: click Done, then
  System Settings › Privacy & Security › Open Anyway, and confirm with your password.
- **Terminal, no warning:** paste this line.

  ```sh
  curl -fsSL https://verba-talk.vercel.app/install.sh | sh
  ```

  It downloads Verba into Applications and opens it ([read the script](scripts/install.sh)).

Why the warning: Verba is made by one person and not registered with Apple (that costs 99 $ a
year), so macOS stops it when it comes through a browser. Verba lives in the menu bar, with no
window: the first time, a short welcome asks for two permissions (Microphone, Accessibility),
your key and your language, and has you try a first dictation. Updates arrive from the menu
bar icon, each one signed.

## Using it

- **Dictate:** hold your key (fn, bottom left, by default), speak, let go.
- **Long dictation:** while holding your key, tap the key next to it, then let go of both.
  Verba keeps listening until you do it again.
- **Throw away** what you are saying: `esc`.
- **The ball:** drag it anywhere, flick it to hide it for a while, right-click it for its menu.
- **Teach it words:** Settings › Dictionary, or simply fix a misheard name once after dictating.
- Everything else is in Settings, from the menu bar icon.

## Languages

The menus are in English; dictation works in English (the default), Español, Français, Deutsch,
Português, Italiano and Català. Pick yours in the welcome window, or later in Settings › General ›
I speak (the list shows each language in its own name, e.g. *Español · Spanish*). The Mac downloads each
language once. Verba listens for one language at a time: switch there when you switch.

## What stays on your Mac

Everything, with the standard setup: the voice is transcribed by macOS's own speech
recogniser. The dictionary, learned fixes, history and log live in
`~/Library/Application Support/Verba/` and never leave the Mac. With a Groq key, the text of
each dictation is sent to Groq for the rewrite; with an online engine picked in Settings › AI,
the audio is sent too.

## Build it yourself

Needs the Xcode Command Line Tools (`xcode-select --install`) with Swift 6.2 or newer. Xcode
itself is optional: to use it, open `Package.swift`.

```sh
git clone https://github.com/Piervaglia/verba.git
cd verba
make check      # a quick self-check of the logic
make install    # build, copy to /Applications, open
```

If the build stops at "plugin for module 'SwiftUIMacros' not found", point it at the macOS 26
SDK: `SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk make install`.

A build of your own does not check for updates, so a release of this copy never replaces it.
To hand out your own version, give it its own bundle id and update key first
([docs/DISTRIBUTING.md](docs/DISTRIBUTING.md)).

## Make it yours

Verba is meant to be changed. Most things are in Settings; the rest is a small, readable Swift
app.

- [docs/CUSTOMIZING.md](docs/CUSTOMIZING.md): from Settings to code, the easiest changes first.
- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): how a dictation travels from key to text, and
  where each part lives (`Sources/Verba`).
- [docs/DISTRIBUTING.md](docs/DISTRIBUTING.md): building a release and putting a page online.
- [CLAUDE.md](CLAUDE.md) briefs an AI coding assistant: open the folder in Claude Code, or any
  assistant, and ask for the change you want. That is how most of Verba was made.

## Ideas and bugs

[Open an issue](https://github.com/Piervaglia/verba/issues/new/choose): an idea, a bug, a word it
keeps getting wrong. Never paste your `runs.jsonl`: it holds what you dictated. Verba is a
spare-time toy, so answers may be slow; forks are always welcome. More in
[CONTRIBUTING.md](CONTRIBUTING.md).

## Credits

Verba started as Francesco's Detta, itself rewritten from
[watzon/pindrop](https://github.com/watzon/pindrop) (MIT). This version is by Pierluigi
Vagliante. On-device Parakeet through [FluidAudio](https://github.com/FluidInference/FluidAudio)
(Apache 2.0). MIT licence: use it, change it, pass it on ([LICENSE](LICENSE),
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)).
