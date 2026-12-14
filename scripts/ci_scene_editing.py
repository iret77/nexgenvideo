"""Run the signed-image Studio runtime checks on the app produced by this Core job."""

import os
from pathlib import Path
import plistlib
import re
import subprocess

from retained_app_test_products import checksum, require, write
from signed_scene_history import INSTALLED, execute_history


def main():
    root = Path(os.environ["RUNNER_TEMP"]) / "ci-scene-editing"
    evidence = root / "evidence"
    evidence.mkdir()
    source = os.environ["GITHUB_SHA"]
    artifact = os.environ["APP_ARTIFACT_ID"]
    digest = os.environ["APP_ZIP_SHA256"]
    archive = root / "input/NexGenVideo.zip"
    require(re.fullmatch(r"[0-9a-f]{40}", source) and re.fullmatch(r"[1-9][0-9]*", artifact)
            and re.fullmatch(r"[0-9a-f]{64}", digest) and checksum(archive) == digest,
            "The Studio test requires the exact app archive from Build & Test")
    write(evidence / "input.json", dict(sourceSHA=source, runID=os.environ["GITHUB_RUN_ID"],
          attempt=os.environ["GITHUB_RUN_ATTEMPT"], artifactID=int(artifact), appArchiveSHA256=digest))
    require(not INSTALLED.exists() and not INSTALLED.is_symlink(), "Installation destination is occupied")
    unpacked = root / "unpacked"
    subprocess.run(["ditto", "-x", "-k", archive, unpacked], check=True)
    subprocess.run(["ditto", unpacked / "NexGenVideo.app", INSTALLED], check=True)
    with (INSTALLED / "Contents/Info.plist").open("rb") as stream:
        require(plistlib.load(stream).get("NGVSourceCommit") == source, "Installed Core app has a different source")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", INSTALLED], check=True)
    subprocess.run(["scripts/verify_bpy_bundle.sh", INSTALLED, "--development"], check=True)
    result = execute_history(INSTALLED, root, evidence, source, scope="scene-editing")
    write(evidence / "verified.json", result)


if __name__ == "__main__":
    main()
