> Revision 3.6.0: The source is the supplied archive `ai-film-production-4.skill` (SHA256 `f962bc5b419c68a99046c04f328090d320bb82a4929914bedea0891d4abc29d4`), identical to upstream tag `v3.6.0` (commit `46a02f20`). Runtime delta and work packages: [Migration contract 3.6](../migration-3.6.spec.md); corpus: [Handbook 3.6.0](../README.md). The 3.4 text below stays in force wherever this block does not change it. This spec does not change any locked phase order.

### Shared 3.8.2 delta

- A performance take is judged against the exact song passage it covers. Sound that cannot be heard in the review stays an open point; a waveform does not replace listening.
- A trim that serves the beat keeps the trigger of the action and the handover to the next shot.
- The song stays the only music. A video prompt states the music exclusion once; in technique C it is part of the closing list.

### Shared 3.6.0 delta

Creative choices belong to the director: conventions (camera grammar, cut style, genre defaults, structures, recipes, score) are offered as Crew choices and marked ASSUMED until confirmed; only technical limits (route capacity, red list, canon) block. For projects pinned to 3.6.0 the economy doctrine is in force: the plan stays complete, but camera, continuity locks, match-action cues, rescue cuts and numeric look controls enter a prompt only with a recorded reason; projects pinned to 3.1.1 keep the mandatory projection. A shot runs as long as its beat; the take holds it within the route's limit. Where the route offers Seedance 2.5 Draft mode, the production take is the Draft→Final render of the approved draft; otherwise it is a new generation that is approved again. Every video prompt's Lint row is counted natively by the rules of the skill's `lint_prompt.py` (failing on more than one negation, any absolute measure or a broken timecode chain) and delivered in a Render Slate. Kling 4.x and Gemini Omni use their vendor containers with a single-take clause and Veo makes one scene per clip, each only when the live catalog offers the model. The causal story lint binds only the agent's own proposals; the director's material gets one note. Every reference that shows a subject is an identity reference. Recipe bodies, Verify lines and `[edit]` markers are unchanged; a failing Verify is flagged and the director decides.

For Music Video: the original master track stays the only song and the score rule of SKILL rule 10 never replaces it. Generated takes carry no music of their own; when a take leaks music, the escalation of video-prompting 12b applies (house restatement first, then the vendor start-and-end audio policy). Spoken non-song lines use one Seedance audio notation per prompt (quoted prose or the `{ }` symbol form); per-word direction is avoided because it triggers subtitles on Seedance 2.5.

Implementation: the 3.6.0 Render overlay carries this delta for projects pinned to 3.6.0.

> Revision 3.4: The source is the provided archive, not a claimed GitHub commit. Historical issues #488–#490 are implemented/closed; the new runtime adaptation is a separate delta scope. Complete rules and exceptions: [Migration contract](../../ai-film-production-3.4/migration-3.4.spec.md), [Handbook](../../ai-film-production-3.4/README.md). This spec does not change any locked phase order.

### Shared 3.4 delta

One technique documented project-wide, A (Caption Spine), B (Blocks) or C (Master Style Block + Story), carries the prompts; there is no universal default and no silent switching. The agent supplies canon, event sequence/end states, acting and reference jobs, adds look/camera controls only with justification, and keeps lint and Crew choices separate from the model prompt. Drafts check the planned take length; ten seconds is only a fallback. W10 adds an animatic as a planning artifact. Explicit `[edit]` blueprint checks run in Assembly and do not force a reroll. Context is loaded per section and per technique.

Song segments remain exact excerpts of the original track. One declared class and use per audio reference; partial audio/video references name the parts taken over and not taken over already in the first prompt. Sung original performance, voice reference, dialogue, diegetic playback and score remain separate. Technique B uses exactly one dialogue notation and writes the spoken text only once; Technique C puts the music ban in its single terminal list. Timing/mouth gates rest on real media, not on claimed prompt timecodes.

# [Musicvideo] Bind the original song as performance source with exact segments and mouth ownership

Tracking: https://github.com/iret77/nexgenvideo/issues/488

Parent: #447; skill evaluation: #433.

Source: **ai-film-production v3.4 from the provided archive**; its identity is in `../../ai-film-production-3.4/inventory.json`. Product basis of this update: NexGenVideo `main` @ `8bd8fbde`. Provider capabilities are not confirmed live by this evaluation.

## Problem

"The character sings/raps" or an unspecific audio hint binds neither the song section actually selected nor the right mouth. At the same time, provider audio must not replace or duplicate the original track in the finished Musicvideo. The existing song anchor and the default `addLinkedAudio: false` remain the basis.

## Pack-owned contract

A versioned `MusicPerformanceBinding` links:

- original track hash, sample/frame-based source offsets with timebase, the segment bytes/hash actually exported and the target position on the song timeline;
- purpose `timing_only`, `performed_song` or an approved standalone dialogue/diegetic layer. Singing uses the segment as **the music actually performed**, not merely as a non-binding mood;
- singer/performer IDs, audible voices and visible mouth ownership per time range; other characters receive no unordered singing. Duet/chorus are explicit multi-speaker cases, not a global single-singer limit;
- approved lyrics/alignment where available; without lyrics the track itself can be the performance source, never singing text invented by the agent;
- segment boundaries along existing musical phrases/breath pauses where actually evidenced; otherwise a proposal with review. No universal 12-second duration and no claimed sample accuracy of a generator.

The Core plans/compiles the necessary audio/video input role according to the evidenced provider offering. If the active route does not support the performance source, a visible alternative decision arises: another executable route, imported performance, or approved non-lip-synced coverage. Silent mouth-moving is not accepted as successful sync proof.

## Final-mix policy

The original song remains the unchanged musical source at the approved timeline position. Provider audio is muted by default in the song master. Explicitly approved additional layers are separate and must produce neither song replacement nor doubled music. The pack delivery projection names song/segment provenance and confirmed credit/usage metadata; it does not decide legal questions and does not invent approvals. Generic mix/export/QC is implemented by #445.

## Acceptance

- [ ] Two segments of the same track bind different exact offsets/hashes; swapping segment, singer or target time stops before generation/approval.
- [ ] A solo fixture holds mouth ownership; a duet with overlapping approved voices remains representable. Visual/acoustic sync is actually viewed and attributed, not derived from equal hashes.
- [ ] Audio content/mode/reference limits come from the route; a wrong input slot or a route without audio conditioning is rejected before spend.
- [ ] A final-mix fixture contains the original song once, no accidentally linked provider music bed; permitted diegetic layers remain visible and separate.
- [ ] Valid paths exist without lyrics, without a content provider and with imported performance. Original media that already exists does not have to be generated.
- [ ] Reconnect/retry duplicates neither spend nor a timeline clip; #480 approves the actual number of planned performance generations, not future indeterminate retakes.

## Sources and responsibilities

[Performed music / Voice / Audio finishing, ch. 18](../../ai-film-production-3.4/handbook/post-audio-legal.md), [Music Film](../../ai-film-production-3.4/handbook/genre-baselines.md), [Music track as timing input / voice channel, ch. 14b](../../ai-film-production-3.4/handbook/video-prompting.md).

#438 owns generic multimodal reference bindings, #439 their syntax, #442/#443 review/repair, #444 assembly and #445 generic delivery. Here lie song semantics, performance/mouth ownership and the pack projection. #447 is reduced to integrating this policy; no duplicate writer.

## Shared implementation boundary

Pack-owned policy and resources consume Core writers, AssetGraph, Execution/ReferencePlan, Compiler, Review and Assembly. New versioned extension artifacts instead of stored fields in ABI-pinned types; closed tool schema, one canonical writer, independent gate and exact source lineage. Old pinned projects are not migrated on open. The locked start/phase contract is preserved; necessary deviations are decided separately before implementation. Verification exclusively via GitHub Actions, no paid generation tests. The 3.4 update is tracked in #547; no build/merge/release approval.
