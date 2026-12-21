# 3.8.2 runtime status

Tracking: [#1298](https://github.com/iret77/nexgenvideo/issues/1298). Contract: [migration-3.8.spec.md](ai-film-production-3.8/migration-3.8.spec.md). The 3.6.0 runtime below it is described in [its own status page](ai-film-production-3.6-runtime-status.md).

| Row | Runtime | Limits |
|---|---|---|
| S1 | `ProductionKnowledgeRevisionV1.v3_8_2` is the pin of new projects; versioned libraries, archive, phase rules and Music Video overlays | Agent cold runs on 3.8.2 have not been made |
| S2 | `VideoPromptLintV1.RuleSet`; slate schema `render-slate/v2` counts with the 3.8.2 rules | — |
| S3, S4, S12 | `SceneContinuityPlanV1` with the Shot List, `ScenePlanWaiverV1`, findings `CUT_WITHOUT_CHANGE`, `REPEATED_COVERAGE`, `SCENE_VIDEO_MODELS_MIXED` | The angle change is stated by the plan, not computed |
| S5, S9 | `TakeReview.requirements`, range protection, `TakeRepairPlan.RevisionNote` | The user judges the take; the agent does not see it |
| S6 | `ProductionCutChecksV1` on the rendered review film | Thresholds are provisional; light is compared on whole pictures. The gate applies to export and delivery, because film review follows Render approval |
| S7 | Additional `FrameAudit` keys, inspection in tiles at source resolution, audits per recorded candidate | Bible sheets have no audit yet |
| S8 | `ProviderContentRefusal`, `provider-refusals.jsonl`, holds in the batch | Typed for fal, Runway and Higgsfield. The route test cannot run before Render, because workflow V2 generates video only there |
| S10 | Fixed sides from the plan in still audits and take reviews; mirrored clips ask for a decision | — |
| S11, S13 | Phase rules for Generic, Music Video and other packs | Guidance, not a gate |

No paid generation has exercised a 3.8.2 route.
