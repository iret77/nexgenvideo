"""Mount the pinned transcript in the same replay entry point as the candidate."""
from pathlib import Path
import subprocess


PIN = "6a56826a64faae5df48c24ec3f35311f50aacc7c"
PANEL = Path("Sources/NexGenVideo/Agent/Panel")


def pinned(name):
    return subprocess.check_output(["git", "show", f"{PIN}:{PANEL / name}"], text=True)


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Replay source boundary changed: {old.strip()}")
    return source.replace(old, new, 1)


def prepare():
    entry = Path("Sources/NexGenVideo/App/HangDiagnosticReplay.swift")
    live = replace_once(entry.read_text(), "AgentPanelView(replayTranscriptOnly: true)", "RecordedReplayPanel()")
    control = pinned("AgentPanelView.swift")
    first = "    var body: some View {"
    last = "    private func refreshDiscoveredPlugins() {"
    if control.count(last) != 1 or first not in control:
        raise ValueError("Pinned panel body changed")
    start = control.index(first)
    end = control.index(last, start)
    control = control[:start] + "    var body: some View { messageList(turns: transcriptTurns) }\n\n" + control[end:]
    control = replace_once(control, "struct AgentPanelView: View", "struct RecordedReplayPanel: View")
    control = control.replace("AgentSurfaceState", "RecordedReplaySurfaceState")
    control = replace_once(control, "                    surface: editor.uiContract?.phases[gate.phase]?.surface,\n", "")
    for decision, action in [("approved", "onApprove"), ("declined", "onDecline")]:
        old = f"{action}: {{\n                        Task {{ await service.resolveGate(.{decision}) }}"
        new = f"{action}: {{ approvalID in\n                        Task {{ await service.resolveGate(.{decision}, approvalID: approvalID) }}"
        control = replace_once(control, old, new)
    control = replace_once(control, "{ service.model = m }", "{ service.selectModel(m) }")
    control = replace_once(control, "Text(service.effectiveModel.displayName)", 'Text(service.effectiveModel?.displayName ?? "")')
    for anchor in [
        "                    .padding(.bottom, AppTheme.Spacing.md)\n                }\n            } else {\n                scrollingMessages(turns: turns)",
        "                .frame(maxWidth: .infinity)\n            }\n            .scrollIndicators(.never)",
    ]:
        last_modifier, boundary = anchor.split("\n", 1)
        indent = last_modifier[:len(last_modifier) - len(last_modifier.lstrip())]
        control = replace_once(control, anchor, last_modifier + "\n" + indent + ".background { HangReplayTranscriptProbe() }\n" + boundary)

    entry.write_text(live)
    (PANEL / "RecordedReplayPanel.swift").write_text(control)
    (PANEL / "RecordedReplaySurfaceState.swift").write_text(
        pinned("AgentSurfaceState.swift").replace("AgentSurfaceState", "RecordedReplaySurfaceState"))
    for name in ("MarkdownText.swift", "AgentTranscriptLayout.swift"):
        (PANEL / name).write_text(pinned(name))


if __name__ == "__main__":
    prepare()
