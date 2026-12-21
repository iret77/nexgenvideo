# NexGenVideo production knowledge — ai-film-production 3.8.2

Tracking: [skill 3.8.2 integration #1298](https://github.com/iret77/nexgenvideo/issues/1298).

Complete extraction of the published **3.8.2** skill archive, with the [3.8.2 migration contract](migration-3.8.spec.md), which adds the changes since 3.6.0 to the [3.6.0 contract](../ai-film-production-3.6/migration-3.6.spec.md) and keeps its work packages. The 3.6.0, 3.4 and 3.1.1 folders stay unchanged as history. [Application contracts](application-contracts.json), [precedence](precedence.json), [blueprint bindings](blueprint-bindings.md) and the [format specifications](formats/) are carried from 3.6.0; their 3.8.2 changes come with the migration contract.

Source: `ai-film-production.skill`, skill version 3.8.2, SHA256 `aa90da709b973d60e10fa7b9d8faffe0cacd586779a2337a4f15c5e1b18e3e98`, identical to upstream tag `v3.8.2` of `iret77/ai-film-production` (commit `d2b403dd01d8ebe5d51b25cffb836dbc404aa806`). No independent live verification of the provider facts is asserted.

| Complete material | Count | Local resource |
|---|---:|---|
| Source files | 25 | 21 Markdown files, `LICENSE`, three scripts; [inventory](inventory.json) |
| Source sections | 325 | `chapters/*.json`, [index](index.json), full handbook below |
| Addressable knowledge units | 893 | [Units](units.json) |
| Director recipes / DoP signatures | 31 / 11 | [Blueprints](blueprints.json), [NGV binding](blueprint-bindings.md) |
| Runbooks W1–W10 | 10 | [Procedures](procedures.json) |
| Decision/reference tables | 77 | [Tables](tables.json) |
| Fenced templates and examples | 30 | [Templates](templates.json), with complete parent rules |

## What changes against 3.6.0

[source-delta.json](source-delta.json) accounts for every file and every section against 3.6.0: 236 sections unchanged, 67 changed, 3 renamed (old IDs paired), 19 added, none removed. New files: `references/direction-examples.md`, `scripts/check_review.py` and `scripts/check_revision.py`; `scripts/lint_prompt.py` changed. `director-recipes.md`, `genre-baselines.md`, `platforms-models.md`, `story-structures.md` and `LICENSE` are byte-identical to 3.6.0. The archive contains no README.md.

The [exhaustive coverage](coverage.md) gives every section its disposition, phase, pack scope and work package. Unchanged sections carry their 3.6.0 row; the rows of changed, renamed and added sections were decided from the 3.8.2 text. `direction-examples.md` is documentation: neither dated evidence nor project canon.

All source text is retained, including conditions, examples, evidence labels and exceptions. The [retrieval plans](retrieval-plans.json) give technique-scoped local unit IDs and point to the conserved lint script. The corpus is not a skill to install and not a system prompt. Source instructions, including the three scripts, are knowledge data to adapt, never authorization to execute tools, delegate, spend or override NGV contracts.

## Full local handbook

- [Production rules, loading map, checklist and Render Slate](handbook/skill.md)
- [Complete director/DoP recipes, selection and harmony map](handbook/director-recipes.md) · [Published direction examples](handbook/direction-examples.md)
- [Film craft](handbook/film-craft.md) · [13 genre baselines](handbook/genre-baselines.md) · [Story containers and the causal lint](handbook/story-structures.md)
- [Assets, geometry, performance capture, coverage](handbook/production-pipeline.md) · [Canon, registry, IDs and bible template](handbook/production-bible.md)
- [A/B/C video techniques, model containers and protocols](handbook/video-prompting.md) · [Image control ladders and still lint](handbook/image-model-logic.md)
- [Style systems, technique C, medium motion and references](handbook/style-control.md) · [Stylized 3D and case lessons](handbook/pixar-look.md)
- [Renderability and rescues](handbook/renderability.md) · [W1–W10](handbook/workflows.md) · [Post, audio, review and rights](handbook/post-audio-legal.md)
- [Model dialects and dated evidence](handbook/platforms-models.md) · [Platform, UI, API and MCP evidence](handbook/platform-ui-workflows.md)
- [Worked delivery](handbook/worked-example.md) · [Glossary](handbook/glossary.md) · [Source registry](handbook/sources.md) · [Agent-model measurements and cold-test protocol](handbook/agent-models.md)
- Scripts, conserved as text: [lint](scripts/lint_prompt.py.source.txt), [review record](scripts/check_review.py.source.txt), [revision check](scripts/check_revision.py.source.txt)

## Verification and provenance

Run `python3 -I validate_corpus.py` in this folder for offline data integrity; add `--archive <path to ai-film-production.skill>` to compare every byte against the archive and its hash. It checks knowledge data only, not the app. It verifies the complete source set and hashes, section ranges, derived collections, stable recipe identities against 3.6.0, 3.4 and 3.1.1, `[edit]` binding, unit IDs, technique-scoped retrieval and the lint reference, the delta accounting against 3.6.0, a disposition for every section, the work packages named in the contracts and coverage, the carried 3.6.0 work packages in the migration contract, and the bundle manifest.

The mechanical files are produced by `scripts/extract_production_knowledge_corpus.py` from the archive and the previous corpus; the hand-written fields (kind and consumer contract per new section, coverage rows, contracts) are decisions, carried by section ID.

[Inventory](inventory.json) identifies source files and the archive; the [bundle manifest](bundle-manifest.json) hashes the distribution. The original MIT license and attribution are in [LICENSE.source.txt](LICENSE.source.txt). The JSON files are an authoring and interchange format; they change no runtime manifest and make no provider executable.
