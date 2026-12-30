# Production profiles

Production profiles are reusable filmmaking doctrine owned by `NexGenEngine`. Format packs activate
and compose them; they do not copy their prompts, schemas, or checks. A production without a pack
uses the same engine profiles under the host's own workflow declaration.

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
  execution and before any Storyboard sketch, which references them.
- Plan one primary action and one coherent camera plan per generated shot. Resolve visible-character
  and reference capacity from the selected route's effective capability profile; an ensemble
  contributes its declared `member_count`, not one reference.
- Anchor generated character blocking to a named set or prop asset of the plan. Screen direction
  alone is not an anchor.
- A shot outside the selected route's reliable duration declares the material risk and a rescue or
  selects another route. Approved Storyboard/Animatic timing owns editorial duration. The route and
  execution plan must satisfy it or the user explicitly revises the plan; native generation duration
  and source-in remain separate execution fields and never silently rewrite editorial timing.
- Rate renderability `green`, `yellow`, or `red`; every yellow/red shot declares risks and a rescue cut.
- Persist continuity locks and the transition into the next shot instead of relying on prompt prose.

### `narrative_storytelling`

Active when project metadata declares `concept_type` as `narrative` or `hybrid`.

- Every planned generated or AI-enhanced shot declares a narrative beat: establish, action, reaction,
  detail, transition, performance, or atmosphere. Imported footage remains planless production truth.
- Planned narrative sequences of three or more shots make context and consequence visible around an
  action beat rather than explaining them in prose. Performance/atmosphere-only sequences are exempt.
- Ellipsis is preferred when a continuous action is materially harder to render than its story beat.

## Production plan

The Shot List is the `shotlist/v5` production plan: stable shot IDs, exact Storyboard editorial ticks,
source ownership and a current Shot Planning promotion receipt, bound together by
`PipelineProductionPlanWriter`. Each generated or AI-enhanced shot carries its primary action, start
and end state, camera, blocking, continuity locks, transition, renderability, risks and rescue. The
profile constraints above apply to the approved plan.

`compile_prompt(shotId:)` ignores caller-supplied action, setting, lighting, and style for a planned
video and projects the approved plan. Still-image prompts retain only the caller's concrete t=0
subject plus structured camera, blocking anchors, and continuity locks; a shared engine policy
rejects camera-motion language during compilation and again at Frames approval. The same policy
rejects video camera movement outside the current plan during compilation and Render approval.
A movement a person or an object can make too, such as tilting up, counts only when the camera is its
subject or nobody is; otherwise the finished prompt is read for it before it is sent.
`next_render_shot` returns the same plan, including the rescue cut, so rendering cannot silently
substitute an improvised execution strategy.
The compile token is bound to the open project, shot id, and exact current shot-plan fingerprint;
generation preserves all three binding values in media provenance, `record_render` rejects project,
shot, or plan reassignment, and the Frames/Render gates independently require the current plan's
deterministic directives in the stored provider prompt.

Video prompts follow the skill's economy doctrine:

- The plan stays complete and approved: primary action, camera movement, blocking anchors,
  continuity locks, transition and rescue cut are still planned, validated and approved.
- A video prompt compiles only after the project has recorded its prompting technique (Caption
  Spine, block structure or Master Style Block); the technique's fingerprint is part of the
  compiler inputs, so changing it invalidates earlier compiled prompts.
- `compile_prompt(shotId:)` projects the approved action, its timed beats and end state, the
  scene, blocking, the job of each reference and the approved Production Design look. Camera
  (movement and camera setup), continuity locks, the match-action cue (the planned transition) and the
  rescue cut are model-owned axes: they enter
  the prompt only through the `steering` its Render Review was compiled with, each with a recorded
  reason, namely that the canon states it, a deliberate look needs exactly that control, or a failed batch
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
