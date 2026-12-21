import Foundation
import NexGenEngine

enum PromptDialectRegistry {
    /// The video dialect a model compiles in for a project's knowledge revision. Legacy (3.1.1)
    /// projects keep the dialects their compiled records were bound to. From 3.6.0 on, Kling 4.x and
    /// Gemini Omni get their vendor containers; both are reached only for a model the catalog offers,
    /// since every compile resolves the model of a catalog route or the agent's catalog choice.
    static func requireVideoDialect(
        modelID: String,
        endpointID: String? = nil,
        modeID: String,
        revision: ProductionKnowledgeRevisionV1
    ) throws -> VideoPromptDialectV1 {
        let identity = [modelID, endpointID ?? ""]
            .joined(separator: " ")
            .lowercased()
        if identity.contains("seedance") {
            return VideoPromptDialectV1(
                id: isSeedance26(identity) ? "seedance-2.6" : identity.contains("2.5") ? "seedance-2.5" : "seedance",
                version: 1,
                family: .seedance,
                evidence: "ai-film-production/video-prompting ch.12,14"
            )
        }
        if identity.contains("minimax-h3") || identity.contains("minimax/h3")
            || identity.contains("hailuo-3") || identity.contains("hailuo 3") {
            return VideoPromptDialectV1(
                id: "minimax-h3",
                version: 1,
                family: .h3,
                evidence: "MiniMax H3 official prompt-writing guides 2026-09-02"
            )
        }
        if revision.appliesEconomyDoctrine, isKling4(identity) {
            return VideoPromptDialectV1(
                id: "kling-4",
                version: 1,
                family: .kling4,
                evidence: "ai-film-production 3.6.0 video-prompting 12g; platforms-models ch.21 (Kling 4.0 guides 2026-11-04)"
            )
        }
        if identity.contains("kling") {
            return VideoPromptDialectV1(
                id: "kling",
                version: 1,
                family: .cameraFirst,
                evidence: "ai-film-production/platforms-models ch.21"
            )
        }
        if revision.appliesEconomyDoctrine, isGeminiOmni(identity) {
            return VideoPromptDialectV1(
                id: "gemini-omni",
                version: 1,
                family: .geminiOmni,
                evidence: "ai-film-production 3.6.0 video-prompting 12g; platforms-models ch.21 (Omni docs 2026-12-09)"
            )
        }
        if identity.contains("veo") {
            return VideoPromptDialectV1(
                id: "veo",
                version: 1,
                family: .cameraFirst,
                evidence: "ai-film-production/platforms-models ch.21"
            )
        }
        if identity.contains("grok") {
            return VideoPromptDialectV1(
                id: "grok-imagine",
                version: 1,
                family: .styleFirst,
                evidence: "ai-film-production/platforms-models ch.21"
            )
        }
        if identity.contains("runway") {
            return VideoPromptDialectV1(
                id: "runway-video",
                version: 1,
                family: .generic,
                evidence: "Runway official prompting guide"
            )
        }
        // Runtime-discovered models without a verified guide still compile through the engine.
        return VideoPromptDialectV1(
            id: "generic-video",
            version: 1,
            family: .generic,
            evidence: "No model-specific prompt guide verified; generic structured prompt"
        )
    }

    /// Seedance 2.6 ids and labels: `bytedance/seedance-2.6/...`, `seedance_2_6_flash`, `seedance2_6`.
    /// It has no prompt guide of its own and compiles on the 2.5 guide (video-prompting ch. 14b).
    static func isSeedance26(_ identity: String) -> Bool {
        identity.range(of: #"seedance[-_ ]?2[._-]6(?!\d)"#, options: .regularExpression) != nil
    }

    /// Kling 4.x ids and labels: `kling/v4/...`, `kling-video/v4...`, `kling_4_0`, "Kling 4.0".
    /// Kling 3.x (`kling-video/v3/4k`) and the Kling O line stay on the camera-first dialect.
    static func isKling4(_ identity: String) -> Bool {
        identity.range(
            of: #"kling(?:[-_/ ]video)?[-_/ ]v?4(?:[._]\d+)?(?![\dk])"#,
            options: .regularExpression
        ) != nil
    }

    /// Gemini Omni ids and labels: `google/gemini-omni`, `gemini_omni`, "Gemini Omni".
    static func isGeminiOmni(_ identity: String) -> Bool {
        identity.range(of: #"gemini[-_ /]?omni"#, options: .regularExpression) != nil
    }

    /// Image-model notes from production knowledge 3.6.0 (style-control §2 and §3, image-model-logic
    /// 24g), returned with the compiled still prompt. They never change the prompt text.
    static func imageDialectNotes(modelID: String, revision: ProductionKnowledgeRevisionV1) -> [String] {
        guard revision.appliesEconomyDoctrine else { return [] }
        let id = modelID.lowercased()
        if id.contains("gpt-image-2.6") || id.contains("gpt_image_2_6") {
            return [
                "GPT Image 2.6 follows the GPT Image 2.6/2.5 style mechanics: one style-repulsion anchor and one Avoid list.",
                "GPT Image 2.6 local edits (plate edit, figure removal, prop swap) run at complexity low; a new dense layout runs at high.",
                "GPT Image 2.6 is untested for figure-less stylized stills; keep a figure in frame or use the style-forcing blocks.",
            ]
        }
        if id.contains("nano-banana-3") || id.contains("nano_banana_3") {
            return [
                "Nano Banana 3: the Nano Banana style rules were tested on Pro; treat them as a starting hypothesis and run one A/B before relying on them.",
                "Nano Banana 3 renders 1K or 2K natively; a 4K deliverable is a 2K generation plus upscale. Repeat a set tool mode (transparency, SVG, upscale) in the prompt.",
                "Nano Banana 3 edits end with a keep clause and change one element per turn; branch from the approved master.",
            ]
        }
        if id.contains("nano-banana-2.1") || id.contains("nano_banana_2_1") {
            return [
                "Nano Banana 2.1: the Nano Banana style rules were tested on Pro; treat them as a starting hypothesis and run one A/B before relying on them.",
            ]
        }
        return []
    }
}
