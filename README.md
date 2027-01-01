<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/brandmark-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/brandmark-light.png">
    <img alt="Newsbuddy mark" src="docs/assets/readme/brandmark-light.png" width="120">
  </picture>
</p>

<h1 align="center">Newsbuddy</h1>

<p align="center">
  <strong>A calmer internet, built from what you love.</strong>
</p>

Newsbuddy gathers the feeds, newsletters, podcasts and links you follow into one quiet iPhone app. Read your news, listen to spoken editions and podcasts, ask questions about any piece, turn one into a Learning Deck, and save what's worth keeping to Knowledge. It is a native iOS app on a Rust backend you host yourself.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/news-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/news-light.png">
    <img alt="Newsbuddy showing News story rows under Science and Nature" src="docs/assets/readme/news-light.png" width="23%">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/articles-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/articles-light.png">
    <img alt="Newsbuddy showing the Articles contents grid with editorial artwork" src="docs/assets/readme/articles-light.png" width="23%">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/readme/ask-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/assets/readme/ask-light.png">
    <img alt="Newsbuddy chat attached to an article showing a question and an answer with source links" src="docs/assets/readme/ask-light.png" width="23%">
  </picture>
  <img alt="Newsbuddy Learning Deck slide showing a diagram with Ask about this slide below" src="docs/assets/readme/deck-light.png" width="23%">
</p>

<p align="center">
  <sub>News · Articles · Ask anything · A Learning Deck</sub>
</p>

## Features

- **One quiet feed.** Unread News, Podcasts and Articles organized cleanly so you can catch up and close the app.
- **News two ways.** Clustered story rows, or short newspaper-style roundups by category.
- **News Filter.** Say in plain language what you don't want, and still see what was held back.
- **Listen.** A spoken edition of any unread News, Podcasts or Articles section, plus narrations of individual pieces.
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
