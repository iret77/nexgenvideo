import SwiftUI

// AI Edit menu for a media asset's context menu.
struct AIEditMenu: View {
    let asset: MediaAsset
    @Environment(EditorViewModel.self) private var editor

    var body: some View {
        if availableActions.isEmpty {
            EmptyView()
        } else {
            Menu("AI Edit") {
                if availableActions.contains(.upscale) {
                    Menu("Upscale") {
                        ForEach(UpscaleModelConfig.selections(for: asset, in: editor)) { selection in
                            Button(selection.label(durationSeconds: asset.duration)) {
                                runUpscale(selection)
                            }
                        }
                    }
                }
                if availableActions.contains(.edit) {
                    Button("Edit…") { edit() }
                }
                if availableActions.contains(.generateMusic) {
                    Button("\(VideoToAudioEditKind.music.title)…") { videoAudio(kind: .music) }
                }
                if availableActions.contains(.generateSFX) {
                    Button("\(VideoToAudioEditKind.sfx.title)…") { videoAudio(kind: .sfx) }
                }
                if availableActions.contains(.rerun) {
                    Button("Rerun") { rerun() }
                }
                if availableActions.contains(.createVideo) {
                    Menu("Create Video") {
                        Button("Set as first frame") { createVideo(asReference: false) }
                        Button("Set as reference") { createVideo(asReference: true) }
                    }
                }
            }
        }
    }

    private var availableActions: [EditAction] {
        EditAction.available(for: asset, in: editor)
    }

    private func runUpscale(_ selection: UpscaleSelection) {
        Task { @MainActor in
            _ = await EditSubmitter.submitUpscale(
                asset: asset,
                model: selection.model,
                targetResolution: selection.targetResolution,
                editor: editor
            )
        }
    }

    private func edit() {
        guard let stored = EditSubmitter.editSeed(for: asset, in: editor) else { return }
        editor.seedGenerationPanel(asset: asset, stored: stored)
    }

    private func videoAudio(kind: VideoToAudioEditKind) {
        guard let stored = EditSubmitter.videoAudioSeed(for: asset, kind: kind, services: .live.scoped(to: editor)) else { return }
        editor.seedGenerationPanel(asset: asset, stored: stored)
    }

    private func rerun() {
        Task { @MainActor in
            do {
                if try await editor.startProductionRerun(asset: asset) { return }
                if UpscaleModelConfig.allIds.contains(asset.generationInput?.model ?? "") {
                    _ = try await EditSubmitter.rerun(asset: asset, editor: editor)
                } else if let stored = asset.generationInput {
                    editor.seedGenerationPanel(asset: asset, stored: stored)
                }
            } catch {
                editor.mediaPanelToast = MediaPanelToast(message: error.localizedDescription)
            }
        }
    }

    private func createVideo(asReference: Bool) {
        guard let stored = EditSubmitter.createVideoSeed(for: asset, asReference: asReference) else { return }
        editor.seedGenerationPanel(asset: asset, stored: stored)
    }
}
