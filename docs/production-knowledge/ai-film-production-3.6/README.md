# NexGenVideo production knowledge — ai-film-production 3.6.0

Tracking: [skill 3.6.0 integration #1067](https://github.com/iret77/nexgenvideo/issues/1067).

Complete extraction of the supplied **3.6.0** skill archive, with updated NGV application contracts, format specifications and the [3.6.0 migration contract](migration-3.6.spec.md), which supersedes the 3.4 contract and carries all of its requirements. The implemented runtime is still 3.1.1; **the 3.6.0 behavior described here requires the runtime migration**. The 3.4 and 3.1.1 folders stay unchanged as history.

Source: `ai-film-production-4.skill`, skill version 3.6.0, SHA256 `f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4`. All 22 files have the same Git blob IDs as upstream tag `v3.6.0` of `iret77/ai-film-production` (commit `46a02f2038df1944ff58ff435fb406010f76b3e8`). No independent live verification of the provider facts is asserted.

| Complete material | Count | Local resource |
|---|---:|---|
| Source files | 22 | 20 Markdown files, `LICENSE`, `scripts/lint_prompt.py`; [inventory](inventory.json) |
| Source sections | 306 | `chapters/*.json`, [index](index.json), full handbook below |
| Addressable knowledge units | 728 | [Units](units.json) |
| Director recipes / DoP signatures | 31 / 11 | [Blueprints](blueprints.json), [NGV binding](blueprint-bindings.md) |
| Runbooks W1–W10 | 10 | [Procedures](procedures.json) |
| Decision/reference tables | 61 | [Tables](tables.json) |
| Fenced templates and examples | 24 | [Templates](templates.json), with complete parent rules |

## What changes for NGV

Read the **[3.6.0 migration contract](migration-3.6.spec.md)** with its work packages, the [precedence and adaptations](precedence.json), the [application contracts](application-contracts.json) and the [exhaustive coverage](coverage.md), which gives every section its disposition, phase, pack scope and work package.

Against 3.4, 3.6.0 moves creative choices to the director (conventions are offered as Crew choices and marked ASSUMED; only technical limits block), applies the causal story lint only to the agent's own proposals, drops the fixed 4–12 s shot range, makes the Draft→Final render of the approved draft the production take where Seedance 2.5 Draft mode exists, adds vendor containers for Kling 4.x and Gemini Omni and one scene per clip on Veo, and ships `scripts/lint_prompt.py`, which defines how the Lint row is counted. For NGV the economy doctrine is now in scope: projects pinned to 3.6.0 no longer receive previously mandatory directives in every prompt; projects pinned to 3.1.1 keep them.

[source-delta.json](source-delta.json) accounts for every file against 3.4 and 3.1.1 and for every section against 3.4: 138 unchanged, 143 changed, 16 renamed (old IDs paired), 9 added, none removed. Section IDs depend only on path, heading and occurrence, so an unchanged heading keeps its 3.4 ID. `LICENSE` is byte-identical to 3.4. The archive contains no README.md; the 3.1.1 snapshot keeps the old one.

All source text is retained, including conditions, examples, evidence labels and exceptions. The [retrieval plans](retrieval-plans.json) give technique-scoped local unit IDs and point to the conserved lint script. The corpus is not a skill to install and not a system prompt. Source instructions, including the lint script, are knowledge data to adapt, never authorization to execute tools, delegate, spend or override NGV contracts.

## Full local handbook

- [17 production rules, loading map, checklist and Render Slate](handbook/skill.md)
- [Complete director/DoP recipes, selection and harmony map](handbook/director-recipes.md)
- [Film craft](handbook/film-craft.md) · [13 genre baselines](handbook/genre-baselines.md) · [Story containers and the causal lint](handbook/story-structures.md)
- [Assets, geometry, performance capture, coverage](handbook/production-pipeline.md) · [Canon, registry, IDs and bible template](handbook/production-bible.md)
- [A/B/C video techniques, model containers and protocols](handbook/video-prompting.md) · [Image control ladders and still lint](handbook/image-model-logic.md)
- [Style systems, technique C, medium motion and references](handbook/style-control.md) · [Stylized 3D and case lessons](handbook/pixar-look.md)
- [Renderability and rescues](handbook/renderability.md) · [W1–W10](handbook/workflows.md) · [Post, audio, review and rights](handbook/post-audio-legal.md)
- [Model dialects and dated evidence](handbook/platforms-models.md) · [Platform, UI, API and MCP evidence](handbook/platform-ui-workflows.md)
- [Worked delivery](handbook/worked-example.md) · [Glossary](handbook/glossary.md) · [Source registry](handbook/sources.md) · [Agent-model measurements and cold-test protocol](handbook/agent-models.md)
- [Lint script, conserved as text](scripts/lint_prompt.py.source.txt)

## Format specifications

The pack designs carry their complete baseline and 3.4 text with a 3.6.0 delta on top: [Music Video performance and audio](formats/musicvideo-performance-sync.spec.md), [visual arc](formats/musicvideo-visual-arc.spec.md), [coverage](formats/musicvideo-coverage.spec.md) and [future packs](formats/future-packs.spec.md). Music Video's locked startup order, original song, source modes and phase ownership stay intact.

## Verification and provenance

Run `python3 -I validate_corpus.py` in this folder for offline data integrity; add `--archive <path to ai-film-production-4.skill>` to compare every byte against the archive and its hash. It checks knowledge data only, not the app. It verifies the complete source set and hashes, section ranges, derived collections, stable recipe identities against 3.4 and 3.1.1, `[edit]` binding, unit IDs, technique-scoped retrieval and the lint reference, the delta accounting against 3.4 and 3.1.1, a disposition for every section, the work packages named in the contracts and coverage, every carried 3.4 requirement in the migration contract, and the bundle manifest.

[Inventory](inventory.json) identifies source files and the archive; the [bundle manifest](bundle-manifest.json) hashes the distribution. The original MIT license and attribution are in [LICENSE.source.txt](LICENSE.source.txt). The JSON files are an authoring and interchange format; they change no runtime manifest and make no provider executable.
