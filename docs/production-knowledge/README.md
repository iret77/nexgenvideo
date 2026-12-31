# Production knowledge revisions

[ai-film-production 3.8.2](ai-film-production-3.8/README.md) is the source revision of new projects, identical to upstream tag `v3.8.2` (commit `d2b403dd`). Its [migration contract](ai-film-production-3.8/migration-3.8.spec.md) specifies what it adds to the 3.6.0 runtime.

[ai-film-production 3.6.0](ai-film-production-3.6/README.md) is the revision before it, which its projects keep: the supplied archive, whose files are identical to upstream tag `v3.6.0` (commit `46a02f20`). Its [migration contract](ai-film-production-3.6/migration-3.6.spec.md) specifies how the runtime adopted it. The [3.6.0 runtime status](ai-film-production-3.6-runtime-status.md) records what the runtime applies.

## Which revision a project uses

The project's pin decides: `production-knowledge-pin.json` in the project's engine data. Starting a production creates that data and writes the pin with it, for 3.8.2. A project started before keeps its pin, for example 3.6.0. A production without a pin, or with a revision this version does not know, is refused; it is never served another revision. Prompts written without an open production use 3.8.2. Opening a project never writes or changes its pin, and every production-knowledge read uses the pinned revision, so one project never mixes revisions.

## What changes in a 3.8.2 project

Everything a 3.6.0 project has, and in the shared workflow of Generic and Music Video:

- **Scene plan.** The Shot List carries one continuity plan per scene: ground plan, time and light, background figures, details that belong to one side of the body, and what every cut hands over. A cut needs a new camera position or a full step in framing; a jump cut is the director's decision for exactly that cut. Only the director can waive the plan of a scene.
- **Evidence for the action.** A take is reviewed against each acceptance criterion of its shot. A take in which a required action is missing is rejected, however good it looks.
- **Cut checks.** Every picture cut of the reviewed film is measured for near-identical pictures and light jumps and decided one by one.
- **Stills.** Every generated or corrected still gets a complete review of the whole picture before it is offered for approval.
- **Refusals.** A provider's content refusal is recorded as such. It is not a failed roll, is never sent again automatically and never moves to another provider by itself.
- **Protected wording.** A repair keeps the prompt passages that worked; a prompt that lost one is not sent.

## What 3.6.0 brings to a project

- **Prompting technique.** Before Treatment, the agent applies the pinned selection criteria to the approved Brief and Production Design. NexGenVideo records A (Caption Spine), B (block structure) or C (Master Style Block + story) as ASSUMED and shows the reason in Decisions. A later request for a different visual result can confirm a change. The project keeps the decision history and invalidates prompts compiled under the previous technique.
- **Prompt economy.** A compiled video prompt states the action, the canon content and the end state. Camera, continuity locks, the match-action cue and the rescue cut enter it only with a recorded reason (the canon, a deliberate look or a failed batch); Veo prompts always carry the approved camera line, because Veo's prompt format requires it. Settings such as aspect ratio and resolution live in the Render Slate, not in the prompt text.
- **Render Slate.** Every video and image prompt run in a production carries a Render Slate in its generation package: Render ID, intent, crew choices with their reasons, the route it runs on, settings, inputs and, for video, the prompt's lint result. An agent-written video prompt that fails the lint (more than one negation, an absolute measure, a broken timeline) is not sent; a prompt the director writes is recorded with its findings and never blocked.
- **Catalog-gated features.** The Kling 4.x and Gemini Omni prompt formats apply only when the live model catalog offers those models. Draft→Final, which turns an approved draft into the production take, has no supported provider route yet; the production take is generated again and approved on its own.
