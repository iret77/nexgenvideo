import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import re
import subprocess


HARNESS_PATHS = {
    "scripts/isolated_test_home.py",
    "scripts/test_isolated_test_home.py",
    ".github/workflows/diagnostic-acceptance.yml",
    "scripts/hang_diagnostic_acceptance.py",
    "scripts/verify_diagnostic_candidate.py",
    "scripts/test_diagnostic_acceptance.py",
}
CAPTURE_HARNESS_PATHS = HARNESS_PATHS | {".github/workflows/release.yml", "scripts/verify_hang_startup.py"}
SIGNED_BPY_HARNESS_PATHS = HARNESS_PATHS | {
    ".github/workflows/bpy-runtime-acceptance.yml",
    "scripts/bpy_scene_acceptance.py",
    "scripts/test_bpy_scene_acceptance.py",
    "scripts/test_bpy_directory_accounting.py",
}
SIGNED_JOURNEY_BASE_HARNESS_PATHS = SIGNED_BPY_HARNESS_PATHS | {
    ".github/workflows/external-gui-acceptance.yml",
    "scripts/external-gui/acceptance.py",
    "scripts/pack_compatibility.py",
    "scripts/notarization_proof.py",
    "scripts/external-gui/test_bundle.py",
    "scripts/external-gui/project.yml",
    "scripts/external-gui/NexGenVideoExternalUITests/UserJourneyTests.swift",
    "scripts/test_external_gui_test_bundle.py",
}
SIGNED_JOURNEY_HARNESS_PATHS = SIGNED_JOURNEY_BASE_HARNESS_PATHS | {
    "scripts/release_checkpoint.py",
    "scripts/export_color_diagnostic.swift",
}
SIGNED_WORKSPACE_HARNESS_PATHS = SIGNED_JOURNEY_BASE_HARNESS_PATHS | {
    ".github/workflows/chat-hang-replay.yml",
    ".github/workflows/private-example-analysis.yml",
    "scripts/retained_release_runtime.py",
    "scripts/test_retained_release_runtime.py",
    "scripts/test_private_example_workflow.py",
}
SIGNED_DESKTOP_HARNESS_PATHS = {
    "scripts/isolated_test_home.py",
    "scripts/test_isolated_test_home.py",
    ".github/workflows/workspace-ui-acceptance.yml",
    ".github/actions/prepare-native-runtime/action.yml",
    "scripts/workspace_native_ci.py",
    "scripts/verify_diagnostic_candidate.py",
    "scripts/test_workspace_native_ci.py",
    "scripts/test_ci_workflow.py",
    "scripts/test_diagnostic_acceptance.py",
}
SIGNED_ACCEPTANCE_EVIDENCE_PATHS = {
    "scripts/isolated_test_home.py",
    "scripts/test_isolated_test_home.py",
    ".github/workflows/ci-batch.yml",
    ".github/workflows/settings-owner-acceptance.yml",
    ".github/workflows/diagnostic-acceptance.yml",
    ".github/workflows/external-gui-acceptance.yml",
    "scripts/verify_diagnostic_candidate.py",
    "scripts/retained_release_runtime.py",
    "scripts/release_acceptance_identity.py",
    "scripts/settings_owner_acceptance.py",
    "scripts/external-gui/acceptance.py",
    "scripts/pack_compatibility.py",
    "scripts/external-gui/transport.py",
    "scripts/external-gui/transport_fixture.py",
    "scripts/external-gui/NexGenVideoExternalUITests/UserJourneyTests.swift",
    "scripts/test_diagnostic_acceptance.py",
    "scripts/test_retained_release_runtime.py",
    "scripts/test_release_acceptance_identity.py",
    "scripts/test_settings_owner_acceptance.py",
    "scripts/test_external_gui_test_bundle.py",
    "scripts/test_ci_workflow.py",
    "scripts/test_external_transport.py",
}
SIGNED_TRANSPORT_HARNESS_PATHS = SIGNED_ACCEPTANCE_EVIDENCE_PATHS
SIGNED_SETTINGS_HARNESS_PATHS = SIGNED_ACCEPTANCE_EVIDENCE_PATHS


MAC_RUNNERS = "macrunner or the hosted xcode-27 image"


def on_mac_runner(job):
    """macrunner, or the GitHub-hosted macOS 27 image that stands in while macrunner is down."""
    return job.get("labels") in (["macrunner"], ["xcode-27"])


def verify(run, jobs, artifact, run_id, source_sha, artifact_id, digest, changed_paths):
    if str(run.get("head_branch", "")).startswith("iret77/rc-"):
        mounted = verify_signed_bpy(run, jobs, artifact, run_id, source_sha, artifact_id, digest,
                          changed_paths, harness_paths=CAPTURE_HARNESS_PATHS)
        release = next(job for job in jobs["jobs"] if job["name"] == "release")
        if run.get("actor", {}).get("login") != "iret77" or not on_mac_runner(release):
            raise ValueError("RC capture must retain an owned release from " + MAC_RUNNERS)
        return mounted
    if not re.fullmatch(r"[0-9a-f]{40}", source_sha) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        raise ValueError("invalid candidate identity")
    if (run["id"] != run_id or run["head_sha"] != source_sha
            or run["path"] != ".github/workflows/release.yml"
            or run["event"] != "workflow_dispatch" or run["head_branch"] != "main"
            or run["status"] != "completed"
            or run["repository"]["full_name"] != "iret77/nexgenvideo"):
        raise ValueError("candidate must be a completed main-branch release build")
    releases = [job for job in jobs["jobs"] if job["name"] == "release"]
    if jobs["total_count"] != len(jobs["jobs"]) or len(releases) != 1 or releases[0]["conclusion"] != "success":
        raise ValueError("candidate release job did not succeed")
    require_seal(jobs, run_id, source_sha, run.get("run_attempt"))
    if (artifact["id"] != artifact_id or artifact["name"] != "diagnostic-release-evidence"
            or artifact["expired"] or artifact["digest"] != f"sha256:{digest}"
            or artifact["workflow_run"]["id"] != run_id
            or artifact["workflow_run"]["head_sha"] != source_sha):
        raise ValueError("candidate artifact provenance mismatch")
    if set(changed_paths) - HARNESS_PATHS:
        raise ValueError("application or build inputs changed; a new signed build is required")


def require_seal(jobs, run_id, source_sha, attempt):
    """A release whose graph seals its candidate is valid only once that seal passed."""
    seals = [job for job in jobs.get("jobs", []) if job.get("name") == "candidate-seal"]
    if seals and (len(seals) != 1 or seals[0].get("conclusion") != "success" or seals[0].get("status") != "completed"
                  or seals[0].get("run_id") != run_id or seals[0].get("head_sha") != source_sha
                  or seals[0].get("run_attempt") != attempt):
        raise ValueError("candidate seal did not pass; the signed product lacks its native Release tests")


INTERNAL_IMAGE_BRANCH = "iret77/rc-delivery-base-795"


def internal_image(run, jobs):
    """Only an internal image does not skip the job acceptance-pending; its state while it waits or runs is no answer."""
    pending = [job for job in jobs.get("jobs", []) if job.get("name") == "acceptance-pending"]
    if pending:
        return any(job.get("conclusion") != "skipped" for job in pending)
    return run.get("head_branch") == INTERNAL_IMAGE_BRANCH


def verify_signed_bpy(run, jobs, artifact, run_id, source_sha, artifact_id, digest, changed_paths,
                      *, artifact_name="diagnostic-release-evidence", harness_paths=SIGNED_BPY_HARNESS_PATHS):
    internal = internal_image(run, jobs)
    if (not re.fullmatch(r"[0-9a-f]{40}", source_sha)
            or not re.fullmatch(r"[0-9a-f]{64}", digest)
            or run.get("id") != run_id or run.get("head_sha") != source_sha
            or run.get("path") != ".github/workflows/release.yml"
            or run.get("event") != "workflow_dispatch"
            or run.get("status") not in {"queued", "in_progress", "completed"}
            or run.get("repository", {}).get("full_name") != "iret77/nexgenvideo"
            or type(run.get("run_attempt")) is not int or run["run_attempt"] < 1):
        raise ValueError("candidate must be a release producer with a bound attempt")
    if jobs.get("total_count") != len(jobs.get("jobs", [])):
        raise ValueError("incomplete release job inventory")
    releases = [job for job in jobs["jobs"] if job.get("name") == "release"]
    if (len(releases) != 1 or releases[0].get("conclusion") != "success"
            or releases[0].get("status") != "completed"
            or releases[0].get("run_id") != run_id
            or releases[0].get("head_sha") != source_sha
            or releases[0].get("run_attempt") != run["run_attempt"]):
        raise ValueError("candidate release job did not succeed in the bound attempt")
    require_seal(jobs, run_id, source_sha, run["run_attempt"])
    if (artifact.get("id") != artifact_id or artifact.get("name") != artifact_name
            or artifact.get("expired") is not False or artifact.get("digest") != "sha256:" + digest
            or artifact.get("workflow_run", {}).get("id") != run_id
            or artifact.get("workflow_run", {}).get("head_sha") != source_sha):
        raise ValueError("candidate artifact provenance mismatch")
    try:
        instant = lambda value: datetime.fromisoformat(value.replace("Z", "+00:00"))
        if not (instant(releases[0]["started_at"]) <= instant(artifact["created_at"])
                <= instant(artifact["updated_at"]) <= instant(releases[0]["completed_at"])
                and instant(artifact["expires_at"]) > datetime.now(timezone.utc)):
            raise ValueError("candidate artifact is not bound to the successful release attempt")
    except (KeyError, TypeError) as error:
        raise ValueError("missing release production timestamps") from error
    if set(changed_paths) - harness_paths:
        raise ValueError("application or build inputs changed; retained signed App cannot be used")
    if internal:
        from release_checkpoint import internal_image_evidence
        return internal_image_evidence(run, jobs, source_sha, harness_paths=harness_paths)


def verify_signed_journey(*args, **kwargs):
    return verify_signed_bpy(*args, artifact_name="release-user-journey-input", harness_paths=SIGNED_JOURNEY_HARNESS_PATHS, **kwargs)


def verify_signed_transport(*args, **kwargs):
    mounted = verify_signed_bpy(*args, artifact_name="release-user-journey-input", harness_paths=SIGNED_TRANSPORT_HARNESS_PATHS, **kwargs)
    release = next(job for job in args[1]["jobs"] if job["name"] == "release")
    if not on_mac_runner(release):
        raise ValueError("retained transport DMG must be produced on " + MAC_RUNNERS)
    return mounted


def verify_signed_settings(*args, **kwargs):
    mounted = verify_signed_bpy(*args, artifact_name="workspace-ui-app", harness_paths=SIGNED_SETTINGS_HARNESS_PATHS, **kwargs)
    release = next(job for job in args[1]["jobs"] if job["name"] == "release")
    if not on_mac_runner(release):
        raise ValueError("retained Settings runtime must be produced on " + MAC_RUNNERS)
    return mounted


def verify_signed_workspace(*args, **kwargs):
    return verify_signed_bpy(*args, artifact_name="workspace-ui-app", harness_paths=SIGNED_WORKSPACE_HARNESS_PATHS, **kwargs)


def verify_signed_desktop(*args, **kwargs):
    mounted = verify_signed_bpy(*args, artifact_name="workspace-ui-app", harness_paths=SIGNED_DESKTOP_HARNESS_PATHS, **kwargs)
    release = next(job for job in args[1]["jobs"] if job["name"] == "release")
    if not on_mac_runner(release):
        raise ValueError("retained desktop runtime must be produced on " + MAC_RUNNERS)
    return mounted


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("run_id", type=int)
    parser.add_argument("source_sha")
    parser.add_argument("artifact_id", type=int)
    parser.add_argument("digest")
    parser.add_argument("metadata", type=Path)
    parser.add_argument("--candidate-kind", choices=("signed-release", "signed-bpy", "signed-journey", "signed-transport"), default="signed-release")
    args = parser.parse_args()
    subprocess.run(["git", "merge-base", "--is-ancestor", args.source_sha, "HEAD"], check=True)
    subprocess.run(['git', 'diff', '--exit-code', 'HEAD', '--'], check=True, stdout=subprocess.DEVNULL)
    paths = subprocess.check_output([
        "git", "diff", "--no-renames", "--name-only", "-z", args.source_sha, "HEAD"
    ]).decode().split("\0")
    verifier = {"signed-release": verify, "signed-bpy": verify_signed_bpy,
                "signed-journey": verify_signed_journey, "signed-transport": verify_signed_transport}[args.candidate_kind]
    mounted = verifier(*(json.loads((args.metadata / name).read_text()) for name in ("run.json", "jobs.json", "artifact.json")),
           args.run_id, args.source_sha, args.artifact_id, args.digest, [path for path in paths if path])
    harness_sha = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    record = {
        "candidateKind": args.candidate_kind, "buildSourceSHA": args.source_sha,
        "harnessSourceSHA": harness_sha, "changedPaths": sorted(path for path in paths if path),
    }
    if mounted is not None:
        record['mountedInternalImage'] = mounted
    if args.candidate_kind == "signed-bpy":
        from candidate_seal import sealed_producer
        record['diagnosticAppTreeSHA256'] = sealed_producer(args.run_id, args.source_sha)['diagnosticAppTreeSHA256']
    (args.metadata / "harness.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f"{args.candidate_kind} candidate provenance verified; only acceptance tooling changed.")


if __name__ == "__main__":
    main()
