# Pipeline agent harness

Status: locked release contract.

The host has one production workflow. A production binds it in one of two ways: a format pack such as
Music Video, resolved by its exact pack, version, project schema and workflow (`musicvideo.pipeline.v2`),
or the host's own declaration `core.production.v2` / `2.0.0` without a pack. A project that holds
production data but declares neither is refused at open.

The agent explains and proposes; deterministic host code owns ordering, persistence, invalidation,
and approval eligibility. Packaged phase prose is guidance inside this state machine, never the
state machine itself. Common current-phase, exact-byte lineage, consent and source-ownership
invariants apply with and without a pack. An existing project changes its contract only through an
explicit pack upgrade in the Recovery copy.

## Canonical phase order

Music Video `musicvideo.pipeline.v2`:

`project_init → analysis → brief → production_design → treatment → script → storyboard → shot_planning → bible → shotlist → sanity → frames → render_review → render`

A production without a pack has the same phases except `analysis`, and no Track or Lyrics intake. The
workflow identity, never file presence or the pack ID alone, selects the order.

Script, Storyboard and Shot Planning plan in text and structure and generate nothing. The Bible then
anchors every character, ensemble, location, recurring prop and state that Shot Planning requires.
Only after its approval does Shot List run the sketch pass for the Storyboard moments; Frames and
Render follow. Before the approval the host refuses `compile_storyboard_sketch`, `generate_video` and
every `generate_image` or `prepare_generation_batch` outside Production Design and Bible, and names the
open phases and missing anchors.

Music Video `project_init` follows the separate observable intake contract in
`docs/MUSICVIDEO_START_CONTRACT.md`. Every later phase follows the same four-part contract:

1. a schema-validated writer or deterministic runner;
2. a structural gate requirement for the canonical artifact;
3. a cumulative input/output lineage fingerprint;
4. the common phase text followed by the packaged instructions for that exact phase.

## Phase artifacts

Paths are relative to the pipeline data root; `N` identifies the immutable revision.

| Phase | Canonical writer | Canonical artifact |
|---|---|---|
| Project Init | host Track/Lyrics intake | `audio/`, optional `lyrics/` |
| Audio Analysis | `run_phase`, `write_analysis_interpretation` | measured and interpreted `analysis/` |
| Brief | `record_affect`, then `write_brief` | `analysis/affect.json`, `brief.yaml`, synchronized `project.yaml` |
| Production Design | `write_production_design` | `production_design/production_design.yaml` and referenced files |
| Treatment | `PipelineTreatmentWriterV2` / `write_treatment` | versioned treatment plus `treatment/current.md`; versioned/current causality JSON alongside it |
| Script | `PipelineScriptWriter` / `write_script` | `script/vN.v1.json`, `script/current.v1.json` |
| Storyboard | `PipelineStoryboardBundleWriter` / `write_storyboard_bundle` | `storyboard/vN.v2.yaml` and `current.v2.yaml`; versioned/current causality, timing and identity JSON alongside it |
| Shot Planning | `PipelineShotPlanningWriter` / `write_shot_planning_draft` | `shot-planning/vN.v1.json`, `shot-planning/current.v1.json` |
| Bible | `write_bible` | `bible/bible.yaml`, generated-asset proof, and referenced files |
| Shot List | `PipelineProductionPlanWriter` / `write_shotlist` | `shotlist/vN.v5.yaml`, `shot-planning/promotion-vN.v1.json`, `shot-planning/promotion-current.v1.json`; from production knowledge 3.8.2 `shotlist/scene-continuity-vN.v1.json`, with the director's waivers in `shotlist/scene-plan-waivers.v1.json` |
| Sanity | `run_sanity` | `sanity/report.json` |
| Frames | `run_phase`, `crop_to_aspect`, `record_render`, `save_frame_audit` | role-aware Frames manifest, exact images, exact audits |
| Render Review | `PipelineRenderReviewWriter` / host page review started by `get_render_review_inputs` | `render-review/vN.v1.json`, `render-review/current.v1.json`, exact bound receipts under `render-review/receipts/` |
| Render | `run_phase`, `record_render`, `assemble_timeline` | final render manifest, render-proof sidecar, exact provider videos or accepted animated stills, and exact timeline assembly proof |

Storyboard timing owns editorial duration. Shot Planning and promotion bind that timing,
stable shot identities, sources and execution choices; they cannot silently change the approved edit.

Only these canonical artifact writers may capture fresh phase lineage. Adjacent actions such as preview
assembly, media inspection, generation, copying, or cropping may support a phase but cannot legitimize
an artifact written outside its validated writer. File staging is restricted to image-asset paths in
Production Design and Bible; it cannot read from or overwrite canonical pipeline artifacts. Native
sketch import separately validates real images and binds host-owned `storyboard/sketches/`
bytes through its canonical sketch writer; it does not widen generic file staging. Scene3D
extraction accepts only pipeline-local panoramas and writes only beneath the matching Bible location.

The Intent Ledger is evolving creative memory, not a planning artifact. Bible and Frames may update it;
those updates apply to subsequent compiled prompts and do not retroactively invalidate already reviewed
media. Exact generated-media proofs retain the provider prompt that was actually used.

The harness also exposes an explicit capability set per phase for both phase-bound writers/runners and
current-phase support tools. Planning phases cannot invoke rendering tools; Production Design and Bible
may generate stills; Frames may generate/crop stills; Render may generate final media. A tool outside
the current phase's capability set is rejected before it can spend money or mutate the project.

Storyboard supports only `compile_prompt` and `import_media` and is approved without images; every
shot needs at least one planned moment. Shot List adds `compile_storyboard_sketch`,
`assign_storyboard_sketch`, `generate_image` and `prepare_generation_batch` for sketches of those
moments; `generate_image` accepts only a compiled sketch request there. An assigned sketch is written to
`storyboard/sketch-assignments.v1.json`, which no phase lineage reads, so the approved Storyboard, Shot
Planning and Bible stay valid. A generated sketch never replaces an image the user chose, nor a damaged
image that nothing shows to be generated. Shot List approval requires a verified sketch for every Storyboard moment.

A sketch request and its assignment record the shot's story steps and what the moment shows: its continuity
row with the states and holders the Bible resolves. When one of them changes, the moment opens again. A request
of an earlier build without these values is compiled again before it is sent or assigned; an assignment of an
earlier build is judged by what it recorded, and a generated sketch also by the states and holders its request
stated; without such evidence it stays. A sketch that cannot be read is marked at its own moment and leaves
the rest of the Board in view.

Every generated still that is not a frame gets one recorded look in `image-verdicts.v1.json`, written by
`record_image_verdict` and bound to the project, the exact file, its request, its target and the approved
text. A generated Production Design reference or lighting anchor, every generated image a Bible binds and a
generated sketch need a current match before they are bound or assigned. `GeneratedImageGate` decides this
for the writers and approvals of both phases; it recognizes a generated image by its generation receipt or
staging record, not by its path. A look at a Bible image also holds only for the description of its state or
variant: the write that binds the image binds its look to that description, and once the description changes,
the approval asks for a new look at that entity's images. Images the user confirmed or chose and spatial geometry need none. While
Frames is open, a generated frame gets its look with `save_frame_audit`.

The same gate covers the free references of an agent's image or video order, single or batch: before the
prompt is compiled or priced, and again right before the request is sent. Where the image comes from decides, not
the phase: every generated reference needs a current match for some target, or, for a frame, an audit without an
unaccepted blocking finding. Outside Production Design and Bible `record_image_verdict` takes kind `image` for it, a
look against the image's own request that binds nothing in the Bible. In Production Design a request sends the
reference images it names, otherwise those the design draft binds, without looks rejected since; other files under
`production_design/refs/` are not sent. One repeat may send a mismatching image: the one that edits it, for the same
target and with `retake` naming it (`GenerationEdit`); the new image needs its own look. The references of planned
sketches, frames and videos passed their own approval, and what the user sends from the Generation panel is
the user's choice.

The sketch pass relies on the approved Bible. `ApprovedBibleCheck` runs its full check once, away from the main
actor, and holds until a file it read changes. Later steps only confirm by file stamps that nothing changed;
after a change the full check runs again, and what it finds is the step's refusal. Preparing a batch confirms
this away from the main actor before its first request and once more before the user reviews the batch, not for
every request. When the batch is sent, each request is confirmed again right before it goes out,
also away from the main actor.

From the second run on for the same storyboard moment, shot frame, reference obligation and view, or shot
video, a request carries `retake`: the newest result, the finding, one cause (wording, reference, model or
chance) and, except for chance, one line that names what changes. The name of a look and the view of a
reference are the agent's own words, so the checks decide: after a look, or a reference image of the same
obligation or subject, that was rejected or never checked, the next request repeats it, whatever its name or
view is, until an image matches or the user answers the image question about it. The images of one batch are
no repeats of each other. An accepted view is repeated only when it is ordered again. Looks derived in Bible
count per approved Production Design image they come from. `TakeRepairPlan.requireForGeneration` checks `retake` before the approval, before
submission and before dispatch, for single and batch requests alike. It rests on the image verdict, the
frame audit, or for a video the user's take review or the `inspect_media` receipt. A sketch is judged
against the moment it was compiled for. A run without a result and the variants of one order are no repeats.
An audit and the user's acceptance belong to one image file and its bytes; the audit of a recorded frame also
counts as the look at the result it was recorded from.

`GenerationRunHistory` reads the runs from their spend receipts, single and batch. The media library only says
which results can still be looked at: removing one leaves its run in the count.

Under a phase approval or an automatic amount, at most two repeats of a frame, a look or a reference with
an open finding start on their own, counted by the runs actually started. After that the user decides on the card of
the next run, as for a frame, look or reference that passed its check, a frame the user chose or whose deviation
the user accepted, every repeat of a Storyboard sketch, and any request, videos included, whose previous result
is no longer in the library; that one carries no `retake`. "Rerun" on such a result starts an agent task;
free library media reruns directly.

The host owns every sketch request. The compiled prompt names the cast with its Bible appearance, the
location, the props and the approved look; the ordered references are the characters, the location, the
accepted earlier sketches and the props, cut at the model's `maxReferenceImages` with the omitted images
named in the tool result and the approval card. A moment that continues an earlier one (same setup, a
carried prop or a derived state) cannot compile until that earlier sketch is assigned, and one batch takes
no two dependent sketches. Sketches run only on the image model the user chose for the project or in the
Brief; without a choice, compilation opens the native model choice. An agent-supplied model is refused.

## Runtime invariants

- Before any phase tool executes, that phase must be the single current phase, its host-owned intake
  must be complete or explicitly declined, all earlier gates must be approved, and the immediate
  predecessor's structural requirement plus lineage must still be current. Editing an approved phase
  requires an explicit rewind.
- A project has at most one host-executed phase job. Concurrent calls and MCP reconnect retries for
  its current phase join that job instead of starting duplicate work; a different phase is refused
  until it settles. Runner-emitted stage boundaries are the only source of user-visible progress.
- While a phase job is running, approval, revision-state changes, and rewind fail before mutation.
  Approval becomes available only after the completed canonical artifact passes the same structural
  gate used by agent approval.
- Pipeline approval controls derive their enabled state from that shared approval check. They stay
  visibly disabled while it is blocked, and the mutation re-runs the check to close click-time races.
- A successful canonical write rewinds its own gate and every downstream gate, then records lineage
  from the current cumulative inputs and exact artifact bytes.
- Native artifact edits use the same canonical data root and phase-access guard as agent tools. They
  cannot change an approved or future phase implicitly; the pipeline must first be rewound until that
  artifact's phase is current.
- An upstream-input mutation rewinds the affected phase and downstream phases without recording new
  artifact lineage.
- Gate approval through the agent and through the Pipeline panel uses the same fail-closed requirement.
- Missing, unreadable, mismatched, manually changed, or stale lineage blocks approval.
- Project files are accepted only as regular files inside the project; symlink and traversal escapes
  never count as artifacts.
- Track discovery has one engine-owned implementation shared by intake, analysis, writers, and gates;
  an audio symlink escaping the project is not a track.
- Production Design, Bible, and Shot List image references must resolve to actual image files before
  their typed writer persists them, and the approval gate repeats the check independently.
- Every media path referenced by the Shot List is part of its exact-byte lineage. Replacing an
  AI-enhancement source or explicit reference at the same path invalidates Shot List and every
  downstream phase.
- The Shot List view still opens when single shots have a missing file or an outdated model and marks
  those shots; gates, writers and renders stay strict.
- Every generated or AI-enhanced Shot List shot carries its action, states, camera, blocking and
  acceptance as `ExecutionShotV1` in the production plan (`shotlist/vN.v5.yaml`); imported shots omit
  the generation requirement. Active core production profiles determine which conditional fields and
  sanity checks apply. Prompt compilation projects the approved action, states,
  blocking and Production Design look; camera move, continuity locks, match-action cue and rescue
  cut enter a video prompt only through a recorded steering entry with its reason, except where a
  model's container requires them (the Veo camera line).
- A required spatial blockout binds stable location-local camera setups, metric layouts, entity
  shapes, State Ladder IDs, camera paths, internal shot ranges, cut kinds, and shot-owned timed
  reference roles. Native graybox export and imported QuickTime blockouts pass through the same
  canonical Shot List writer. The blockout proof binds those exact canonical bytes, the ordered
  setup/shape/state identities, and the exported clip hash; a changed plan, assignment, or clip
  blocks approval before generation.
- Analysis binds to the exact track hash. Frames bind each required role to its exact image hash,
  compiled provider prompt, generation model, and current vision audit. Render binds each
  non-imported final shot to its exact executable delivery, compiled provider prompt, generation
  model, and the exact current conditioning inputs required by the Shot List. A provider-video
  delivery binds its video hash and source video, start/end frames, or deterministic reference-image
  plan. An animated-still delivery binds the exact accepted Frames image, adds no Render generation
  cost, and binds its deterministic timeline motion and placement.
- Model-dependent Sanity checks validate each shot against the capabilities of its actually selected
  production route, as captured from the host's live catalog in that route's capability snapshot. The
  active pack's versioned capability file holds only pack rules per model family: for a selected route
  of a known family it adds those rules, never provider facts such as duration, keyframe, or aspect
  support; while a shot has no route selected for its current requirement, the family rules of the
  pack's default render model stand in. Provider aliases of one family share one rule set. An unknown
  family adds no pack rules and, without a selected route, gets only the generic checks; it never
  fails Sanity by itself. A selected route that is unreadable, schema-mismatched, or inconsistent with
  its fingerprints, or whose execution plan is missing or unreadable, fails closed, as does a missing
  or invalid pack rule file.
- Imported and AI-enhanced shots never enter Frames. Every AI-enhanced shot declares one project-local
  `source_path` in the Shot List; `next_render_shot` resolves that source for the agent, and Render
  approval rejects any missing, changed, or substituted source.
- Conditioning is an explicit, versioned plan decision. Existing pinned plans retain their exact
  behavior; adopting a new strategy requires an explicitly approved plan and, where necessary, the
  transactional Recovery-copy pack upgrade. No route silently substitutes one strategy for another.
- A chained generated shot uses either `frame_continuation` or an explicitly chosen `native_extension`.
  Frame continuation retains the predecessor's extracted last frame as its sole start condition:
  `keyframe_strategy=none`, `seedance_input_mode=keyframe`, no explicit reference images, and no
  separate Frames start image. Its proof binds the exact predecessor video and extracted frame.
  Native extension instead binds the exact approved predecessor video, direction, boundary state,
  permitted original references, and a verified executable extension mode. An extracted frame cannot
  stand in for its video input, and no first frame is added implicitly.
- `reference_anchor`, `two_state_interpolation`, and explicitly selected `first_frame` are distinct
  conditioning strategies, not substitutes for chaining. A reference anchor occupies a genuine
  reference slot; interpolation uses the same shot's approved start/end states in their actual input
  slots. Frames owns the required still approvals; Render Review then checks the current render inputs
  without replacing the Frames approval. Missing capability,
  changed input bytes, substituted slots, or unapproved states block before spend and at Render
  approval. Imported and AI-enhanced source ownership remains unchanged.
- Every Bible sheet and Scene3D panorama binds exact current bytes to one of two host-recorded
  provenance classes: a completed generation with compiled prompt/model, or an identity image the
  user explicitly confirmed in the host-owned prepared-character/location intake. A confirmed image
  may be adopted as the demanded canonical view without generation; an arbitrary library import may
  not. Only a demanded view lacking either proof is generated. Spatially derived geometry has separate typed
  exact-byte provenance; neutral Clay is never identity or appearance evidence.
- A confirmed character or location image may also be staged as a Production Design look reference
  or lighting anchor. `production_design/provenance.json` records that copy under `source_records`
  with source kind `identity_look_reference`, the exact target hash and the intake confirmation.
  The copy never writes the intake record or Bible adoptions, so the image keeps its identity role
  and every approval stays valid.
- The lighting anchor (a generated look test image or a confirmed identity image) is staged with
  `copy_project_file`, which places it in the project's own output folder
  `production_design/lighting/<namespace>/…` and returns that path. `write_production_design` binds
  exactly that path; the Production Design gate accepts a path inside that folder or
  `production_design/lighting_anchor.png` and nothing else.
- A real outfit or persistent identity-state change is a distinct Bible entity plus the versioned
  `bible/identity-variants.v1.json` inheritance artifact. Its changed attributes are exhaustive;
  every undeclared attribute remains byte-identical to the base entity, inherited paths must be
  actual base Canon images, and the derived entity owns distinct proven sheets. Storyboard and Shot
  List select the derived entity id, so the normal reference planner consumes its Canon directly.
- The plan keeps a continuity ledger. `bible/entity-states.v1.json` holds the states
  of recurring props (state, description, condition, holder); a state is the exact Bible entity whose
  approved sheet shows it. Storyboard and Shot Planning bind one row per moment and per shot
  (`continuity-ledger/v1`) naming entity, state and holder. A state or holder change needs its visible
  causing beat. Approval of both phases, Bible approval and every sketch, frame and video generation
  check the row against its predecessor and refuse a named deficit. Rows of generated shots become
  required Shot Planning obligations. Frame plans carry the shown state sheets as required references
  and earlier frames with a resolved audit as optional identity anchors; a required reference beyond
  the model limit is a deficit, never a silent drop.
- `source_mode=imported` is deliberately outside provider rendering. Therefore empty Frames/Render
  manifests are valid only when the current shot list requires no provider-generated assets.
- Timeline assembly completes the Render artifact and covers provider outputs plus every imported
  Shot List source. `assemble_timeline` writes the exact clip, source,
  placement, duration, and motion proof; the Render gate rejects missing, stale, substituted, or
  incomplete assembly. Provider videos retain their source motion. Animated stills receive the
  deterministic host-owned motion declared by their execution plan.
- End-frame audits bind explicit visible character count, positions, gaze, zones and distinct camera
  fields in the canonical execution inputs. Moving cameras require end framing, angle and height;
  static cameras retain their declared constraints unless explicit end values override them. Start
  geometry remains owned by the Shot List. Historical audits stay readable without granting current
  approval when execution inputs are stale.
- A production frame is one image without a mask. In Frames and Render, an image, video or upscale
  that belongs to no shot is a free request: the user confirms each one, also below the cost limit
  and under a phase approval, and it stays a library item. The same confirmation applies
  when a request runs on another model than the user's one-time or project choice.
- The compile token binds the prompt together with the lyrics, style instructions and references of
  the request, for a References image also with the obligation it fulfils, whose locked decisions the
  prompt states. A changed value needs a new compile before any spend.
- `run_provider_tool` runs only operations NGV names, and only when the live input schema matches the
  checked one before the approval and is still the same at the call.
- An upscale of a recorded frame candidate is a new candidate of the same shot and role. Its receipt
  binds the source candidate, and it needs its own audit.
- A Script event that no Storyboard step uses needs one reason. The reasons are bound to the Script
  and Storyboard version and appear in the Storyboard approval.
- Every new frame audit needs the observation receipt that `inspect_media` returned for the exact
  current image. The audit and its acceptance belong to that image; auditing another candidate of the
  same shot and role leaves them in place.
- Read-only image inspection never changes phase artifacts. Bounded transient observations become
  durable exact-byte evidence only when their canonical audit is saved. Minor/blocking findings
  require repair or native user acceptance of the exact audit, image and style with a reason. This
  acceptance is available only in the current Frames phase, preserves original findings, and expires
  when its bound evidence changes. Agent routing must respect a still-current explicit acceptance.
- Style criteria declare the media evidence they require. Stills cannot attest timing, cut relations,
  motion or audio. An approved production style requires native human review of the actual timeline
  before movie export, with observations or explicit deviations for each criterion. The receipt
  binds the cut and exact source/style bytes and is rechecked before and after encoding. It does not
  re-seal the Render phase, and does not gate project backup or XML interchange.

## Release evidence

The release suite must fail if:

- the phase order or coverage differs from the exact supported workflow bound to the project;
- a phase lacks a gate, lineage provider, packaged instruction document, or executable writer path;
- a non-writer can capture lineage;
- a changed upstream input permits later phase work;
- an artifact or generated media file changes after its recorded proof;
- a future or approved phase can be mutated without becoming the current phase through rewind;
- a phase-bound runner or writer is accepted outside that phase's explicit capability set;
- a Storyboard sketch, frame or video can be generated before the Bible is approved;
- assigning a sketch invalidates an earlier approval, or Shot List passes with an open moment;
- an MCP reconnect duplicates or loses a running host phase, or a running phase can be approved;
- the Pipeline UI enables approval while the shared approval check is blocked;
- a Render passes with missing, stale, substituted, or unplanned conditioning input;
- host intake appears in an unsupported phase or violates the locked startup sequence;
- an imported-only project cannot create and approve valid empty Frames/Render artifacts.
- a new agent-written generated or AI-enhanced shot omits its production plan, a narrative/hybrid
  planned shot omits its narrative beat, or a generated long take reaches Sanity without a declared
  risk and rescue cut.

macOS execution evidence comes from the GitHub Actions build, native acceptance and release
workflows. Local Swift builds and tests are prohibited. Source validation and contract review alone
do not establish runtime or visual acceptance.
