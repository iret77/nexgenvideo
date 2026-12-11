# Production knowledge revisions

[ai-film-production 3.6.0](ai-film-production-3.6/README.md) is the latest extracted source revision: the supplied archive, whose files are identical to upstream tag `v3.6.0` (commit `46a02f20`). Its [migration contract](ai-film-production-3.6/migration-3.6.spec.md) specifies the runtime delta on the implemented baseline and supersedes the 3.4 contract, carrying all of its requirements. The [3.6.0 runtime status](ai-film-production-3.6-runtime-status.md) records what the runtime applies.

## Which revision a project uses

The project's pin decides: `production-knowledge-pin.json` in the project's engine data. Starting a production (the cockpit's Start production or the agent's `init_project`) writes it once, for 3.6.0. A project without a pin, such as a production started before pins existed, stays on 3.1.1 with unchanged behavior and compiled prompts. Opening a project never writes or changes its pin, and every production-knowledge read uses the pinned revision, so one project never mixes revisions.

## What changes in a 3.6.0 project

- **Prompting technique.** The director chooses how video prompts are written: A (Caption Spine), B (block structure) or C (Master Style Block + story). The agent offers the choice with its recommendation from the Brief on (in Music Video after the approved audio analysis); the Treatment cannot start before it is recorded. A director who is unsure can ask for a test: the chosen technique then runs as ASSUMED while draft batches of the candidates are compared, until the director confirms or changes it. A later change is a recorded decision, and prompts compiled under the previous technique become stale.
- **Prompt economy.** A compiled video prompt states the action, the canon content and the end state. Camera, continuity locks, the match-action cue and the rescue cut enter it only with a recorded reason (the canon, a deliberate look or a failed batch); Veo prompts always carry the approved camera line, because Veo's prompt format requires it. Settings such as aspect ratio and resolution live in the Render Slate, not in the prompt text.
- **Render Slate.** Every video and image prompt run in a 3.6.0 project carries a Render Slate in its generation package: Render ID, intent, crew choices with their reasons, the route it runs on, settings, inputs and, for video, the prompt's lint result. An agent-written video prompt that fails the lint (more than one negation, an absolute measure, a broken timeline) is not sent; a prompt the director writes is recorded with its findings and never blocked.
- **Catalog-gated features.** The Kling 4.x and Gemini Omni prompt formats apply only when the live model catalog offers those models. Draft→Final, which turns an approved draft into the production take, has no supported provider route yet; the production take is generated again and approved on its own.

## Other revisions

[ai-film-production 3.4](ai-film-production-3.4/README.md) remains as a historical extraction; it was never a runtime version. [ai-film-production 3.1.1](ai-film-production-3.1.1/README.md) remains the implemented snapshot with its original provenance and is the revision of every project without a pin. This index does not select a runtime version or migrate pinned projects.
