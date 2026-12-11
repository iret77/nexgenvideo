# 3.6.0 runtime migration status

Tracking: [skill 3.6.0 integration #1067](https://github.com/iret77/nexgenvideo/issues/1067). Contract: [migration-3.6.spec.md](ai-film-production-3.6/migration-3.6.spec.md). This page states what the runtime does for a project pinned to knowledge 3.6.0 and what is still open. It was written with work package WP10 on top of WP1–WP6; WP7, WP8 and WP9 were not merged at that point, and their rows say so. None of this has run yet: the tests named here run only in GitHub Actions.

## Execution authority and dated evidence (R17, 3.4-§7)

Vendor facts in the skill (models, modes, endpoints, prices, dates, legal status) are evidence. They are retrievable, they never execute.

- **Evidence records.** `ProductionKnowledgeEvidenceV1` (engine) is the evidence view over the 3.6.0 retrieval archive. A record is evidence when the archive marks it `dated-evidence-not-executable` (platform-ui-workflows, platforms-models, sources, agent-models) or when it belongs to a section that `coverage.md` disposes as evidence although its contract is guidance: renderability §6, post-audio-legal ch. 20, production-pipeline ch. 5b, its subsection "Higgsfield perspective tools" and pixar-look §10. Each record carries its domain (`platform`, `model`, `legal`, `sources`, `agent-models`), the ISO days it states (or its section's, `dateScope`), the version-ledger keys it names (`HF-MCP@2026-12-10`), the source's confidence labels (🟢 verified, 🟡 single source, 🔴 marketing claim, ⚠️ conflict, [PP] first-party), `executable: false` and the host-computed receipt of its exact bytes.
- **Retrieval.** `get_production_knowledge` operation `evidence` lists evidence sections per domain, searches every evidence record with `query`, or reads one record by ID or citation with its receipt; it refuses a guidance record. A plain `read` of an evidence record appends the same evidence line. Both state that a model, mode, route, price or limit in the text enables nothing.
- **Route declaration.** `GenerationRouteDeclaration` writes the skill's RECEIPT line for a generation package from its `GenerationRouteReceipt` alone: platform → access route (API or MCP, the receipt's transport) → tool or endpoint → model · operation, then the receipt state. `live-checked <day>` appears only when the receipt holds a live catalog check of exactly this target. Otherwise the line cites the newest stored ledger key of the same prefix from the 3.6.0 evidence as `from reference <KEY> (checked <day>), not live-checked this session`, or says that no stored receipt exists (fal API, Runway API and other prefixes the skill's ledger does not name). The Render Slate's `Run in` row is this line. A stored key never upgrades a route to live-checked, and `CatalogCapabilityRuntime` with the live catalog stays the only execution authority.
- **Runtime ledger.** The 3.4 runtime ledger is not repeated as a separate file: every archive record already carries its consumers, intended consumers, disposition and digest, and the evidence view adds dates and confidence at read time.

Known divergence, kept deliberately: 16 sections are evidence in the archive's per-contract disposition while `coverage.md` names a runtime consumer for them: the verification gate, the mandatory route declaration and the MCP execution gate (consumer: the route receipt and the declaration above), "Seedance 2.5 Draft Mode and Flash" (WP6), the Higgsfield MCP tool inventory (R18) and eleven platforms-models sections with the cross-model syntax profiles (WP7). They stay labeled as evidence when read, because their vendor facts are dated; the archive itself is unchanged.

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
| R9 drafts and Draft→Final production take | merged on this branch, catalog-gated | WP6 |
| R10 asset-swap re-draft | merged on this branch | WP6 |
| R11 dialects and vendor containers | pending, not merged at this writing | WP7 |
| R12 story authorship and causality | pending, not merged at this writing | WP8 |
| R13 creative-authority consumers | pending, not merged at this writing | WP8 |
| R14 identity references and sheets | pending, not merged at this writing | WP8 |
| R15 renderability assessment | pending, not merged at this writing | WP8 |
| R16 audio intent | pending, not merged at this writing | WP8 |
| R17 evidence never executable | as described above | WP10 |
| R18 Higgsfield MCP CIMD | handled outside this migration and merged here: provider OAuth identifies NGV by a Client ID Metadata Document where the server advertises `client_id_metadata_document_supported`, and registers dynamically only otherwise; the evidence (`HF-MCP@2026-12-09`, DCR off on 2027-01-01) stays retrievable | separate fix |
| 3.4-A1 coverage | `coverage.md` complete, checked by `validate_corpus.py`; runtime wiring per row above | WP1–WP10 |
| 3.4-A6 Music Video ownership and startup order | pending, not merged at this writing | WP9 |
| 3.4-§7 evidence | evidence view and route declaration above; the new 3.6.0 profiles and surfaces stay evidence until verified live | WP7, WP10 |
| 3.4-A7 cold fixtures | fixtures and oracle done; live runs not run | WP10 |

## Open items for the integration

- Native test inventories (migration hazard 2): `scripts/fixtures/compiled-app-native-inventory.json`, `scripts/fixtures/app-cohort-native-inventory.json` and the counts in `scripts/compiled_app_release.py` pin test IDs with line numbers; they must be regenerated once after all work packages are merged.
- `application-contracts.json`: no contract lists `RenderSlate` as a planned consumer. The `evidence` contract still names `RouteReceiptV1` as planned; its consumer is now `GenerationRouteReceipt` through `GenerationRouteDeclaration`. Moving it to `runtimeConsumers` changes the archive's `intendedConsumers` and therefore its bytes, so it belongs with the one archive regeneration and the `bundle-manifest.json` update at integration.
