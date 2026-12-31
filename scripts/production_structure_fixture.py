"""Generate anonymous synthetic records for the native Production reader comparisons."""
from collections import Counter
import hashlib
import json
from pathlib import Path
from uuid import UUID

from production_project_structure import describe


SHAPE = Path(__file__).with_name("fixtures") / "production-structure.json"
BRIEF = Path(__file__).resolve().parents[1] / "Tests/NexGenEngineTests/Fixtures/basic-project/pipeline/brief.yaml"
WORDS = "Seedance oder Minimax H3?"


def expanded(counts):
    return [name for name, count in counts.items() for _ in range(count)]


def summary(data, index):
    audio = data["kind"] == "audioAnalysis"
    title = {"projectInit": "Project Init ready", "audioAnalysis": "Audio analysis interpreted",
             "other": "Review result"}[data["kind"]]
    if index > 1:
        title += f" {index + 1}"
    facts = []
    for position, state in enumerate(expanded(data["factStates"])):
        value = "1:51 found by alignment only" if index == 1 and position == 0 else f"Observation {position + 1}"
        fact = {"state": state, "kind": "tempo" if audio and position == 0 else "note",
                "label": f"Fact {position + 1}", "value": value}
        if state == "attention":
            fact["note"] = "Cuts may miss the section change"
        facts.append(fact)
    return {"title": title, "outcome": "done", "facts": facts}


def decisions(sample):
    for index in range(sample["decisions"].get("legacyChoice", 0)):
        yield {"choiceRecord": {"selections": [{"label": f"Choice {index + 1}", "values": ["Synthetic-board.png" if index == 0 else "Selected"]}],
                                "attachmentNames": ["Synthetic-board.png"] if index == 0 else [], "confirmed": True},
               "typedText": WORDS if index == 0 else None}
    for key in ("taskWithDirection", "taskTitleOnly"):
        for index in range(sample["decisions"].get(key, 0)):
            yield {"choiceRecord": {"selections": [{"label": "Task", "values": ["Continue"]}], "attachmentNames": [], "confirmed": True},
                   "typedText": f"Direction {index + 1}" if key == "taskWithDirection" else None}
    for state in expanded(sample["materials"]):
        yield {"workflowRecord": {"title": "Materials", "symbol": "paperclip", "outcome": state,
                                  "attachmentNames": ["Synthetic-sheet.png"] if state == "attached" else []}}


def session(sample, number):
    def message(role, index):
        identity = number * 10000 + index * 2 + (role == "user")
        return {"role": role, "id": str(UUID(int=identity)), "blocks": []}

    assistants = [message("assistant", i) for i in range(sample["roles"]["assistant"])]
    users = [message("user", i) for i in range(sample["roles"]["user"])]
    calls = expanded(sample["tools"])
    paired = min(len(calls), (sample["messages"] - sample["blocks"]["text"] + 1) // 2, len(assistants), len(users))
    summaries = iter(enumerate(sample["resultSummaries"]))
    states = Counter(sample["hostStates"])
    for index, name in enumerate(calls):
        turn = index * paired // len(calls)
        call_id = f"synthetic-{index + 1}"
        args = {}
        if name == "show_result_summary":
            position, facts = next(summaries)
            args = summary(facts, position)
        candidates = {"approve_gate": ("approved", "declined"), "rewind": ("rewound",)}.get(name, ())
        if name.startswith("write_"):
            candidates = ("writeRejected", "persisted")
        state = next((state for state in candidates if states[state] > 0), None)
        assistants[turn]["blocks"].append({"kind": "toolUse", "name": name, "id": call_id, "input": json.dumps(args)})
        users[turn]["blocks"].append({"kind": "toolResult", "toolUseId": call_id, "content": [{"kind": "text", "text": "Recorded"}],
                                      "isError": state == "writeRejected"})
        if state:
            states[state] -= 1
            users[turn].setdefault("hostStateRecords", []).append({
                "id": str(UUID(int=number * 10000 + 1000 + index)), "state": state, "action": "none",
                "toolUseID": call_id, "phase": "treatment", "toolName": name})
    for user, presentation in zip(users[paired:], decisions(sample)):
        user["userPresentation"] = presentation
    text_turns = assistants[paired:] + users[paired:]
    for index in range(sample["blocks"]["text"]):
        text_turns[index % len(text_turns)]["blocks"].append({"kind": "text", "text": f"Entry {index + 1}"})
    messages = [message for pair in zip(assistants, users) for message in pair] + users[len(assistants):]
    return {"id": str(UUID(int=number)), "title": f"Session {number}", "isOpen": True,
            "updatedAt": f"2001-01-0{number}T12:00:00Z", "messages": messages}


def treatments(root):
    folder = root / "treatment"
    (folder / "causality").mkdir(parents=True)
    (root / "project.yaml").write_text("mode: generic\n")
    brief = BRIEF.read_bytes().replace(b"project: basic-project\n", b"project: Fixture\n")
    (root / "brief.yaml").write_bytes(brief)
    questions = ("thereforeBut", "visibleCause", "coincidenceDirection", "endingTurn",
                 "plantPayoff", "deletionRipple", "sceneTurn", "removalRewiring")
    for version, excerpt in [(1, "The circle moves."), (2, "The circle rolls into light.")]:
        closing = "The square turns."
        body = f"## Opening\n\n{excerpt}\n\n## Closing\n\n{closing}\n\n## Coda\n\nA shadow settles."
        origin = "agent_proposal" if version == 1 else "agent_revision"
        data = (f"---\nproject: Fixture\nversion: {version}\ngenerated: fixture\norigin: {origin}\n"
                f"generator: fixture\nsummary_oneline: Two shapes\n---\n{body}").encode()
        (folder / f"v{version}.md").write_bytes(data)
        beats = [{"id": name, "sceneID": name, "excerpt": text, "elementIDs": []} for name, text in
                 [("opening", excerpt), ("closing", closing)]]
        concerns = {"endingTurn", "visibleCause"} if version == 1 else {"endingTurn"}
        checks = [{"question": name, "verdict": "concern" if name in concerns else "satisfied",
                   "explanation": f"Review of {name}."} for name in questions]
        named = {"treatment": (f"treatment/v{version}.md", data), "brief": ("brief.yaml", brief),
                 "source": ("brief/story-source.v1.json", b"Two shapes")}
        if version > 1:
            prior = f"treatment/causality/v{version - 1}.v2.json"
            named["prior"] = (prior, (root / prior).read_bytes())
        references = {name: {"id": name, "role": "core.fixture", "path": path, "sha256": hashlib.sha256(content).hexdigest()}
                      for name, (path, content) in named.items()}
        plan = {"schema": "story-causality/v2",
                "header": {"projectID": "Fixture", "revision": version, "inputs": list(references.values()),
                           "origin": "agentProposal" if version == 1 else "agentRevision"},
                "treatmentReference": references["treatment"], "briefReference": references["brief"],
                "storySourceReference": references["source"], "applicationReason": "Independent shapes.", "mode": "abstract",
                "beats": beats, "edges": [], "temporalRelations": [], "elements": [], "stateChanges": [], "unresolvedDecisions": [],
                "changeReview": {"reviewer": "Fixture", "upstreamCause": "Shape study.", "downstreamConsequence": "Check the movement.",
                                 "affectedBeatIDs": ["opening", "closing"], "checks": checks}}
        (folder / "causality" / f"v{version}.v2.json").write_text(json.dumps(plan))


def prepare(output, scale):
    root = output / f"production-activity-history-{round(scale * 100)}" / "structure-sample"
    chat = root / "chat"
    chat.mkdir(parents=True)
    expected = json.loads(SHAPE.read_text())
    for number, shape in enumerate(expected["sessions"], 1):
        record = session(shape, number)
        (chat / (record["id"] + ".json")).write_text(json.dumps(record))
    treatments(root)
    if describe(root) != expected:
        raise ValueError("Synthetic records differ from the reference structure")
    return root
