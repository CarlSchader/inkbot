# InkBot roadmap

## Release history

| Version | What changed |
| --- | --- |
| [0.18.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.18.0) | [Save a reply as a standalone PDF](docs/manual.md#save-a-reply-as-a-standalone-pdf) (**Tools → Save reply as PDF**: offline in-memory preview with zero disk writes, then explicit **Save new PDF** creating a brand-new standalone PDF document without modifying existing notebooks) and [local BM25/phrase library search](docs/manual.md#local-library-search) (**Tools → Search library**: 100% offline ranked keyword and quoted `"exact phrase"` search with **Insert excerpt into draft** and zero AI calls; also upgrades AI `search_documents` ranking when **Sharing → Document access → Search library** is on). |
| [0.17.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.17.0) | Opt-in fail-open [toolbar-synced launcher visibility](docs/manual.md#open-and-position-the-panel) (**Menu → Hide launcher with toolbar**, off by default): hides the top-right **InkBot** icon when the tablet’s native document toolbar collapses and restores it on expand, without ever closing an open chat panel or changing panel layout settings on rollback. |
| [0.16.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.16.0) | [Offline draft queue](docs/manual.md#offline-draft-queue) (**Tools → Saved drafts**: save up to 8 typed/ink drafts per document and profile and reload for explicit **Send**, never auto-sends), [named custom server profiles with optional timeout, token cap and non-sending `/models` connection test](docs/providers.md#connections-on-the-tablet), and [Study mode](docs/manual.md#study-mode-quiz-me-and-flashcards) (**Tools → Study**: **Quiz me** and **Flashcards** over saved text). |
| [0.15.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.15.0) | [Switch saved providers and save API profiles on the tablet](docs/providers.md#connections-on-the-tablet) without restarting the notebook UI. Tap the active provider name → **Connections** to review and switch saved profiles or **Offline demo**, or save a first Claude, OpenAI, OpenRouter or custom API profile using masked key input. Fresh ChatGPT sign-in still uses the computer wizard. |
| [0.14.1](https://github.com/CarlSchader/inkbot/releases/tag/v0.14.1) | Fix dock-switch and resize layout stalls, harden OpenRouter streaming for trailing usage chunks, mid-stream errors and reasoning-token limits, and fix saved notebook crops on vertically scrolled pages. |
| [0.14.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.14.0) | [Review saved content](docs/manual.md#review-saved-content) locally before **Send once**. Choose whole text within limits, the visible area or a drawn box. The reviewed question leaves out earlier messages, automatic location details, Web and document tools. Ordinary [Web search](docs/manual.md#web-search) now uses Exa only with your approval. Existing opt-outs stay off. Local LaTeX rendering adds aligned equations, boxed answers, indexed roots, small matrices and cases. |
| [0.13.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.13.0) | [Full-screen handwriting](docs/manual.md#write-a-question-in-full-screen) and a simpler panel. Check permissions under **Sharing**, open saved conversations in **Chats**, and find page actions under **Tools**. [Split Bottom layouts](docs/manual.md#open-and-position-the-panel) can give drafts more room. Docking and resizing avoid repeated formatting work. |
| [0.12.0](https://github.com/CarlSchader/inkbot/releases/tag/v0.12.0) | [Web search notices and OpenRouter routing](docs/manual.md#web-search), clearer math and less work for short pen strokes and long unbroken text. [Long chats](docs/manual.md#release-notes) no longer jump to the end when you release a drag toward older messages. Also addresses missed pen strokes above Bottom and text showing through the Side keyboard. |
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

**Still to verify on a physical Paper Pro:** inline and full-screen ink, streaming and **Stop**, upgrades and rollback from 0.6.0 through 0.17.0, on-tablet Connections and named custom profiles, offline draft queue, Study mode, toolbar-synced launcher hiding, standalone PDF export, local library search, browsing and restoring multiple chats, formatted replies, launcher placement, switching and resizing both docks, saved-content review, selection accuracy and page jumps. Desktop previews don't establish hardware compatibility.

## Request decisions

Keep the issue open and notify the maintainer directly when a choice **Needs human review**. Only the disputed part is on hold.

- [#8 — Switch providers on the tablet](https://github.com/CarlSchader/inkbot/issues/8). **Scoped alternative shipped in 0.15.0:** switching saved profiles or offline demo and masked first-time API setup on the tablet (without restarting the notebook UI) are available under **provider name → Connections**. **Needs human review:** only fresh ChatGPT authorization from a phone or tablet. Use the [computer wizard](docs/manual.md#use-your-chatgpt-plan) for new ChatGPT sign-ins. The authorized flow requires a local callback, so a phone scanning a QR code would send the response back to itself. Revisit if OpenAI supports device sign-in for InkBot’s client.
- [#9 — Choose what to include](https://github.com/CarlSchader/inkbot/issues/9). **Scoped alternative chosen:** locally preview the exact saved text or crop for a visible area or drawn box, then require **Send once**. Offer whole-document text only when it fits in full; otherwise ask for a smaller selection. **Needs human review:** raw or unlimited uploads can expose unrelated notes and exceed model limits. Revisit broader uploads only with approved limits and a way to review everything shared.
- [#20 — Usage reports](https://github.com/CarlSchader/inkbot/issues/20). **Deferred — Needs human review** before revisiting in-app reporting. Report problems only through the [GitHub website](https://github.com/CarlSchader/inkbot/issues). Logging adds overhead and can capture notes, credentials or activity. No telemetry, automatic log collection or uploads. Revisit only after a privacy review of a minimal report you can inspect locally and choose to share manually.
- [#30 — Put InkBot in the notebook toolbar](https://github.com/CarlSchader/inkbot/issues/30). **2026-12-30 — Opt-in fail-open corner-launcher toolbar-sync shipped in 0.17.0; in-rail toolbar slot still blocked on safe placement.** Enable **Menu → Hide launcher with toolbar** (off by default, saved separately in `/home/root/.config/inkbot-launcher/settings.json`) to hide the top-right **InkBot** icon when the tablet’s native document toolbar collapses and restore it on expand; InkBot always fails open if a unique native toolbar cannot be detected and never closes an already-open chat panel. **Needs human review / blocked:** no supported in-rail slot above the bottom three tools was verified, and a visible gap can still receive native taps. Keep the high Ink Chat launcher as the default and fallback. Revisit an in-rail square button only when InkBot has a stable, reserved slot that displaces no native control and works with existing updaters’ pinned QMD.
- [Web search](docs/manual.md#web-search) reliability. **2026-12-28 — Maintainer approved Exa as the default search service; shipped in 0.14.0.** In 0.13, **Web search unavailable** means a failed search or unusable response, not zero matches or model refusal. An earlier DuckDuckGo check hit a challenge; the reported cause is unknown. One anonymous desktop [Exa MCP](https://exa.ai/docs/get-started/exa-mcp) test returned four dated results. Access depends on direct IPv4 and rate limits. Before the first search after an upgrade, name Exa and explain that queries can reveal private notes. Preserve **Web: Off**. No automatic fallback, other provider or new search fee is approved.

Update one entry per issue, using only non-private examples: `[issue link] — need; status and disputed scope; concern and evidence or uncertainty; safer option; maintainer decision needed or revisit criterion; outcome and date when known`.

The ideas below are tentative. No release dates or version numbers are assigned.

## Writing and study

- **Phase 1 (shipped in 0.18.0 — standalone PDF export):** Preview and save a reply as a brand-new standalone PDF document (**Tools → Save reply as PDF**), never modifying existing `.rm` notebooks.
- **Future phase:** Insert a reply directly into an existing notebook only after preview, explicit confirmation and verified `.rm` v6 write safety.

## Reliability and compatibility

Improve everyday reliability, test across tablet models and firmware versions, and polish onboarding and distribution.

## Unscheduled ideas

- **Library search — Phase 1 (shipped in 0.18.0, 100% local):** Ranked BM25 and quoted `"exact phrase"` search (**Tools → Search library** and model `search_documents` ranking) with zero network or LLM calls for local search. Future phase: opt-in semantic search across the library.
- Optional startup after reboot with a safe recovery path.
