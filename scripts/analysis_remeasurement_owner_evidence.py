"""Native remeasurement/failure/retry against actual canonical bytes and runner stages."""
import hashlib
import json
from pathlib import Path

from model_choice_evidence import delivered_pointer
from production_frames_owner_evidence import read, states, visible_group


def require(value, message):
    if not value: raise ValueError(message)


def validate(directory, expected_scale=None):
    directory = Path(directory)
    load = lambda name: json.loads(read(directory, name))
    digest = lambda name: hashlib.sha256(read(directory, name)).hexdigest()
    result = load("analysis-owner-result.json")
    scale = result.get("scale")
    require(scale in (1.0, 1.25, 1.5) and (expected_scale is None or scale == expected_scale)
            and result.get("viewport") == [960, 640] and result.get("liveAgent") is False
            and result.get("liveAnalyzer") is False, "actual analysis presentation/fixture limits differ")
    settings = load("startup/intake-project-ngv.json")
    require(result.get("pack") == {"id": "musicvideo", "version": "0.7.10", "projectSchema": "musicvideo/3.0.0",
                                   "contract": "musicvideo.pipeline.v2"}
            and (settings.get("activePlugin"), settings.get("activePluginVersion"), settings.get("activePluginProjectSchema"))
            == ("musicvideo", "0.7.10", "musicvideo/3.0.0"), "the live Music Video V2 pack or project pin differs")
    source = result["songName"]
    require(source == "Analysis owner song.wav" and digest(source) == result["songSHA256"]
            == digest("startup/intake-track-source.bin") == digest("startup/intake-track-assigned.bin"), "actual assigned song bytes changed")
    before, after = load("initial-analysis.json"), load("retried-analysis.json")
    require(read(directory, "initial-analysis.json") == read(directory, "failed-analysis.json") == read(directory, "during-analysis.json")
            and digest("retried-analysis.json") != digest("initial-analysis.json"), "failed/running remeasurement replaced its last-known artifact or Retry did not publish")
    require(before["song_sha256"] == after["song_sha256"] == result["songSHA256"] and before["song_path"] == after["song_path"]
            and before["duration_s"] == after["duration_s"] == 8, "retry changed actual source/duration")
    for name in ("initial-analysis", "failed-analysis", "during-analysis", "retried-analysis"):
        proof = load(name + "-proof.json")
        require(proof["schema"] == "analysis_measurement_proof/v1" and proof["song_sha256"] == result["songSHA256"]
                and proof["project"] == before["project"] and not proof.get("lyrics_alignment"), "actual measurement source proof differs")
    require(before["structure_resolution"]["status"] == "needs_review" and before["structure_resolution"]["method"] == "unresolved"
            and before["downbeats"] == [0] and len(before["sections"]) == 1
            and before["sections"][0].get("source") == "unresolved_structure"
            and before["sections"][0]["start"] == 0 and before["sections"][0]["end"] == before["duration_s"],
            "the actual Consolidator did not publish unresolved structure")
    require(any(row["stage"] == "music_understanding" and row["status"] == "unavailable" for row in before["stage_diagnostics"]), "actual absent-adapter uncertainty missing")
    require(after["downbeat_source"] == "music-understanding" and after["structure_resolution"]["method"] == "music_understanding_hierarchy"
            and after["structure_resolution"]["status"] == "resolved" and len(after["sections"]) == 2,
            "retried canonical hierarchy differs from explicit deterministic adapter")
    require(result.get("projectInitGatesSHA256") == digest("gates-before-refusal.yaml")
            and read(directory, "gates-before-refusal.yaml") == read(directory, "gates-after-refusal.yaml")
            == read(directory, "gates-after-retry.yaml") and "unresolved" in result.get("gateRefusal", ""),
            "uninterpreted analysis changed approval")
    jobs = [result[name] for name in ("initialJob", "failedJob", "duringJob", "retriedJob")]
    initial, failed, during, complete = jobs
    require(len({initial["runID"], failed["runID"], complete["runID"]}) == 3 and during["runID"] == complete["runID"]
            and [job["status"] for job in jobs] == ["completed", "failed", "running", "completed"]
            and len({job["root"] for job in jobs}) == 1 and all(job["phase"] == "analysis" and job["sourceFilename"] == source for job in jobs),
            "actual host jobs did not fail/retry one current phase independently")
    stages = ["decode_audio", "measure_structure", "separate_stems", "resolve_beat_grid", "detect_harmony", "align_lyrics", "write_analysis"]
    require(initial["stages"] == complete["stages"] == stages and complete["completed"] == complete["total"] == len(stages)
            and failed["stages"] == during["stages"] == ["decode_audio"] and during["completed"] == 0,
            "progress is not actual runner-emitted stage boundaries")
    tools = load("actual-tools.json")
    require(len(tools["requests"]) == 2 and all(any("analysis" in text.lower() for text in request) for request in tools["requests"])
            and [row["isError"] for row in tools["results"]] == [True, False]
            and "isolated analysis decoder is temporarily unavailable" in tools["results"][0]["result"],
            "actual native Continue/Retry tool path is incomplete")
    require(tools["decoder"] == [{"attempt": attempt, "sha256": result["songSHA256"], "filename": source} for attempt in (1, 2)],
            "real decoder did not receive the exact current source for both attempts")
    actions = result["interactions"]
    progress = load(result["progress"])
    require(progress.get("failure") is None and progress["interactions"] == actions and progress["screenshots"] == result["screenshots"], "native analysis driver log differs")
    clicks = [row for row in actions if row.get("kind") == "pointer"]
    resume = "pipeline.overview.dock.continue"
    activity = states(actions, "activity before failed analysis diagnostics")
    require(activity in ([{"open": True}], [{"open": False}]), "initial Activity state missing")
    opening = [] if activity[0]["open"] else ["production.ai"]
    require([row.get("id") for row in clicks] == ["analysis.structure.unresolved.details", resume, *opening,
                                                 "agent.diagnostics", "agent.diagnostics.analysis", "production.activity.close", resume]
            and all(delivered_pointer(row) for row in clicks),
            "actual native remeasurement/Retry/failure reading inputs missing")
    groups = [row for row in actions if row.get("kind") == "visible-group" and visible_group(row)]
    require(any({"agent.diagnostics", "production.activity.close"}.issubset(row["ids"]) for row in groups),
            "Diagnostics was not visible in the open Activity panel")
    require(any({resume, "production.changes"}.issubset(row["ids"]) for row in groups),
            "incomplete Analysis actions were not visible together")
    reduced = states(actions, "actual reduced measurement evidence")
    require(len(reduced) == 1 and reduced[0].get("stageWarningShown")
            is any(row["status"] == "failed" for row in before["stage_diagnostics"])
            and reduced[0].get("unresolvedDetail") == before["structure_resolution"]["detail"]
            and reduced[0]["analysisSHA256"] == digest("initial-analysis.json") and reduced[0]["songSHA256"] == result["songSHA256"]
            and reduced[0].get("unresolvedWarning") and reduced[0].get("approveEnabled") is False
            and reduced[0].get("dockStatus") == "Incomplete" and reduced[0].get("reason"),
            "actual uncertainty was not visibly exposed")
    listed = states(actions, "actual analysis steps in Diagnostics")
    require(len(listed) == 1 and "No system music-structure analyzer is registered." in listed[0]["visible"]
            and listed[0]["analysisSHA256"] == digest("failed-analysis.json"), "Diagnostics does not list the unavailable analyzer")
    observed_failure = states(actions, "actual analysis failure")
    require(len(observed_failure) == 1 and observed_failure[0]["job"] == failed
            and observed_failure[0]["visibleError"] == result["visibleFailure"]
            and "isolated analysis decoder is temporarily unavailable" in result["visibleFailure"]
            and observed_failure[0]["analysisSHA256"] == digest("failed-analysis.json"), "actual visible retryable failure missing")
    retained = states(actions, "actual remeasurement retains last grid")
    prior_grid = f"beats={len(before['beats'])};downbeats={len(before['downbeats'])};sections=0"
    require(retained == [{"job": during, "trackName": source, "grid": prior_grid, "analysisSHA256": digest("during-analysis.json")}],
            "remeasurement overlay used a different source/grid")
    for identifier in (resume, "analysis.remeasure", "analysis.remeasure.progress"):
        require(any({identifier, "analysis.grid"}.issubset(row["ids"]) for row in groups),
                "remeasurement grid/progress was clipped or overlapped")
    finished = states(actions, "actual retry completed")
    require(finished == [{"job": complete, "analysisSHA256": digest("retried-analysis.json"),
                         "grid": f"beats={len(after['beats'])};downbeats={len(after['downbeats'])};sections=2", "nextPhase": "analysis"}],
            "new actual grid or interpretation/approval boundary differs")
    for identifier in ("analysis.structure.unresolved", "analysis.structure.unresolved.detail.0", listed[0]["id"],
                       "analysis.remeasure", "agent.failure.message"):
        require(any(identifier in row["ids"] for row in groups), "actual uncertainty/progress was clipped")
    require(len(result["screenshots"]) >= 4 and all(len(read(directory, name)) > 1000
            and read(directory, name).startswith(b"\x89PNG\r\n\x1a\n") for name in result["screenshots"]), "actual analysis owner screenshots missing")
    return result
