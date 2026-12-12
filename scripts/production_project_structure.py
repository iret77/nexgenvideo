#!/usr/bin/env python3
"""Read a project in place and print counts using only known structural labels."""
from collections import Counter
import json
from pathlib import Path
import re
import sys


ROLES = {"user", "assistant"}
BLOCKS = {"text", "thinking", "serverTool", "toolUse", "toolResult"}
FACT_STATES = {"ok", "info", "attention", "missing", "failed"}
MATERIAL_OUTCOMES = {"attached", "provided", "skipped", "completed", "failed", "needsAction"}
HOST_STATES = {"draft", "writeBlocked", "writeRejected", "writeOutcomeUnavailable", "persisted",
               "persistedPhaseRecordFailed", "checked", "approved", "approvalFailed", "declined", "rewound"}
SDK_TOOLS = {"Read", "Write", "Edit", "Glob", "Grep", "Bash", "ToolSearch"}


def known(value, names):
    return value if isinstance(value, str) and value in names else "other"


def approved_tool_names():
    source = Path(__file__).resolve().parents[1] / "Sources/NexGenVideo/Agent/Tools/ToolDefinitions.swift"
    names = re.findall(r'^    case \w+ = "([a-z][a-z0-9_]*)"$', source.read_text().split("\n}", 1)[0], re.M)
    if "show_result_summary" not in names:
        raise ValueError
    return set(names) | SDK_TOOLS


def entries(path):
    if path.is_symlink() or (path.exists() and not path.is_dir()):
        raise ValueError
    return sorted(path.iterdir()) if path.exists() else []


def regular(path):
    if path.is_symlink() or not path.is_file():
        raise ValueError
    return path


def read_json(path):
    return json.loads(regular(path).read_bytes())


def describe_session(session, tools):
    counts = {key: Counter() for key in ("roles", "blocks", "decisions", "materials", "hostStates", "tools")}
    summaries = []
    for message in session["messages"]:
        counts["roles"][known(message["role"], ROLES)] += 1
        presentation = message.get("userPresentation") or {}
        choice = presentation.get("choiceRecord")
        if choice is not None:
            task = any(item["label"] == "Task" for item in choice["selections"])
            if task:
                kind = "taskWithDirection" if presentation.get("typedText") else "taskTitleOnly"
            else:
                kind = "scopedChoice" if choice.get("phase") else "legacyChoice"
            counts["decisions"][kind] += 1
            if presentation.get("typedText") or any(item.get("userText") for item in choice["selections"]):
                counts["decisions"]["withTypedText"] += 1
        material = presentation.get("workflowRecord")
        if material is not None:
            counts["decisions"]["material"] += 1
            counts["materials"][known(material["outcome"], MATERIAL_OUTCOMES)] += 1
        host_records = list(message.get("hostStateRecords", []))
        if presentation.get("hostStateRecord"):
            host_records.append(presentation["hostStateRecord"])
        for record in host_records:
            counts["hostStates"][known(record["state"], HOST_STATES)] += 1
        for block in message["blocks"]:
            counts["blocks"][known(block["kind"], BLOCKS)] += 1
            if block["kind"] != "toolUse":
                continue
            name = block["name"]
            if name.startswith("mcp__"):
                name = name.rsplit("__", 1)[-1]
            tool = known(name, tools)
            counts["tools"][tool] += 1
            if tool == "show_result_summary":
                try:
                    summary = json.loads(block["input"])
                    facts = summary["facts"]
                    states = Counter(known(fact["state"], FACT_STATES) for fact in facts)
                    if any(fact.get("kind") in {"tempo", "key", "structure"} for fact in facts):
                        kind = "audioAnalysis"
                    elif summary.get("title") == "Project Init ready":
                        kind = "projectInit"
                    else:
                        kind = "other"
                    summaries.append({"kind": kind, "factStates": dict(states)})
                except (TypeError, KeyError, ValueError, AttributeError):
                    summaries.append({"kind": "unreadable"})
    return {"messages": len(session["messages"]), **counts, "resultSummaries": summaries}


def describe_treatments(root):
    folder = root / "treatment"
    versions = []
    for file in entries(folder):
        match = re.fullmatch(r"v([1-9][0-9]{0,17})\.md", file.name)
        if not match:
            continue
        regular(file)
        version = int(match[1])
        plans = folder / "causality"
        if plans.is_symlink():
            raise ValueError
        review = None
        for suffix in (".v2.json", ".json"):
            path = plans / ("v" + str(version) + suffix)
            if path.exists() or path.is_symlink():
                stored = read_json(path)
                review = stored if suffix == ".v2.json" else stored["draft"]
                break
        points = None
        if review is not None:
            points = sum(check["verdict"] == "concern" for check in review["changeReview"]["checks"])
            points += len(review["unresolvedDecisions"])
        versions.append({"version": version, "hasPlan": review is not None, "openReviewPoints": points})
    return sorted(versions, key=lambda row: row["version"])


def describe(project):
    project = project.resolve(strict=True)
    for root in (project / "pipeline", project / "_studio", project):
        if root.is_symlink():
            raise ValueError
        marker = root / "project.yaml"
        if marker.is_file():
            regular(marker)
            break
    else:
        raise ValueError
    tools = approved_tool_names()
    sessions = [describe_session(read_json(file), tools) for file in entries(project / "chat") if file.suffix == ".json"]
    return {"sessions": sessions, "treatments": describe_treatments(root)}


def main():
    if len(sys.argv) != 2:
        sys.exit("Usage: production_project_structure.py PROJECT_DIRECTORY")
    try:
        report = describe(Path(sys.argv[1]))
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RecursionError, RuntimeError):
        sys.exit("Project structure could not be read.")
    print(json.dumps(report, sort_keys=True, indent=2))


if __name__ == "__main__":
    main()
