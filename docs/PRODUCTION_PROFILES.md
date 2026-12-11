# Production profiles

Production profiles are reusable filmmaking doctrine owned by `NexGenEngine`. Format packs activate
and compose them; they do not copy their prompts, schemas, or checks. Native Core V2 production
uses the same engine profiles under its explicit host-owned workflow declaration.

## Boundary

- A **profile** applies across formats and owns phase guidance plus deterministic sanity checks.
- A **pack** owns category-specific knowledge, phase order, intake, analysis, patterns, and policy.
- Model capability claims remain in the provider/model catalog. A profile contains only stable
  production constraints, never claims tied to one vendor or model version.
- Pack-owned deterministic Sanity may consume a versioned capability projection of that host truth;
  it is data rather than profile doctrine, resolves provider aliases, and fails closed when stale or
  invalid.

`EngineRegistry.registerProductionProfile` is the composition boundary. Activations use generic
project metadata so the engine does not learn pack-specific concepts.

## Standard profiles

### `generative_film`

Always active for the musicvideo pack and reusable by any pack that generates moving images.

- Build named style, character, location, prop, geometry, and reverse-view anchors before shot
  execution. Rough V2 Storyboard sketches precede that production-asset stage.
- Plan one primary action and one coherent camera plan per generated shot. Resolve visible-character
  and reference capacity from the selected route's effective capability profile; an ensemble
  contributes its declared `member_count`, not one reference.
- Anchor generated character blocking through a non-empty `production_plan.blocking_anchors` entry
  exactly naming one of the shot's `prop_refs` or `visible_zones`; keep its spatial relationship in `character_blocking.relation_to_set`.
  Screen direction alone is not an anchor.
- Legacy shot planning resolves duration from the selected route's effective capability profile.
  A shot outside that route's reliable range declares the material risk and a rescue or selects
  another route. In V2, approved Storyboard/Animatic timing owns editorial duration. The route and
  execution plan must satisfy it or the user explicitly revises the plan; native generation duration
  and source-in remain separate execution fields and never silently rewrite editorial timing.
- Rate renderability `green`, `yellow`, or `red`; every yellow/red shot declares risks and a rescue cut.
- Persist continuity locks and match-action cues instead of relying on prompt prose.

### `narrative_storytelling`

Active when project metadata declares `concept_type` as `narrative` or `hybrid`.

- Every planned generated or AI-enhanced shot declares a narrative beat: establish, action, reaction,
  detail, transition, performance, or atmosphere. Imported footage remains planless production truth.
- Planned narrative sequences of three or more shots make context and consequence visible around an
  action beat rather than explaining them in prose. Performance/atmosphere-only sequences are exempt.
- Ellipsis is preferred when a continuous action is materially harder to render than its story beat.

## Legacy shot-list contract

`shotlist/v4` adds `production_plan` to every newly agent-written generated or AI-enhanced shot;
imported shots omit it because their existing footage is the production truth:

- `primary_action`
- `camera_movement` and optional `camera_movement_detail`
- optional `narrative_beat`, required by the narrative profile's sanity gate
- `renderability`, `risks`, and optional `rescue_cut`
- optional `match_action_cue`
- `continuity_locks`
- `blocking_anchors`, keyed by character reference for every generated-shot blocking entry

`primary_action` and `camera_movement_detail` are single-clause directives: each is limited to 240
characters and rejects coordination, sequencing, list punctuation, and multiple sentences.

Older shot lists migrate losslessly with no invented plan. They remain readable and receive only a
non-blocking missing-plan warning until revised. New writes require the structure through the tool
schema; once a plan exists, active profiles enforce all of its conditional fields.

V2 instead uses the `shotlist/v5` production projection with stable shot IDs, exact Storyboard
editorial ticks, source ownership and a current Shot Planning promotion receipt. Its canonical
`PipelineProductionPlanWriter` binds those inputs together. This does not silently migrate old
projects, inherit approvals, or invent missing plans; changing workflow requires the explicit
Recovery-copy transaction. The shared profile constraints below still apply to the approved plan.

`compile_prompt(shotId:)` ignores caller-supplied action, setting, lighting, and style for a planned
video and projects the approved action as a deterministic single-action directive, plus camera movement, blocking anchors,
continuity locks, the match-action cue, and any declared rescue cut, into video prompts. Still-image
prompts retain only the caller's concrete t=0 subject plus structured camera, blocking anchors, and
continuity locks; a shared engine policy rejects camera-motion language during compilation and again at
Frames approval. The same policy rejects
video camera movement outside the current plan during compilation and Render approval.
`next_render_shot` returns the same plan, including the rescue cut, so rendering cannot silently
substitute an improvised execution strategy.
The compile token is bound to the open project, shot id, and exact current shot-plan fingerprint;
generation preserves all three binding values in media provenance, `record_render` rejects project,
shot, or plan reassignment, and the Frames/Render gates independently require the current plan's
deterministic directives in the stored provider prompt.

The two paragraphs above hold for projects pinned to production knowledge 3.1.1, which includes
every project without a knowledge pin. Projects pinned to 3.6.0 follow the skill's economy doctrine
for video prompts:

- The plan stays complete and approved: primary action, camera movement, blocking anchors,
  continuity locks, match-action cue and rescue cut are still planned, validated and approved.
- A video prompt compiles only after the project has recorded its prompting technique (Caption
  Spine, block structure or Master Style Block); the technique's fingerprint is part of the
  compiler inputs, so changing it invalidates earlier compiled prompts.
- `compile_prompt(shotId:)` projects the approved action, its timed beats and end state, the
  scene, blocking, the job of each reference and the approved Production Design look. Camera
  (movement and camera setup), continuity locks, the match-action cue and the rescue cut are
  model-owned axes: they enter the prompt only through a `steering` entry with a recorded reason,
  namely that the canon states it, a deliberate look needs exactly that control, or a failed batch
  of this take showed the model failing on that axis. Numeric look controls (lens, FOV, Kelvin)
  reach the prompt only through the steered camera setup or the approved Production Design, which
  is the recorded deliberate look. Pack policy lines such as performance and lip-sync timing stay
  in every prompt.
- Settings (duration, aspect ratio, mode) leave the prose; the compiled video prompt has no
  `OUTPUT:` line. The compiled-prompt record stores the knowledge revision and the steering, and
  the generation recipe carries the steering into media provenance for the Render Slate's
  Crew choices.
- The Render gates require the projected set: the unsteered core always, a steered directive
  verbatim from the plan, and camera movement either exactly as approved (steered) or not at all.
  `record_render` checks the exact set recorded with the generation.
- Still prompts keep the projection described above: the t=0 subject, structured camera, blocking
  anchors and continuity locks.

## Pack composition

| Pack | Core profiles | Pack-owned doctrine |
|---|---|---|
| `musicvideo` | `generative_film`; conditional `narrative_storytelling` | Audio analysis, lyrics, beat/section modes, music pacing, music-video patterns |
| `fiction` / `shortmovie` | `generative_film`, `narrative_storytelling` | Screenplay structure, dialogue coverage, scene/act policy |
| `trailer` | `generative_film`, `narrative_storytelling` | Trailer escalation, reveals, compression, campaign variants |
| `explainer` | `generative_film`; optional `narrative_storytelling` | Pedagogy, voice-over, comprehension pacing, information hierarchy |
| `vacation` | Optional profiles selected by project intent | Source-footage coverage, chronology, place/travel structure |

Future cross-format doctrine becomes another core profile only when at least two packs need the same
behavior. Category-only rules stay in their pack.
