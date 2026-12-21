> Revision 3.6.0: The source is the supplied archive `ai-film-production-4.skill` (SHA256 `f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4`), identical to upstream tag `v3.6.0` (commit `46a02f20`). Runtime delta and work packages: [Migration contract 3.6](../migration-3.6.spec.md); corpus: [Handbook 3.6.0](../README.md). The 3.4 text below stays in force wherever this block does not change it. This spec does not change any locked phase order.

### Shared 3.6.0 delta

Creative choices belong to the director: conventions (camera grammar, cut style, genre defaults, structures, recipes, score) are offered as Crew choices and marked ASSUMED until confirmed; only technical limits (route capacity, red list, canon) block. For projects pinned to 3.6.0 the economy doctrine is in force: the plan stays complete, but camera, continuity locks, match-action cues, rescue cuts and numeric look controls enter a prompt only with a recorded reason; projects pinned to 3.1.1 keep the mandatory projection. A shot runs as long as its beat; the take holds it within the route's limit. Where the route offers Seedance 2.5 Draft mode, the production take is the Draft→Final render of the approved draft; otherwise it is a new generation that is approved again. Every video prompt's Lint row is counted natively by the rules of the skill's `lint_prompt.py` (failing on more than one negation, any absolute measure or a broken timecode chain) and delivered in a Render Slate. Kling 4.x and Gemini Omni use their vendor containers with a single-take clause and Veo makes one scene per clip, each only when the live catalog offers the model. The causal story lint binds only the agent's own proposals; the director's material gets one note. Every reference that shows a subject is an identity reference. Recipe bodies, Verify lines and `[edit]` markers are unchanged; a failing Verify is flagged and the director decides.

For future packs: every pack-neutral 3.6.0 rule reaches a pack through host and engine contracts without pack knowledge code; the fixture pack proves this (migration WP9). Pack code only selects phases and adds pack policy. Generic projects pinned to 3.6.0 receive phase knowledge as well.

How it reaches a pack: for projects pinned to 3.6.0 the host appends the revision's pack-neutral rules per knowledge phase (`ProductionKnowledgePhaseRulesV1`, only rules that the system prompt, the render runtime and the tool contracts do not already state) and, at the knowledge phases `init` and `brief`, the archive's new-project loading map instead of the library selection. A pack may ship pack policy as overlays at `revisions/<revision>/<phase instructions path>`; the host appends an overlay to the phase document only for projects pinned to that revision. Generic V2 projects use the host descriptor `core-production-knowledge` 1.0.0. Projects pinned to 3.1.1 receive unchanged context.

> Revision 3.4: The source is the provided archive, not a claimed GitHub commit. Historical issues #488–#490 are implemented/closed; the new runtime adaptation is a separate delta scope. Complete rules and exceptions: [Migration contract](../../ai-film-production-3.4/migration-3.4.spec.md), [Handbook](../../ai-film-production-3.4/README.md). This spec does not change any locked phase order.

### Shared 3.4 delta

One technique documented project-wide, A (Caption Spine), B (Blocks) or C (Master Style Block + Story), carries the prompts; there is no universal default and no silent switching. The agent supplies canon, event sequence/end states, acting and reference jobs, adds look/camera controls only with justification, and keeps lint and Crew choices separate from the model prompt. Drafts check the planned take length; ten seconds is only a fallback. W10 adds an animatic as a planning artifact. Explicit `[edit]` blueprint checks run in Assembly and do not force a reroll. Context is loaded per section and per technique.

For animation: complete medium/motion signatures and the seven-layer Master Style Block from Style Control §6c; stills carry a budgeted condensation, no video motion layer. For commercial/social: performance capture/re-skin with source lineage, separately routed text/motion-design output, loop blockout and a real reframe check. For documentary/explainer: speaker source clip, voice reference/voice profile and audio/picture portions assigned separately; real testimony remains source-bound. Fiction/series adopt the animatic and technique-aware blueprint synthesis. Trailer/vacation remain marked as NGV design derivations; the source does not turn them into newly evidenced complete pack workflows.

# Future Format Packs — Knowledge & Behavior Spec v0.2

**Status: elaborated draft for later pack decisions; no implementation/release approval.** This spec is itself the prepared knowledge base, not a ticket, with a spec still to be written. Parent #433; knowledge migration #482. The candidates are domain scopes, not already decided pack IDs.

Source: the provided skill v3.4; archive SHA256 in `../../ai-film-production-3.4/inventory.json`. Reference abbreviations below refer to the fully locally extracted chapters in `../../ai-film-production-3.4/handbook/`. The first spec arose from 3.1.1; this revision adopts its still-valid pack design and the 3.4 deltas named below.

## 1. How to read this spec

- **S** = knowledge concretely extracted from the skill; **N** = NexGenVideo product/contract draft derived from it. Both are proposals for the future packs; none of the numbers mentioned is a live-verified model limit.
- **SS** = `references/story-structures.md`; **GB** = `genre-baselines.md`; **PP** = `production-pipeline.md`; **PB** = `production-bible.md`; **PA** = `post-audio-legal.md`; **FC** = `film-craft.md`; **SC** = `style-control.md`; **PX** = `pixar-look.md`; **W** = `workflows.md`.
- Genre (action/horror/comedy etc.), look (anime/stylized 3D), story container (three-act/Kishōtenketsu/mosaic) and director/DoP recipe are initially libraries. A pack of its own needs additional intake, artifact, phase or delivery policy. Animation/vertical can therefore also become compose modules instead of standalone packs.
- All phase orders below are **logical draft flows**. A later approved pack declares exactly one ordered harness contract of its own per #441. No additional global phase list is introduced, and the locked graph of Musicvideos is not changed.
- Mandatory questions only for missing format-deciding information; use existing canon. A pack can deliver creative DRAFT proposals, but must not invent missing facts, sources, customer commitments or approvals. Generation requires the actual approval/spend path.

## 2. Shared technical contracts (N)

Each pack delivers its own versioned context/policy extensions and runtime instructions; Core consumes only references and generic execution requirements. Each extension names `schema`, `pack_id`, `project_id`, stable domain IDs, exact source artifact/media hashes and separate approval/decision references. No second canon text as a copy in Core.

- #440: format-neutral execution/creative-context projection; #483: camera/state/take/cut/blockout plan; #484: causal proposals, only when narratively fitting.
- #438/#437/#439: assets, requirements, actual route and model/mode dialect. No provider lists, price figures or request syntax in the pack. A dated skill claim is not an executable capability.
- #442/#443: real media review/take/sequence proofs. Hard integrity/identity/quality exclusions before emotion ranking; no claimed viewing of unseen media.
- #444/#445: assembly and finish/delivery. The pack delivers pacing/audio/readiness policy, Core writes/checks the actual sources, times and exports.
- Pure imported, generated and ai_enhanced are respected per shot. Real material is not regenerated for an abstract "stills-first" obligation. AI-enhanced uses exclusively the declared project source.
- A new fact/asset state internal to a pack requires its own approval and the matching rewind. Public ABI remains unchanged; new artifact versions, real separate `.ngvpack` loads and exact project pins.

## 3. Fiction / Shortmovie

**S — Core knowledge:** SS 23a–c/23d/23g: format length and story determine the container; a short film = one situation/one essential turn, late in, early out, not automatically a shortened feature. Non-linearity needs separate story/presentation order and continuity per time level. PP 7: dialogue as deliberately recurring coverage with axis/eyeline binding; W10 for complex spaces.

**N — Intake:** existing script or greenfield; target scope, POV, premise/want/tension/turn/ending direction, dialogue language and intended container. Missing story parts are proposals. A silent short film does not require dialogue.

**N — Draft flow:** premise/container → treatment/script → scene/beat review → setup/storyboard/state plan → assets/blockout if needed → execution/generation → take/sequence review → edit/delivery. Look-free planning can exist before finished assets; no pretended asset approvals.

**N — Pack artifacts:** `FictionStoryContext` with scene/beat IDs, story time and presentation order, POV, scene goal/value change, dialogue references and a narrative state graph. `DialogueCoveragePolicy` binds speaker, reaction, listening coverage, axis and deliberate exceptions. Film look remains a Core library.

**Acceptance:** A non-linear three-scene sequence receives correct prop states in both chronological and presented order. Deleting a plant marks the later payoff. A short film without dialogue works completely; a missing approved dialogue is not invented into the prompt. #448 remains the small technical fixture proof, not a complete fiction pack.

## 4. Series / Episodic

**S — Core knowledge:** SS 23d/PB 22a.6 separate episodic (stable world, local resolution/reset), serialized (season as a continuous film), hybrid (episodic A-plot plus B season arc), anthology (theme/tone/frame instead of the same characters) and limited series (fixed ending). Sitcom: cold open, premise pivot, A/B plot, escalation, status-quo reset. Sketch: one absurd principle, escalation, deliberate break-off at the peak; no forced classical ending.

**N — Intake:** series pole, target count/scope, known world/cast, season finale or open series, entry prerequisites and episode/season arc. Sketch/sitcom are variants, not new packs on suspicion.

**N — Draft flow:** world/season contract → season/episode map → approved episode → fiction/sketch sub-workflow → episode review → season consistency/delivery. A project owns canonical world/season artifacts and slim episode indexes; in V1 episodes are not foreign external projects with unsecured cross-paths.

**N — Artifacts:** `SeriesContext` (pole, immutable world version, shared asset index), `SeasonArc` (B-arc/reveal/payoff IDs, boundary changes), `EpisodePlan` (hook, local arc, in/out state, reset/cliffhanger decision). Serialized continuity applies across episode boundaries; an anthology may change cast/look per episode. Changes to the world happen only as an explicit new version with the affected episodes, not as a silent chat edit.

**Acceptance:** An episodic injury carries over only with approved carryover; a serialized injury does not vanish in episode 2. An anthology does not inherit a foreign character. A season change names exactly the dependent episodes. Within a project, still only one active phase job runs.

## 5. Documentary / Interview / Biographical

**S — Core knowledge:** SS 23d: choose one argument form — thesis/essay, chronology, investigative reveal ladder, observation or portrait mosaic. Interview: paper edit before image production, soundbites at film positions, voices as witness/expert/counter-position/emotional center, self-contained statements, held silence at the emotional peak. PP 7b: audio first, consistent look side, planned B-roll, J/L cuts; PA 18/20: voice/provenance and approvals.

**N — important adaptation:** Real documentation uses real interviews/transcripts/sources. The skill also describes invented documentary scenes; their "written answers" must never count as authentic witness statements in NGV. Generated B-roll is illustration/reconstruction, not evidence of a real event. A biography distinguishes documented facts from explicitly fictionalized scenes.

**N — Intake/flow:** documentary truth class and question → sources/interviews/consent metadata → transcript/paper edit → narration/audio lock → image/reconstruction plan → assets/execution → claim/context/sequence review → edit/disclosure delivery. An observational film may start without interview/VO.

**N — Artifacts:** `DocumentaryEvidenceMap` (claim → real source/time range, status), `PaperEdit` (verbatim bite, source in/out, argument function, target position), `ReconstructionPlan` (what is staged/generated and how it is labeled), `InterviewCoveragePolicy`. Speaker functions are dramaturgy, not permission to rephrase statements or distort context.

**Acceptance:** A generated clip cannot mark a claim as substantiated; a shortened bite retains original source/range. Disclosure/source missing → no claimed factual proof. A held-silence beat is not automatically covered with B-roll. An audio-only portrait and an imported-only observational film work. Legal status remains a documented user statement; no automatic legal approval from the skill.

## 6. Commercial / Product / UGC Ad

**S — Core knowledge:** GB Commercial/Ad and SS 23d: one memorable message, product as protagonist/payoff, dramaturgy by length; a short bumper one image/gag, a longer spot setup/payoff or mini-arc. One dominant polish (glossy or deliberately UGC), product geometry/packshot consistent, exact logos/claims/endcards in the post path. Macro/liquid/food needs concrete risk/rescue planning.

**N — Intake/flow:** target audience, core message, actual product/brand canon, substantiated claims, CTA, approved variants/aspect ratios → message/concept → script/packshot/endcard plan → assets/execution → brand/claim/sequence review → variants/delivery. No automatic shop, publishing or ad booking.

**N — Artifacts:** `CampaignBrief` (one message, claims with source/approval, brand/product version), `AdVariantPlan` (length, hook, payoff, CTA, mandatory components, safe areas), `ProductTruthConstraints` (referenced shape/color/packaging/scale). 6/15/30/60 seconds are skill examples, not hard-wired platform limits.

**Acceptance:** A shorter variant does not silently lose the mandatory claim/CTA. A wrong logo or product deformation becomes visible as a finding; exact endcard text comes from the approved text/graphics path. A synthetic UGC speaker is not presented as a real customer with a lived result. Regional disclosures are carried as a concrete delivery requirement with a clarified source, not asserted from blanket legal knowledge.

## 7. Vertical / Social / Microdrama

**S — Core knowledge:** SS 23d: hook → promise → partial payoffs/rehooks → promise payoff/loop; faceless VO, recurring sketch character, part series and serialized microdrama are different forms. 9:16 prefers legible singles/vertical geography; the title/thumbnail promise is fulfilled in the script. Skill time spans are starting heuristics, not universal retention gates.

**N — Intake/flow:** content form, target platform/format, hook promise, length, caption/audio intent, single piece versus series → micro-outline/if needed season/parts map → vertical setup/safe-area plan → execution → promise/loop/legibility review → variants/delivery. Platform requirements come from a dated current delivery spec.

**N — Artifacts:** `RetentionPlan` with hook/open-question/payoff IDs and justified rehooks; `VerticalFramingPolicy`; `PartBoundaryPlan` for cliffhanger, re-entry and final resolution. Microdrama consumes series canon; faceless consumes explainer/documentary voiceover; do not store the same facts twice.

**Acceptance:** Every promise set has a payoff or a deliberately approved cliffhanger; the last part does not accidentally leave the series open. A 16:9→9:16 reframe checks faces, hands/product and caption areas in the actual export. The loop is viewed on real end/start bytes. No guarantee of reach/retention and no automatic monetization from the skill.

## 8. Explainer / Educational / Faceless VO

**S — Core knowledge:** SS 23d/23e: VO spine, hook/promise, segmented payoffs, VO should give the picture additional information; PP 7b provides B-roll/audio-first mechanics. The skill contains no complete pedagogy spec.

**N — therefore an explicit NGV draft:** Intake clarifies learning goal, audience/prior knowledge, source material, substantiated statements, target length and language. Plan: learning brief → claim/concept map → VO/explanation structure → visual explanation plan → audio/assets/execution → comprehension/fact review → delivery.

**N — Artifacts:** `LearningObjectiveMap` (goal → required concepts/steps → proof in the content), `ExplanationScript` (VO with source/example binding), `VisualExplanationPlan` (diagram/demo/analogy/B-roll and the respective statement). Necessary concepts are introduced before their use; an analogy is marked as an analogy, not as proof of a mechanism. Exact formulas, UI texts and diagram labels belong in the deterministic graphics/post path, not in a freely generated shot.

**Acceptance:** A tutorial without a face needs no character/voice clone/lipsync. An unsubstantiated number stays open instead of being completed by the agent; a defined learning goal without an explaining step is reported; an automatically set bool does not claim actual human comprehension. An imported screencast and a generated illustration are distinguishable per shot. Pedagogical evaluation and concrete audience policies must still be worked out before product approval — this gap is not evidenced by the skill.

## 9. Animation / Family / Anime Production

**S — Core knowledge:** GB Family Animation separates dramaturgy from look: want/need, earned emotional turn, comic and emotional beats; anime can use held poses, visible emotion beats and selectively elaborate motion. PP 1/3/8, PX 8–10 and W10: characters/proportions before blockout/plates, state/expression sheets, clear separation of blocking and look, motion ladder for style checking.

**N — Pack boundary:** A cartoon look alone activates only libraries/profiles. A separate animation pack is justified only when character development, rig/expression/motion approval and animatic approval carry its own workflow. Otherwise animation remains a compose module on fiction/series/Musicvideo.

**N — Intake/flow:** story/format plus animation technique/grammar → character/expression/proportion design → storyboard/animatic → blockout/layout → style/location anchor → motion test/execution → performance/continuity review → picture lock/audio/delivery. The logical flow must be declared consistently with W10 and existing canon; it invents no simultaneously active phases.

**N — Artifacts:** `AnimationPerformancePolicy` (pose/timing/holds/smears/weight per approved technique), `CharacterPerformanceModel` (expression/state asset refs), `AnimaticApproval` (cut/timing plan, raw source versus final pixel path). Family psychology is optional by story container; anime is not a mandatory tournament plot.

**Acceptance:** A character-based plate uses the character as a style/scale reference without a double character; an empty derived plate keeps the correct origin. Fast action or squash/stretch is reviewed as explained animation intent, not discarded as a general physics error. No necessary style/motion test is declared passed because a file exists.

## 10. Trailer / Teaser

**S — usable basis:** SS 23d (hook/reveal ladder), FC §4/7 (cutting rhythm, tension, motifs), PP 10 (clean coverage ranges) and GB Thriller/Commercial provide building blocks. The skill provides no complete dedicated trailer workflow.

**N — Product draft:** Intake fixes the available source work, teaser versus story trailer, target promise, spoiler limit, target variants and mandatory title/release info. Flow: source map → promise/reveal/spoiler plan → selected media ranges/if needed approved additional production → trailer assembly → promise/spoiler/audio review → endcards/delivery.

**N — Artifacts:** `TrailerDisclosurePlan` (visible information per beat, forbidden reveals, approval version), `TrailerSelectionPlan` (original source/range, purpose, order), `CampaignVariant`. The same source from another project is explicitly taken into the current project and locally hashed; no unchecked cross-project link. Additional shots are new approved production, not a claim disguised as an existing film scene.

**Acceptance:** A plot twist outside the approved spoiler limit blocks the selection decision. Reordering uses the correct source ranges and changes no original takes. A teaser may stay abstract; a story trailer promises no plot that the source work does not have. Exact length/endcard data are checked against the real delivery. A trailer-specific variant/spoiler policy must be confirmed separately on the product side before implementation.

## 11. Vacation / Travel / Personal Documentary

**S — usable basis:** SS 23c (mosaic/bookend/vignette), SS 23d/GB Documentary (chronology/observation), FC (editing/location orientation) and PP 9 (hybrid material). The skill is written for generative filmmaking and provides no complete footage-first vacation editing.

**N — Product draft:** Default existing material; intake asks trip/period, people/places only as far as needed, desired narrative form/privacy, music and target scope. Flow: import/curation → evidenced place/time groups → chronology or approved memory edit → coverage/gap plan → edit → review/delivery. Generative supplementation is optional and explicitly labeled as such.

**N — Artifacts:** `TravelMemoryIndex` (media IDs, known time/place metadata with origin/uncertainty), `JourneyEditPlan` (location changes, encounters, details, sounds, recurring motifs), `GapDecision` (deliberately omit, title card, existing material or approved generative illustration). EXIF and file names are hints, not permission to invent people/places/events.

**Acceptance:** Imported-only from intake to export without provider/bible regeneration. An unknown place stays unknown; a missing trip segment is not automatically synthetically "reconstructed". A deliberate mosaic edit is not a broken chronology. Original sound and music can be reviewed separately; proposed private person/place titles are confirmed before use unless already canon.

## 12. Activation, gaps and later implementation

| Candidate | Category responsibility | Shared libraries / profiles | Evidence breadth |
|---|---|---|---|
| Fiction | Script/scene/dialogue/story time | Narrative, genre, setup/coverage | direct, rich |
| Series | World/season/episode/reset | Fiction/comedy/retention | direct, rich |
| Documentary | Sources/claims/paper edit/reconstruction | Interview/VO/look | direct, with truth-class adaptation |
| Commercial | Brand/product/message/CTA/variants | Genre/product coverage | direct |
| Vertical | Hook/payoff/loop/parts/framing | Series/VO/narrative per form | direct; packaging decision open |
| Explainer | Learning goal/explanation/claim | VO/diagram/source QA | partial; pedagogy is N |
| Animation | Character/motion/animatic | Look/family/anime/narrative | direct; own pack only with own workflow |
| Trailer | Spoiler/reveal/source selection | Editing/tension/campaign | derived; dedicated policy is N |
| Vacation | Footage/place/time curation/memory | Mosaic/documentary/assembly | derived; footage-first is N |

Before a pack implementation, the candidate ID and actual product scope, ordered PhaseContracts, concrete closed schemas/writers, UI intake and independent acceptance traces are confirmed. This spec already provides content and examples for that. Neither new packs nor provider/model facts are published by the inventory alone. Existing #448 deliberately stays small.

## 13. Completeness and review criteria of the spec

- [x] Nine future candidates contain concrete intake/flow/artifact/acceptance drafts and source locations.
- [x] Format knowledge is separated from genre/look/provider knowledge and the shared core.
- [x] Direct skill extraction and additional NGV drafts are distinguishable; thinly evidenced areas are explicitly named.
- [x] Sitcom/sketch, episodic/serialized/anthology, faceless/part series and animation-as-look are classified as variants.
- [x] Real documentation, imported material and individual creative exceptions are not distorted by generative default rules.
- [ ] Product decisions and actual executable schemas/CI contracts follow only with the respective approved pack order.

No existing locked specs are changed by this draft. This spec and the Musicvideo child issues are permanently linked in #433/#447/#482; ephemeral session notes are not a prerequisite for understanding them.
