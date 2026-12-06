# Verba

**Hold a key. Talk. It's written.** Free, open source dictation for the Mac:
[verba-talk.vercel.app](https://verba-talk.vercel.app)

Hold fn, say what you want to write, let go: the words appear wherever the cursor is, in
any app. Your Mac does the transcription itself, so there is no account and nothing to pay. An
optional AI key adds a rewrite in the tone of each app.

Verba is a small gift for friends, and meant to be bent to your taste: change it in Settings,
or take the code and make it your own.

## Install

Needs macOS 26 or newer on Apple silicon (M1 or later).

- **Download:** get `Verba.zip` from [the page](https://verba-talk.vercel.app), drag Verba into
  Applications and open it. macOS says it could not verify Verba: click Done, then
  System Settings › Privacy & Security › Open Anyway. Only the first time.
- **Terminal, no warnings:** paste this line.

  ```sh
  curl -fsSL https://verba-talk.vercel.app/install.sh | sh
  ```

  It downloads Verba into Applications and opens it ([read the script](scripts/install.sh)).

Why the warning: Verba is not registered with Apple (that costs 99 $ a year), so macOS stops it
when it comes through a browser. Fetched by `curl`, the app is not flagged. Verba lives in the
menu bar, with no window: the first time, a short welcome asks for the two permissions
(Microphone, Accessibility), your key and your language, and has you try a first dictation.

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

## What stays on the Mac

Everything, with the standard setup: the voice is transcribed by macOS's own speech
recogniser. The dictionary, learned fixes, history and log live in
`~/Library/Application Support/Verba/` and never leave the Mac. With a Groq key, the text of
each dictation is sent to Groq for the rewrite; with an online engine picked in Settings › AI,
the audio is sent too.

## Make it yours

Verba is malleable software: small, readable, and meant to be changed. Fork it, change what you
like, build it with the Command Line Tools alone (no Xcode).


- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md): how a dictation travels from key to text, and
  where each part of the code lives.
- [docs/CUSTOMIZING.md](docs/CUSTOMIZING.md): changing colours, the AI provider, styles, keys.
- [docs/DISTRIBUTING.md](docs/DISTRIBUTING.md): building a release and putting the page online.
- `CLAUDE.md` briefs an AI coding assistant on the project: open the folder in Claude Code and
  ask for the change you want.

```sh
make check      # the self-check, run before every install
make install    # build, copy to /Applications, relaunch
```

A build of your own does not check for updates, so a release of this copy never replaces it.
To hand out your own version, give it its own bundle id and update key first
([docs/DISTRIBUTING.md](docs/DISTRIBUTING.md)).

## Ideas and bugs

[Open an issue](https://github.com/Piervaglia/verba/issues/new): an idea, a bug, a word it keeps
getting wrong. Please never paste your `runs.jsonl`: it holds what you dictated.

## Credits

Verba (called Detta until November 2026) is Francesco's Detta, rewritten from [watzon/pindrop](https://github.com/watzon/pindrop) (MIT);
this copy is Pierluigi Vagliante's fork, under the MIT licence ([LICENSE](LICENSE)). Parakeet support through
[FluidAudio](https://github.com/FluidInference/FluidAudio) (Apache 2.0). See
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md). The original design notes are in
`archive/README-original-francesco.md`.
