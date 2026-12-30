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

from release_attempts import job_history, release_job
from retained_app_test_products import api, archive_bytes, checksum, download, on_mac_runner, require, verify_artifact, write


REPOSITORY = "iret77/nexgenvideo"
FILES = ("NexGenVideo.zip", "symbols.tar.gz", "plugins.tar.gz", "bpy-source-receipt.json")
NATIVE_TIMEOUT = 900
SIGNED_MANIFEST_MAX_BYTES = 16 * 1024**2
SEALED_TESTS = "sealed-release-tests/v1"
CONTINUATION_INPUTS = ("signed_build_run_id", "notary_progress_run_id")
NOTARY_MODES = ("dmg-only", "app-and-dmg")
SEAL_JOB, SEAL_ARTIFACT, SEAL_RECORD = "candidate-seal", "release-candidate-seal", "release-candidate-seal.json"
RESTORE_STEP = "Restore exact signed build"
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
            and intent.get("runID") == str(producer["id"]) and intent.get("attempt") == str(job["run_attempt"])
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
            and os.environ.get('GITHUB_JOB') == 'release-tests' and sys.platform == 'darwin', 'Native test products require the owned release job')
    temporary = Path(os.environ['RUNNER_TEMP']).resolve()
    require(root.resolve().is_relative_to(temporary) and scratch.resolve().is_relative_to(temporary),
            'Native checkpoint paths must remain in the owned job')
    attempt = os.environ['GITHUB_RUN_ATTEMPT']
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
                and plan.get('runID') == os.environ['GITHUB_RUN_ID'] and plan.get('attempt') == attempt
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
                'runID': os.environ['GITHUB_RUN_ID'], 'attempt': attempt, 'binaryRoot': str(binary),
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
              'sourceSHA': source, 'runID': os.environ['GITHUB_RUN_ID'], 'attempt': attempt,
              'phase': phase, 'bytes': archive.stat().st_size, 'sha256': checksum(archive),
              'manifestSHA256': checksum(root / (phase + '-manifest.json'))})


def confirm_native_test_products(root, artifact_id, artifact_digest):
    require(os.environ.get('GITHUB_REPOSITORY') == REPOSITORY and os.environ.get('GITHUB_JOB') == 'release-tests'
            and sys.platform == 'darwin', 'Owned native release checkpoint required')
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
            and artifact['name'] == 'release-test-compiler-products-' + os.environ['GITHUB_RUN_ID'] + '-a' + os.environ['GITHUB_RUN_ATTEMPT']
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
    inputs = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_bytes())["inputs"]
    require(os.environ.get("GITHUB_JOB") == "release" and not any(inputs.get(name) for name in CONTINUATION_INPUTS)
            and os.environ.get("NGV_NOTARY_MODE") in NOTARY_MODES,
            "Separately sealed Release tests require a freshly built candidate")
    evidence = {"schema": SEALED_TESTS, "sourceSHA": os.environ["GITHUB_SHA"], "runID": int(os.environ["GITHUB_RUN_ID"])}
    info = identity(build)
    require(info["version"] == os.environ["REL_VERSION"]
            and info["sourceSHA"] == os.environ["GITHUB_SHA"], "Signed App version or source differs")
    manifest = {"schema": "release-signed-input/v1", "repository": REPOSITORY,
                "sourceSHA": os.environ["GITHUB_SHA"], "runID": int(os.environ["GITHUB_RUN_ID"]),
                "attempt": int(os.environ["GITHUB_RUN_ATTEMPT"]), "identity": info,
                "appTreeSHA256": tree_digest(build / "NexGenVideo.app"),
                "nativeEvidence": evidence, "notaryMode": os.environ["NGV_NOTARY_MODE"], "files": {
                    name: {"bytes": (root / name).stat().st_size, "sha256": checksum(root / name)}
                    for name in FILES}}
    validate_app_zip(root / "NexGenVideo.zip")
    write_signed_manifest(root / "manifest.json", manifest)


def verify_manifest(manifest, source, run_id, attempt):
    require(manifest.get("schema") == "release-signed-input/v1"
            and manifest.get("repository") == REPOSITORY and manifest.get("sourceSHA") == source
            and manifest.get("runID") == run_id and manifest.get("attempt") == attempt,
            "Signed input belongs to another source or execution")
    info = manifest.get("identity", {})
    require(isinstance(info.get("version"), str) and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", info["version"])
            and isinstance(info.get("build"), str) and re.fullmatch(r"[1-9][0-9]*", info["build"])
            and info.get("sourceSHA") == source
            and isinstance(info.get("catalogURL"), str) and info["catalogURL"].startswith("https://")
            and isinstance(manifest.get("appTreeSHA256"), str)
            and re.fullmatch(r"[a-f0-9]{64}", manifest["appTreeSHA256"]), "Invalid signed App identity")
    require(manifest.get("nativeEvidence") == {"schema": SEALED_TESTS, "sourceSHA": source, "runID": run_id}
            and manifest.get("notaryMode") in NOTARY_MODES, "Signed input lacks its separately sealed Release tests")
    require(set(manifest.get("files", {})) == set(FILES), "Signed input file inventory differs")
    for value in manifest["files"].values():
        require(type(value.get("bytes")) is int and 0 < value["bytes"] < 12 * 1024**3
                and isinstance(value.get("sha256"), str) and
                re.fullmatch(r"[a-f0-9]{64}", value["sha256"]), "Invalid signed input digest")
    return manifest


def internal_image_evidence(run, jobs, source, *, harness_paths=None):
    run_id = run['id']
    harness = source if harness_paths is None else os.environ['GITHUB_SHA']
    require(type(run.get('run_attempt')) is int and run['run_attempt'] >= 1 and run.get('actor', {}).get('login') == 'iret77'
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
    if run['run_attempt'] > 1:
        jobs = {'jobs': job_history(api, run)[-1]}
    origins = {}

    def inventory(producer_id):
        listed = api(f'actions/runs/{producer_id}/artifacts?per_page=100')
        require(listed['total_count'] == len(listed['artifacts']), 'Incomplete internal image inventory')
        return listed['artifacts']

    artifacts = inventory(run_id)

    def producer_job(name):
        producers = [job for job in jobs['jobs'] if job['name'] == name]
        require(len(producers) == 1, 'Ambiguous internal image producer')
        return producers[0]

    def original(job_name, artifact_name, member, byte_limit, labels=('macrunner',)):
        job = producer_job(job_name)
        require((on_mac_runner(job) if labels == ('macrunner',) else job.get('labels') == list(labels)) and job.get('conclusion') == 'success'
                and job.get('status') == 'completed' and 1 <= job.get('run_attempt', 0) <= run['run_attempt']
                and job.get('run_id') == run_id and job.get('head_sha') == source,
                'Internal image producer identity differs')
        return evidence(run, job, artifacts, artifact_name, member, byte_limit)

    def evidence(producer, job, available, artifact_name, member, byte_limit):
        matches = [item for item in available if item['name'] == artifact_name]
        require(len(matches) == 1, 'Missing or ambiguous internal image evidence')
        item = matches[0]
        require(re.fullmatch(r'sha256:[a-f0-9]{64}', item.get('digest', ''))
                and 0 < item['size_in_bytes'] <= byte_limit, 'Invalid internal image archive')
        verify_artifact(item, producer, job, item['id'], item['digest'][7:], artifact_name)
        origins[artifact_name] = {'runID': producer['id'], 'jobID': job['id'], 'artifactID': item['id'],
                                  'sha256': item['digest'][7:]}
        with tempfile.TemporaryDirectory(dir=os.environ['RUNNER_TEMP']) as temporary:
            path = Path(temporary) / 'original.zip'
            download(item, path)
            require(checksum(path) == item['digest'][7:], 'Internal image archive digest differs')
            with zipfile.ZipFile(path) as archive:
                require(archive.namelist() == [member], 'Unexpected internal image evidence entries')
                return json.loads(archive_bytes(archive, member, byte_limit))

    from candidate_seal import SEAL_LABELS, TEST_STEP, job_named, release_run, verify_record
    seal = verify_record(original(SEAL_JOB, SEAL_ARTIFACT, SEAL_RECORD, SIGNED_MANIFEST_MAX_BYTES,
                                  labels=SEAL_LABELS), source, run_id, producer_job(SEAL_JOB)['run_attempt'])
    from internal_release_tests import SCHEMA as INTERNAL_TESTS, binding_gate
    signed_run_id, tests = seal['signedManifestRunID'], seal['tests']
    require(type(signed_run_id) is int and signed_run_id > 0, 'Sealed candidate names no signed build run')
    if tests['schema'] == INTERNAL_TESTS:
        require(tests['runID'] == signed_run_id, 'Retained tests are bound to another signed build run')
    else:
        require(tests['schema'] == 'fresh-release-tests/v1' and tests.get('origin', {}).get('runID') == signed_run_id,
                'Fresh Release tests of the exact signed build run required')
    mounted = original('release', 'release-workspace-producer', 'release-workspace-producer.json', 100_000)
    packaged = {step.get('name'): step.get('conclusion') for job in jobs['jobs'] if job['name'] == 'release'
                for step in job.get('steps', [])}
    signed_here = [packaged.get(name) == 'success' for name in SIGNING_STEPS]
    restored = packaged.get(RESTORE_STEP) == 'success'
    require(all(signed_here) and not restored if signed_run_id == run_id else restored and not any(signed_here),
            'Sealed build run contradicts what the image run signed or restored')
    proof = 'release-signed-input-' + source + '-proof', 'manifest.json', SIGNED_MANIFEST_MAX_BYTES
    if signed_run_id == run_id:
        manifest, builder = original('release', *proof), producer_job('release')
    else:
        signed_run, signed_jobs = release_run(signed_run_id, source)
        require(signed_run.get('actor', {}).get('login') == 'iret77' and signed_run.get('status') == 'completed'
                and signed_run.get('head_branch') == run['head_branch'], 'Continued image has a foreign signed build run')
        if tests['schema'] == INTERNAL_TESTS:
            require(binding_gate(signed_jobs, signed_run_id, source)['id'] == tests['binding']['jobID'],
                    'Sealed test binding differs from the signed build run')
        else:
            tester = job_named(signed_jobs, 'release-tests', signed_run_id, source, ('macrunner',))
            require(tester['id'] == tests['origin']['jobID']
                    and {step.get('name'): step.get('conclusion') for step in tester.get('steps', [])}.get(TEST_STEP) == 'success',
                    'Sealed Release tests differ from the signed build run')
        builder = signed_builder(job_history(api, signed_run), source, signed_run_id)
        manifest = evidence(signed_run, builder, inventory(signed_run_id), *proof)
    manifest = verify_manifest(manifest, source, signed_run_id, builder['run_attempt'])
    require(manifest['identity'] == seal['identity']
            and hashlib.sha256(json.dumps(manifest, sort_keys=True, separators=(',', ':')).encode()).hexdigest()
            == seal['signedManifestSHA256'], 'Sealed candidate differs from its signed build record')
    identity = seal['identity']
    app = mounted.get('app', {})
    require(mounted.get('schema') == 'nexgenvideo/release-workspace-producer/1'
            and mounted.get('sourceSHA') == source == app.get('NGVSourceCommit')
            and mounted.get('runID') == str(run_id) and mounted.get('runAttempt') == str(producer_job('release')['run_attempt'])
            and mounted.get('packOrigin') == 'mounted-dmg'
            and app.get('CFBundleVersion') == identity['build']
            and app.get('CFBundleShortVersionString') == identity['version']
            and mounted.get('mountedAppTreeSHA256') == app.get('treeSHA256')
            and mounted.get('mountedPackTreeSHA256') == mounted.get('packTreeSHA256')
            and all(re.fullmatch('[a-f0-9]{64}', mounted.get(key, '')) for key in
                    ('dmgSHA256', 'mountedAppTreeSHA256', 'mountedPackTreeSHA256', 'archiveSHA256',
                     'runtimeInputSHA256', 'bpySourceReceiptSHA256')), 'Mounted internal product differs')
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


def require_saved_notary(producer, jobs, inventory, root):
    selected = notary_state_entry(inventory, producer["head_sha"])
    for job in jobs:
        if job.get("name") == "release":
            require_notary_checkpoint(inventory, producer["head_sha"], job)
    if selected is None:
        return
    name = selected["name"]
    packaging = [job for job in jobs if job.get("name") == "release"]
    require(len(packaging) == 1 and packaging[0].get("head_sha") == producer["head_sha"]
            and on_mac_runner(packaging[0]), "Original notary job differs")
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
                require_notary_checkpoint(inventory, producer["head_sha"], packaging[0], payload_count=0)
                return
            notary_root = os.environ.get("RELEASE_NOTARY_BINDING", "")
            require(notary_root, "Original build has Apple submissions; use notary_progress_run_id")
            notary_root = Path(notary_root)
            binding = json.loads((notary_root / "notary-binding.json").read_text())
            context = binding.get("context", {})
            require(binding.get("schema") == "release-notary-binding/v1"
                    and context.get("sourceSHA") == producer["head_sha"]
                    and context.get("buildRunID") == producer["id"]
                    and context.get("runID") == binding.get("producer", {}).get("id")
                    and checksum(notary_root / "state.zip") == binding["stateArtifact"]["digest"][7:],
                    "Saved notary continuation belongs to another build")
            with zipfile.ZipFile(notary_root / "state.zip") as saved:
                for name in journals:
                    require(json.loads(archive_bytes(archive, name)) == json.loads(archive_bytes(saved, name)),
                            "Saved continuation lost an original Apple submission")


def signed_builder(history, source, run_id):
    signer = release_job(history)
    require(signer.get("head_sha") == source and on_mac_runner(signer) and signer.get("status") == "completed"
            and signer.get("run_id") == run_id, "Original signed build did not pass")
    steps = {step.get("name"): step.get("conclusion") for step in signer.get("steps", [])}
    require(all(steps.get(name) == "success" for name in SIGNING_STEPS), "Original signed build did not pass")
    return signer


def adopt(root):
    require(os.environ.get("GITHUB_REPOSITORY") == REPOSITORY and os.environ.get("GITHUB_JOB") == "release",
            "Only the signing release job may adopt its own signed build")
    source, run_id = os.environ["GITHUB_SHA"], int(os.environ["GITHUB_RUN_ID"])
    manifest = verify_manifest(json.loads((root / "manifest.json").read_bytes()), source, run_id,
                               int(os.environ["GITHUB_RUN_ATTEMPT"]))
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
    source = os.environ["GITHUB_SHA"]
    require(run_id > 0 and os.environ["GITHUB_REPOSITORY"] == REPOSITORY, "Invalid signed input producer")
    producer = api(f"actions/runs/{run_id}")
    require(producer.get("head_sha") == source
            and producer.get("repository", {}).get("full_name") == REPOSITORY
            and producer.get("path") == ".github/workflows/release.yml"
            and producer.get("event") == "workflow_dispatch"
            and producer.get("actor", {}).get("login") == "iret77"
            and producer.get("status") == "completed",
            "Signed input producer differs")
    builder = signed_builder(job_history(api, producer), source, run_id)
    artifacts = api(f"actions/runs/{run_id}/artifacts?per_page=100")
    require(artifacts.get("total_count") == len(artifacts.get("artifacts", [])), "Incomplete signed artifact inventory")
    require_saved_notary(producer, [builder], artifacts["artifacts"], root)
    prefix = "release-signed-input-" + source
    selected = {}
    for name in (prefix, prefix + "-proof"):
        values = [item for item in artifacts["artifacts"] if item.get("name") == name]
        require(len(values) == 1, "Signed input artifact is missing or duplicated")
        item = api(f"actions/artifacts/{values[0]['id']}")
        require(isinstance(item.get("digest"), str) and item["digest"].startswith("sha256:"),
                "Signed artifact has no immutable digest")
        verify_artifact(item, producer, builder, item["id"], item["digest"][7:], name)
        selected[name] = item
    root.mkdir(parents=True, exist_ok=False)
    proof = selected[prefix + "-proof"]
    require(proof["size_in_bytes"] < SIGNED_MANIFEST_MAX_BYTES, "Signed input proof is oversized")
    download(proof, root / "proof.zip")
    require(checksum(root / "proof.zip") == proof["digest"][7:], "Signed proof archive changed")
    with zipfile.ZipFile(root / "proof.zip") as archive:
        require(archive.namelist() == ["manifest.json"], "Unexpected signed proof entries")
        manifest = verify_manifest(json.loads(signed_manifest_bytes(archive)), source, run_id, builder["run_attempt"])
    # Without the Release tests of this build its seal would fail only after packaging and notarization.
    from candidate_seal import release_run, signed_tests
    signed_tests(*release_run(run_id, source), manifest["identity"])
    binding = {"schema": "release-signed-binding/v1", "sourceSHA": source,
               "producer": producer, "builder": builder, "artifact": selected[prefix], "manifest": manifest}
    write(root / "binding.json", binding)


def restore(root):
    binding = json.loads((root / "binding.json").read_text())
    source = os.environ["GITHUB_SHA"]
    require(binding.get("schema") == "release-signed-binding/v1" and binding.get("sourceSHA") == source,
            "Signed input binding differs")
    artifact = binding["artifact"]
    require(artifact["size_in_bytes"] < 8 * 1024**3, "Signed input archive exceeds its bound")
    download(artifact, root / "payload.zip")
    require(checksum(root / "payload.zip") == artifact["digest"][7:], "Signed input archive changed")
    manifest = verify_manifest(binding["manifest"], source, binding["producer"]["id"], binding["builder"]["run_attempt"])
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
    require(manifest["identity"]["version"] == os.environ["REL_VERSION"], "Requested release version differs")
    require(manifest["identity"]["catalogURL"] == os.environ["PLUGIN_CATALOG_URL"],
            "Restored App belongs to another plugin channel")
    run("codesign", "--verify", "--strict", str(build / "NexGenVideo.app"))
    shutil.copyfile(payload / "NexGenVideo.zip", build / "NexGenVideo.zip")
    (build / "bpy-source").mkdir(exist_ok=True)
    shutil.copyfile(payload / "bpy-source-receipt.json", build / "bpy-source/bpy-source-receipt.json")
    with Path(os.environ["GITHUB_ENV"]).open("a") as output:
        output.write("BUILD_NUMBER=" + manifest["identity"]["build"] + "\n")
        output.write("NGV_SIGNED_APP_ARCHIVE_SHA256=" + manifest["files"]["NexGenVideo.zip"]["sha256"] + "\n")
        output.write("NGV_NOTARY_MODE=" + manifest["notaryMode"] + "\n")
    write(root / "restored.json", {"sourceSHA": binding["sourceSHA"], "producerRun": binding["producer"]["id"],
          "appTreeSHA256": manifest["appTreeSHA256"], "identity": manifest["identity"]})
    if os.environ.get("NOTARY_STATE_DIR"):
        state = Path(os.environ["NOTARY_STATE_DIR"])
        state.mkdir(parents=True, exist_ok=True)
        context = {"schema": "release-notary-context/v1", "repository": REPOSITORY,
                   "sourceSHA": binding["sourceSHA"], "buildRunID": binding["producer"]["id"],
                   "runID": int(os.environ["GITHUB_RUN_ID"])}
        write(state / "context.json", context)


def create_dmg(root):
    root.mkdir(parents=True, exist_ok=False)
    build = Path(".build")
    shutil.copyfile(build / "NexGenVideo.dmg", root / "NexGenVideo.dmg")
    run("tar", "-czf", str(root / "plugins.tar.gz"), "-C", str(build), "plugins")
    context = json.loads(Path(os.environ["NOTARY_STATE_DIR"]).joinpath("context.json").read_text())
    require(context["sourceSHA"] == os.environ["GITHUB_SHA"] and context.get("schema") == "release-notary-context/v1",
            "Notary context belongs to another source")
    checkpoint = {"schema": "release-dmg-checkpoint/v1", "context": context,
          "appTreeSHA256": tree_digest(build / "NexGenVideo.app"), "files": {
              name: {"bytes": (root / name).stat().st_size, "sha256": checksum(root / name)}
              for name in ("NexGenVideo.dmg", "plugins.tar.gz")}}
    write(root / 'dmg-checkpoint.json', checkpoint)


def prepare_notary(run_id, root):
    source = os.environ["GITHUB_SHA"]
    producer = api(f"actions/runs/{run_id}")
    require(producer.get("repository", {}).get("full_name") == REPOSITORY
            and producer.get("head_sha") == source and producer.get("actor", {}).get("login") == "iret77"
            and producer.get("path") == ".github/workflows/release.yml"
            and producer.get("event") == "workflow_dispatch"
            and producer.get("status") == "completed" and producer.get("conclusion") in ("failure", "cancelled"),
            "Notary continuation requires a completed failed same-source release")
    job = release_job(job_history(api, producer))
    require(on_mac_runner(job) and job.get("head_sha") == source and job.get("run_id") == run_id
            and job.get("status") == "completed", "Original notarization job differs")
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
        require(context.get("schema") == "release-notary-context/v1"
                and context.get("repository") == REPOSITORY and context.get("sourceSHA") == source
                and context.get("runID") == run_id and type(context.get("buildRunID")) is int
                and context["buildRunID"] > 0, "Notary context differs")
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
            require_notary_checkpoint(inventory["artifacts"], source, job, payload_count=0)
    require_notary_payload_coverage(inventory["artifacts"], source, producer, job, journals,
        lambda item, name: read_notary_intent(item, name, producer, job, root))
    binding = {"schema": "release-notary-binding/v1", "context": context,
               "producer": producer, "job": job, "stateArtifact": state,
               "dmgArtifact": selected.get("release-dmg-input-" + source)}
    write(root / "notary-binding.json", binding)
    with Path(os.environ["GITHUB_OUTPUT"]).open("a") as output:
        output.write("build_run_id=" + str(context["buildRunID"]) + "\n")


def restore_notary(root):
    binding = json.loads((root / "notary-binding.json").read_text())
    context = binding["context"]
    require(binding.get("schema") == "release-notary-binding/v1" and context.get("sourceSHA") == os.environ["GITHUB_SHA"],
            "Notary binding belongs to another source")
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
            require(manifest.get("schema") == "release-dmg-checkpoint/v1"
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
