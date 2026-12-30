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
CATALOG = "catalog.json"


def command(arguments):
    return subprocess.run(arguments, stdin=subprocess.DEVNULL, capture_output=True,
                          text=True, check=True, timeout=90).stdout


def version(value):
    if not re.fullmatch(r"\d+\.\d+\.\d+", value):
        raise ValueError("The actual pack has an invalid version")
    return tuple(map(int, value.split(".")))


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def release_asset(release, name):
    if release.get("tag_name") != TAG:
        raise ValueError("The published packs came from a different release")
    found = [asset for asset in release.get("assets", []) if asset.get("name") == name]
    if len(found) != 1:
        raise ValueError(f"The published release has no single {name}")
    return found[0]


def older_entries(catalog, target_version):
    """Every Music Video pack the published catalog offers below the target version, newest first."""
    if catalog.get("schema") != "plugins/v2" or not isinstance(catalog.get("plugins"), list):
        raise ValueError("The published catalog is not supported")
    entries = [entry for entry in catalog["plugins"] if entry.get("id") == "musicvideo"]
    if len({entry["version"] for entry in entries}) != len(entries):
        raise ValueError("The published catalog repeats a pack version")
    return sorted((entry for entry in entries if version(entry["version"]) < version(target_version)),
                  key=lambda entry: version(entry["version"]), reverse=True)


def select_published(entries, target, minimum_contract):
    """The newest published pack this engine contract accepts, if any, and the newest one with an older contract."""
    # A pack published before contracts were recorded has none.
    contract = lambda entry: entry.get("engineContract", 0)
    if any(contract(entry) > target["engineContract"] for entry in entries):
        raise ValueError("A published pack below the target needs a newer engine contract")
    accepted = [entry for entry in entries if contract(entry) >= minimum_contract]
    refused = [entry for entry in entries if contract(entry) < minimum_contract]
    if not refused:
        raise ValueError("No published pack has an older engine contract for the refusal case")
    return accepted[0] if accepted else None, refused[0]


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

    def fetch(name):
        asset = release_asset(release, name)
        if not re.fullmatch(r"sha256:[0-9a-f]{64}", asset.get("digest") or ""):
            raise ValueError(f"The published {name} has no GitHub exact-byte digest")
        command(["gh", "release", "download", TAG, "--repo", REPOSITORY, "--pattern", name, "--dir", str(output)])
        if "sha256:" + digest(output / name) != asset["digest"]:
            raise ValueError(f"The actual published {name} digest does not match GitHub")
        return asset, output / name

    def fetch_pack(entry):
        asset, archive = fetch(f"musicvideo-{entry['version']}.ngvpack.zip")
        pack = pack_metadata(archive)
        if (digest(archive) != entry["sha256"] or pack["id"] != target["id"] or pack["version"] != entry["version"]
                or pack["engineContract"] != entry.get("engineContract", 0)):
            raise ValueError("The published catalog entry and the actual pack disagree")
        return asset, archive, pack

    release = json.loads(command(["gh", "api", f"repos/{REPOSITORY}/releases/tags/{TAG}"]))
    catalog = json.loads(fetch(CATALOG)[1].read_text())
    accepted, older = select_published(older_entries(catalog, target["version"]), target, int(match.group(1)))
    refused_asset, refused_zip, refused = fetch_pack(older)
    if accepted:
        asset, baseline_zip, baseline = fetch_pack(accepted)
        origin, record = PUBLISHED, published_record(release, asset)
    else:
        origin, record, baseline_zip = BUILT, None, output / "built-baseline.ngvpack.zip"
        baseline = archive_bundle(args.built_baseline, baseline_zip)
        require_built(baseline, target)
    require_startable(baseline, target)
    command(["/usr/bin/ditto", "-x", "-k", str(baseline_zip), str(output / "baseline")])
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
