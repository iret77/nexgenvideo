# 3.6.0 runtime migration status

Tracking: [skill 3.6.0 integration #1067](https://github.com/iret77/nexgenvideo/issues/1067). Contract: [migration-3.6.spec.md](ai-film-production-3.6/migration-3.6.spec.md). This page states what the runtime does for a project pinned to knowledge 3.6.0 and what is still open, on the integration branch with WP1–WP10 and the Higgsfield CIMD fix merged. None of this has run yet: the tests named here run only in GitHub Actions, and no paid generation has exercised a 3.6.0 route.

## Execution authority and dated evidence (R17, 3.4-§7)

Vendor facts in the skill (models, modes, endpoints, prices, dates, legal status) are evidence. They are retrievable, they never execute.

- **Evidence records.** `ProductionKnowledgeEvidenceV1` (engine) is the evidence view over the 3.6.0 retrieval archive. A record is evidence exactly when the archive marks it `dated-evidence-not-executable`, and the bundler marks exactly the sections that `coverage.md` disposes as evidence, with their units, tables and templates: the dated platform-ui-workflows sections, platforms-models ch. 13 (historical Cinema Studio notes), sources, agent-models, renderability §6, post-audio-legal ch. 20, production-pipeline ch. 5b with "Higgsfield perspective tools", and pixar-look §10. The verification gate, the mandatory route declaration and the MCP execution gate are rules, and platforms-models ch. 13b and the ch. 21 prompt-language profiles are doctrine, so they are guidance; worked examples are neither evidence nor project canon. Each record carries its domain (`platform`, `model`, `legal`, `sources`, `agent-models`), the ISO days it states (or its section's, `dateScope`), the version-ledger keys it names (`HF-MCP@2026-12-10`), the source's confidence labels (🟢 verified, 🟡 single source, 🔴 marketing claim, ⚠️ conflict, [PP] first-party), `executable: false` and the host-computed receipt of its exact bytes.
- **Retrieval.** `get_production_knowledge` operation `evidence` lists evidence sections per domain, searches every evidence record with `query`, or reads one record by ID or citation with its receipt; it refuses a guidance record. A plain `read` of an evidence record appends the same evidence line. Both state that a model, mode, route, price or limit in the text enables nothing.
- **Route declaration.** `GenerationRouteDeclaration` writes the skill's RECEIPT line for a generation package from its `GenerationRouteReceipt` alone: platform → access route (API or MCP, the receipt's transport) → tool or endpoint → model · operation, then the receipt state. `live-checked <day>` appears only when the receipt holds a live catalog check of exactly this target. Otherwise the line cites the newest stored ledger key of the same prefix from the 3.6.0 evidence as `from reference <KEY> (checked <day>), not live-checked this session`, or says that no stored receipt exists (fal API, Runway API and other prefixes the skill's ledger does not name). The Render Slate's `Run in` row is this line. A stored key never upgrades a route to live-checked, and `CatalogCapabilityRuntime` with the live catalog stays the only execution authority.
- **Runtime ledger.** The 3.4 runtime ledger is not repeated as a separate file: every archive record already carries its consumers, intended consumers, disposition and digest, and the evidence view adds dates and confidence at read time.

The archive, `coverage.md` and the evidence view agree by construction: the evidence view has no section list of its own, and `scripts/test_production_knowledge_archive.py` fails when the committed archive is not the bundle of the corpus.

## Cold fixtures for both agent backends (3.4-A7)

`Tests/NexGenEngineTests/Fixtures/production-knowledge-cold-3.6/cold-tests.json` adapts the skill's cold-test protocol (agent-models, "The cold-test protocol") to NGV's local retrieval. One harness text for every backend and model; the selectable backends Claude Code (tools over NGV's MCP server) and Anthropic API (host round trip) both receive the same `get_production_knowledge` definition and executor. Three cases:

| Case | Protocol test | Machine-decided by `ProductionKnowledgeColdTestV1.evaluate` | Left to an independent judge |
|---|---|---|---|
| `intake-retrieval` | Intake test | Exactly the loading map's reads for the frame (W1, ch. 23a, the horror baseline, W7), none of the excluded ones (renderability §6 while a video model is named, technique chapters); ASSUMED defaults, bible B1, the three-technique menu and the draft offer named | one grouped question; the recommendation's reason; no story content filled in |
| `prompt-lint` | Prompt test | W3, the Caption Spine chapter, renderability §2–3 and the platform section read; no other technique's chapter (its shared lint units allowed); the slate's Lint row survives a native recount of the fenced prompt, which passes; Crew choices in two halves; a receipt state; a risk register; only registered `@tags` | cause before reaction; the risk register's rescues; nothing beyond the canon |
| `dialogue-canon` | Dialogue test | as above for technique B, plus: the canon line exactly once, one audio notation (quoted prose or the ByteDance symbols), the music exclusion as a plain sentence, a speech count lock naming the line's word count | the line's speaker; the voice as one conditions statement |

Reads count only through receipts that match the archive; a self-reported reading list is checked against them, never trusted. Any generation, upscale or approval tool call fails a run. The oracle is tested against the source's own worked example (§3b passes the prompt test) and against false Lint rows, forged receipts, other-technique reads, unregistered tags and each dialogue break.

**Not yet run:** the live cold runs themselves. They spend agent tokens on both backends; the existing paid agent workflow (`agent-backend-live-acceptance.yml`, one approval per dispatch) does not run these fixtures yet. Per migration decision 7 that need goes to the integration coordinator. Until then the fixtures prove the oracle and the host retrieval path, not an agent's behavior.

## Requirements

| Req | Runtime status | Work package |
|---|---|---|
| R1 pin and per-version resources | merged on this branch | WP1 |
| R2 loading map and read plans | merged on this branch | WP2 |
| R3 technique state | merged on this branch | WP3 |
| R4 economy doctrine in the compiler and gates | merged on this branch | WP4 |
| R5 version-scoped agent text | merged on this branch | WP4 |
| R6 native video and still lint | merged on this branch, conformance fixtures from the conserved script | WP5 |
| R7 Render Slate on the generation package | merged on this branch; `Run in` from the route declaration | WP5, WP10 |
| R8 iteration threshold and repair | merged on this branch | WP6 |
| R9 drafts and Draft→Final production take | merged on this branch. Draft→Final is catalog-gated and has no transport yet: `PipelineProductionTakeGate.draftToFinalTransports` is empty, so even where the catalog lists Draft mode the production take is a new generation of the locked prompt with its own approval | WP6 |
| R10 asset-swap re-draft | merged on this branch | WP6 |
| R11 dialects and vendor containers | merged on this branch: technique layouts, Veo one scene per clip and camera duty, Seedance audio in one notation, one Kling 4.x style exclusion. The Kling 4.x and Gemini Omni containers are catalog-gated: they apply only to a model a live catalog route names; `catalog/models.json` lists neither model; whether a provider catalog offers one is not verified | WP7 |
| R12 story authorship and causality | merged on this branch (`StoryCausalityAuthorshipV1`; treatment variants count as agent proposals) | WP8 |
| R13 creative-authority consumers | merged on this branch (`ProductionStyleAdvisorV2` proposals and tensions, `ProductionStyleDeviationLogV1`) | WP8 |
| R14 identity references and sheets | merged on this branch (identity-reference rule, `ProductionSheetOrderGateV1`) | WP8 |
| R15 renderability assessment | merged on this branch (text exceptions, the two new failure classes, one lighting fragment per film) | WP8 |
| R16 audio intent | merged on this branch (ElevenLabs stability as a director control in `CharacterVoiceProfileV1`) | WP8 |
| R17 evidence never executable | as described above | WP10 |
| R18 Higgsfield MCP CIMD | handled outside this migration and merged here: provider OAuth identifies NGV by a Client ID Metadata Document where the server advertises `client_id_metadata_document_supported`, and registers dynamically only otherwise; the evidence (`HF-MCP@2026-12-09`, DCR off on 2027-01-01) stays retrievable. Not live-verified: no sign-in has run against Higgsfield with the document, and the document URL (`pages/oauth/client-metadata.json` on GitHub Pages) is published only by the Pages workflow on `main` | separate fix |
| 3.4-A1 coverage | `coverage.md` complete, checked by `validate_corpus.py`; runtime wiring per row above | WP1–WP10 |
| 3.4-A6 Music Video ownership and startup order | merged on this branch; the pack version stays 0.6.0 (the locked harness tuple), 3.6.0 behavior keys on the project pin | WP9 |
| 3.4-§7 evidence | evidence view and route declaration above; no 3.6.0 model, mode or surface executes from the text, only from the live catalog | WP7, WP10 |
| 3.4-A7 cold fixtures | fixtures and oracle done; live runs not run | WP10 |

## Open items

- Live verification: the cold runs above, a Higgsfield sign-in through the Client ID Metadata Document, and a 3.6.0 render on a live-checked route have not run.
- Catalog-gated features stay inert until the live catalog offers them: Kling 4.x and Gemini Omni containers, Draft→Final (which additionally needs a transport that sends the draft reference).
- Native test inventories (migration hazard 2) need no regeneration: `scripts/fixtures/compiled-app-native-inventory.json` and `scripts/fixtures/app-cohort-native-inventory.json` pin fixed historical app sources, and `scripts/compiled_app_release.py` reads them only for a compiled-product continuation.
