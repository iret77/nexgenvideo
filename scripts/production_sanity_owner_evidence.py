"""Verify the real negative audit, refused approval and scoped native correction."""
from collections import Counter
import hashlib
import json
from pathlib import Path

from native_approval_evidence import approval_sequence
from production_chronology_owner_evidence import gate
from production_frames_owner_evidence import read, visible_group


def require(condition, message):
    if not condition:
        raise ValueError(message)


def validate(directory):
    directory = Path(directory)
    result = json.loads(read(directory, "sanity-result.json"))
    progress = json.loads(read(directory, "sanity-owner.json"))
    require(result["schema"] == "sanity-owner-acceptance/v1" and progress.get("failure") is None,
            "The native Sanity case failed")
    require(result.get("sanityToolSucceeded") is True,
            "The actual Sanity tool did not successfully produce the negative audit")
    shot = result["shotID"]
    before = read(directory, "blocked-gates.yaml")
    require(before == read(directory, "refused-gates.yaml") and gate(before, "shotlist") and not gate(before, "sanity"),
            "The actual error was approved or its refusal changed approval bytes")
    after = read(directory, "repaired-gates.yaml")
    require(gate(after, "sanity") and not gate(after, "frames") and result["nextPhase"] == "frames",
            "The correction approved a future phase or failed to approve Sanity")
    blocked = json.loads(read(directory, "blocked-sanity.json"))
    repaired = json.loads(read(directory, "repaired-sanity.json"))
    errors = [value for value in blocked["findings"] if value["level"] == "error"]
    require(len(errors) == 1 and errors[0]["code"] == "BLOCKING_ANCHOR_MISSING" and errors[0]["shot_id"] == shot,
            "The persisted deterministic audit lacks its deliberate actual missing anchor")
    require(not any(value["level"] == "error" for value in repaired["findings"])
            and blocked["input_fingerprint"] != repaired["input_fingerprint"], "Sanity reused a stale successful audit")
    plans = []
    for stage in ("blocked", "repaired"):
        representation = json.loads(read(directory, stage + "-projection.json"))
        actual = read(directory, stage + ".v5.yaml")
        require(hashlib.sha256(actual).hexdigest() == representation["sourceSHA256"], "Plan representation differs from actual canonical YAML bytes")
        plans.append(representation["projection"])
    old, new = plans
    require(old["schema"] == new["schema"] == "shotlist/v5" and new["header"]["revision"] > old["header"]["revision"],
            "Repair bypassed normalized revision history")
    old_shots, new_shots = old["executionPlan"]["shots"], new["executionPlan"]["shots"]
    require([value["id"] for value in old_shots] == [value["id"] for value in new_shots]
            and old["timings"] == new["timings"] and old_shots[0]["id"] == shot,
            "Repair replaced actual Shot identity or editorial timing")
    require(len(old_shots[0]["blocking"]) == 1 and old_shots[0]["blocking"][0].get("anchor_asset_id") is None
            and new_shots[0]["blocking"] == [{**old_shots[0]["blocking"][0], "anchor_asset_id": new_shots[0]["blocking"][0].get("anchor_asset_id")}]
            and new_shots[0]["blocking"][0]["anchor_asset_id"], "The alleged missing-anchor correction never changed that real requirement")
    for original, corrected in zip(old_shots, new_shots):
        require({key: value for key, value in original.items() if key != "blocking"}
                == {key: value for key, value in corrected.items() if key != "blocking"}, "Scoped repair changed unrelated execution intent")
    require(result["runtimeToolCalls"] == 1 and result["providerGenerations"] == 0
            and result["wrongPhaseTool"] == "write_script" and result["canonicalScriptUnchanged"]
            and '"script"' in result["wrongPhaseRefusal"] and '"sanity"' in result["wrongPhaseRefusal"]
            and "current phase" in result["wrongPhaseRefusal"],
            "Repair bypassed the real tool contract or unrelated phase mutation was accepted")
    interactions = progress["interactions"]
    clicks = Counter(row.get("id") for row in interactions if row.get("kind") == "pointer")
    required = ["sanity.finding.BLOCKING_ANCHOR_MISSING." + shot, "agent.task.run"]
    require(all(clicks[value] >= 1 for value in required), "A required actual native decision was bypassed")
    digests = {name: hashlib.sha256(read(directory, name)).hexdigest()
               for name in ("blocked.v5.yaml", "repaired.v5.yaml", "repaired-sanity.json")}
    require(approval_sequence(interactions) == [("shotlist", digests["blocked.v5.yaml"]), ("shotlist", digests["repaired.v5.yaml"]),
                                                ("sanity", digests["repaired-sanity.json"])],
            "The initial plan, the corrected plan and its Sanity report were not natively approved in this order")
    require(any(row.get("kind") == "text" and row.get("field", {}).get("id") == "agent.composer.input" for row in interactions),
            "No actual scoped correction was typed")
    require(any(row.get("kind") == "menu" and row.get("id") == "agent.task.choose"
                and row.get("item") == "Revise Selected Object" and row.get("closed") for row in interactions),
            "The actual selected-object task was not chosen")
    require(clicks["pipeline.overview.dock.revise"] == 1
            and [row["evidence"]["target"] for row in interactions if row.get("kind") == "verified-state"
                 and row.get("label") == "native-pointer"] == ["button.Rewind to Shot List"],
            "Native Shot List rewind was bypassed")
    require(any(row.get("kind") == "visible-group" and visible_group(row) for row in interactions), "No actual bounded controls were observed")
    require(len(progress["screenshots"]) >= 2 and all(read(directory, name).startswith(b"\x89PNG\r\n\x1a\n")
            for name in progress["screenshots"]), "Actual native refusal/correction screenshots are missing")
    return {"schema": "independent-sanity-owner-verification/v1", "actualFinding": errors[0]["code"],
            "nativeCorrectionAndApproval": True, "wrongPhaseWriterRefused": True, "providerGenerations": 0}
