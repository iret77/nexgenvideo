import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import posixpath
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.error
import zipfile

from retained_app_test_products import api, archive_bytes, checksum, download, require, verify_artifact, write


REPOSITORY = "iret77/nexgenvideo"
FILES = ("NexGenVideo.zip", "symbols.tar.gz", "plugins.tar.gz", "bpy-source-receipt.json")
NATIVE_TIMEOUT = 900
SIGNED_MANIFEST_MAX_BYTES = 16 * 1024**2
NATIVE_TEST_JOBS = ("release-build", "release-tests")
SEALED_TESTS = "sealed-release-tests/v1"
NOTARY_MODES = ("dmg-only", "app-and-dmg")
LEGACY_INPUTS = ("compiled_app_targets_json", "retained_product_source_sha", "completed_release_tests_run_id",
                 "completed_engine_tests_run_id", "compiler_checkpoint_run_id", "signed_build_run_id",
                 "notary_progress_run_id")
SEAL_JOB, SEAL_ARTIFACT, SEAL_RECORD = "candidate-seal", "release-candidate-seal", "release-candidate-seal.json"
SIGNING_STEPS = ("Record signed build before notarization", "Retain signed build input", "Retain signed build proof")


def signed_manifest_bytes(archive):
    return archive_bytes(archive, "manifest.json", SIGNED_MANIFEST_MAX_BYTES)


def write_signed_manifest(path, manifest):
    raw = (json.dumps(manifest, indent=2) + "\n").encode("utf-8")
    require(len(raw) <= SIGNED_MANIFEST_MAX_BYTES, "Signed manifest exceeds its shared byte bound")
    Path(path).write_bytes(raw)


def notary_state_names(source):
    return tuple(prefix + source for prefix in (
        "release-notary-state-", "release-dmg-notary-submission-", "release-app-notary-submission-"))


def notary_state_entry(inventory, source):
    selected = None
    for name in notary_state_names(source):
        matches = [entry for entry in inventory if entry.get("name") == name]
        require(len(matches) <= 1, "Notary checkpoint is ambiguous: " + name)
        if selected is None and matches:
            selected = matches[0]
    return selected


def require_notary_checkpoint(inventory, source, job, *, payload_count=None):
    final, dmg, app = notary_state_names(source)
    present = {item.get("name") for item in inventory}
    checkpoints = {
        "Submit App notarization exactly once": {final, app},
        "Notarize and staple app": {final, app},
        "Submit DMG notarization exactly once": {final, dmg},
        "Notarize and staple DMG": {final, dmg},
        "Notarize and staple downloadable format packs": {final, app, dmg},
    }
    for step in job.get("steps", []):
        if step.get("name") in checkpoints and step.get("conclusion") != "skipped" and (
                step.get("started_at") or step.get("status") == "in_progress"
                or step.get("conclusion") in {"success", "failure", "cancelled", "timed_out"}):
            require(bool(present & checkpoints[step["name"]]),
                    "Apple submission outcome is unknown; reconcile the original job before any resubmission")
            require(payload_count != 0,
                    "Apple submission outcome is unknown; the saved checkpoint has no payload journal")


def require_notary_payload_coverage(inventory, source, producer, job, journals, acquire):
    for role, step_name in (("app", "Submit App notarization exactly once"), ("dmg", "Submit DMG notarization exactly once")):
        steps = [step for step in job.get("steps", []) if step.get("name") == step_name]
        require(len(steps) <= 1, "Ambiguous Apple submission stage")
        if not steps or steps[0].get("conclusion") == "skipped" or not (
                steps[0].get("started_at") or steps[0].get("status") == "in_progress"
                or steps[0].get("conclusion") in {"success", "failure", "cancelled", "timed_out"}):
            continue
        name = "release-" + role + "-notary-intent-" + source
        matches = [item for item in inventory if item.get("name") == name]
        require(len(matches) == 1, "Apple submission outcome is unknown; its pre-upload intent is missing or ambiguous")
        intent = acquire(matches[0], name)
        require(isinstance(intent, dict) and set(intent) == {"schema", "repository", "sourceSHA", "producerSourceSHA",
            "runID", "attempt", "role", "sha256", "existingSubmissionID"}
            and intent.get("schema") == "release-notary-intent/v1" and intent.get("repository") == REPOSITORY
            and intent.get("sourceSHA") == source and intent.get("producerSourceSHA") == producer["head_sha"]
            and intent.get("runID") == str(producer["id"]) and intent.get("attempt") == "1"
            and intent.get("role") == role and isinstance(intent.get("sha256"), str)
            and re.fullmatch(r"[a-f0-9]{64}", intent["sha256"]), "Apple intent belongs to another payload or execution")
        journal = journals.get(intent["sha256"], {})
        identifier = journal.get("submissionID")
        require(journal.get("sha256") == intent["sha256"] and journal.get("sourceSHA") == source
                and isinstance(identifier, str) and re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", identifier)
                and intent.get("existingSubmissionID") in ("", identifier),
                "Apple submission outcome is unknown for its exact payload; no resubmission")


def read_notary_intent(item, name, producer, job, root):
    artifact = api(f"actions/artifacts/{item['id']}")
    digest = artifact.get("digest", "")
    size = artifact.get("size_in_bytes")
    require(isinstance(digest, str) and re.fullmatch(r"sha256:[a-f0-9]{64}", digest)
            and type(size) is int and 0 < size <= 65536, "Invalid Apple intent artifact")
    verify_artifact(artifact, producer, job, item["id"], digest[7:], name)
    with tempfile.TemporaryDirectory(dir=root.parent) as directory:
        path = Path(directory) / "intent.zip"
        download(artifact, path)
        require(checksum(path) == digest[7:] and path.stat().st_size == artifact["size_in_bytes"], "Apple intent archive changed")
        with zipfile.ZipFile(path) as archive:
            require(archive.namelist() == ["intent.json"], "Unexpected Apple intent archive")
            return json.loads(archive_bytes(archive, "intent.json"))


def packaging_binding():
    if not os.environ.get("RETAINED_PACKAGING_ROOT") and not os.environ.get("RETAINED_PACKAGING_INPUT_SHA256"):
        return None
    from retained_packaging import current_binding
    return current_binding()


def product_source():
    binding = packaging_binding()
    return binding["productSourceSHA"] if binding is not None else os.environ["GITHUB_SHA"]


def tree_digest(root):
    digest = hashlib.sha256()
    for path in sorted(root.rglob("*")):
        relative = path.relative_to(root).as_posix()
        mode = stat.S_IMODE(path.lstat().st_mode)
        if path.is_symlink():
            target = os.readlink(path)
            require(path.resolve().is_relative_to(root.resolve()), "Signed payload symlink escapes its bundle")
            value = "link:" + target
        elif path.is_file():
            value = checksum(path)
        elif path.is_dir():
            value = "directory"
        else:
            raise ValueError("Signed payload contains a special file")
        digest.update(json.dumps([relative, mode, value], separators=(",", ":")).encode() + b"\n")
    return digest.hexdigest()


def native_test_products(root, scratch, cache, phase):
    require(os.environ.get('GITHUB_REPOSITORY') == REPOSITORY and os.environ.get('GITHUB_ACTIONS') == 'true'
            and os.environ.get('GITHUB_JOB') in NATIVE_TEST_JOBS and os.environ.get('GITHUB_RUN_ATTEMPT') == '1'
            and sys.platform == 'darwin', 'Native test products require the owned release job')
    temporary = Path(os.environ['RUNNER_TEMP']).resolve()
    require(root.resolve().is_relative_to(temporary) and scratch.resolve().is_relative_to(temporary),
            'Native checkpoint paths must remain in the owned job')
    root.mkdir(parents=True, exist_ok=True)
    python_proof = json.loads((temporary / 'native-test-python.json').read_text())
    required_python = ('waitid', 'P_PID', 'WEXITED', 'WNOHANG', 'WNOWAIT', 'CLD_EXITED', 'CLD_KILLED', 'CLD_DUMPED')
    require(python_proof.get('passed') is True and python_proof.get('platform') == 'darwin'
            and python_proof.get('machine') == 'arm64' and python_proof.get('version', '').startswith('3.13.')
            and all(python_proof.get('interfaces', {}).get(key) is True for key in required_python)
            and Path(python_proof.get('executable', '')).resolve() == Path(sys.executable).resolve(),
            'Native Python capability proof failed')
    argv = ['swift', 'build', '--cache-path', cache, '-c', 'release', '--scratch-path', str(scratch),
            '-Xswiftc', '-enable-testing', '--show-bin-path']
    plan_path = root / 'plan-manifest.json'
    if phase == 'available' and plan_path.is_file():
        plan = json.loads(plan_path.read_bytes())
        require(not plan_path.is_symlink() and plan.get('schema') == 'release-native-products/v1'
                and plan.get('phase') == 'plan' and plan.get('sourceSHA') == os.environ['GITHUB_SHA']
                and plan.get('runID') == os.environ['GITHUB_RUN_ID'] and plan.get('attempt') == '1'
                and plan.get('scratchPath') == str(scratch) and plan.get('binPathCommand') == argv
                and plan.get('binaryRoot') == os.environ.get('NGV_RELEASE_TEST_PRODUCTS_ROOT'),
                'Native product plan differs from this execution')
        binary = Path(plan['binaryRoot']).resolve()
        query_stderr = plan['binPathStderr']
    else:
        query = subprocess.run(argv, stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=60)
        require(query.returncode == 0 and len(query.stdout.strip().splitlines()) == 1, 'Native product metadata query failed')
        binary = Path(query.stdout.strip()).resolve()
        query_stderr = query.stderr
    require(binary.is_relative_to(scratch.resolve()), 'Native product root escapes its scratch path')
    with Path(os.environ['GITHUB_ENV']).open('a') as environment:
        environment.write('NGV_RELEASE_TEST_PRODUCTS_ROOT=' + str(binary) + '\n')
    source = os.environ['GITHUB_SHA']
    require(subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip() == source,
            'Native compiler checkpoint source differs')
    dirty = subprocess.check_output(['git', 'diff', '--no-renames', '--name-only'], text=True).splitlines()
    require(set(dirty) <= {'Sources/NexGenVideo/Resources/Info.plist'}, 'Native source changed beyond the release version')
    if phase == 'runtime':
        require((root / 'compiler-upload.json').is_file(), 'Confirmed compiler checkpoint required before runtime staging')
    manifest = {'schema': 'release-native-products/v1', 'phase': phase, 'sourceSHA': source,
                'runID': os.environ['GITHUB_RUN_ID'], 'attempt': '1', 'binaryRoot': str(binary),
                'scratchPath': str(scratch), 'configuration': 'release', 'swiftcFlags': ['-enable-testing'],
                'binPathCommand': argv, 'binPathStderr': query_stderr, 'pythonProof': python_proof,
                'trackedDirtyPaths': dirty, 'runtimeReady': phase == 'runtime', 'images': {}, 'files': {}}
    manifest['sourceObjects'] = {name: subprocess.check_output(['git', 'rev-parse', 'HEAD:' + name], text=True).strip()
        for name in ('Sources', 'Engine', 'Tests', 'Package.swift', 'Package.resolved', 'Runtime', 'Metal', 'Vendor', 'plugins')}
    manifest['recipeHashes'] = {name: checksum(Path(name)) for name in
        ('.github/workflows/release.yml', 'scripts/run_macos_tests.py', 'scripts/stage_test_runtime.sh',
         'scripts/compile_metal_resources.sh', 'scripts/stage_runtime_dependencies.sh',
         '.github/actions/setup-native-test-python/action.yml')}
    for path in sorted(binary.rglob('*')) if binary.is_dir() else []:
        relative = path.relative_to(binary).as_posix()
        metadata = {'mode': stat.S_IMODE(path.lstat().st_mode)}
        if path.is_symlink():
            metadata.update(kind='symlink', target=os.readlink(path))
        elif path.is_file():
            metadata.update(kind='file', bytes=path.stat().st_size, sha256=checksum(path))
        elif path.is_dir():
            metadata.update(kind='directory')
        else:
            raise ValueError('Native product contains a special file')
        manifest['files'][relative] = metadata
    for name in ('NexGenVideoAppKitTestHost', 'NexGenVideoTests.xctest/Contents/MacOS/NexGenVideoTests'):
        path = binary / name
        if path.is_file():
            uuid = subprocess.check_output(['xcrun', 'dwarfdump', '--uuid', str(path)], text=True, timeout=30)
            manifest['images'][name] = {'sha256': checksum(path), 'uuidOutput': uuid}
    if phase in ('compiler', 'runtime'):
        require(len(manifest['images']) == 2, 'Successful native product checkpoint is incomplete')
        manifest['treeSHA256'] = tree_digest(binary)
    write(root / (phase + '-manifest.json'), manifest)
    if phase in ('compiler', 'runtime'):
        archive = root / (phase + '-products.zip')
        require(not archive.exists(), 'Native product archive already exists; never overwrite a checkpoint')
        run('ditto', '-c', '-k', '--keepParent', str(binary), str(archive))
        write(root / (phase + '-archive.json'), {'schema': 'release-native-product-archive/v1',
              'sourceSHA': source, 'runID': os.environ['GITHUB_RUN_ID'], 'attempt': '1',
              'phase': phase, 'bytes': archive.stat().st_size, 'sha256': checksum(archive),
              'manifestSHA256': checksum(root / (phase + '-manifest.json'))})


def confirm_native_test_products(root, artifact_id, artifact_digest):
    require(os.environ.get('GITHUB_REPOSITORY') == REPOSITORY and os.environ.get('GITHUB_JOB') in NATIVE_TEST_JOBS
            and os.environ.get('GITHUB_RUN_ATTEMPT') == '1' and sys.platform == 'darwin', 'Owned native release checkpoint required')
    require(artifact_id and artifact_id.isdecimal() and int(artifact_id) > 0
            and re.fullmatch('[a-f0-9]{64}', artifact_digest or ''), 'Exact successful compiler upload required')
    for delay in (1, 2, 4, 8, 15, 30, None):
        try:
            artifact = api('actions/artifacts/' + artifact_id)
            break
        except urllib.error.HTTPError as error:
            if error.code != 404 or delay is None:
                raise
            error.close()
            time.sleep(delay)
    require(artifact['id'] == int(artifact_id) and artifact['digest'] == 'sha256:' + artifact_digest
            and artifact['name'] == 'release-test-compiler-products-' + os.environ['GITHUB_RUN_ID'] + '-a1'
            and artifact['workflow_run']['id'] == int(os.environ['GITHUB_RUN_ID'])
            and artifact['workflow_run']['head_sha'] == os.environ['GITHUB_SHA'] and not artifact['expired'],
            'Compiler checkpoint upload belongs to a different artifact or execution')
    saved = json.loads((root / 'compiler-archive.json').read_text())
    require(saved['sourceSHA'] == os.environ['GITHUB_SHA'] and saved['runID'] == os.environ['GITHUB_RUN_ID'],
            'Compiler archive source differs')
    write(root / 'compiler-upload.json', {'artifact': artifact, 'archive': saved})


def validate_app_zip(path):
    total = 0
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        require(len(names) == len(set(names)) and names, "App archive has missing or duplicate entries")
        for item in archive.infolist():
            name = PurePosixPath(item.filename)
            require(bool(name.parts) and not name.is_absolute() and ".." not in name.parts
                    and name.parts[0] in ("NexGenVideo.app", "__MACOSX"),
                    "App archive path escapes its bundle")
            total += item.file_size
            require(total <= 12 * 1024**3, "App archive exceeds its extraction bound")
            mode = item.external_attr >> 16
            require(not stat.S_IFMT(mode) or stat.S_ISREG(mode) or stat.S_ISDIR(mode) or stat.S_ISLNK(mode),
                    "App archive contains a special file")
            if stat.S_ISLNK(mode):
                target = archive.read(item).decode()
                resolved = posixpath.normpath(posixpath.join(posixpath.dirname(item.filename), target))
                require(not target.startswith("/") and resolved.startswith("NexGenVideo.app/"),
                        "App archive symlink escapes its bundle")
    return total


def run(*args):
    subprocess.run(args, stdin=subprocess.DEVNULL, check=True, timeout=NATIVE_TIMEOUT)


def identity(root):
    info = plistlib.loads((root / "NexGenVideo.app/Contents/Info.plist").read_bytes())
    return {"version": info["CFBundleShortVersionString"], "build": str(info["CFBundleVersion"]),
            "sourceSHA": info["NGVSourceCommit"], "catalogURL": info["NGVPluginCatalogURL"]}


def create(root):
    require(os.environ["GITHUB_REPOSITORY"] == REPOSITORY, "Foreign release repository")
    build = Path(".build")
    run("codesign", "--verify", "--strict", str(build / "NexGenVideo.app"))
    root.mkdir(parents=True, exist_ok=False)
    run("/usr/bin/ditto", "-c", "-k", "--keepParent", str(build / "NexGenVideo.app"),
        str(root / "NexGenVideo.zip"))
    binary = subprocess.check_output(["swift", "build", "-c", "release", "--show-bin-path"],
                                    stdin=subprocess.DEVNULL, text=True, timeout=40).strip()
    run("dsymutil", str(Path(binary) / "libMusicvideoPlugin.dylib"), "-o", str(build / "MusicvideoPlugin.dSYM"))
    run("tar", "-czf", str(root / "symbols.tar.gz"), "-C", str(build),
        "NexGenVideo.dSYM", "NexGenVideoDiagnostics.dSYM", "NexGenEngine.dSYM", "MusicvideoPlugin.dSYM")
    run("tar", "-czf", str(root / "plugins.tar.gz"), "-C", str(build), "plugins")
    (root / "bpy-source-receipt.json").write_bytes((build / "bpy-source/bpy-source-receipt.json").read_bytes())
    native = os.environ.get("RELEASE_NATIVE_PROOF", "")
    sealed = os.environ.get("RELEASE_TESTS_SEALED") == "true"
    if sealed:
        inputs = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_bytes())["inputs"]
        require(not native and os.environ.get("GITHUB_JOB") == "release"
                and not any(inputs.get(name) for name in LEGACY_INPUTS)
                and os.environ.get("NGV_NOTARY_MODE") in NOTARY_MODES,
                "Separately sealed Release tests require a freshly built parallel candidate")
        evidence = {"schema": SEALED_TESTS, "sourceSHA": os.environ["GITHUB_SHA"],
                    "runID": int(os.environ["GITHUB_RUN_ID"])}
    elif native:
        evidence = json.loads(Path(native).read_text())
        if evidence.get("schema") == "release-native-scoped-repair/v1":
            from release_test_repair import verify_receipt
            verify_receipt(evidence, os.environ["GITHUB_SHA"], int(os.environ["GITHUB_RUN_ID"]))
        else:
            require(evidence.get("schema") == "release-native-reuse/v1"
                    and evidence.get("sourceSHA") == os.environ["GITHUB_SHA"], "Native release proof differs")
    else:
        suite = json.loads(Path(os.environ["RELEASE_TEST_EVIDENCE"]).joinpath("suite.json").read_text())
        require(suite.get("sourceSHA") == os.environ["GITHUB_SHA"] and suite.get("completed") is True
                and suite.get("configuration") == "release" and suite.get("scope") == "all"
                and suite.get("filter") == "", "Fresh Release tests did not complete")
        if "retainedBackends" in suite:
            from release_engine_resume import verify_completed_suite
            verify_completed_suite(suite, os.environ["GITHUB_SHA"], int(os.environ["GITHUB_RUN_ID"]))
            evidence = {"schema": "resumed-release-tests/v1", "suite": suite}
        else:
            require(not any(key in suite for key in ("freshTestExecutions", "reusedTestExecutions"))
                    and all("reusedFrom" not in phase for phase in suite.get("phases", [])),
                    "Retained Release executions cannot be labeled fresh")
            evidence = {"schema": "fresh-release-tests/v1", "suite": suite}
            compiler_origin = os.environ.get("RELEASE_COMPILER_ORIGIN")
            inputs = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_bytes())['inputs']
            require(bool(inputs.get('compiler_checkpoint_run_id')) == bool(compiler_origin),
                    'Compiler origin receipt must match the release dispatch')
            if compiler_origin:
                from release_compiler_restore import origin_receipt
                evidence["compilerOrigin"] = json.loads(Path(compiler_origin).read_bytes())
                require(evidence["compilerOrigin"] == origin_receipt(suite["sourceSHA"], int(os.environ["GITHUB_RUN_ID"])),
                        "Test compiler receipt belongs to a different execution")
    info = identity(build)
    require(info["version"] == os.environ["REL_VERSION"]
            and info["sourceSHA"] == os.environ["GITHUB_SHA"], "Signed App version or source differs")
    manifest = {"schema": "release-signed-input/v1", "repository": REPOSITORY,
                "sourceSHA": os.environ["GITHUB_SHA"], "runID": int(os.environ["GITHUB_RUN_ID"]),
                "attempt": int(os.environ["GITHUB_RUN_ATTEMPT"]), "identity": info,
                "appTreeSHA256": tree_digest(build / "NexGenVideo.app"),
                "nativeEvidence": evidence, "files": {
                    name: {"bytes": (root / name).stat().st_size, "sha256": checksum(root / name)}
                    for name in FILES}}
    if sealed:
        manifest["notaryMode"] = os.environ["NGV_NOTARY_MODE"]
    validate_app_zip(root / "NexGenVideo.zip")
    write_signed_manifest(root / "manifest.json", manifest)


def verify_manifest(manifest, source, run_id):
    require(manifest.get("schema") == "release-signed-input/v1"
            and manifest.get("repository") == REPOSITORY and manifest.get("sourceSHA") == source
            and manifest.get("runID") == run_id and manifest.get("attempt") == 1,
            "Signed input belongs to another source or execution")
    info = manifest.get("identity", {})
    require(isinstance(info.get("version"), str) and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", info["version"])
            and isinstance(info.get("build"), str) and re.fullmatch(r"[1-9][0-9]*", info["build"])
            and info.get("sourceSHA") == source
            and isinstance(info.get("catalogURL"), str) and info["catalogURL"].startswith("https://")
            and isinstance(manifest.get("appTreeSHA256"), str)
            and re.fullmatch(r"[a-f0-9]{64}", manifest["appTreeSHA256"]), "Invalid signed App identity")
    evidence = manifest.get("nativeEvidence", {})
    if evidence.get("schema") in ("release-native-compiled-app/v1", "release-native-compiled-app/v2", "release-native-compiled-app/v3", "release-native-compiled-app/v4", "release-native-compiled-app/v5", "release-native-compiled-app/v6"):
        from compiled_app_release import verify_receipt
        verify_receipt(evidence, source, run_id)
        if 'componentAssembly' in manifest:
            from compiled_app_release import verify_component_assembly
            verify_component_assembly(manifest['componentAssembly'], source, run_id, info, manifest.get('files', {}), evidence)
        elif info.get('build') == '107' or evidence.get('schema') in ('release-native-compiled-app/v5', 'release-native-compiled-app/v6'):
            raise ValueError('Corrected compiled product lacks its actual component assembly')
    elif evidence.get("schema") == "release-native-scoped-repair/v1":
        from release_test_repair import verify_receipt
        verify_receipt(evidence, source, run_id)
    elif evidence.get("schema") == "release-native-reuse/v1":
        from release_native_proof import SOURCE, RUN, ARTIFACT, DIGEST
        require(evidence.get("sourceSHA") == source and evidence.get("originalSourceSHA") == SOURCE
                and evidence.get("originalRun", {}).get("id") == RUN
                and evidence.get("artifact", {}).get("id") == ARTIFACT
                and evidence.get("artifactSHA256") == DIGEST
                and evidence.get("proof", {}).get("executions") == 4607,
                "Reused native test evidence differs")
    elif evidence.get("schema") == "resumed-release-tests/v1":
        from release_engine_resume import verify_completed_suite
        verify_completed_suite(evidence.get("suite", {}), source, run_id)
    elif evidence.get("schema") == SEALED_TESTS:
        require(evidence == {"schema": SEALED_TESTS, "sourceSHA": source, "runID": run_id}
                and manifest.get("notaryMode") in NOTARY_MODES, "Separately sealed Release tests belong to another build")
    else:
        suite = evidence.get("suite", {})
        require(evidence.get("schema") == "fresh-release-tests/v1"
                and suite.get("sourceSHA") == source and suite.get("completed") is True
                and suite.get("configuration") == "release" and suite.get("scope") == "all"
                and suite.get("filter") == ""
                and not any(key in suite for key in ("retainedBackends", "freshTestExecutions", "reusedTestExecutions"))
                and all("reusedFrom" not in phase for phase in suite.get("phases", [])),
                "Signed input lacks completed fresh Release tests")
        if "compilerOrigin" in evidence:
            from release_compiler_restore import origin_receipt
            require(evidence["compilerOrigin"] == origin_receipt(source, run_id), "Unexpected release test compiler origin")
    require(evidence.get("schema") == SEALED_TESTS or "notaryMode" not in manifest,
            "Only a separately sealed candidate may select its notarization mode")
    require(set(manifest.get("files", {})) == set(FILES), "Signed input file inventory differs")
    for value in manifest["files"].values():
        require(type(value.get("bytes")) is int and 0 < value["bytes"] < 12 * 1024**3
                and isinstance(value.get("sha256"), str) and
                re.fullmatch(r"[a-f0-9]{64}", value["sha256"]), "Invalid signed input digest")
    return manifest


def internal_image_evidence(run, jobs, source, *, harness_paths=None):
    run_id = run['id']
    harness = source if harness_paths is None else os.environ['GITHUB_SHA']
    require(run.get('run_attempt') == 1 and run.get('actor', {}).get('login') == 'iret77'
            and run.get('head_branch') == 'iret77/rc-delivery-base-795' and run.get('head_sha') == source
            and harness == os.environ['GITHUB_SHA'] == subprocess.check_output(
                ['git', 'rev-parse', 'HEAD'], text=True, timeout=30).strip()
            and not subprocess.check_output(['git', 'status', '--porcelain', '--untracked-files=no'], timeout=30),
            'Internal image requires its exact reviewed checkout')
    if harness != source:
        subprocess.run(['git', 'merge-base', '--is-ancestor', source, harness], check=True, timeout=30)
        changed = subprocess.check_output(['git', 'diff', '--no-renames', '--name-only', '-z', source, harness], timeout=30)
        require(not set(filter(None, changed.decode().split('\0'))) - set(harness_paths),
                'Internal image harness changed product inputs')
    inventory = api(f'actions/runs/{run_id}/artifacts?per_page=100')
    require(inventory['total_count'] == len(inventory['artifacts']), 'Incomplete internal image inventory')

    origins = {}

    def original(job_name, artifact_name, member, byte_limit, labels=('macrunner',)):
        producers = [job for job in jobs['jobs'] if job['name'] == job_name]
        require(len(producers) == 1, 'Ambiguous internal image producer')
        job = producers[0]
        require(job.get('labels') == list(labels) and job.get('conclusion') == 'success'
                and job.get('status') == 'completed' and job.get('run_attempt') == 1
                and job.get('run_id') == run_id and job.get('head_sha') == source,
                'Internal image producer identity differs')
        matches = [item for item in inventory['artifacts'] if item['name'] == artifact_name]
        require(len(matches) == 1, 'Missing or ambiguous internal image evidence')
        item = matches[0]
        require(re.fullmatch(r'sha256:[a-f0-9]{64}', item.get('digest', ''))
                and 0 < item['size_in_bytes'] <= byte_limit, 'Invalid internal image archive')
        verify_artifact(item, run, job, item['id'], item['digest'][7:], artifact_name)
        origins[artifact_name] = {'jobID': job['id'], 'artifactID': item['id'], 'sha256': item['digest'][7:]}
        with tempfile.TemporaryDirectory(dir=os.environ['RUNNER_TEMP']) as temporary:
            path = Path(temporary) / 'original.zip'
            download(item, path)
            require(checksum(path) == item['digest'][7:], 'Internal image archive digest differs')
            with zipfile.ZipFile(path) as archive:
                require(archive.namelist() == [member], 'Unexpected internal image evidence entries')
                return json.loads(archive_bytes(archive, member, byte_limit))

    sealed = any(job.get('name') == SEAL_JOB for job in jobs['jobs'])
    if sealed:
        from candidate_seal import SEAL_LABELS, verify_record
        seal = verify_record(original(SEAL_JOB, SEAL_ARTIFACT, SEAL_RECORD, SIGNED_MANIFEST_MAX_BYTES,
                                      labels=SEAL_LABELS), source, run_id)
        from internal_release_tests import SCHEMA as INTERNAL_TESTS
        if seal['tests']['schema'] != INTERNAL_TESTS:
            require(seal['tests']['schema'] == 'fresh-release-tests/v1' and seal['tests'].get('origin', {}).get('runID') == run_id,
                    'Fresh Release tests of this exact run required')
        manifest = verify_manifest(original('release', 'release-signed-input-' + source + '-proof', 'manifest.json',
                                            SIGNED_MANIFEST_MAX_BYTES), source, run_id)
        require(manifest['nativeEvidence']['schema'] == SEALED_TESTS and manifest['identity'] == seal['identity']
                and hashlib.sha256(json.dumps(manifest, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
                == seal['signedManifestSHA256'], 'Sealed candidate differs from its signed build record')
        identity = seal['identity']
    else:
        manifest = original('release-build', 'release-signed-input-' + source + '-proof',
                            'manifest.json', SIGNED_MANIFEST_MAX_BYTES)
        verify_manifest(manifest, source, run_id)
        require(manifest['nativeEvidence']['schema'] == 'fresh-release-tests/v1', 'Fresh Release tests required')
        builder, = [job for job in jobs['jobs'] if job['name'] == 'release-build']
        restore_steps = [step['conclusion'] for step in builder.get('steps', [])
                         if step['name'] == 'Restore the original release test compiler products']
        require(restore_steps in ([], ['skipped'], ['success'])
                and (restore_steps == ['success']) == ('compilerOrigin' in manifest['nativeEvidence']),
                'Signed compiler provenance differs from the original build steps')
        identity = manifest['identity']
    mounted = original('release', 'release-workspace-producer', 'release-workspace-producer.json', 100_000)
    app = mounted.get('app', {})
    require(mounted.get('schema') == 'nexgenvideo/release-workspace-producer/1'
            and mounted.get('sourceSHA') == source == app.get('NGVSourceCommit')
            and mounted.get('runID') == str(run_id) and mounted.get('runAttempt') == '1'
            and mounted.get('packOrigin') == 'mounted-dmg'
            and app.get('CFBundleVersion') == identity['build']
            and app.get('CFBundleShortVersionString') == identity['version']
            and mounted.get('mountedAppTreeSHA256') == app.get('treeSHA256')
            and mounted.get('mountedPackTreeSHA256') == mounted.get('packTreeSHA256')
            and all(re.fullmatch('[a-f0-9]{64}', mounted.get(key, '')) for key in
                    ('dmgSHA256', 'mountedAppTreeSHA256', 'mountedPackTreeSHA256', 'archiveSHA256',
                     'runtimeInputSHA256', 'bpySourceReceiptSHA256')), 'Mounted internal product differs')
    if sealed:
        from notarization_proof import SUMMARY_SCHEMA, validate_any
        validate_any(mounted.get('notarization'), mounted['dmgSHA256'])
        require(mounted['notarization']['schema'] == SUMMARY_SCHEMA, 'Mounted product lacks its notarization summary')
        require(mounted['dmgSHA256'] == seal['dmgSHA256']
                and mounted['notarization']['mode'] == seal['notaryMode']
                and re.fullmatch('[a-f0-9]{64}', mounted.get('diagnosticAppTreeSHA256', '')),
                'Mounted internal product differs from its sealed candidate')
    return dict(mounted, evidenceArtifacts=origins)


def extract_tar(path, build, allowed):
    with tarfile.open(path) as archive:
        members = archive.getmembers()
        require(members and len({item.name for item in members}) == len(members),
                "Payload tar has missing or duplicated entries")
        for item in members:
            name = PurePosixPath(item.name)
            require(bool(name.parts) and not name.is_absolute() and ".." not in name.parts
                    and name.parts[0] in allowed, "Payload tar escapes its declared roots")
            require(not (build / name.parts[0]).is_symlink(), "Payload tar root is a symlink")
            if item.issym() or item.islnk():
                target = posixpath.normpath(posixpath.join(str(name.parent), item.linkname)
                                           if item.issym() else item.linkname)
                link = PurePosixPath(target)
                require(not link.is_absolute() and bool(link.parts) and ".." not in link.parts
                        and link.parts[0] == name.parts[0], "Payload tar link escapes its declared root")
        def confined(item, destination):
            checked = tarfile.data_filter(item, destination)
            root = PurePosixPath(checked.name).parts[0]
            require((build / checked.name).resolve().is_relative_to((build / root).resolve()),
                    "Payload tar resolves outside its declared root")
            return checked
        archive.extractall(build, filter=confined)


def require_saved_notary(producer, jobs, inventory, root, *, retained=None):
    if producer["id"] == int(os.environ["GITHUB_RUN_ID"]):
        return
    selected = notary_state_entry(inventory, producer["head_sha"])
    for job in jobs:
        if job.get("name") == "release":
            require_notary_checkpoint(inventory, producer["head_sha"], job)
    if selected is None:
        return
    name = selected["name"]
    packaging = [job for job in jobs if job.get("name") == "release"]
    require(len(packaging) == 1 and packaging[0].get("head_sha") == producer["head_sha"]
            and packaging[0].get("labels") == ["macrunner"], "Original notary job differs")
    artifact = api(f"actions/artifacts/{selected['id']}")
    digest = artifact.get("digest", "")
    require(re.fullmatch(r"sha256:[a-f0-9]{64}", digest) and artifact["size_in_bytes"] < 4 * 1024**2,
            "Invalid original notary state")
    verify_artifact(artifact, producer, packaging[0], artifact["id"], digest[7:], name)
    with tempfile.TemporaryDirectory(dir=root.parent) as directory:
        path = Path(directory) / "state.zip"
        download(artifact, path)
        require(checksum(path) == digest[7:], "Original notary state changed")
        with zipfile.ZipFile(path) as archive:
            journals = [name for name in archive.namelist() if re.fullmatch(r"[a-f0-9]{64}\.json", name)]
            require_notary_payload_coverage(inventory, producer["head_sha"], producer, packaging[0],
                {name[:-5]: json.loads(archive_bytes(archive, name)) for name in journals},
                lambda item, name: read_notary_intent(item, name, producer, packaging[0], root))
            if not journals:
                from compiled_app_release import original_empty_notary
                if not original_empty_notary(path.read_bytes(), producer["head_sha"], producer["head_sha"], producer["id"]):
                    require_notary_checkpoint(inventory, producer["head_sha"], packaging[0], payload_count=0)
                return
            notary_root = os.environ.get("RELEASE_NOTARY_BINDING", "")
            require(notary_root, "Original build has Apple submissions; use notary_progress_run_id")
            notary_root = Path(notary_root)
            binding = json.loads((notary_root / "notary-binding.json").read_text())
            context = binding.get("context", {})
            require(binding.get("schema") == ("release-notary-binding/v2" if retained is not None else "release-notary-binding/v1")
                    and context.get("sourceSHA") == producer["head_sha"]
                    and context.get("buildRunID") == producer["id"]
                    and context.get("runID") == binding.get("producer", {}).get("id")
                    and checksum(notary_root / "state.zip") == binding["stateArtifact"]["digest"][7:],
                    "Saved notary continuation belongs to another build")
            with zipfile.ZipFile(notary_root / "state.zip") as saved:
                for name in journals:
                    require(json.loads(archive_bytes(archive, name)) == json.loads(archive_bytes(saved, name)),
                            "Saved continuation lost an original Apple submission")


def signed_builders(jobs, source):
    builders = [job for job in jobs if job.get("name") == "release-build" and job.get("conclusion") != "skipped"]
    if builders:
        require(len(builders) == 1 and builders[0].get("conclusion") == "success"
                and builders[0].get("head_sha") == source and builders[0].get("labels") == ["macrunner"],
                "Original signed build did not pass")
        return builders
    signers = [job for job in jobs if job.get("name") == "release" and job.get("conclusion") != "skipped"]
    require(len(signers) == 1 and signers[0].get("head_sha") == source and signers[0].get("labels") == ["macrunner"]
            and signers[0].get("status") == "completed" and signers[0].get("run_attempt") == 1,
            "Original signed build did not pass")
    steps = {step.get("name"): step.get("conclusion") for step in signers[0].get("steps", [])}
    require(all(steps.get(name) == "success" for name in SIGNING_STEPS), "Original signed build did not pass")
    return signers


def adopt(root):
    require(os.environ.get("GITHUB_REPOSITORY") == REPOSITORY and os.environ.get("GITHUB_JOB") == "release",
            "Only the signing release job may adopt its own signed build")
    source, run_id = os.environ["GITHUB_SHA"], int(os.environ["GITHUB_RUN_ID"])
    manifest = verify_manifest(json.loads((root / "manifest.json").read_bytes()), source, run_id)
    require(manifest["nativeEvidence"]["schema"] == SEALED_TESTS, "Adoption requires a separately sealed candidate")
    build = Path(".build")
    require(tree_digest(build / "NexGenVideo.app") == manifest["appTreeSHA256"]
            and identity(build) == manifest["identity"], "Adopted signed App differs from its record")
    for name in FILES:
        require(checksum(root / name) == manifest["files"][name]["sha256"], "Recorded signed input changed: " + name)
    require(manifest["identity"]["version"] == os.environ["REL_VERSION"]
            and manifest["identity"]["build"] == os.environ["BUILD_NUMBER"]
            and manifest["identity"]["catalogURL"] == os.environ["PLUGIN_CATALOG_URL"]
            and manifest["notaryMode"] == os.environ["NGV_NOTARY_MODE"], "Adopted App identity differs")
    run("codesign", "--verify", "--strict", str(build / "NexGenVideo.app"))
    shutil.copyfile(root / "NexGenVideo.zip", build / "NexGenVideo.zip")
    with Path(os.environ["GITHUB_ENV"]).open("a") as output:
        output.write("NGV_SIGNED_APP_ARCHIVE_SHA256=" + manifest["files"]["NexGenVideo.zip"]["sha256"] + "\n")
    state = Path(os.environ["NOTARY_STATE_DIR"])
    state.mkdir(parents=True, exist_ok=True)
    write(state / "context.json", {"schema": "release-notary-context/v1", "repository": REPOSITORY,
          "sourceSHA": source, "buildRunID": run_id, "runID": run_id})


def prepare(run_id, root):
    retained = packaging_binding()
    source = retained["productSourceSHA"] if retained is not None else os.environ["GITHUB_SHA"]
    if retained is not None:
        require(run_id == retained["originalSignedBuildRunID"], "Retained packaging selected another signed build")
    require(run_id > 0 and os.environ["GITHUB_REPOSITORY"] == REPOSITORY, "Invalid signed input producer")
    producer = api(f"actions/runs/{run_id}")
    require(producer.get("head_sha") == source
            and producer.get("repository", {}).get("full_name") == REPOSITORY
            and producer.get("path") == ".github/workflows/release.yml"
            and producer.get("event") == "workflow_dispatch" and producer.get("run_attempt") == 1
            and producer.get("actor", {}).get("login") == "iret77"
            and (producer.get("status") == "completed" or
                 run_id == int(os.environ["GITHUB_RUN_ID"]) and producer.get("status") == "in_progress"),
            "Signed input producer differs")
    jobs = api(f"actions/runs/{run_id}/attempts/1/jobs?per_page=100")
    require(jobs.get("total_count") == len(jobs.get("jobs", [])), "Incomplete signed build job inventory")
    builders = signed_builders(jobs["jobs"], source)
    artifacts = api(f"actions/runs/{run_id}/artifacts?per_page=100")
    require(artifacts.get("total_count") == len(artifacts.get("artifacts", [])), "Incomplete signed artifact inventory")
    require_saved_notary(producer, jobs["jobs"], artifacts["artifacts"], root, retained=retained)
    prefix = "release-signed-input-" + source
    selected = {}
    for name in (prefix, prefix + "-proof"):
        values = [item for item in artifacts["artifacts"] if item.get("name") == name]
        require(len(values) == 1, "Signed input artifact is missing or duplicated")
        item = api(f"actions/artifacts/{values[0]['id']}")
        require(isinstance(item.get("digest"), str) and item["digest"].startswith("sha256:"),
                "Signed artifact has no immutable digest")
        verify_artifact(item, producer, builders[0], item["id"], item["digest"][7:], name)
        selected[name] = item
    root.mkdir(parents=True, exist_ok=False)
    proof = selected[prefix + "-proof"]
    require(proof["size_in_bytes"] < SIGNED_MANIFEST_MAX_BYTES, "Signed input proof is oversized")
    download(proof, root / "proof.zip")
    require(checksum(root / "proof.zip") == proof["digest"][7:], "Signed proof archive changed")
    with zipfile.ZipFile(root / "proof.zip") as archive:
        require(archive.namelist() == ["manifest.json"], "Unexpected signed proof entries")
        manifest = verify_manifest(json.loads(signed_manifest_bytes(archive)), source, run_id)
    require((manifest["nativeEvidence"].get("schema") == SEALED_TESTS) == (builders[0]["name"] == "release"),
            "Signed build producer and its test evidence location differ")
    binding = {"schema": "release-signed-binding/v1", "sourceSHA": source,
               "producer": producer, "builder": builders[0], "artifact": selected[prefix], "manifest": manifest}
    if retained is not None:
        binding.update(schema="release-signed-binding/v2", producerSourceSHA=os.environ["GITHUB_SHA"],
                       executionRunID=int(os.environ["GITHUB_RUN_ID"]),
                       packagingInputSHA256=os.environ["RETAINED_PACKAGING_INPUT_SHA256"])
    write(root / "binding.json", binding)


def restore(root):
    binding = json.loads((root / "binding.json").read_text())
    retained = packaging_binding()
    source = retained["productSourceSHA"] if retained is not None else os.environ["GITHUB_SHA"]
    require(binding.get("schema") == ("release-signed-binding/v2" if retained is not None else "release-signed-binding/v1")
            and binding.get("sourceSHA") == source, "Signed input binding differs")
    if retained is not None:
        require(binding.get("producerSourceSHA") == os.environ["GITHUB_SHA"]
                and binding.get("executionRunID") == int(os.environ["GITHUB_RUN_ID"])
                and binding.get("packagingInputSHA256") == os.environ["RETAINED_PACKAGING_INPUT_SHA256"]
                and binding.get("producer", {}).get("id") == retained["originalSignedBuildRunID"],
                "Retained signed binding belongs to another execution")
    artifact = binding["artifact"]
    require(artifact["size_in_bytes"] < 8 * 1024**3, "Signed input archive exceeds its bound")
    download(artifact, root / "payload.zip")
    require(checksum(root / "payload.zip") == artifact["digest"][7:], "Signed input archive changed")
    manifest = verify_manifest(binding["manifest"], source, binding["producer"]["id"])
    payload = root / "payload"
    payload.mkdir()
    with zipfile.ZipFile(root / "payload.zip") as archive:
        require(len(archive.namelist()) == len(FILES) + 1
                and set(archive.namelist()) == set(FILES) | {"manifest.json"}, "Unexpected signed payload files")
        require(json.loads(signed_manifest_bytes(archive)) == manifest, "Signed manifests differ")
        for name in FILES:
            entry = archive.getinfo(name)
            expected = manifest["files"][name]
            require(entry.file_size == expected["bytes"], "Signed payload size differs")
            with archive.open(entry) as source, (payload / name).open("xb") as destination:
                shutil.copyfileobj(source, destination)
            require(checksum(payload / name) == expected["sha256"], "Signed payload bytes differ")
    validate_app_zip(payload / "NexGenVideo.zip")
    build = Path(".build")
    build.mkdir(exist_ok=True)
    run("/usr/bin/ditto", "-x", "-k", str(payload / "NexGenVideo.zip"), str(build))
    for name in ("symbols.tar.gz", "plugins.tar.gz"):
        allowed = {"plugins"} if name == "plugins.tar.gz" else {
            "NexGenVideo.dSYM", "NexGenVideoDiagnostics.dSYM", "NexGenEngine.dSYM", "MusicvideoPlugin.dSYM"}
        extract_tar(payload / name, build, allowed)
    require(tree_digest(build / "NexGenVideo.app") == manifest["appTreeSHA256"]
            and identity(build) == manifest["identity"], "Restored signed App differs")
    if 'componentAssembly' in manifest:
        from compiled_app_release import verify_component_materialization
        verify_component_materialization(manifest['componentAssembly'], build / 'NexGenVideo.app', build / 'NexGenEngine.dSYM')
    require(manifest["identity"]["version"] == os.environ["REL_VERSION"], "Requested release version differs")
    require(manifest["identity"]["catalogURL"] == os.environ["PLUGIN_CATALOG_URL"],
            "Restored App belongs to another plugin channel")
    from retained_packaging import compiled_signed_product, cohort_signed_product
    from compiled_component_reuse import qualified, reuse_native
    if qualified(retained):
        reuse_native(root, build / 'NexGenVideo.app', manifest, retained)
    elif retained is not None and compiled_signed_product(retained):
        from compiled_app_release import reuse_current_signature
        reuse_current_signature(root, build / 'NexGenVideo.app', manifest, retained)
    else:
        run("codesign", "--verify", "--strict", str(build / "NexGenVideo.app"))
    shutil.copyfile(payload / "NexGenVideo.zip", build / "NexGenVideo.zip")
    (build / "bpy-source").mkdir(exist_ok=True)
    shutil.copyfile(payload / "bpy-source-receipt.json", build / "bpy-source/bpy-source-receipt.json")
    with Path(os.environ["GITHUB_ENV"]).open("a") as output:
        output.write("BUILD_NUMBER=" + manifest["identity"]["build"] + "\n")
        output.write("NGV_SIGNED_APP_ARCHIVE_SHA256=" + manifest["files"]["NexGenVideo.zip"]["sha256"] + "\n")
        if manifest["nativeEvidence"].get("schema") in ("release-native-compiled-app/v1", "release-native-compiled-app/v2", "release-native-compiled-app/v3", "release-native-compiled-app/v4", "release-native-compiled-app/v5", "release-native-compiled-app/v6"):
            output.write("NGV_COMPILED_APP_RELEASE=true\n")
        if retained is not None and (compiled_signed_product(retained) or qualified(retained)):
            output.write('NGV_CURRENT_COMPILED_SOURCE_REUSE=true\n')
        if qualified(retained):
            output.write('NGV_COMPONENT_NOTARY_CONTINUATION=true\n')
        if retained is not None and cohort_signed_product(retained) and retained['previousNotary'].get('cohortPackChecks'):
            output.write('NGV_COHORT_PACK_CHECKS_REUSED=true\n')
        output.write("NGV_NOTARY_MODE=" + manifest.get("notaryMode", "app-and-dmg") + "\n")
    write(root / "restored.json", {"sourceSHA": binding["sourceSHA"], "producerRun": binding["producer"]["id"],
          "appTreeSHA256": manifest["appTreeSHA256"], "identity": manifest["identity"]})
    if os.environ.get("NOTARY_STATE_DIR"):
        state = Path(os.environ["NOTARY_STATE_DIR"])
        state.mkdir(parents=True, exist_ok=True)
        context = {"schema": "release-notary-context/v1", "repository": REPOSITORY,
                   "sourceSHA": binding["sourceSHA"], "buildRunID": binding["producer"]["id"],
                   "runID": int(os.environ["GITHUB_RUN_ID"])}
        if retained is not None:
            context.update(schema="release-notary-context/v2", producerSourceSHA=os.environ["GITHUB_SHA"])
        write(state / "context.json", context)


def create_dmg(root):
    root.mkdir(parents=True, exist_ok=False)
    build = Path(".build")
    shutil.copyfile(build / "NexGenVideo.dmg", root / "NexGenVideo.dmg")
    run("tar", "-czf", str(root / "plugins.tar.gz"), "-C", str(build), "plugins")
    context = json.loads(Path(os.environ["NOTARY_STATE_DIR"]).joinpath("context.json").read_text())
    retained = packaging_binding()
    source = retained["productSourceSHA"] if retained is not None else os.environ["GITHUB_SHA"]
    require(context["sourceSHA"] == source
            and context.get("schema") == ("release-notary-context/v2" if retained is not None else "release-notary-context/v1"),
            "Notary context belongs to another source")
    if retained is not None:
        require(context.get("producerSourceSHA") == os.environ["GITHUB_SHA"]
                and context.get("runID") == int(os.environ["GITHUB_RUN_ID"])
                and context.get("buildRunID") == retained["originalSignedBuildRunID"], "DMG context belongs to another packaging execution")
    checkpoint = {"schema": "release-dmg-checkpoint/v2" if retained is not None else "release-dmg-checkpoint/v1", "context": context,
          "appTreeSHA256": tree_digest(build / "NexGenVideo.app"), "files": {
              name: {"bytes": (root / name).stat().st_size, "sha256": checksum(root / name)}
              for name in ("NexGenVideo.dmg", "plugins.tar.gz")}}
    if retained is not None:
        from release_acceptance_identity import tree_sha256
        checkpoint['appRuntimeTreeSHA256'] = tree_sha256(build / 'NexGenVideo.app')
    write(root / 'dmg-checkpoint.json', checkpoint)
    if retained is not None:
        with Path(os.environ["GITHUB_ENV"]).open("a") as output:
            output.write("RETAINED_PACKAGING_DMG_CHECKPOINT=" + str((root / "dmg-checkpoint.json").resolve()) + "\n")


def prepare_notary(run_id, root):
    retained = packaging_binding()
    source = retained["productSourceSHA"] if retained is not None else os.environ["GITHUB_SHA"]
    producer_source = source
    if retained is not None:
        require(run_id == retained["mode"]["priorNotaryRunID"], "Retained packaging selected another notary producer")
        producer_source = retained["previousNotary"]["producer"]["head_sha"]
    producer = api(f"actions/runs/{run_id}")
    require(producer.get("repository", {}).get("full_name") == REPOSITORY
            and producer.get("head_sha") == producer_source and producer.get("actor", {}).get("login") == "iret77"
            and producer.get("path") == ".github/workflows/release.yml"
            and producer.get("event") == "workflow_dispatch" and producer.get("run_attempt") == 1
            and producer.get("status") == "completed" and producer.get("conclusion") in ("failure", "cancelled"),
            "Notary continuation requires a completed failed same-source release")
    jobs = api(f"actions/runs/{run_id}/attempts/1/jobs?per_page=100")
    require(jobs.get("total_count") == len(jobs.get("jobs", [])), "Incomplete notarization job inventory")
    matches = [job for job in jobs["jobs"] if job.get("name") == "release"]
    require(len(matches) == 1 and matches[0].get("labels") == ["macrunner"]
            and matches[0].get("head_sha") == producer_source and matches[0].get("run_id") == run_id
            and matches[0].get("run_attempt") == 1
            and matches[0].get("status") == "completed", "Original notarization job differs")
    job = matches[0]
    inventory = api(f"actions/runs/{run_id}/artifacts?per_page=100")
    require(inventory.get("total_count") == len(inventory.get("artifacts", [])), "Incomplete notary artifacts")
    require_notary_checkpoint(inventory["artifacts"], source, job)
    selected = {}
    for name in (*notary_state_names(source), "release-dmg-input-" + source):
        values = [item for item in inventory["artifacts"] if item.get("name") == name]
        require(len(values) <= 1, "Notary artifact is ambiguous")
        if not values:
            continue
        item = api(f"actions/artifacts/{values[0]['id']}")
        require(isinstance(item.get("digest"), str) and item["digest"].startswith("sha256:"),
                "Notary artifact has no digest")
        verify_artifact(item, producer, job, item["id"], item["digest"][7:], name)
        selected[name] = item
    state = notary_state_entry(list(selected.values()), source)
    require(state and state["size_in_bytes"] < 4 * 1024**2, "Notary state is missing or oversized")
    if selected.get("release-dmg-input-" + source):
        for name in ("Record DMG before notarization", "Retain DMG before notarization"):
            steps = [step for step in job.get("steps", []) if step.get("name") == name]
            require(len(steps) == 1 and steps[0].get("conclusion") == "success",
                    "Original DMG stage did not pass: " + name)
        steps = {step.get("name"): step.get("conclusion") for step in job.get("steps", [])}
        require(steps.get("Build and sign DMG") == "success"
                or steps.get("Build and sign DMG") == "skipped"
                and steps.get("Restore saved notarization and DMG") == "success",
                "Original DMG was neither built nor restored successfully")
    root.mkdir(parents=True, exist_ok=False)
    download(state, root / "state.zip")
    require(checksum(root / "state.zip") == state["digest"][7:], "Notary state changed")
    with zipfile.ZipFile(root / "state.zip") as archive:
        require(len(set(archive.namelist())) == len(archive.namelist()), "Duplicate notary entries")
        context = json.loads(archive_bytes(archive, "context.json"))
        require(context.get("schema") in ({"release-notary-context/v1", "release-notary-context/v2"} if retained is not None else {"release-notary-context/v1"})
                and context.get("repository") == REPOSITORY and context.get("sourceSHA") == source
                and context.get("runID") == run_id and type(context.get("buildRunID")) is int
                and context["buildRunID"] > 0, "Notary context differs")
        if retained is not None:
            require(context == retained["previousNotary"]["context"], "Retained notary context changed")
            require(context["schema"] == "release-notary-context/v1" and producer_source == source
                    or context["schema"] == "release-notary-context/v2" and context.get("producerSourceSHA") == producer_source,
                    "Retained notary source meaning differs")
        journals = {}
        for name in archive.namelist():
            if name == "context.json":
                continue
            require(re.fullmatch(r"[a-f0-9]{64}\.json", name), "Unexpected notary state entry")
            value = json.loads(archive_bytes(archive, name))
            require(value.get("schema") == "release-notary/v1" and value.get("sourceSHA") == source
                    and value.get("sha256") == name[:-5]
                    and isinstance(value.get("submissionID"), str)
                    and re.fullmatch(r"[a-fA-F0-9]{8}(?:-[a-fA-F0-9]{4}){3}-[a-fA-F0-9]{12}", value["submissionID"]),
                    "Notary submission binding differs")
            journals[name[:-5]] = value
        payload_count = sum(name != "context.json" for name in archive.namelist())
        if payload_count == 0:
            from compiled_app_release import original_empty_notary
            if not original_empty_notary((root / "state.zip").read_bytes(), source, producer_source, run_id):
                require_notary_checkpoint(inventory["artifacts"], source, job, payload_count=0)
    require_notary_payload_coverage(inventory["artifacts"], source, producer, job, journals,
        lambda item, name: read_notary_intent(item, name, producer, job, root))
    binding = {"schema": "release-notary-binding/v1", "context": context,
               "producer": producer, "job": job, "stateArtifact": state,
               "dmgArtifact": selected.get("release-dmg-input-" + source)}
    if retained is not None:
        binding.update(schema="release-notary-binding/v2", producerSourceSHA=os.environ["GITHUB_SHA"],
                       executionRunID=int(os.environ["GITHUB_RUN_ID"]),
                       packagingInputSHA256=os.environ["RETAINED_PACKAGING_INPUT_SHA256"])
    write(root / "notary-binding.json", binding)
    with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
        output.write("build_run_id=" + str(context["buildRunID"]) + "\n")


def restore_notary(root):
    binding = json.loads((root / "notary-binding.json").read_text())
    context = binding["context"]
    retained = packaging_binding()
    source = retained["productSourceSHA"] if retained is not None else os.environ["GITHUB_SHA"]
    require(binding.get("schema") == ("release-notary-binding/v2" if retained is not None else "release-notary-binding/v1")
            and context.get("sourceSHA") == source, "Notary binding belongs to another source")
    if retained is not None:
        require(binding.get("producerSourceSHA") == os.environ["GITHUB_SHA"]
                and binding.get("executionRunID") == int(os.environ["GITHUB_RUN_ID"])
                and binding.get("packagingInputSHA256") == os.environ["RETAINED_PACKAGING_INPUT_SHA256"]
                and context == retained["previousNotary"]["context"], "Retained notary binding belongs to another execution")
    require(checksum(root / "state.zip") == binding["stateArtifact"]["digest"][7:], "Saved notary state changed")
    state = Path(os.environ["NOTARY_STATE_DIR"])
    current = json.loads((state / "context.json").read_text())
    require(current["buildRunID"] == context["buildRunID"], "Notary state belongs to another signed build")
    with zipfile.ZipFile(root / "state.zip") as archive:
        for name in archive.namelist():
            if name != "context.json":
                require(re.fullmatch(r"[a-f0-9]{64}\.json", name), "Invalid notary state filename")
                (state / name).write_bytes(archive_bytes(archive, name))
    artifact = binding.get("dmgArtifact")
    if artifact:
        require(artifact["size_in_bytes"] < 8 * 1024**3, "DMG continuation is oversized")
        download(artifact, root / "dmg.zip")
        require(checksum(root / "dmg.zip") == artifact["digest"][7:], "DMG continuation changed")
        payload = root / "dmg"
        payload.mkdir()
        with zipfile.ZipFile(root / "dmg.zip") as archive:
            require(len(archive.namelist()) == 3
                    and set(archive.namelist()) == {"NexGenVideo.dmg", "plugins.tar.gz", "dmg-checkpoint.json"},
                    "Unexpected DMG checkpoint files")
            manifest = json.loads(archive_bytes(archive, "dmg-checkpoint.json"))
            expected_schema = "release-dmg-checkpoint/v2" if context["schema"] == "release-notary-context/v2" else "release-dmg-checkpoint/v1"
            require(manifest.get("schema") == expected_schema
                    and manifest.get("context") == context, "DMG checkpoint context differs")
            for name in ("NexGenVideo.dmg", "plugins.tar.gz"):
                expected = manifest["files"][name]
                require(archive.getinfo(name).file_size == expected["bytes"], "DMG checkpoint size differs")
                with archive.open(name) as source, (payload / name).open("xb") as target:
                    shutil.copyfileobj(source, target)
                require(checksum(payload / name) == expected["sha256"], "DMG checkpoint bytes differ")
        build = Path(".build")
        shutil.copyfile(payload / "NexGenVideo.dmg", build / "NexGenVideo.dmg")
        extract_tar(payload / "plugins.tar.gz", build, {"plugins"})
        with tempfile.TemporaryDirectory(dir=root) as mount:
            run("hdiutil", "attach", str(build / "NexGenVideo.dmg"), "-nobrowse", "-readonly", "-mountpoint", mount)
            try:
                app = Path(mount) / "NexGenVideo.app"
                require(tree_digest(app) == manifest["appTreeSHA256"], "Checkpoint DMG App differs")
                run("ditto", str(app), str(build / "NexGenVideo.app"))
            finally:
                run("hdiutil", "detach", mount)
        require(tree_digest(build / "NexGenVideo.app") == manifest["appTreeSHA256"], "Restored notarized App differs")
        if retained is not None:
            with Path(os.environ["GITHUB_ENV"]).open("a") as output:
                output.write("RETAINED_PACKAGING_DMG_CHECKPOINT=" + str((payload / "dmg-checkpoint.json").resolve()) + "\n")
    with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
        output.write("dmg_present=" + str(bool(artifact)).lower() + "\n")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("operation", choices=("create", "adopt", "prepare", "restore", "create-dmg",
                                             "prepare-notary", "restore-notary", "native-test-products", "confirm-native-test-products"))
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--run-id", type=int)
    parser.add_argument("--scratch-path", type=Path)
    parser.add_argument("--cache-path")
    parser.add_argument("--phase", choices=('plan', 'compiler', 'runtime', 'available'))
    parser.add_argument("--artifact-id")
    parser.add_argument("--artifact-digest")
    args = parser.parse_args()
    if args.operation not in ('native-test-products', 'confirm-native-test-products') and any(
            (args.scratch_path, args.cache_path, args.phase, args.artifact_id, args.artifact_digest)):
        parser.error('Native test checkpoint inputs cannot be ignored by another operation')
    if args.operation == 'native-test-products':
        require(args.scratch_path is not None and args.cache_path and args.phase, 'Exact native product selection required')
        native_test_products(args.root, args.scratch_path, args.cache_path, args.phase)
    elif args.operation == 'confirm-native-test-products':
        confirm_native_test_products(args.root, args.artifact_id, args.artifact_digest)
    elif args.operation == "create":
        create(args.root)
    elif args.operation == "adopt":
        adopt(args.root)
    elif args.operation == "prepare":
        prepare(args.run_id, args.root)
    elif args.operation == "restore":
        restore(args.root)
    elif args.operation == "create-dmg":
        create_dmg(args.root)
    elif args.operation == "prepare-notary":
        prepare_notary(args.run_id, args.root)
    else:
        restore_notary(args.root)
