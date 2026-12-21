# Shotlist

Use write_shotlist to promote the exact approved timing, technical draft and Bible to the normalized production plan in one transaction. Preserve stable UUIDs and source choices; resolve every required obligation. Never construct a legacy sNNN Shot List for this contract.

## Storyboard sketches

The approved Bible makes this the sketch pass. Every required Storyboard moment needs a sketch before Shot List approval; the host blocks the approval and names the open moments. Call compile_storyboard_sketch with the shot UUID, moment ID, the Storyboard fingerprint and an available image model. The host compiles the moment's intent and framing. Pass compiledPrompt, compileToken, the literal shotId="none" and storyboardCompileReceipt unchanged to generate_image with numImages=1; generate_image accepts nothing else in this phase. prepare_generation_batch may collect these exact requests under one review; keep each storyboardCompileReceipt with its own request. The existing native spend card authorizes the request and can cover the phase.

Inspect the returned image, then call assign_storyboard_sketch with its media ID, its compilation receipt and the same Storyboard fingerprint. An assignment appears on the Storyboard Board and Animatic and changes neither the approved Storyboard, Shot Planning nor Bible, nor the fingerprint. Generate no replacement when a valid sketch exists. A moment whose image the user chose keeps it; the host refuses a generated replacement, and the user can also choose an image for any open moment there. A declined or failed generation remains visibly open: explain the failure and retry within the existing consent. Sketches are planning images; they never replace a required Frame, sheet or render reference.
