"""Native Settings acceptance with local transports and real, supplied pack ZIPs."""
import argparse
from contextlib import ExitStack
import hashlib
import json
import math
import os
from pathlib import Path
import plistlib
import struct
import subprocess
import zipfile

from file_dialog_ui import session, start, wait_for_native

NATIVE_LIMIT_SECONDS = 360
MINIMUM_CATALOG_ENTRIES = 1500
MINIMUM_CATALOG_PUBLICATIONS = 3
MAXIMUM_MAIN_THREAD_STALL_SECONDS = 1.0
PROJECT_SETTINGS_CAPTURE = "project-preferred-model"
OLDER_CONTRACT_SENTENCE = "Built for a different version of NexGenVideo — update the pack."
# AppTheme.Acceptance.inspectorViewport: Project Settings belong to the project window, so the case hosts them at this size.
INSPECTOR_VIEWPORT = [440, 650]
from release_acceptance_identity import after_case, before_case, digest, installed_target


def pack_metadata(path):
    path = path.resolve(strict=True)
    with zipfile.ZipFile(path) as archive:
        candidates = [name for name in archive.namelist()
                      if name.endswith(".ngvpack/Contents/Info.plist") and not name.startswith("__MACOSX/")]
        if len(candidates) != 1:
            raise ValueError("The pack ZIP must contain exactly one real bundle Info.plist")
        info_bytes = archive.read(candidates[0])
    info = plistlib.loads(info_bytes)
    return {
        "id": info["NGVPackID"], "displayName": info["NGVPackDisplayName"],
        "zipPath": str(path), "version": info["CFBundleShortVersionString"],
        "projectSchema": info["NGVProjectSchema"], "minAppVersion": info["NGVMinAppVersion"],
        "migratesFrom": info.get("NGVMigratesFrom", []),
        "engineContract": info["NGVEngineContract"],
        "infoSHA256": hashlib.sha256(info_bytes).hexdigest(),
    }


def catalog_publication_evidence(result):
    """The native run published a realistic fal catalog repeatedly while Models was shown, without a 1 s stall."""
    evidence = result.get("catalogPublication")
    if not isinstance(evidence, dict):
        raise AssertionError("The native run did not measure catalog publication responsiveness")
    published = evidence.get("publishedVideoModels")
    gap = evidence.get("maximumMainThreadGapSeconds")
    if (evidence.get("syntheticEntries", 0) < MINIMUM_CATALOG_ENTRIES
            or not isinstance(published, list) or len(published) < MINIMUM_CATALOG_PUBLICATIONS
            or len(published) != evidence.get("publications")
            or any(not isinstance(count, int) or count < MINIMUM_CATALOG_ENTRIES for count in published)):
        raise AssertionError("The catalog publication case did not publish a realistic catalog often enough")
    if (evidence.get("maximumAllowedGapSeconds") != MAXIMUM_MAIN_THREAD_STALL_SECONDS
            or evidence.get("heartbeatSamples", 0) < 2 or not isinstance(gap, (int, float))
            or not 0 < gap < MAXIMUM_MAIN_THREAD_STALL_SECONDS):
        raise AssertionError("A catalog publication stalled the main thread for 1 s or more, or was not measured")
    return {"entries": evidence["syntheticEntries"], "publications": len(published),
            "maximumMainThreadGapSeconds": gap}


def project_settings_capture(interactions, screenshots, scale):
    """The one Project Settings capture and its exact pixel size: the inspector viewport at its recorded backing scale."""
    names = [name for name in screenshots if name.endswith("-" + PROJECT_SETTINGS_CAPTURE + ".png")]
    records = [row.get("evidence") for row in interactions
               if row.get("kind") == "verified-state" and row.get("label") == "project settings capture"]
    if len(names) != 1 or len(records) != 1 or not isinstance(records[0], dict) or records[0].get("screenshot") != names[0]:
        raise AssertionError("The Project Settings capture has no single recorded viewport")
    backing = records[0].get("backingScale")
    if (records[0].get("viewport") != INSPECTOR_VIEWPORT or records[0].get("interfaceScale") != scale
            or type(backing) not in (int, float) or not math.isfinite(backing) or backing <= 0):
        raise AssertionError("The Project Settings capture was not taken at the inspector viewport and the requested scale")
    return names[0], [bound * backing for bound in INSPECTOR_VIEWPORT]


def screenshot_evidence(output, interactions, screenshots, scale):
    """Settings window captures keep at least the acceptance viewport; the Project Settings capture has its exact size."""
    if len(screenshots) < 8 or len(set(screenshots)) != len(screenshots):
        raise AssertionError("Incomplete native Settings screenshots")
    project_settings, project_settings_pixels = project_settings_capture(interactions, screenshots, scale)
    for name in screenshots:
        if Path(name).name != name:
            raise AssertionError("Screenshot escaped its evidence directory")
        raw = (output / name).read_bytes()
        if len(raw) < 2048 or raw[:8] != b"\x89PNG\r\n\x1a\n":
            raise AssertionError("Missing actual window PNG")
        width, height = struct.unpack(">II", raw[16:24])
        if name == project_settings:
            if any(abs(actual - expected) > 0.5 for actual, expected in zip((width, height), project_settings_pixels)):
                raise AssertionError("The Project Settings capture is not the inspector viewport at its backing scale")
        elif not any(label in name for label in ("file-panel", "file-selected")) and (width < 900 or height < 600):
            raise AssertionError("The actual native window was smaller than the acceptance viewport")


def refusal_evidence(interactions, isolated_home, refused):
    """The published pack with an older engine contract was refused with the plain sentence and left nothing behind."""
    records = [row.get("evidence") for row in interactions
               if row.get("kind") == "verified-state" and row.get("label") == "older contract refused"]
    if records != [{"version": refused["version"], "installed": False, "sentence": OLDER_CONTRACT_SENTENCE}]:
        raise AssertionError("The pack with an older engine contract was not refused with its one plain sentence")
    if list(isolated_home.rglob(refused["version"] + ".ngvpack")):
        raise AssertionError("The refused pack was installed")
    return {"version": refused["version"], "engineContract": refused["engineContract"], "sentence": OLDER_CONTRACT_SENTENCE}


def restarted_update(executable, isolated_home, env, target):
    """A fresh app process, as after the restart, loads the update the previous process installed."""
    installs = list(isolated_home.rglob(target["version"] + ".ngvpack"))
    if len(installs) != 1:
        raise AssertionError("The installed update is missing or ambiguous after the restart")
    result = subprocess.run([str(executable)], env={**env, "NGV_SELFTEST_PACK": str(installs[0])},
                            stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
    loaded = f"SELFTEST_PACK_OK loaded {target['id']} v{target['version']}"
    if result.returncode or loaded not in result.stdout.splitlines():
        raise AssertionError("The restarted app did not load the installed update: " + result.stderr.strip())
    return loaded


def validate_result(output, isolated_home, baseline, target, refused, scale, *, expected_tree=None):
    result = json.loads((output / "settings-owner-result.json").read_text())
    driver = result["driver"]
    progress = json.loads((output / driver["progress"]).read_text())
    if progress.get("failure") is not None or progress["interactions"] != driver["interactions"]:
        raise AssertionError("The actual native progress log disagrees with the final result")
    interactions = progress["interactions"]
    pointers = [row for row in interactions if row.get("kind") == "pointer"]
    clicked = {row["id"] for row in pointers}
    required = {
        "settings.tab.general", "settings.tab.providers", "settings.tab.models", "settings.tab.agent",
        "settings.tab.storage", "settings.tab.plugins", "settings.general.notifications", "settings.general.telemetry",
        "settings.providers.raw", "settings.provider.key.fal", "settings.provider.save.fal", "settings.provider.remove.fal",
        "settings.models.setup.image_concept.remove.fal-ai/qwen-image", "settings.models.setup.image_concept.automatic", "settings.models.search", "settings.research.accept",
        "settings.research.decline",
        "settings.research.cancel", "settings.agent.backend", "settings.agent.key", "settings.agent.key.save",
        "settings.agent.key.remove", "settings.agent.mcp", "settings.mcp.add", "settings.mcp.name",
        "settings.mcp.connection", "settings.mcp.cancel", "settings.mcp.save", "settings.mcp.edit.fixture",
        "settings.mcp.remove.renamed-fixture", "settings.storage.folder.choose", "settings.storage.folder.reset",
        "settings.toggle.Index imported media", "settings.storage.cache.clear", "settings.storage.index.clear",
        "settings.storage.model.remove", "settings.pack.update." + baseline["id"],
        "settings.pack.apply." + baseline["id"],
        "settings.pack.remove." + baseline["id"] + "@" + baseline["version"],
        "settings.pack.removal.cancel", "settings.pack.removal.confirm",
    }
    if missing := required - clicked:
        raise AssertionError("Missing native pointer inputs: " + ", ".join(sorted(missing)))
    for row in pointers:
        frame = row.get("frame", [])
        if len(frame) != 4 or min(frame[2:]) <= 0 or not row.get("hitClass") or not row.get("window"):
            raise AssertionError("A pointer observation has no real native target")
    for prefix in ("settings.research.start.", "settings.research.disable.", "settings.research.enable.",
                   "settings.research.archive.", "settings.research.update.", "settings.research.delete.", "settings.provider.signin.", "settings.provider.local."):
        if not any(value.startswith(prefix) for value in clicked):
            raise AssertionError("Missing actual control: " + prefix)
    menus = [row for row in interactions if row.get("kind") in ("menu", "menu-selection")]
    if not menus:
        raise AssertionError("No actual native scale menu was selected")
    dialogs = {row.get("evidence", {}).get("title") for row in interactions
               if row.get("kind") == "verified-state" and row.get("label") == "native-dialog-pointer"}
    if not {"Cancel", "Trust and Save", "Delete specifications", "Remove “renamed-fixture”"}.issubset(dialogs):
        raise AssertionError("Native confirmation/cancellation is missing")
    if not any(row.get("kind") == "keyboard" and row.get("code") == 48 for row in interactions):
        raise AssertionError("No actual keyboard commit input was posted")
    if not any(row.get("kind") == "file-panel-cancel" for row in interactions):
        raise AssertionError("No native folder-panel cancellation was observed")
    screenshots = progress["screenshots"]
    screenshot_evidence(output, interactions, screenshots, scale)
    installs = list(isolated_home.rglob(target["version"] + ".ngvpack/Contents/Info.plist"))
    if len(installs) != 1 or hashlib.sha256(installs[0].read_bytes()).hexdigest() != target["infoSHA256"]:
        raise AssertionError("The installed target Info.plist differs from the supplied archive")
    installed = installed_target(isolated_home, target, expected_tree) if expected_tree is not None else None
    if list(isolated_home.rglob(baseline["version"] + ".ngvpack/Contents/Info.plist")):
        raise AssertionError("The selected baseline version was not actually removed")
    pinned = json.loads((output / ("settings-owner-" + str(round(scale * 100))) / "Pinned original format.ngv/ngv.json").read_text())
    if (pinned.get("activePlugin") != baseline["id"] or pinned.get("activePluginVersion") != baseline["version"]
            or pinned.get("activePluginProjectSchema") != baseline["projectSchema"]):
        raise AssertionError("The original exact project pin changed")
    if result.get("scale") != scale or result.get("realCredentials") is not False or result.get("realNetworkRequests") != 0:
        raise AssertionError("The native result does not declare its isolation limits")
    catalog_publication = catalog_publication_evidence(result)
    refusal = refusal_evidence(interactions, isolated_home, refused)
    return {"scale": scale, "pointerInputs": len(pointers), "screenshots": len(screenshots),
            "actualPackInfoSHA256": target["infoSHA256"], "actualPackTree": installed, "refusedPack": refusal,
            "recoveryUpgrade": "pending separate native project flow", "catalogPublication": catalog_publication}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--executable", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--baseline-pack-zip", type=Path, required=True)
    parser.add_argument("--target-pack-zip", type=Path, required=True)
    parser.add_argument("--refused-pack-zip", type=Path, required=True)
    parser.add_argument("--target-pack-root", type=Path)
    parser.add_argument("--runtime-identity", type=Path)
    parser.add_argument("--scale", type=float, choices=(1, 1.25, 1.5), action="append")
    args = parser.parse_args()
    if args.runtime_identity is not None and args.target_pack_root is None:
        parser.error("A retained release identity requires its exact target pack tree")
    baseline, target, refused = map(pack_metadata, (args.baseline_pack_zip, args.target_pack_zip, args.refused_pack_zip))
    if not baseline["id"] == target["id"] == refused["id"]:
        raise ValueError("The actual pack artifacts must share their ID")
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    results = []
    for scale in args.scale or (1.0, 1.25, 1.5):
        run = output / ("scale-" + str(round(scale * 100)))
        run.mkdir(exist_ok=False)
        home = run / "isolated-user"
        home.mkdir()
        manifest = run / "pack-fixtures.json"
        manifest.write_text(json.dumps({"id": baseline["id"], "displayName": baseline["displayName"],
                                       "baseline": baseline, "target": target, "refused": refused}, indent=2))
        safe_keys = {"PATH", "TMPDIR", "LANG", "LC_ALL", "__CF_USER_TEXT_ENCODING", "DISPLAY", "TERM"}
        env = {key: value for key, value in os.environ.items() if key in safe_keys}
        env.update({"HOME": str(home), "CFFIXED_USER_HOME": str(home)})
        restart_env = dict(env)
        env.update({"NGV_SETTINGS_OWNER_ACCEPTANCE": "1",
                    "NGV_WORKSPACE_UI_ACCEPTANCE": "1", "NGV_SETTINGS_OWNER_EVIDENCE": str(run),
                    "NGV_SETTINGS_OWNER_SCALE": str(scale), "NGV_SETTINGS_PACK_FIXTURE": str(manifest)})
        before = before_case(args.executable, args.target_pack_root, args.runtime_identity) if args.target_pack_root else None
        if before is not None:
            before.update(targetArchiveSHA256=digest(args.target_pack_zip), baselineArchiveSHA256=digest(args.baseline_pack_zip))
            (run / "byte-binding-before.json").write_text(json.dumps(before, indent=2) + "\n")
        try:
            executable = args.executable.resolve(strict=True)
            with ExitStack() as stack:
                client = stack.enter_context(session(executable.parents[2], env, run, "settings", scale=round(scale * 100)))
                log = stack.enter_context((run / "settings.log").open("w"))
                # A launch argument would shadow the isolated Settings store the case changes through its picker.
                process = start(stack, [str(executable), "-ApplePersistenceIgnoreState", "YES"], env=env, log=log)
                wait_for_native(process, client, NATIVE_LIMIT_SECONDS)
            if process.returncode:
                raise RuntimeError("The native Settings process failed; inspect " + str(run / "settings.log"))
            expected_tree = before['before']['packTreeSHA256'] if before is not None else None
            validated = validate_result(run, home, baseline, target, refused, scale, expected_tree=expected_tree)
            validated["restart"] = restarted_update(executable, home, restart_env, target)
            results.append(validated)
        finally:
            if before is not None:
                after = after_case(args.executable, args.target_pack_root, before, run / "byte-binding-after.json")
                if (digest(args.target_pack_zip) != before['targetArchiveSHA256']
                        or digest(args.baseline_pack_zip) != before['baselineArchiveSHA256']):
                    raise ValueError("Settings changed its exact input pack archives")
                (run / "byte-binding-after.json").write_text(json.dumps(after, indent=2) + "\n")
    (output / "settings-owner-validation.json").write_text(json.dumps({"nativeSettings": results}, indent=2))


if __name__ == "__main__":
    main()
