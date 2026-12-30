import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import zipfile

from retained_app_test_products import download
from reuse_bpy_binary_evidence import api
from verify_diagnostic_candidate import verify_signed_workspace
from workspace_native_ci import extract_transfer, runtime_receipt


def release_notarization(run, jobs, source_sha):
    """A sealed release app may be unstapled; its producer record carries the DMG ticket binding."""
    if not any(job.get('name') == 'candidate-seal' for job in jobs['jobs']):
        return None
    from notarization_proof import SUMMARY_SCHEMA, validate_any
    from retained_app_test_products import verify_artifact
    release = next(job for job in jobs['jobs'] if job['name'] == 'release')
    inventory = api(f"/actions/runs/{run['id']}/artifacts?name=release-workspace-producer&per_page=100")
    if inventory.get('total_count') != 1 or len(inventory.get('artifacts', [])) != 1:
        raise ValueError('The sealed release has no unique workspace producer record')
    artifact = api('/actions/artifacts/' + str(inventory['artifacts'][0]['id']))
    digest = str(artifact.get('digest', '')).removeprefix('sha256:')
    if not re.fullmatch('[0-9a-f]{64}', digest) or not 0 < artifact.get('size_in_bytes', 0) <= 1024 * 1024:
        raise ValueError('Invalid workspace producer artifact')
    verify_artifact(artifact, run, release, artifact['id'], digest, 'release-workspace-producer')
    with tempfile.TemporaryDirectory() as directory:
        archive = Path(directory) / 'producer.zip'
        download(artifact, archive)
        if hashlib.sha256(archive.read_bytes()).hexdigest() != digest:
            raise ValueError('Workspace producer archive changed')
        with zipfile.ZipFile(archive) as bundle:
            if bundle.namelist() != ['release-workspace-producer.json'] or bundle.infolist()[0].file_size > 100_000:
                raise ValueError('Unexpected workspace producer archive')
            producer = json.loads(bundle.read('release-workspace-producer.json'))
    record = producer.get('notarization')
    if (producer.get('sourceSHA') != source_sha or producer.get('runID') != str(run['id'])
            or not isinstance(record, dict) or record.get('schema') != SUMMARY_SCHEMA):
        raise ValueError('Workspace producer lacks the notarization of this sealed release')
    validate_any(record, producer.get('dmgSHA256'))
    return {'notarization': record, 'dmgSHA256': producer['dmgSHA256'], 'archiveSHA256': producer.get('archiveSHA256'),
            'mountedAppTreeSHA256': producer.get('mountedAppTreeSHA256'), 'producerArtifactID': artifact['id'],
            'producerArtifactSHA256': digest}


def bind(run_id, source_sha, artifact_id, digest, *, verifier=None):
    if (run_id <= 0 or artifact_id <= 0 or not re.fullmatch('[0-9a-f]{40}', source_sha)
            or not re.fullmatch('[0-9a-f]{64}', digest)):
        raise ValueError('A complete original release runtime identity is required')
    subprocess.run(['git', 'merge-base', '--is-ancestor', source_sha, 'HEAD'], check=True)
    subprocess.run(['git', 'diff', '--exit-code', 'HEAD', '--'], check=True, stdout=subprocess.DEVNULL)
    changed = subprocess.check_output(['git', 'diff', '--no-renames', '--name-only', '-z', source_sha, 'HEAD']).decode()
    run = api('/actions/runs/' + str(run_id))
    attempt = run.get('run_attempt')
    if type(attempt) is not int or attempt <= 0:
        raise ValueError('Original release has no execution attempt')
    jobs = api(f'/actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100')
    artifact = api('/actions/artifacts/' + str(artifact_id))
    mounted = (verifier or verify_signed_workspace)(run, jobs, artifact, run_id, source_sha, artifact_id, digest,
                                         list(filter(None, changed.split('\0'))))
    harness = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True).strip()
    producer = next(job for job in jobs['jobs'] if job['name'] == 'release')
    proof = dict(schema='nexgenvideo/retained-release-runtime/1', productSourceSHA=source_sha,
                 harnessSourceSHA=harness, producerRunID=run_id, producerAttempt=attempt,
                 producerJobID=producer['id'], runtimeArtifactID=artifact_id,
                 runtimeArtifactSHA256=digest, executionRunID=os.environ.get('GITHUB_RUN_ID'),
                 executionAttempt=os.environ.get('GITHUB_RUN_ATTEMPT'),
                 changedHarnessPaths=sorted(filter(None, changed.split('\0'))))
    if mounted is not None:
        proof['mountedInternalImage'] = mounted
    else:
        notarized = release_notarization(run, jobs, source_sha)
        if notarized is not None:
            proof['releaseNotarization'] = notarized
    return artifact, proof


def validate_app(directory, source_sha, receipt, *, proof=None):
    sys.path.insert(0, str(Path(__file__).resolve().parent / 'external-gui'))
    try:
        from acceptance import metadata, tree_sha256
    finally:
        sys.path.pop(0)
    app = directory / 'NexGenVideo.app'
    identity = metadata(app, source_sha)
    if identity['treeSHA256'] != receipt['appTreeSHA256']:
        raise ValueError('Retained installed App tree differs from its producer receipt')
    pack = directory / 'plugins/musicvideo.ngvpack'
    if not pack.is_dir() or pack.is_symlink():
        raise ValueError('Original external Musicvideo pack is missing')
    mounted = (proof or {}).get('mountedInternalImage')
    released = (proof or {}).get('releaseNotarization')
    if released is not None and (receipt['archiveSHA256'] != released['archiveSHA256']
                                 or identity['treeSHA256'] != released['mountedAppTreeSHA256']):
        raise ValueError('Restored workspace differs from its notarized release producer')
    record = mounted.get('notarization') if mounted is not None else (released or {}).get('notarization')
    subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True, stdin=subprocess.DEVNULL, timeout=120)
    import notarization_proof
    proof_record = notarization_proof.verify_copy(app, record, pack=pack if record is not None else None)
    if proof is not None:
        proof['appNotarization'] = proof_record
    if mounted is not None:
        if (identity != mounted['app'] or receipt['archiveSHA256'] != mounted['archiveSHA256']
                or tree_sha256(pack) != mounted['mountedPackTreeSHA256']):
            raise ValueError('Restored workspace differs from the mounted internal DMG')
        subprocess.run(['codesign', '--verify', '--deep', '--strict', str(pack)], check=True, timeout=120)
        subprocess.run(['xcrun', 'stapler', 'validate', str(pack)], check=True, timeout=120)
        return identity
    subprocess.run(['codesign', '--verify', '--strict', str(pack)], check=True, stdin=subprocess.DEVNULL, timeout=120)
    return identity


def runtime_destination(directory):
    if (os.environ.get('GITHUB_ACTIONS') != 'true' or os.environ.get('GITHUB_REPOSITORY') != 'iret77/nexgenvideo'
            or sys.platform != 'darwin' or os.environ.get('GITHUB_RUN_ATTEMPT') != '1'):
        raise ValueError('Unknown retained runtime execution')
    temporary, workspace = Path(os.environ['RUNNER_TEMP']), Path(os.environ['GITHUB_WORKSPACE'])
    job = os.environ.get('GITHUB_JOB')
    expected = {'analyze': workspace / '.build', 'replay': temporary / 'chat-replay',
                'acceptance': temporary / 'settings-runtime'}
    if (job not in expected or directory.resolve() != expected[job].resolve()
            or directory.is_symlink() or expected[job].is_symlink()):
        raise ValueError('Retained runtime destination differs from its actual caller')
    return workspace if job == 'analyze' else temporary


def phase(name):
    # The job log stamps every line, so the slow part of a restore shows without extra timing code.
    print('Runtime restore phase: ' + name, flush=True)


def restore(artifact, proof, directory):
    if sys.platform != 'darwin' or os.environ.get('GITHUB_ACTIONS') != 'true':
        raise ValueError('Restore signed release runtime only on macrunner in GitHub Actions')
    from consume_bpy_distributable_source import source_directory_identity
    base = runtime_destination(directory)
    if (artifact.get('id') != proof.get('runtimeArtifactID')
            or artifact.get('digest') != 'sha256:' + proof.get('runtimeArtifactSHA256', '')
            or artifact.get('workflow_run', {}).get('id') != proof.get('producerRunID')):
        raise ValueError('Current runtime transfer differs from its authenticated original artifact')
    bound_proof = json.dumps(proof, sort_keys=True)
    directory.mkdir(parents=True, exist_ok=True)
    anchor = source_directory_identity(directory, base)
    transfer = directory.parent / (directory.name + '-retained-transfer')
    transfer.mkdir(parents=True, exist_ok=False)
    archive = transfer / 'original.zip'
    phase('download')
    download(artifact, archive)
    phase('extraction and receipt check')
    payload = transfer / 'payload'
    payload.mkdir()
    extract_transfer(archive, payload, {'workspace-ui.tar.gz', 'workspace-ui-input.json', 'bpy-source-receipt.json'})
    receipt = runtime_receipt(payload, {'sourceSHA': proof['productSourceSHA']})
    mounted = proof.get('mountedInternalImage')
    if mounted is not None:
        for name, key in [('workspace-ui-input.json', 'runtimeInputSHA256'),
                          ('bpy-source-receipt.json', 'bpySourceReceiptSHA256')]:
            if hashlib.sha256((payload / name).read_bytes()).hexdigest() != mounted[key]:
                raise ValueError('Transferred workspace receipt differs from its DMG producer')
    if (directory / 'NexGenVideo.app').exists() or (directory / 'plugins').exists():
        raise ValueError('Refusing to replace an existing runtime')
    if json.dumps(proof, sort_keys=True) != bound_proof:
        raise ValueError('Current runtime producer binding changed during acquisition')
    source_directory_identity(directory, base, anchor)
    phase('app and pack unpacking')
    subprocess.run(['tar', '-xzf', str(payload / 'workspace-ui.tar.gz'), '-C', str(directory)],
                   check=True, stdin=subprocess.DEVNULL, timeout=180)
    source_directory_identity(directory, base, anchor)
    phase('signature, notarization and hash check')
    identity = validate_app(directory, proof['productSourceSHA'], receipt, proof=proof)
    proof.update(archiveSHA256=receipt['archiveSHA256'], appTreeSHA256=identity['treeSHA256'],
                 executableSHA256=identity['executableSHA256'],
                 runtimeInputSHA256=hashlib.sha256((payload / 'workspace-ui-input.json').read_bytes()).hexdigest())


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('mode', choices=('bind', 'restore'))
    parser.add_argument('--run-id', type=int, required=True)
    parser.add_argument('--source-sha', required=True)
    parser.add_argument('--artifact-id', type=int, required=True)
    parser.add_argument('--artifact-sha256', required=True)
    parser.add_argument('--receipt', type=Path, required=True)
    parser.add_argument('--destination', type=Path)
    args = parser.parse_args()
    if (args.mode == 'restore') != (args.destination is not None):
        parser.error('Only restore requires a runtime destination')
    artifact, proof = bind(args.run_id, args.source_sha, args.artifact_id, args.artifact_sha256)
    if args.mode == 'restore':
        restore(artifact, proof, args.destination.resolve())
    args.receipt.parent.mkdir(parents=True, exist_ok=True)
    args.receipt.write_text(json.dumps(proof, indent=2, sort_keys=True) + '\n')
    print(json.dumps({'mode': args.mode, 'productSourceSHA': proof['productSourceSHA'],
                      'harnessSourceSHA': proof['harnessSourceSHA'], 'runtimeArtifactID': args.artifact_id}))


if __name__ == '__main__':
    main()
