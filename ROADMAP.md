# InkBot roadmap

## 0.7.1 — Stable

InkBot reopens [local chats](docs/manual.md#local-chat-history) by document and profile, renders Markdown and math, and lets you resize the sidebar. [0.7.1](docs/manual.md#release-notes) improves fast replies and reduces button flicker while writing.

## 0.11.0 — Unreleased preview

[PR #4](https://github.com/CarlSchader/inkbot/pull/4) combines these changes. The numbers track development steps, **not separate releases or downloads**.

- **0.8.0** — [Circle and ask](docs/manual.md#circle-and-ask), editable quick actions, [same-document page jumps](docs/manual.md#quick-actions-and-sources) and optional [DuckDuckGo searches](docs/manual.md#web-search), on by default in live chats with tools.
- **0.9.0** — Find a model in the [OpenRouter picker](docs/providers.md#choose-an-openrouter-model) in the browser or terminal ([#6](https://github.com/CarlSchader/inkbot/issues/6)).
- **0.10.0** — See the running OpenRouter model ID or alias in the panel ([#7](https://github.com/CarlSchader/inkbot/issues/7)).
- **0.11.0** — [Saved text, library search and saved images](docs/manual.md#ask-about-saved-documents) start on in eligible live chats. Opt-outs survive provider changes and restarts. Circle still requires a separate image grant for each selection.

**Version policy going forward:** Each bug fix or backward-compatible feature advances the minor version once and resets the patch number to zero. Several such changes can ship together.

**Still to verify on a physical Paper Pro:** live ink, streaming and **Stop**, upgrade and rollback from 0.6.0, chat restoration, formatting, resizing, selection accuracy and page jumps. Desktop previews don't establish hardware compatibility.

The ideas below are tentative. No release dates or version numbers are assigned.

## Writing and study

- Insert a reply into a notebook only after preview and explicit confirmation.
- Add a study mode with quizzes and flashcards.

## Reliability and compatibility

Improve everyday reliability, test across tablet models and firmware versions, and polish onboarding and distribution.

## Unscheduled ideas

- Full-screen handwriting input.
- Opt-in semantic search across the library.
- A private AI companion running on your own computer, such as a DGX Spark over Tailscale.
- Optional startup after reboot with a safe recovery path.
- An offline queue that waits for you to press **Send** after reconnecting.
