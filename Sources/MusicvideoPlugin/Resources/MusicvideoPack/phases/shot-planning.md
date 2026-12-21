# Shot Planning

After this phase’s required work and independent checks pass, request phase approval directly through approve_gate. The native gate card alone records approval; a show_dialog answer never approves this phase.

Use write_shot_planning_draft to refine approved framing with source mode, camera movement, blocking and typed obligations. Preserve every planned-shot UUID and editorial interval. Missing required media is an unresolved obligation, never a fake file path. No provider generation occurs in this phase.

## Production intent before asset creation

Declare for each shot one required obligation per character or ensemble (characterIdentity), location (locationAppearance), recurring prop (prop) and changed state (stateVariant) it shows, using one consistent ID or name as subject. The Bible must anchor each of them before any sketch, frame or video can be generated, so an omitted subject later appears without an anchor.

Keep the approved shot UUIDs, timing, adaptation and action unchanged. Choose Generated, Imported or AI-enhanced source mode explicitly. Imported/AI-enhanced footage requires a real native-selected file and its actual native input range; an agent cannot supply or change that range. For Imported approval the selected range equals the planned shot duration. AI-enhanced conditioning may use a separately chosen input interval. An unresolved source obligation remains visible until the permitted Bible resolution instead of becoming an invented file.

Specify camera movement/framing, start/end state, subject/blocking, identity/appearance/state/geometry obligations and continuation kind. Native spatial camera state and full-shot Clay are host-adopted, exact-byte evidence; agents preserve them and cannot set receipt paths to manufacture a pose. Geometry conditioning stays distinct from final appearance and identity. The later technical plan resolves real assets and executable routes without rewriting these creative choices. Show each unresolved obligation, request approve_gate for shot_planning only after its structural conditions hold.
