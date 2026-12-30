<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/brandmark-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/brandmark-light.png">
    <img alt="Newsbuddy mark" src="docs/assets/readme/brandmark-light.png" width="120">
  </picture>
</p>

<h1 align="center">Newsbuddy</h1>

<p align="center">
  <strong>Your news, articles and podcasts as one calm edition you can finish.</strong>
</p>

Newsbuddy gathers the feeds, newsletters, podcasts and links you follow into a daily Briefing with a real end. Read it, listen to it, ask questions about any piece, turn one into a Learning Deck, and save what's worth keeping to Knowledge. It is a native iOS app on a Rust backend you host yourself.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/news-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/news-light.png">
    <img alt="Newsbuddy Briefing showing News story rows under Science and Nature" src="docs/assets/readme/news-light.png" width="23%">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/articles-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/articles-light.png">
    <img alt="Newsbuddy Briefing showing the Articles contents grid with editorial artwork" src="docs/assets/readme/articles-light.png" width="23%">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/detail-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/detail-light.png">
    <img alt="Newsbuddy article detail with hero art, Save, Read, Ask and Deck actions, and summary prose" src="docs/assets/readme/detail-light.png" width="23%">
  </picture>
  <img alt="Newsbuddy Learning Deck slide showing a diagram with Ask about this slide below" src="docs/assets/readme/deck-light.png" width="23%">
</p>

<p align="center">
  <sub>News · Articles · A story · A Learning Deck</sub>
</p>

## Features

- **Briefing.** A finite edition of unread news, articles and podcasts that you can finish.
- **News two ways.** Clustered story rows, or short newspaper-style roundups by category.
- **News Filter.** Say in plain language what you don't want, and still see what was held back.
- **Listen.** A spoken edition of any unread Briefing tier, plus narrations of individual pieces.
- **Ask.** A chat attached to any item, deck or your whole library, with answers that cite their sources.
- **Learning Decks.** Illustrated, interactive slide decks that teach an article, podcast or story through a running example.
- **Knowledge.** A saved library where each source keeps its chats, decks and narrations together.
- **Sources.** RSS and Atom, podcasts, Substack, YouTube, Hacker News, Reddit, Techmeme, arXiv, X bookmarks, and anything you send from the iOS share sheet.
- **CLI and Markdown sync.** The `newsbuddy` command line and an offline Markdown copy of your library.

## Run it yourself

Requires Rust 1.94+, PostgreSQL 15+, and `uv` for the isolated document extractor.

```bash
git clone https://github.com/willemave/newsbuddy.git
cd newsbuddy
./scripts/setup_local_postgres.sh
./scripts/start_services.sh all --env-file .env
```

Open `client/newsly/newsly.xcodeproj` in Xcode to build the iOS app against your local server (`http://127.0.0.1:8000` by default). To install the CLI:

```bash
brew install willemave/newsbuddy/newsbuddy
```

See [Local development and self-hosting](docs/library/guides/local-development.md) for Docker Compose, environment variables, checks and deployment, or the [CLI README](rust/crates/newsly-cli/README.md) for full command usage.

## Docs

- [Product principles](docs/PRODUCT.md)
- [Design principles](docs/DESIGN.md)
- [Architecture](docs/architecture.md)

## License

Released under the [MIT License](LICENSE).
