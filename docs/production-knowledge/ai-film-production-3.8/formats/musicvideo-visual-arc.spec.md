> Revision 3.6.0: The source is the supplied archive `ai-film-production-4.skill` (SHA256 `f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4`), identical to upstream tag `v3.6.0` (commit `46a02f20`). Runtime delta and work packages: [Migration contract 3.6](../migration-3.6.spec.md); corpus: [Handbook 3.6.0](../README.md). The 3.4 text below stays in force wherever this block does not change it. This spec does not change any locked phase order.

### Shared 3.8.2 delta

- Repetition of the visual concept is planned per scene: the plan names what the returning view shows that the earlier one did not. The closest earlier shot is checked, not only the neighbours.
- One video model carries a scene. A change of model or version between chorus repetitions is a change of look the director decides.

### Shared 3.6.0 delta

Creative choices belong to the director: conventions (camera grammar, cut style, genre defaults, structures, recipes, score) are offered as Crew choices and marked ASSUMED until confirmed; only technical limits (route capacity, red list, canon) block. For projects pinned to 3.6.0 the economy doctrine is in force: the plan stays complete, but camera, continuity locks, match-action cues, rescue cuts and numeric look controls enter a prompt only with a recorded reason; projects pinned to 3.1.1 keep the mandatory projection. A shot runs as long as its beat; the take holds it within the route's limit. Where the route offers Seedance 2.5 Draft mode, the production take is the Draft→Final render of the approved draft; otherwise it is a new generation that is approved again. Every video prompt's Lint row is counted natively by the rules of the skill's `lint_prompt.py` (failing on more than one negation, any absolute measure or a broken timecode chain) and delivered in a Render Slate. Kling 4.x and Gemini Omni use their vendor containers with a single-take clause and Veo makes one scene per clip, each only when the live catalog offers the model. The causal story lint binds only the agent's own proposals; the director's material gets one note. Every reference that shows a subject is an identity reference. Recipe bodies, Verify lines and `[edit]` markers are unchanged; a failing Verify is flagged and the director decides.

For Music Video: the approved song, section and motif arc stays canon. Style packages and director recipes are proposals the director confirms; a Pixar-style color script per block is optional. One lighting fragment is reused across the film unless the arc deliberately changes it.

> Revision 3.4: The source is the provided archive, not a claimed GitHub commit. Historical issues #488–#490 are implemented/closed; the new runtime adaptation is a separate delta scope. Complete rules and exceptions: [Migration contract](../../ai-film-production-3.4/migration-3.4.spec.md), [Handbook](../../ai-film-production-3.4/README.md). This spec does not change any locked phase order.

### Shared 3.4 delta

One technique documented project-wide, A (Caption Spine), B (Blocks) or C (Master Style Block + Story), carries the prompts; there is no universal default and no silent switching. The agent supplies canon, event sequence/end states, acting and reference jobs, adds look/camera controls only with justification, and keeps lint and Crew choices separate from the model prompt. Drafts check the planned take length; ten seconds is only a fallback. W10 adds an animatic as a planning artifact. Explicit `[edit]` blueprint checks run in Assembly and do not force a reroll. Context is loaded per section and per technique.

The approved song/section/motif arc remains canon. Model autonomy applies to the realization within this arc; it permits neither new plot nor a replacement composition. Medium-typical motion can be chosen deliberately as a variation; it is implemented once via the chosen technique instead of being repeated in every block. The animatic and the actual edit prove motif recurrence and variation independently of generated cut suggestions.

# [Musicvideo] Plan the visual concept as a song-bound curve of repetition and escalation

Tracking: https://github.com/iret77/nexgenvideo/issues/489

Parent: #447; skill evaluation: #433.

Source: **ai-film-production v3.4 from the provided archive**; its identity is in `../../ai-film-production-3.4/inventory.json`. Product basis of this update: NexGenVideo `main` @ `8bd8fbde`. Provider capabilities are not confirmed live by this evaluation.

## Problem and existing basis

The brief already knows `narrative | performance | abstract | hybrid`; the storyboard has section functions such as build-up/chorus/contrast/resolution and a chorus anchor. These existing terms should not be introduced again. What the skill evaluation additionally demands is a traceable connection between **one carrying visual concept**, its deliberate recurrence/variation and the actually measured course of the song.

## Pack-owned function

A versioned `MusicVisualArc` links the approved treatment, the track/analysis fingerprint and existing section/motif/shot IDs:

- per section: musical function from the approved analysis, visual function, motif/setup relation, what stays the same, what varies and why; variation can affect framing, performance, color/light, space or state;
- recurring chorus: deliberate recognition plus planned change; mere repetition is as permissible as escalation if it is an artistic decision. Not every next chorus must automatically become bigger/brighter/faster;
- bridge/breakdown/outro: explicitly plan contrast, pull-back, reinterpretation or closure; no automatic additional story twist for abstract/performance-driven videos;
- narrative/hybrid: causal story graph #484 plus song arc, distinguishable from one another. Non-narrative: motif/energy/performance arc without an invented protagonist conflict;
- lyrics: approved choice between a literal, metaphorical, contrapuntal or unused image relation. These are semantic assignments; they invent no timestamps and do not change the original lyrics.

The agent generates the arc from existing analysis and creative decisions; no additional mandatory interview. It shows in an understandable way: "The motif returns in the second chorus; this time ... changes". Existing treatment/storyboard writers own their respective extension. A later change request names affected sections, assets and approvals before the required rewind.

## Consumers and acceptance

- [ ] Treatment → storyboard → shot list consume the same section/motif bindings. Every approved variation reaches an effective camera/state/lighting/performance parameter or is explicitly only guidance; no ineffective mandatory fields.
- [ ] A verse–chorus–verse–chorus–bridge–chorus–outro fixture shows recurrence, deliberately constant elements, variation and resolution in all three artifacts.
- [ ] An abstract/performance fixture works without plot; narrative/hybrid uses the approved causal arc without inventing the song timing.
- [ ] Other audio/analysis bytes or nonexistent section/motif IDs block currency/approval. Creative persuasiveness remains an attributed review, not a pretended deterministic score.
- [ ] Already measured musical phrases may inform movement intents; this issue does not secretly unlock the explicitly not yet implemented `project_mode: phrase`.
- [ ] Lyrics missing: complete flow without upload requirement, invented text or forced causal story.

## Sources and responsibilities

[Music Film / Musical](../../ai-film-production-3.4/handbook/genre-baselines.md), [23d Music video / commercial and 23f](../../ai-film-production-3.4/handbook/story-structures.md), [Editing/rhythm and motifs](../../ai-film-production-3.4/handbook/film-craft.md). The concrete data types are an NGV draft derived from this doctrine.

#187/#188 remain owners of pattern schema, measured values and director-recipe content; here selected recipes/`craft_signature`s are consumed, and no new pattern library is created. #483 supplies reusable setups/state ladder, #440 the execution projection. #447 owns integration and migration.

## Shared implementation boundary

Pack-owned policy and resources consume Core writers, AssetGraph, Execution/ReferencePlan, Compiler, Review and Assembly. New versioned extension artifacts instead of stored fields in ABI-pinned types; closed tool schema, one canonical writer, independent gate and exact source lineage. Old pinned projects are not migrated on open. The locked start/phase contract is preserved; necessary deviations are decided separately before implementation. Verification exclusively via GitHub Actions, no paid generation tests. The 3.4 update is tracked in #547; no build/merge/release approval.
