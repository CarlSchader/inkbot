# InkBot roadmap

## Recent stable releases

| Version | What changed |
| --- | --- |
| [0.8.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.8.0) | Fix for OpenRouter replies that disappeared when the stream ended with a repeated finish signal and usage data. |
| [0.7.1](https://github.com/CarlSchader/inkbot/releases/tag/v0.7.1) | Steadier pen controls and better display of fast replies. |
| [0.7.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.7.0) | [Local chats](docs/manual.md#local-chat-history) by document and profile, Markdown and math, and a resizable sidebar. |
| [0.6.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.6.0) | User-controlled updates for eligible standalone installations. |

**Still to test on a physical Paper Pro:** live ink, streaming and **Stop**, upgrading from 0.6.0 or 0.7.x, restoring chats, rendering replies, resizing and rollback.

## In review: Circle and ask

[PR #4](https://github.com/CarlSchader/inkbot/pull/4) is a separate development track, **not part of stable 0.8.0**. Its preview version is not a published release. The plans below are tentative.

- Circle a passage, equation or diagram with the pen and ask about that selection.
- Tap a source citation to jump to the cited page.
- Offer quick actions to summarize, translate, explain or proofread.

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
