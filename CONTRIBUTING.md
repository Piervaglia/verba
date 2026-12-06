# Contributing

Verba is a small spare-time toy. Ideas, bug reports and pull requests are welcome, with no
promise of a quick answer. If you want something different, a fork is the best way: the
licence is MIT and the code is yours to take.

## Reporting

- [Open an issue](https://github.com/Piervaglia/verba/issues/new/choose) and say what you did,
  what you expected and what happened, with your macOS version and your Mac's chip.
- Never paste `~/Library/Application Support/Verba/runs.jsonl` or your history: they hold what
  you dictated. Describe the problem in your own words instead.

## Changing the code

1. Build it as in the [README](README.md#build-it-yourself). No Xcode needed.
2. Keep the change small and in the style around it. [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)
   says where things live.
3. Run `make check` before opening a pull request. Add a line to `Tests/main.swift` when you
   change logic it can test.
4. Use invented names in examples and tests, never real people.

Working with an AI assistant is fine and expected: [CLAUDE.md](CLAUDE.md) briefs it on the
project.
