# Shot Planning

Use write_shot_planning_draft to refine approved framing with source mode, camera movement, blocking and typed obligations. Preserve every planned-shot UUID and editorial interval. Missing required media is an unresolved obligation, never a fake file path. No provider generation occurs in this phase.

Give every planned shot one continuity row in continuity, matching its Storyboard moments. shows is the state at the start of the shot, ends only what differs at its end, and each difference names its causing Treatment beat. Name derived outfits and prop states by the exact Bible entity ID they will have; the Bible is written to fulfil them. The host turns the rows of generated shots into required obligations with IDs starting continuity.; do not write those yourself. Declare your own obligations only for what the rows do not cover, such as a look, a geometry or source footage. The Bible must anchor every shown element before any sketch, frame or video can be generated, so an element missing from the row later appears without an anchor. Resolve every entry of continuity_deficits before requesting approval.

In a narrative or hybrid production, set narrativeBeat on every shot, imported shots included; Sanity refuses a shot without it. Keep the approved causal order. In a scene of three or more shots, put an establish or atmosphere beat before the first action and a reaction, detail or transition after it.

When Production Design has an approved lighting image, declare it as a required look obligation for every generated shot, with the same subject everywhere, so that all frames share the light.

Plan only what the film shows. The host looks for every character, place, prop and state in the Script, the Storyboard, its approved continuity rows and the user's confirmed references, and lists what it does not find in story_gaps. For those call write_shot_planning_draft again with only origin and storyEvidence: quote the exact passage you mean, for example when it uses another word or language, or send no quote. The user then decides once whether to leave them out. Remove everything listed in story_left_out from the obligations and the continuity rows.

## Source and camera

Choose Generated, Imported or AI-enhanced source mode explicitly. Imported/AI-enhanced footage requires a real native-selected file and its actual native input range; an agent cannot supply or change that range. For Imported approval the selected range equals the planned shot duration. AI-enhanced conditioning may use a separately chosen input interval. An unresolved source obligation remains visible until the permitted Bible resolution instead of becoming an invented file.

Specify camera movement/framing, start/end state, subject/blocking, identity/appearance/state/geometry obligations and continuation kind. Native spatial camera state and full-shot Clay are host-adopted, exact-byte evidence; agents preserve them and cannot set receipt paths to manufacture a pose. Geometry conditioning stays distinct from final appearance and identity. The later technical plan resolves real assets and executable routes without rewriting these creative choices. Show each unresolved obligation and request approval only after its structural conditions hold.
