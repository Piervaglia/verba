# Making Verba yours

From the least effort to the most.

## 1. In Settings (everyone)

| Want | Where |
|---|---|
| Another key, or the language | Settings › General |
| Names and words it should know | Settings › Dictionary, or fix a word once after dictating |
| The colour (seven to pick from), the ball, the glow, the sounds | Settings › Look |
| AI rewrite, privacy, engine | Settings › AI |
| How each app is written (chat, mail, terminal…) | Settings › Styles |
| Same setup on another Mac, or for a friend | Settings › Advanced › Export / Import |

Any sound file dropped in `~/Library/Sounds` shows up in the sound lists.

## 2. In files (to share a setup)

Everything lives in `~/Library/Application Support/Verba/` as plain JSON:

- `vocabulary.json`: a list of words;
- `replacements.json`: heard → written;
- `style-rules.json`: one rule per app (bundle identifier) or web address.

Settings › Advanced › Export writes the dictionary, fixes and settings into one file that a
friend imports. It never carries what was said, recordings or keys.

## 3. In the code (with Claude Code or by hand)

Open the folder in Claude Code and say what you want; `CLAUDE.md` tells it how the project is
built and checked. Common changes:

- **Accent colour.** The seven choices live in `UI/Accent.swift`: add a case and its colour there, and the ball, the glow and the picker follow. The website's swatches (`site/index.html`) list the same seven.
- **Other yellows.**
  - The ball and its menu: `UI/FloatingControl.swift`, `UI/RadialMenu.swift`.
  - The glow: `UI/EdgeGlowArt.swift`, function `ring(warmth:)`.
  - The yellow of the welcome guide and the AI page: `Settings/Onboarding.swift`,
    `Settings/SettingsView.swift`.
- **Another AI provider.** `Groq/GroqClient.swift` talks to Groq's OpenAI-compatible API:
  - the address is `base`;
  - the models are `transcriptionModels`, `styleModels` and `commandModels`.

  Any OpenAI-compatible service works by changing those, for example OpenAI, OpenRouter,
  Mistral, or a local server such as LM Studio or Ollama.
- **Another language in the list.** `Context/SpokenLanguage.swift`. The on-device engine
  handles the languages macOS's recogniser supports. The others need an online engine.
- **Default style per app.** `Context/StyleRules.swift`.

After a change:

```sh
make check
SDKROOT=/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk make install
```

Give your copy its own name and identity so it does not collide with the original. The data
folder follows the name:

```sh
APP_NAME=MyVerba BUNDLE_ID=com.example.myverba scripts/build_app.sh
```
