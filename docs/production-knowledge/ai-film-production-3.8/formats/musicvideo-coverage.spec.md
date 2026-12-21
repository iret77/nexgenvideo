> Revision 3.6.0: The source is the supplied archive `ai-film-production-4.skill` (SHA256 `f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4`), identical to upstream tag `v3.6.0` (commit `46a02f20`). Runtime delta and work packages: [Migration contract 3.6](../migration-3.6.spec.md); corpus: [Handbook 3.6.0](../README.md). The 3.4 text below stays in force wherever this block does not change it. This spec does not change any locked phase order.

### Shared 3.8.2 delta

- Every scene of the film gets a continuity plan with the Shot List, performance scenes included. Returning to an established performance setup for a new line or section is valid coverage; showing the same action in the same view twice is not.
- A cut on the beat still changes the camera position or the framing by a full size. A jump cut on a hit and a deliberate chorus reprise are the director's decisions for exactly those cuts.
- Acceptance criteria name what the audience can check against the song: the sung line on the visible mouth, the stroke with the note, the completed dance phrase. A take without it is rejected before polish is judged.
- An instrument, strap or bow hand is a detail on one side of the body. A take or still with the wrong side is rejected; a shot with a played instrument is never mirrored.

### Shared 3.6.0 delta

Creative choices belong to the director: conventions (camera grammar, cut style, genre defaults, structures, recipes, score) are offered as Crew choices and marked ASSUMED until confirmed; only technical limits (route capacity, red list, canon) block. For projects pinned to 3.6.0 the economy doctrine is in force: the plan stays complete, but camera, continuity locks, match-action cues, rescue cuts and numeric look controls enter a prompt only with a recorded reason; projects pinned to 3.1.1 keep the mandatory projection. A shot runs as long as its beat; the take holds it within the route's limit. Where the route offers Seedance 2.5 Draft mode, the production take is the Draft→Final render of the approved draft; otherwise it is a new generation that is approved again. Every video prompt's Lint row is counted natively by the rules of the skill's `lint_prompt.py` (failing on more than one negation, any absolute measure or a broken timecode chain) and delivered in a Render Slate. Kling 4.x and Gemini Omni use their vendor containers with a single-take clause and Veo makes one scene per clip, each only when the live catalog offers the model. The causal story lint binds only the agent's own proposals; the director's material gets one note. Every reference that shows a subject is an identity reference. Recipe bodies, Verify lines and `[edit]` markers are unchanged; a failing Verify is flagged and the director decides.

For Music Video: shot length follows the musical beat it covers, not a fixed range; coverage conventions are offered, never imposed; the locked startup order (Track → optional Lyrics → Init → approved Analysis) and story development from the approved analysis stay unchanged.

Implementation: descriptor `musicvideo-production-knowledge` 1.4.0 marks the genre as evident (Music Film / Musical), so its genre baselines load at project start and the agent never asks for a genre. 3.6.0 overlays for Project Init, Brief, Treatment, Storyboard and Shot List carry this delta.

> Revision 3.4: The source is the provided archive, not a claimed GitHub commit. Historical issues #488–#490 are implemented/closed; the new runtime adaptation is a separate delta scope. Complete rules and exceptions: [Migration contract](../../ai-film-production-3.4/migration-3.4.spec.md), [Handbook](../../ai-film-production-3.4/README.md). This spec does not change any locked phase order.

### Shared 3.4 delta

One technique documented project-wide, A (Caption Spine), B (Blocks) or C (Master Style Block + Story), carries the prompts; there is no universal default and no silent switching. The agent supplies canon, event sequence/end states, acting and reference jobs, adds look/camera controls only with justification, and keeps lint and Crew choices separate from the model prompt. Drafts check the planned take length; ten seconds is only a fallback. W10 adds an animatic as a planning artifact. Explicit `[edit]` blueprint checks run in Assembly and do not force a reroll. Context is loaded per section and per technique.

In addition, performance capture and re-staging derived from it are planned as a route bound to source_mode; motion clip, character identity and look each get separate reference jobs. Instruction on every body mechanic is not a required field. Music/choreography events remain the binding beats; model timecodes budget events and do not prove actual cut times. Loop and camera transitions are checked in the blockout/animatic, then on the result.

# [Musicvideo] Performance, dance and concert coverage as an executable pack policy

Tracking: https://github.com/iret77/nexgenvideo/issues/490

Parent: #447; skill evaluation: #433.

Source: **ai-film-production v3.4 from the provided archive**; its identity is in `../../ai-film-production-3.4/inventory.json`. Product basis of this update: NexGenVideo `main` @ `8bd8fbde`. Provider capabilities are not confirmed live by this evaluation.

## Problem

A step with the function `performance` does not yet describe which views make the performance legible. The skill distinguishes dance, concert and instrumental performance and requires different visual proof, references and cut decisions for each.

## Pack-owned coverage policy

A new versioned `MusicPerformanceCoverage` extension per contiguous song segment, with an explicit type and approved exceptions:

- **Dance:** choreography in named movement beats bound to measured segments; full body and floor/contact relation in the views that must prove the movement; enough uninterrupted coverage before accent inserts cut in. A face-only close-up does not satisfy a full-body proof.
- **Concert/band:** planned master, moving performance view, audience reaction and detail/accent coverage; assignment to singer/musician/audience and set axes. No obligation to generate four new clips if existing approved material or one take fulfills several roles. The audience can be omitted if the concept does not claim a concert.
- **Instrument:** link instrument type, player, hands/orientation, visible action and performance source. Fine motor movement is a review risk with a concrete rescue, e.g. cutting to overall movement or a reaction; do not declare a wrong grip as automatically physically verified.
- **Staged vocal number:** its own visual identity per number/section is allowed while the singer/instrument/song canon is preserved. Coverage is handed over deliberately between performance and story.

The pack generates coverage demands; #483 supplies setups/blockout, #438 required asset roles, #437 the executable route, #439 prompt projection, #442/#443 actual viewing and #444 the edit. "Cut on beat, move with phrase" is bound to actual analysis/audio, not to blanket seconds/BPM tables. A crop must not unnoticeably remove prescribed feet, floor or instrument.

## Acceptance

- [ ] A dance fixture requires real full-body/floor proof; close-up-only candidates remain usable as inserts but do not satisfy the master requirement.
- [ ] A band fixture proves master, performer, reaction and detail, or records a deliberately approved exception; role coverage is used in the actual assembly plan.
- [ ] A missing body/instrument/motion reference becomes visible before spend and is not replaced by additional prompt adjectives. No global character limit; route capabilities determine technical limits.
- [ ] An instrument finding names the time range, the visible error and an actionable rescue. User approval of a risk does not bypass a missing source/lineage proof.
- [ ] A purely imported concert fixture generates no images/videos; it can select existing ranges under the same coverage contract.
- [ ] A change to song/section/choreography invalidates the affected plans; later actual cut times are checked rather than asserted from prompt timestamps.

## Sources and neighboring scopes

[Music Film / Musical: dance, concert, instrument](../../ai-film-production-3.4/handbook/genre-baselines.md), [Renderability/Rescue](../../ai-film-production-3.4/handbook/renderability.md), [Production Pipeline ch. 6/9/10/16](../../ai-film-production-3.4/handbook/production-pipeline.md), [Beat/performance timing 14b](../../ai-film-production-3.4/handbook/video-prompting.md).

The generic camera/asset/review machinery stays in existing Core issues. #187/#188 remain pattern content; this issue delivers its music-specific executable coverage policy. The song/mouth-ownership track lives in the sibling issue #488.

## Shared implementation boundary

Pack-owned policy and resources consume Core writers, AssetGraph, Execution/ReferencePlan, Compiler, Review and Assembly. New versioned extension artifacts instead of stored fields in ABI-pinned types; closed tool schema, one canonical writer, independent gate and exact source lineage. Old pinned projects are not migrated on open. The locked start/phase contract is preserved; necessary deviations are decided separately before implementation. Verification exclusively via GitHub Actions, no paid generation tests. The 3.4 update is tracked in #547; no build/merge/release approval.
