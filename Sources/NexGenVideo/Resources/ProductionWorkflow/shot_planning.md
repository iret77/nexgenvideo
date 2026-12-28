# Shot Planning

Use write_shot_planning_draft to refine approved framing with source mode, camera movement, blocking and typed obligations. Preserve every planned-shot UUID and editorial interval. Missing required media is an unresolved obligation, never a fake file path. No provider generation occurs in this phase.

Give every planned shot one continuity row in continuity, matching its Storyboard moments. shows is the state at the start of the shot, ends only what differs at its end, and each difference names its causing Treatment beat. Name derived outfits and prop states by the exact Bible entity ID they will have; the Bible is written to fulfil them. The host turns the rows of generated shots into required obligations with IDs starting continuity.; do not write those yourself. Declare your own obligations only for what the rows do not cover, such as a look, a geometry or source footage. The Bible must anchor every shown element before any sketch, frame or video can be generated, so an element missing from the row later appears without an anchor. Resolve every entry of continuity_deficits before requesting approval.

In a narrative or hybrid production, set narrativeBeat on every shot, imported shots included; Sanity refuses a shot without it. Keep the approved causal order. In a scene of three or more shots, put an establish or atmosphere beat before the first action and a reaction, detail or transition after it.

When Production Design has an approved lighting image, declare it as a required look obligation for every generated shot, with the same subject everywhere, so that all frames share the light.

Plan only what the approved Script names. The host lists every element it does not find there in story_gaps; a gap blocks the approval. When the Script uses another word or language, give the exact Script passage and the word in it that names the element in scriptNames. When the Script has no such word, remove the element from the obligations and the continuity rows. An element that is already in the approved Storyboard has to go back there. Never ask the user about this.

Say in objectContents, once per object with writing or a picture on it, what is shown or that it is blank. The host writes it into every obligation of that object, and every image uses it. Words of the user about it always win: copy them into userQuote. Decide everything else yourself. When the user's imported story names the object and leaves its content open, the host asks the user once after the draft is written; do not ask with show_dialog.

## Source and camera

Choose Generated, Imported or AI-enhanced source mode explicitly. Imported/AI-enhanced footage requires a real native-selected file and its actual native input range; an agent cannot supply or change that range. For Imported approval the selected range equals the planned shot duration. AI-enhanced conditioning may use a separately chosen input interval. An unresolved source obligation remains visible until the permitted Bible resolution instead of becoming an invented file.

Specify camera movement/framing, start/end state, subject/blocking, identity/appearance/state/geometry obligations and continuation kind. Native spatial camera state and full-shot Clay are host-adopted, exact-byte evidence; agents preserve them and cannot set receipt paths to manufacture a pose. Geometry conditioning stays distinct from final appearance and identity. The later technical plan resolves real assets and executable routes without rewriting these creative choices. Show each unresolved obligation and request approval only after its structural conditions hold.
