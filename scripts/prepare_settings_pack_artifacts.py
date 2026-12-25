"""Select the baseline and refused packs of the Settings update case and package the unchanged target bundle."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess

from settings_baseline_pack import lower_version
from settings_owner_acceptance import pack_metadata


ROOT = Path(__file__).resolve().parents[1]
REPOSITORY, TAG = "iret77/nexgenvideo", "plugins"
PUBLISHED, BUILT = "published", "built from source"
ASSET_PATTERN = re.compile(r"^musicvideo-(\d+\.\d+\.\d+)\.ngvpack\.zip$")


def command(arguments):
    return subprocess.run(arguments, stdin=subprocess.DEVNULL, capture_output=True,
                          text=True, check=True, timeout=90).stdout


def version(value):
    if not re.fullmatch(r"\d+\.\d+\.\d+", value):
        raise ValueError("The actual pack has an invalid version")
    return tuple(map(int, value.split(".")))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def older_assets(release, target_version):
    """Every published Music Video pack below the target version, newest first."""
    if release.get("tag_name") != TAG:
        raise ValueError("The published packs came from a different release")
    found = {}
    for asset in release.get("assets", []):
        parsed = ASSET_PATTERN.fullmatch(asset.get("name", ""))
        if parsed and version(parsed.group(1)) < version(target_version):
            found[version(parsed.group(1))] = asset
    return [found[key] for key in sorted(found, reverse=True)]


def select_published(assets, target, minimum_contract, fetch):
    """The newest published pack this engine contract accepts, if any, and the newest one with an older contract."""
    accepted = None
    for asset in assets:
        pack = fetch(asset)
        if pack["id"] != target["id"] or pack["version"] != ASSET_PATTERN.fullmatch(asset["name"]).group(1):
            raise ValueError("Published filename and actual pack metadata disagree")
        # Contracts only rise with the pack version, so everything below this pack is refused as well.
        if pack["engineContract"] < minimum_contract:
            return accepted, (asset, pack)
        if pack["engineContract"] > target["engineContract"]:
            raise ValueError("A published pack below the target needs a newer engine contract")
        accepted = accepted or (asset, pack)
    raise ValueError("No published pack has an older engine contract for the refusal case")


def require_startable(baseline, target):
    if baseline["projectSchema"] not in (target["projectSchema"], *target["migratesFrom"]):
        raise ValueError("The baseline project schema has no path to the target")


def require_built(baseline, target):
    """The built baseline is the target pack under the next lower version, nothing else."""
    same = ("id", "displayName", "projectSchema", "minAppVersion", "migratesFrom", "engineContract")
    if baseline["version"] != lower_version(target["version"]) or any(baseline[key] != target[key] for key in same):
        raise ValueError("The baseline built from source does not match the target pack")


def archive_bundle(bundle, archive):
    command(["/usr/bin/ditto", "-c", "-k", "--keepParent", str(bundle.resolve(strict=True)), str(archive)])
    return pack_metadata(archive)


def published_record(release, asset):
    return {"repository": REPOSITORY, "releaseTag": TAG, "releaseID": release["id"], "assetID": asset["id"],
            "assetName": asset["name"], "digest": asset["digest"]}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--current-pack", type=Path, required=True)
    parser.add_argument("--built-baseline", type=Path, required=True,
                        help="Lower version of the current pack from the same run, used when no published pack is accepted")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--github-output", type=Path, required=True)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=False)
    target_zip = output / "current.ngvpack.zip"
    target = archive_bundle(args.current_pack, target_zip)
    manifest = json.loads((ROOT / "plugins/musicvideo.json").read_text())
    if (target["id"] != "musicvideo" or target["projectSchema"] != "musicvideo/3.0.0"
            or any(target[key] != manifest[key] for key in ("id", "version", "projectSchema", "minAppVersion", "migratesFrom"))):
        raise ValueError("The actual CI target does not match the current Musicvideo source declaration")
    match = re.search(r"public static let minimumCompatible = (\d+)",
                      (ROOT / "Engine/Sources/NexGenEngine/Packs/EngineContract.swift").read_text())
    if not match:
        raise ValueError("The source has no explicit minimum pack contract")

    def fetch(asset):
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", asset.get("digest") or ""):
            raise ValueError("The published pack has no GitHub exact-byte digest")
        command(["gh", "release", "download", TAG, "--repo", REPOSITORY, "--pattern", asset["name"], "--dir", str(output)])
        if "sha256:" + digest(output / asset["name"]) != asset["digest"]:
            raise ValueError("The actual published pack digest does not match GitHub")
        return pack_metadata(output / asset["name"])

    release = json.loads(command(["gh", "api", f"repos/{REPOSITORY}/releases/tags/{TAG}"]))
    accepted, (refused_asset, refused) = select_published(
        older_assets(release, target["version"]), target, int(match.group(1)), fetch)
    if accepted:
        asset, baseline = accepted
        origin, record, baseline_zip = PUBLISHED, published_record(release, asset), output / asset["name"]
    else:
        origin, record, baseline_zip = BUILT, None, output / "built-baseline.ngvpack.zip"
        baseline = archive_bundle(args.built_baseline, baseline_zip)
        require_built(baseline, target)
    require_startable(baseline, target)
    command(["/usr/bin/ditto", "-x", "-k", str(baseline_zip), str(output / "baseline")])
    refused_zip = output / refused_asset["name"]
    evidence = {"schema": "actual-settings-packs/v2", "target": target, "targetArchiveSHA256": digest(target_zip),
                "baseline": baseline, "baselineOrigin": origin, "baselineArchiveSHA256": digest(baseline_zip),
                "publishedBaseline": record, "refused": refused, "publishedRefused": published_record(release, refused_asset)}
    (output / "pack-pair.json").write_text(json.dumps(evidence, indent=2))
    print(f"Settings baseline: Music Video {baseline['version']}, {origin}. Refused: published {refused['version']}.")
    with args.github_output.open("a") as stream:
        for name, path in (("baseline", baseline_zip), ("target", target_zip), ("refused", refused_zip),
                           ("baseline_bundle", output / "baseline/musicvideo.ngvpack")):
            stream.write(f"{name}={path}\n")


if __name__ == "__main__":
    main()
