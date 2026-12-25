# Format-pack authoring

A format pack owns the workflow decisions that are unique to its format. The host owns media safety, project pinning, production knowledge, provider capabilities, generation requests, and canonical production artifacts. A pack must not copy provider or model enums into its own schema.

Before implementation, answer these ownership questions:

1. Which intake belongs to this format, and which inputs are optional?
2. Which phases are format-specific extensions, and which use a host-owned canonical writer?
3. Which exact files does each phase own?
4. Which upstream bytes make a phase stale?
5. Which production profiles and knowledge libraries apply to each phase?
6. Which source modes enter Frames and Render?
7. Does a schema change require a declared project migration?

Declare the complete ordered graph in `pipeline-contract.json`. Every phase needs packaged runtime instructions, one schema-validated writer, one structural approval gate, and exact cumulative lineage. Every writer is a host writer; a pack adds no writer and no artifact schema of its own.

The host has one production workflow; a pack extends it and brings none of its own. In each phase the agent reads the common phase text from `Sources/NexGenVideo/Resources/ProductionWorkflow`, followed by the pack's text for that phase. A pack text holds only what is special to its format; a rule that holds for every production goes into the common text.

Pack versions install side by side. `ngv.json` pins pack ID, pack version, and project schema. Never edit an existing project under a different pack version without an explicit transactional upgrade. A first version has no invented migration.

Acceptance requires both greenfield and imported-source fixtures, unknown-schema rejection, save/reopen, rewind after upstream byte changes, and actual external `.ngvpack` loading by the app binary. Provider tests stop at a request envelope and spend no credits. Imported-only fixtures produce no provider frame or render requests.

Planned product packs remain documented in [the future-pack matrix](production-knowledge/ai-film-production-3.6/formats/future-packs.spec.md) and require their own product decisions.
