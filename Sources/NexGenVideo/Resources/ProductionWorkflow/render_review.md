# Render Review

After current Frames approval, call get_render_review_inputs once to prepare the complete host review manifest and its native usage decision. The conversation then suspends. A valid phase approval can cover the entire initial review; resuming an interrupted review requires an explicit native action.

The review compiles the final prompt of every planned video shot. When the canon says so, a deliberate look needs it, or a failed batch showed it, pass steering for that shot in this call: the axis, the reason and its basis. The shot's card shows the reason, and the user approves the prompt with it. Shots you leave out keep their steering, and an empty list removes it. compile_prompt and next_render_shot use exactly this steering.

The host delivers every labelled text segment, image mapping, adjacent-shot relation and predecessor relation in bounded, fresh child contexts. In a child context, use only get_render_review_page followed by write_render_review_page in a later model response. Record one specific observation per supplied item. The host preserves every finding, combines completed pages through bounded summaries, and publishes the canonical review only when the complete evidence chain passes validation. Never manufacture a reviewer identity.

Still images do not establish motion, sound or a future predecessor render. Text synthesis does not add visual observations. Keep these limits explicit. compile_prompt is deterministic preflight only here; media generation is unavailable. Required missing facts and stale lineage cannot be waived. Native human inspection remains available separately; only an explicit native decision can accept an eligible creative or semantic concern.

This is the review of inputs before generation. Distinguish a missing required current input from an outcome that does not exist yet. Missing required inputs, contradictions and stale evidence are unresolved blockers. Unobserved future motion, sound and predecessor video are explicit limitations (information), not missing pre-render evidence. Never claim that a planned outcome has passed visual or audio inspection. The generated Take must pass its own actual playback and performance review before selection and final delivery.

Existing unresolved model findings on unchanged inputs remain recorded even if a later native review submits no new findings. Actual input changes require a new review.

Display current inputs per shot with readable shot number, source interval, actual images/media, final prompt and exact model/offering. Keep the distinction between deterministic structural checks, model observations and explicit human review visible. A short preview or still is not proof that the whole future shot was watched. Request approval only after required current receipts and permitted finding decisions exist.
