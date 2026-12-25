# Storyboard

Read `recognized_lyrics` from the approved analysis when no lyrics were supplied. Its `recognized` text and word/line times are unreviewed speech-recognition context, with model confidence where available. Keep lyrical interpretations provisional; these timestamps do not qualify as known-text alignment or performance timing proof. `no_vocals_detected`, `unavailable` and `failed` have distinct meanings; never invent missing words. Supplied lyrics take priority. Do not create a lyrics assignment or change conversation language from recognized text.

After this phase’s required work and independent checks pass, request phase approval directly through approve_gate. The native gate card alone records approval; a show_dialog answer never approves this phase.

Use the native playback range and original analyzed track. Beat/Section plans respect the selected interval; Multicam source plans retain full-song 0…actualSongEnd and the selected excerpt applies only at later output assembly/export. The host derives the exact original AudioBinding; never substitute another track or change its offset.

Write the complete action/adaptation/timing draft with write_storyboard_bundle. It allocates stable shot UUIDs and returns the current fingerprint. A moment is a visual instant inside a shot, not another cut. The approved Script remains authoritative. Beat/Section plans use the selected playback range; Multicam source plans cover the full original song and apply the selected excerpt only at assembly/export. Preserve native edits and exact framing.

This phase plans in words and structure; it makes no image. Give every shot its required moments with a concrete visible intent, exact offset and framing, and name the recurring characters, places, props and their visible states with the same words everywhere. Shot Planning and the Bible turn these names into approved anchors. The host refuses every image and video generation for Storyboard, Frames or Render until the Bible is approved. Sketches of these moments follow in Shot List with those anchors; they do not reopen this phase.

A user may already choose an own image for a moment through the native Storyboard controls. import_media only creates candidates; it does not choose a sketch or fabricate native selection. Never invent receipts, provider IDs, generation provenance or source-frame evidence. Never offer or promise a generated sketch in this phase.

Give every moment one continuity row in proposal.continuity: the exact characters, ensembles, location and props it shows, the state each is in, and who holds or wears each prop. An empty row states that nothing recurring is visible. When a state or holder differs from the last earlier moment that shows the element, name the Treatment beat that visibly causes it. Resolve every entry of continuity_deficits before requesting approval; the host refuses approval and generation of an unexplained change.

## Musical and visual construction

Translate approved Script scenes into stable planned shots with explicit adaptation links, visible action, framing and intra-shot moments. Every required Script action must be covered or have its explicitly reviewable adaptation decision. A second moment within a shot is not an editorial cut. Keep world chronology/causality separate from display order. Use native reorder/duplicate/split/delete/timing edits as genuine new canonical revisions; never overwrite a native decision with an older agent draft.

Beat mode places cuts on measured beat/downbeat boundaries when appropriate. Section mode follows the actual musical structure and can use several atomic coverage shots within a section. Multicam uses two to five distinct camera setups across the complete song, each beginning at zero and ending at the exact original audio end. Do not invent section timestamps, shorten the song to a frame boundary, or duplicate a shot identity merely because it overlaps two musical sections.

Give each longer section some shots that do not advance the story but show mood, a detail or performance: about one shot in four. Make the bridge look different from the rest of the song. The first and the last shot of a section are good places for transitions.

Give each shot one readable primary action, concrete start/end state and a deliberate camera/framing intent. Vary shot size, axis and height with purpose; consecutive shots of one subject need an intentional size or angle change, or an explicit jump-cut intent. Establish a new location unless deliberately withholding orientation. Resolve figure entrances/exits, eyelines, screen direction, positions, prop ownership, floor contact and visible world zones. Additional required image moments make changes inspectable inside a long shot.

Preserve the Brief's visual language and selected director pattern; justify a deliberate departure in the canonical intent. Refrains may repeat a motif while changing its state or visual function. Avoid unmotivated framing/camera monotony and unplanned crowds, off-screen actors in visible descriptions or literal model instructions phrased as metaphors. Plan demanded identities, location views, props, state variants and geometry for later Shot Planning/Bible without inventing existing assets. Use actual model-reference capabilities to expose infeasible obligations early; do not silently drop a required reference.

Before requesting approve_gate for storyboard, show the planned shots and moments with their action, framing and exact timing. Summarize the visual and musical arc and list the characters, places, props and states that the Bible has to anchor. Say that sketches follow after References are approved. Missing images do not hold up this approval; a shot without a planned moment does.
