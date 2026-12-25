"""Assemble the current Music Video pack a second time under a lower version, as the starting point of the Settings update case.

Only the bundle carries the lower version; its compiled code still names the source version. That is enough to install,
update and restart, but the app would refuse to change a project pinned to this pack.
"""
import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]
MANIFEST = ROOT / "plugins/musicvideo.json"
# Below .build/plugins, so signed release checkpoints carry it; publication reads only the top level of that directory.
OUTPUT = Path(".build/plugins/acceptance-baseline")


def lower_version(value):
    """The closest lower version; a zero patch or minor borrows from the number before it."""
    if not re.fullmatch(r"\d+\.\d+\.\d+", value):
        raise ValueError("The source pack has an invalid version")
    major, minor, patch = map(int, value.split("."))
    if patch:
        return f"{major}.{minor}.{patch - 1}"
    if minor:
        return f"{major}.{minor - 1}.999"
    if major:
        return f"{major - 1}.999.999"
    raise ValueError("No version is lower than the source pack")


def baseline_manifest(manifest):
    return {**manifest, "version": lower_version(manifest["version"])}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--config", choices=("debug", "release"), required=True)
    parser.add_argument("--sign-identity", default="")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as directory:
        manifest = Path(directory) / MANIFEST.name
        manifest.write_text(json.dumps(baseline_manifest(json.loads(MANIFEST.read_text())), indent=2) + "\n")
        subprocess.run([str(ROOT / "scripts/assemble_ngvpack.sh"), str(manifest), args.config, str(OUTPUT), args.sign_identity],
                       cwd=ROOT, stdin=subprocess.DEVNULL, check=True, timeout=600)


if __name__ == "__main__":
    main()
