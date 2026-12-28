# InkBot roadmap

## Release history

| Version | What changed |
| --- | --- |
| [0.11.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.11.0) | Keep separate [local chats](docs/manual.md#local-chat-history), browse by document or page, and resume or delete a chat in its original document. **New chat** no longer deletes the previous conversation. |
| [0.10.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.10.0) | A compact Ink Chat launcher near the upper right. [Dock chat on the side or bottom](docs/manual.md#open-and-position-the-panel) and remember a separate size for each. |
| [0.9.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.9.0) | [Circle and ask](docs/manual.md#circle-and-ask), [quick actions and page jumps](docs/manual.md#quick-actions-and-sources), [OpenRouter model picker and running ID](docs/providers.md#choose-an-openrouter-model), [web search](docs/manual.md#web-search) and [persistent document permissions](docs/manual.md#ask-about-saved-documents). |
| [0.8.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.8.0) | Fix for OpenRouter replies that disappeared when the stream ended with a repeated finish signal and usage data. |
| [0.7.1](https://github.com/CarlSchader/inkbot/releases/tag/v0.7.1) | Steadier pen controls and better display of fast replies. |
| [0.7.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.7.0) | [Local chats](docs/manual.md#local-chat-history) by document and profile, Markdown and math, and a resizable sidebar. |
| [0.6.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.6.0) | User-controlled updates for eligible standalone installations. |

**Version policy going forward:** InkBot uses `MAJOR.MINOR.PATCH`. Apply the highest applicable increase **once per release**, even when it combines several changes. Historical tags stay unchanged.

- **PATCH** is the bug-fix number. Increase it for fixes only (0.9.0 → 0.9.1).
- **MINOR** increases for any backward-compatible feature, however small. Reset PATCH to zero (0.9.1 → 0.10.0).
- **MAJOR** increases for a backward-incompatible public API change. Reset MINOR and PATCH to zero (0.10.0 → 1.0.0).

**Still to verify on a physical Paper Pro:** live ink, streaming and **Stop**, upgrades and rollback from 0.6.0 through 0.10.0, browsing and restoring multiple chats, formatted replies, launcher placement, resizing both docks, selection accuracy and page jumps. Desktop previews don't establish hardware compatibility.

## Request decisions

- [#8 — Switch providers on the tablet](https://github.com/CarlSchader/inkbot/issues/8). Switching saved profiles is separate from a new ChatGPT sign-in. Use the [computer wizard](docs/manual.md#use-your-chatgpt-plan) for sign-in. The authorized flow requires a local callback, so a phone scanning a QR code would send the response back to itself. Revisit if OpenAI supports device sign-in for InkBot’s client.
- [#9 — Choose what to include](https://github.com/CarlSchader/inkbot/issues/9). Raw or unlimited uploads can expose unrelated notes and exceed model limits. We propose a size-limited local preview of the exact text or crop from a saved document, visible area or drawn box. Require **Send once**. Offer whole-document text only when it fits in full; otherwise ask for a smaller selection.

For future decisions, record the issue, the specific risk, a safer option and what evidence would justify revisiting it. Use synthetic examples, not private notes or sign-in details.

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
