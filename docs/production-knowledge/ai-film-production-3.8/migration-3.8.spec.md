# Migration contract: ai-film-production 3.8.2

Tracking: [#1298](https://github.com/iret77/nexgenvideo/issues/1298). This contract adds the skill changes from 3.6.0 to 3.8.2 to the implemented [3.6.0 migration](../ai-film-production-3.6/migration-3.6.spec.md). Every 3.6.0 requirement stays in force for projects pinned to 3.8.2 unless a row below replaces it.

## Source identity

Skill version **3.8.2**, published archive `ai-film-production.skill`, SHA256 `aa90da709b973d60e10fa7b9d8faffe0cacd586779a2337a4f15c5e1b18e3e98`, identical to upstream tag `v3.8.2` of `iret77/ai-film-production` (commit `d2b403dd01d8ebe5d51b25cffb836dbc404aa806`).

## Decisions applied

1. **Blueprint, not a copy.** The know-how goes into typed artifacts, gates, lints and phase rules. No skill text is used as a system prompt.
2. **Shared workflow first.** Generic and Music Video run the same production workflow V2 and its host gates. Every change below lands there once. Music Video adds only pack policy: song, master track, beat-bound cuts.
3. **Pins.** New projects pin 3.8.2. Projects on 3.6.0 and 3.1.1 keep their checks and compiled prompt bytes. Every new check asks `ProductionKnowledgeRevisionV1.appliesEvidenceDoctrine`.
4. **ABI.** No stored property is added to a public value type that crosses the pack boundary. New engine data uses new types; host-internal records gain optional fields that keep old bytes when nil.
5. **Evidence is not execution.** Models and modes run only through the live catalog.
6. **The director decides.** Waivers, jump cuts and accepted deviations are the director's recorded decisions. The agent proposes and never grants them.
7. **Provisional thresholds stay marked.** The picture-similarity ceiling (0.98) and the light tolerance (15 of 255 levels) are uncalibrated house values of the skill. A measured value never clears an action, framing or state check on its own.

## Runtime changes

| ID | Skill 3.8.2 | NGV consumer | Phase | Acceptance |
|---|---|---|---|---|
| S1 | Version 3.8.2 | `ProductionKnowledgeRevisionV1.v3_8_2`, versioned libraries and archive, phase rules, Music Video overlays | all | A new Generic and a new Music Video project pin 3.8.2 and receive its rules; a 3.6.0 project is byte-identical. |
| S2 | Lint 3.8.2 (`lint_prompt.py`, ch. 12h) | Video lint selected by the slate's schema; technique C list carries the music exclusion | frames, render | Native result equals the conserved 3.8.2 script on every fixture; stored 3.6.0 slates still verify. |
| S3 | Rule 1, B7, W10 stage 3: one continuity plan per scene before motion | `SceneContinuityPlanV1`, written with the Shot List, approved at its gate; `ScenePlanWaiverV1` for the director's waiver | shotlist, sanity | A 3.8.2 Shot List without a plan or waiver for a scene with generated shots cannot be approved. |
| S4 | W5 boundary test, no repeated or redone action | Boundary rows in the plan; findings in `ProductionPlanAuditV1` | shotlist, sanity | A cut with neither a size nor an angle change is an error unless the approved Shot List carries the director's exception for exactly that cut. The Shot List shows the exception as such, and its approval grants it. |
| S5 | B7 action evidence, ch. 19 pass 3 | `TakeReview.requirements`: one result per acceptance criterion of the shot | render | A take with a missing, open or rejected required result cannot be selected. The part used in the film keeps every frame of a required action; a result that holds throughout, such as composition or light, only has to stay visible. |
| S6 | Ch. 19 cut similarity, light measurement, cut sign-off | `ProductionCutChecksV1` beside the sequence review | render (assembly), export | Every picture cut of the reviewed film has a measurement and a director verdict; a near-duplicate without a recorded exception blocks. |
| S7 | Ch. 19 still sign-off | Additional `FrameAudit` keys for 3.8.2 projects, always with an observation receipt | frames | A still, and every corrected version of it, needs a new full audit. |
| S8 | W10 stage 3 route test, B1b, ch. 20 | Typed moderation refusals and an append-only refusal log; dependent items of the same shot hold | references, frames, render | A refusal is recorded as such, never counted as an iteration, never resubmitted or rerouted by the host. |
| S9 | B4b, W5, rule 15 | `TakeRepairPlan` keeps protected passages, fault, hypothesis and check; literal comparison before dispatch | render | A repaired prompt that lost a protected passage is not sent. A video prompt may grow only with a recorded need. |
| S10 | Side-bound details, mirror checklist (ch. 19, renderability §2) | Fixed sides in the continuity plan, a still key and a take result derived from them; mirroring a generated clip is flagged | references, frames, render | A detail on the wrong side rejects the still or take. |
| S11 | W3 light and view references (#66) | V2 never attaches a neighbouring shot's frame to a new view; phase rules name plate or light patch instead | frames, render | Covered by the existing V2 reference plan and stated in the rules. |
| S12 | Ch. 14b, ch. 11: 2.6 has no Draft; no mixing inside a scene | Finding in `ProductionPlanAuditV1` when generated shots of one scene use different video models | sanity | The finding names both models and the scene. |
| S13 | Rule 2 peak ending, ch. 17 trim, match cut, direct render, blockout and animatic by default, cadence check | `ProductionKnowledgePhaseRulesV1` 3.8.2 rules | storyboard to assembly | The rules reach Generic and Music Video in the phase that uses them. |

## Not taken over

- `check_review.py` and `check_revision.py` are not executed. Their decisions are S5, S6 and S9.
- The skill's one-table bible is not a second source of truth; the plan binds to the approved Shot List.
- Music Video 0.5.x workflows (V1) are not extended. They never pin 3.8.2.
- Draft→Final stays without a transport: the V2 workflow has no draft phase yet. fal, Runway and Higgsfield offer the operation for Seedance 2.5 only.

## Interfaces

```swift
// Engine/Sources/NexGenEngine/Production/SceneContinuityPlanV1.swift
public struct SceneContinuityPlanV1: Codable, Sendable, Equatable {
    // schema, projectID, planRevision (the Shot List revision), planSHA256 (hash of the bound projection file)
    public let scenes: [SceneContinuityV1]      // scene ID, ground plan, time/weather/light, lines per shot
    public let boundaries: [SceneBoundaryV1]    // one per adjacent shot pair of the plan
}
public struct SceneShotContinuityV1 {           // shot ID, framing size, camera position on the plan, background,
    public let extras: [SceneExtrasV1]          // count, place, activity
    public let fixedSides: [SceneFixedSideV1]   // subject ID, detail, side of the body (left | right)
}
public struct SceneBoundaryV1 {                 // outgoing and incoming shot ID, kind (cut | continuation | ellipsis)
    public let changesCameraAngle: Bool         // about 30° or more around the subject
    public let handover: String                 // what carries over and which phase of the action resumes
    public let directedException: String?       // the director's words for a jump cut at exactly this cut
}
public enum SceneContinuityPlanStoreV1 {        // load(dataRoot:), requireCurrent(projection:dataRoot:), waivers
}
```

`SceneContinuityPlanStoreV1.loadIfPresent(dataRoot:)` is what the still audit, the take review and the cut checks read. It returns nil for older pins and waived scenes; consumers then use the Shot List alone.

## Work packages

### WP11 Revision, archive, phase rules and overlays
S1, S11, S13. `ProductionKnowledgePinV1`, `ProductionKnowledgePhaseRulesV1`, `AgentInstructions`, tool texts naming "3.6.0 only", `GenerationRenderSlate` archive revision, `revisions/3.8.2/phases/` of Music Video, corpus and bundles.

### WP12 Lint and slate
S2. `VideoPromptLintV1`, `RenderSlateV1`, `VideoPromptDialectCompilerV1` technique C list, conformance fixtures.

### WP13 Scene continuity plan
S3, S4, S12 and the planning half of S10. New engine artifact, `write_shotlist` input, Shot List gate and lineage, plan audit, waiver decision, plan display.

### WP14 Take evidence and protected repairs
S5, S9, the take half of S10, range protection. `TakeReview`, `ReviewedTakeRange`, `TakeRepairPlan` and their views.

### WP15 Cut checks
S6. Measurement on the rendered review film, `ProductionCutChecksV1`, sequence review and export gate, sequence review view.

### WP16 Still sign-off
S7 and the still half of S10. `FrameAuditExpectations`, audit receipts, frame review view.

### WP17 Moderation refusals and route test
S8. `FalClient`, `RunwayClient`, `MCPGenerationLifecycle`, batch journal, refusal log, agent text.

## Carried 3.6.0 work packages

Sections that did not change keep the consumer and work package of the 3.6.0 contract.

### WP1 Versioned resources, loader and project pin
### WP2 Retrieval, tool and read plans
### WP3 Technique and canon state
### WP4 Compiler economy and version-scoped agent text
### WP5 Native lint and Render Slate
### WP6 Iteration, drafts and production take
### WP7 Dialects and containers
### WP8 Planning and creative-authority consumers
### WP9 Packs: Generic, Music Video, fixture, future packs
### WP10 Evidence, routes and agent evaluation

## Acceptance for the implementation

- `validate_corpus.py` passes for 3.8.2 and 3.6.0; materialization, archive and lint-conformance tests pass.
- Tests cover each S row with one accepted and one refused case, for a 3.8.2 project, and show that a 3.6.0 project does not run the new check.
- Compile, engine and app unit tests, and the external pack load pass in GitHub Actions.
- No paid generation is run for this migration.
