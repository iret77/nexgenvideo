"""Plan, bind and preserve independently resumable native qualifications."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import tarfile
import tempfile
import urllib.request
import urllib.error
import urllib.parse
import zipfile

from workspace_native_case import atomic_json, validate_processes
from workspace_native_evidence import validate_case
from workspace_ui_acceptance import ALL_CASES, ACCEPTANCE_SCOPES, SCALES, parse_events

ROOT = Path(__file__).resolve().parents[1]
REPOSITORY = 'iret77/nexgenvideo'


def sha(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def fingerprint():
    paths = sorted((ROOT / 'scripts').glob('*.py')) + [ROOT / '.github/workflows/workspace-ui-acceptance.yml',
            ROOT / '.github/actions/prepare-native-runtime/action.yml', ROOT / 'scripts/external-gui/acceptance.py',
            ROOT / 'scripts/fixtures/production-structure.json',
            ROOT / 'Tests/NexGenEngineTests/Fixtures/basic-project/pipeline/brief.yaml']
    value = hashlib.sha256()
    for path in paths:
        value.update(str(path.relative_to(ROOT)).encode() + b'\0' + bytes.fromhex(sha(path)))
    return value.hexdigest()


def outputs(values):
    if target := os.environ.get('GITHUB_OUTPUT'):
        with open(target, 'a') as stream:
            for key, value in values.items():
                stream.write(key + '=' + (value if isinstance(value, str) else json.dumps(value, separators=(',', ':'))) + '\n')


def selection(scope, case='', scale='all'):
    choices = {'generationbatch': (), **ACCEPTANCE_SCOPES, **{name: (name,) for name in ALL_CASES}}
    if scope not in choices:
        raise ValueError('Unknown native scope')
    scales = SCALES if scale == 'all' else (float(scale),)
    if not scales or any(value not in SCALES for value in scales):
        raise ValueError('Unknown native interface scale')
    full = scope == 'all' and not case and scale == 'all'
    batch = scope == 'generationbatch' or full
    cases = choices[scope]
    if case:
        selected = [name.strip() for name in case.split(',')]
        if any(re.fullmatch(r'\w+-(100|125|150)', name) for name in selected):
            eligible = {entry['id']: entry for entry in selection(scope)['matrix']['include']}
            if scale != 'all' or len(set(selected)) != len(selected) or not set(selected).issubset(eligible):
                raise ValueError('Expected unique case-scale IDs from the selected scope without a scale filter')
            entries = [eligible[name] for name in selected]
            return {'matrix': {'include': entries}, 'batch': False, 'fullWorkspaceRequested': False,
                    'scope': scope, 'cases': list(dict.fromkeys(row['case'] for row in entries)),
                    'scales': sorted({row['scale'] for row in entries})}
        allowed = set(cases)
        if scope in {'all', 'generationbatch'} and scale == 'all':
            allowed.add('generationbatch')
        if len(set(selected)) != len(selected) or not set(selected).issubset(allowed):
            raise ValueError('Repeated native case or case outside the selected scope')
        batch = 'generationbatch' in selected
        cases = tuple(name for name in selected if name != 'generationbatch')
    entries = [{'id': name + '-' + str(round(value * 100)), 'case': name, 'scale': value}
               for name in cases for value in scales if name != 'embeddedtools' or value == 1.5]
    if (cases and not entries) or (case and set(cases) != {entry['case'] for entry in entries}):
        raise ValueError('The selected scale omits a requested native case')
    return {'matrix': {'include': entries}, 'batch': batch, 'fullWorkspaceRequested': full,
            'scope': scope, 'cases': list(cases), 'scales': list(scales)}


def api(path):
    request = urllib.request.Request('https://api.github.com/repos/' + REPOSITORY + path,
        headers={'Accept': 'application/vnd.github+json', 'Authorization': 'Bearer ' + os.environ['GH_TOKEN'],
                 'X-GitHub-Api-Version': '2022-11-28'})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def require_artifact(run, artifact, source_sha, run_id, name, *, packaging=None):
    if packaging is not None:
        from retained_packaging import consumer_source
        source_sha = consumer_source(source_sha, packaging)
    if (run.get('id') != run_id or run.get('repository', {}).get('full_name') != REPOSITORY
        or run.get('head_sha') != source_sha or run.get('event') not in {'workflow_dispatch', 'workflow_call'}
        or run.get('path') not in {'.github/workflows/ci-batch.yml', '.github/workflows/ci.yml',
                                  '.github/workflows/workspace-ui-acceptance.yml', '.github/workflows/release.yml'}
        or (run.get('path') == '.github/workflows/release.yml' and name != 'workspace-ui-app')
        or artifact.get('name') != name or artifact.get('expired') is not False
        or artifact.get('workflow_run', {}).get('id') != run_id
        or artifact.get('workflow_run', {}).get('head_sha') != source_sha
        or not re.fullmatch(r'sha256:[0-9a-f]{64}', artifact.get('digest', ''))
        or type(artifact.get('id')) is not int or artifact['id'] <= 0):
        raise ValueError('Native runtime artifact has a different source, repository or producer')


def validate_inputs(artifact, run_id, product_source, source_run, unit_filter, *, packaging=None):
    if packaging is not None and not product_source:
        raise ValueError('Packaging selectors require complete retained desktop inputs')
    if source_run and not re.fullmatch(r'[1-9][0-9]*', source_run):
        raise ValueError('A positive verified PR source run is required')
    if (artifact or run_id) and unit_filter:
        raise ValueError('A retained runtime cannot silently skip a unit filter')
    if product_source and (not re.fullmatch(r'[a-f0-9]{40}', product_source)
            or artifact != 'workspace-ui-app' or not re.fullmatch(r'[1-9][0-9]*', run_id)
            or not source_run or unit_filter):
        raise ValueError('Retained desktop input requires complete release and verified source identities')


def source_composition(directory, expected_sha, source_run):
    from verified_pr_source_checks import CHECKS, original_receipt, verify_run_identity, verify_steps, verify_tree, test_completion
    receipt_file = directory / 'receipt.json'
    if not re.fullmatch(r'[a-f0-9]{64}', expected_sha) or sha(receipt_file) != expected_sha:
        raise ValueError('The complete PR source composition changed')
    record = json.loads(receipt_file.read_text())
    if (record.get('schema') != 'core-pr-source-composition/v1'
            or record.get('sourceSHA') != os.environ['GITHUB_SHA']
            or record.get('runID') != os.environ['GITHUB_RUN_ID']
            or not re.fullmatch(r'[1-9][0-9]*', record.get('attempt', ''))
            or not 1 <= int(record['attempt']) <= int(os.environ['GITHUB_RUN_ATTEMPT'])
            or record.get('originalRun', {}).get('id') != source_run or record.get('reusedSteps') != list(CHECKS)):
        raise ValueError('The source composition belongs to another harness or execution')
    job = verify_run_identity(record['originalRun'], record['originalJobs'], source_run)
    original = original_receipt(record['originalArtifact'], (directory / 'original-proof.zip').read_bytes(), record['originalRun'])
    head = subprocess.check_output(['git', 'rev-parse', 'HEAD'], text=True, timeout=30).strip()
    tree = subprocess.check_output(['git', 'rev-parse', 'HEAD^{tree}'], text=True, timeout=30).strip()
    if head != os.environ['GITHUB_SHA'] or original != record['originalReceipt']:
        raise ValueError('The source checkout or original receipt changed')
    verify_tree(original, record['originalPR'], record['originalCheckoutCommit'], head, tree, os.environ['GITHUB_REF_NAME'])
    if verify_steps(job, original) != record['originalStepProof']:
        raise ValueError('Original source step evidence changed')
    raw = (directory / 'original-job.log').read_bytes()
    if (hashlib.sha256(raw).hexdigest() != record['originalLogSHA256']
            or test_completion(raw) != record['originalResult']):
        raise ValueError('Original source test completion changed')
    return {'receiptSHA256': expected_sha, 'composition': record}


def execution_source(identity):
    if identity.get('schema') in {'nexgenvideo/native-input/2', 'nexgenvideo/native-input/3'}:
        if identity['schema'] == 'nexgenvideo/native-input/3':
            from retained_packaging import consumer_record
            consumer_record(identity.get('packaging'), identity['sourceSHA'], identity['runtimeRunID'])
        elif 'packaging' in identity:
            raise ValueError('Packaging provenance requires its explicit identity schema')
        harness = identity.get('harnessSourceSHA', '')
        proof = identity.get('retainedRelease', {})
        source = identity.get('sourceComposition', {}).get('composition', {})
        if (not re.fullmatch(r'[a-f0-9]{40}', harness)
                or source.get('schema') != 'core-pr-source-composition/v1'
                or not re.fullmatch(r'[a-f0-9]{64}', identity.get('sourceComposition', {}).get('receiptSHA256', ''))
                or proof.get('productSourceSHA') != identity['sourceSHA']
                or proof.get('harnessSourceSHA') != harness
                or proof.get('producerRunID') != identity['runtimeRunID']
                or proof.get('runtimeArtifactID') != identity['runtimeArtifactID']
                or proof.get('runtimeArtifactDigest') != identity['runtimeArtifactDigest']
                or source.get('sourceSHA') != harness):
            raise ValueError('Retained runtime product and harness identities are incomplete')
        return harness
    if 'harnessSourceSHA' in identity or 'retainedRelease' in identity or 'packaging' in identity:
        raise ValueError('Retained runtime requires its explicit identity schema')
    return identity['sourceSHA']


def resolve(run_id, name, artifact_id, destination, *, product_source='', proof_directory=None,
            proof_sha='', source_run=0, source_artifact=0, packaging=None):
    harness = os.environ['GITHUB_SHA']
    source_sha = product_source or harness
    if not re.fullmatch(r'[0-9a-f]{40}', source_sha):
        raise ValueError('Invalid source commit')
    composition = None
    if proof_directory is not None:
        if source_run <= 0 or source_artifact <= 0:
            raise ValueError('Complete source proof artifact identity is required')
        composition = source_composition(proof_directory, proof_sha, source_run)
        composition.update(artifactID=source_artifact, executionRunID=int(os.environ['GITHUB_RUN_ID']))
    elif product_source or proof_sha or source_run or source_artifact:
        raise ValueError('A complete current source proof is required')
    run = api('/actions/runs/' + str(run_id))
    if artifact_id:
        artifact = api('/actions/artifacts/' + str(artifact_id))
    else:
        artifacts = []
        page = 1
        while True:
            batch = api(f'/actions/runs/{run_id}/artifacts?per_page=100&page={page}')['artifacts']
            artifacts += [item for item in batch if item['name'] == name and not item['expired']]
            if len(batch) < 100:
                break
            page += 1
        if len(artifacts) != 1:
            raise ValueError('An exact, unexpired runtime artifact is required')
        artifact = artifacts[0]
    from retained_packaging import consumer_binding, consumer_source
    if packaging is not None and not product_source:
        raise ValueError('Packaging runtime requires explicit product and current source proof')
    packaging_binding = consumer_binding(run_id, source_sha, packaging, archive_root=destination.parent / 'packaging-provenance')
    producer_source = consumer_source(source_sha, packaging_binding)
    require_artifact(run, artifact, source_sha, run_id, name, packaging=packaging_binding)
    identity = {'schema': 'nexgenvideo/native-input/1', 'sourceSHA': source_sha, 'runtimeRunID': run_id,
                'runtimeArtifactID': artifact['id'], 'runtimeArtifactDigest': artifact['digest'],
                'runtimeArtifactName': name, 'validatorSHA256': fingerprint()}
    if composition is not None:
        identity['sourceComposition'] = composition
    if product_source:
        from verify_diagnostic_candidate import verify_signed_desktop
        if name != 'workspace-ui-app':
            raise ValueError('Retained desktop requires the release workspace runtime')
        subprocess.run(['git', 'merge-base', '--is-ancestor', producer_source, 'HEAD'], check=True, timeout=30)
        subprocess.run(['git', 'diff', '--exit-code', 'HEAD', '--'], check=True, stdout=subprocess.DEVNULL, timeout=30)
        changed = subprocess.check_output(['git', 'diff', '--no-renames', '--name-only', '-z', producer_source, 'HEAD'], timeout=30).decode()
        jobs = api(f'/actions/runs/{run_id}/attempts/{run["run_attempt"]}/jobs?per_page=100')
        mounted = verify_signed_desktop(run, jobs, artifact, run_id, source_sha, artifact['id'],
                              artifact['digest'].removeprefix('sha256:'), list(filter(None, changed.split('\0'))),
                              **({'packaging': packaging} if packaging is not None else {}))
        if mounted is not None:
            identity['mountedInternalImage'] = mounted
        producer = next(job for job in jobs['jobs'] if job['name'] == 'release')
        identity.update(schema='nexgenvideo/native-input/2', harnessSourceSHA=harness,
            retainedRelease={'productSourceSHA': source_sha, 'harnessSourceSHA': harness,
                'producerRunID': run_id, 'producerAttempt': run['run_attempt'], 'producerJobID': producer['id'],
                'runtimeArtifactID': artifact['id'], 'runtimeArtifactDigest': artifact['digest'],
                'changedHarnessPaths': sorted(filter(None, changed.split('\0')))})
    if packaging_binding is not None:
        identity.update(schema='nexgenvideo/native-input/3', packaging=packaging_binding)
    atomic_json(destination, identity)
    outputs({'artifact_id': str(artifact['id']), 'runtime_run_id': str(run_id)})


def resolve_bpy_followup(run_id, destination):
    if type(run_id) is not int or run_id <= 0:
        raise ValueError('A positive original producer run is required')
    run = api('/actions/runs/' + str(run_id))
    source = run.get('head_sha', '')
    harness = os.environ.get('GITHUB_SHA', '')
    if (run.get('id') != run_id or run.get('repository', {}).get('full_name') != REPOSITORY
            or run.get('event') != 'workflow_dispatch'
            or run.get('path') != '.github/workflows/ci-batch.yml'
            or run.get('status') not in {'in_progress', 'completed'}
            or run.get('conclusion') not in {None, 'failure'}
            or not re.fullmatch(r'[0-9a-f]{40}', source)
            or not re.fullmatch(r'[0-9a-f]{40}', harness)):
        raise ValueError('The original failed CI producer or current harness identity is invalid')

    def records(kind):
        values = []
        for page in range(1, 11):
            query = f'/actions/runs/{run_id}/{kind}?per_page=100&page={page}'
            if kind == 'jobs':
                query += '&filter=latest'
            batch = api(query)[kind]
            if not isinstance(batch, list) or len(batch) > 100:
                raise ValueError('Invalid original producer inventory')
            values.extend(batch)
            if len(batch) < 100:
                return values
        raise ValueError('Original producer inventory exceeds the bounded lookup')

    jobs = records('jobs')

    def job(name, conclusion):
        matches = [j for j in jobs if j.get('name') == name or j.get('name', '').endswith(' / ' + name)]
        if (len(matches) != 1 or matches[0].get('status') != 'completed'
                or matches[0].get('conclusion') != conclusion
                or type(matches[0].get('id')) is not int or matches[0]['id'] <= 0):
            raise ValueError('Missing or ambiguous original ' + name + ' result')
        return matches[0]

    build = job('Build & Test', 'success')
    failed = job('bpy-runtime / runtime', 'failure')
    for name in ('Build', 'Test', 'Bundle (debug, ad-hoc signed)', 'Upload .app artifact'):
        steps = [s for s in build.get('steps', []) if s.get('name') == name]
        if len(steps) != 1 or steps[0].get('status') != 'completed' or steps[0].get('conclusion') != 'success':
            raise ValueError('Original producer did not complete ' + name)
    artifacts = [a for a in records('artifacts') if a.get('name') == 'NexGenVideo-app' and a.get('expired') is False]
    if len(artifacts) != 1:
        raise ValueError('One unexpired original App artifact is required')
    artifact = artifacts[0]
    require_artifact(run, artifact, source, run_id, 'NexGenVideo-app')
    identity = {'schema': 'nexgenvideo/bpy-followup-input/1', 'scope': 'original-app-diagnostic',
                'appSourceSHA': source, 'harnessSHA': harness, 'runtimeRunID': run_id,
                'buildJobID': build['id'], 'failedRuntimeJobID': failed['id'],
                'runtimeArtifactID': artifact['id'], 'runtimeArtifactDigest': artifact['digest']}
    atomic_json(destination, identity)
    outputs({'source_sha': source, 'artifact_id': str(artifact['id']),
             'artifact_sha256': artifact['digest'].removeprefix('sha256:')})
    return identity


class ArtifactRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, target):
        return None


def download_artifact(artifact_id, expected_digest, archive):
    request = urllib.request.Request(f'https://api.github.com/repos/{REPOSITORY}/actions/artifacts/{artifact_id}/zip',
        headers={'Authorization': 'Bearer ' + os.environ['GH_TOKEN'], 'Accept': 'application/vnd.github+json'})
    opener = urllib.request.build_opener(ArtifactRedirect())
    try:
        response = opener.open(request, timeout=30)
    except urllib.error.HTTPError as error:
        if error.code != 302:
            raise ValueError('GitHub refused the exact artifact download') from None
        location = error.headers.get('Location', '')
        error.close()
        target = urllib.parse.urlsplit(location)
        if target.scheme != 'https' or not target.hostname or target.username or target.password:
            raise ValueError('GitHub returned an invalid artifact redirect')
        # Signed blob requests must never receive the GitHub token.
        try:
            response = urllib.request.urlopen(location, timeout=120)
        except urllib.error.URLError:
            raise ValueError('The exact artifact download failed') from None
    digest = hashlib.sha256()
    with response, archive.open('xb') as sink:
        for block in iter(lambda: response.read(1024 * 1024), b''):
            sink.write(block); digest.update(block)
    if 'sha256:' + digest.hexdigest() != expected_digest:
        raise ValueError('The GitHub artifact digest does not match its exact bytes')


def extract_transfer(archive, directory, expected):
    with zipfile.ZipFile(archive) as bundle:
        members = bundle.infolist()
        if len(members) != len(expected) or {item.filename for item in members} != expected:
            raise ValueError('The artifact transfer contains unexpected files')
        for member in members:
            if member.is_dir() or stat.S_IFMT(member.external_attr >> 16) not in {0, stat.S_IFREG}:
                raise ValueError('The artifact transfer contains a link or special member')
            with bundle.open(member) as source, (directory / member.filename).open('xb') as sink:
                for block in iter(lambda: source.read(1024 * 1024), b''):
                    sink.write(block)


def download_runtime(identity_file, directory):
    identity = json.loads(identity_file.read_text())
    directory.mkdir(parents=True, exist_ok=True)
    archive = directory.parent / 'native-runtime-transfer.zip'
    download_artifact(identity['runtimeArtifactID'], identity['runtimeArtifactDigest'], archive)
    extract_transfer(archive, directory, {'workspace-ui.tar.gz', 'workspace-ui-input.json',
                                        'bpy-source-receipt.json'})
    runtime_receipt(directory, identity)


def runtime_receipt(directory, identity):
    receipt = json.loads((directory / 'workspace-ui-input.json').read_text())
    if identity.get('packaging') is not None:
        from retained_packaging import validate_runtime_receipt
        validate_runtime_receipt(receipt, identity['sourceSHA'], identity['packaging'])
        if receipt['archiveSHA256'] != sha(directory / 'workspace-ui.tar.gz'):
            raise ValueError('Packaging runtime archive bytes changed')
        return receipt
    if (not isinstance(receipt, dict)
        or set(receipt) != {'schema', 'sourceSHA', 'archiveSHA256', 'appTreeSHA256'}
        or receipt['schema'] != 'nexgenvideo/workspace-ui-input/1'
        or receipt['sourceSHA'] != identity['sourceSHA']
        or not all(isinstance(receipt[key], str) and re.fullmatch('[a-f0-9]{64}', receipt[key])
                   for key in ('archiveSHA256', 'appTreeSHA256'))
        or receipt['archiveSHA256'] != sha(directory / 'workspace-ui.tar.gz')):
        raise ValueError('The runtime producer receipt does not bind this source and archive')
    return receipt


def prepare(directory, identity_file):
    from consume_bpy_distributable_source import consume
    identity = json.loads(identity_file.read_text())
    from compiled_app_release import consume_packaging_source
    reused = consume_packaging_source(directory / 'qualified-source', identity['sourceSHA'],
        directory / 'bpy-source-receipt.json', identity.get('packaging'), context='workspace-source-preflight',
        evidence=identity_file.parent / 'bpy-source-consumer-reused.json')
    qualified = reused['receipt'] if reused is not None else consume(
        directory / 'qualified-source', identity['sourceSHA'], directory / 'bpy-source-receipt.json')
    if reused is not None:
        identity['sourceReuse'] = reused['reuse']
        identity['sourceReuseSHA256'] = reused['evidenceSHA256']
    elif (directory / 'qualified-source/bpy-source-consumer-reused.json').exists():
        from consume_bpy_distributable_source import verify_reuse
        path = identity_file.parent / 'bpy-source-consumer-reused.json'
        identity['sourceReuse'] = verify_reuse(directory / 'qualified-source', identity['sourceSHA'], path)
        identity['sourceReuseSHA256'] = sha(path)
    validation = qualified['validation']
    receipt = runtime_receipt(directory, identity)
    identity.update(planSHA256=sha(identity_file.parent / 'plan.json'),
                    archiveSHA256=receipt['archiveSHA256'], appTreeSHA256=receipt['appTreeSHA256'],
                    runtimeInputSHA256=sha(directory / 'workspace-ui-input.json'),
                    sourceReceiptSHA256=sha(directory / 'bpy-source-receipt.json'),
                    sourceArchiveSHA256=validation['archiveSHA256'],
                    sourceManifestSHA256=validation['manifestSHA256'], sourceClosure=validation)
    mounted = identity.get('mountedInternalImage')
    if mounted is not None and (identity['archiveSHA256'] != mounted['archiveSHA256']
            or identity['appTreeSHA256'] != mounted['mountedAppTreeSHA256']
            or identity['runtimeInputSHA256'] != mounted['runtimeInputSHA256']
            or identity['sourceReceiptSHA256'] != mounted['bpySourceReceiptSHA256']):
        raise ValueError('Desktop workspace transfer differs from the mounted signed disk image')
    atomic_json(identity_file, identity)
    outputs({'identity_sha256': sha(identity_file)})


def verify_runtime(directory, identity_file, expected_identity_sha):
    if sha(identity_file) != expected_identity_sha:
        raise ValueError('The runtime qualification identity changed')
    identity = json.loads(identity_file.read_text())
    if execution_source(identity) != os.environ['GITHUB_SHA'] or identity['validatorSHA256'] != fingerprint():
        raise ValueError('The runtime or validator input changed')
    if sha(directory / 'workspace-ui.tar.gz') != identity['archiveSHA256']:
        raise ValueError('The immutable native runtime changed')


def verify_installed_runtime(directory, identity_file):
    identity = json.loads(identity_file.read_bytes())
    if identity.get('mountedInternalImage') is not None:
        from retained_release_runtime import validate_app
        validate_app(directory, identity['sourceSHA'], runtime_receipt(directory, identity), proof=identity)


def relative(name):
    value = PurePosixPath(name)
    if not name or name == '.' or value.is_absolute() or '..' in value.parts or '\\' in name or str(value) != name:
        raise ValueError('Evidence path is not a canonical relative path')
    return value


def archive_evidence(directory, identity_file, case, scale, destination):
    if any(name.startswith('NGV_EXAMPLE_') for name in os.environ):
        raise ValueError('Private example inputs cannot be published with synthetic native evidence')
    identity = json.loads(identity_file.read_text())
    directory.mkdir(parents=True, exist_ok=True)
    destination.mkdir(parents=True, exist_ok=True)
    if destination.resolve().is_relative_to(directory.resolve()):
        raise ValueError('The publication directory must be outside the evidence root')
    record = directory / 'case-result.json'
    if not record.exists():
        atomic_json(record, {'schema': 'nexgenvideo/native-case/1', 'case': case, 'scale': scale,
                            'identity': identity, 'completed': False, 'exitCode': None, 'error': 'Native process did not finish'})
    manifest = {'schema': 'nexgenvideo/native-evidence/1', 'identity': identity, 'case': case, 'scale': scale,
                'runID': int(os.environ['GITHUB_RUN_ID']), 'attempt': int(os.environ['GITHUB_RUN_ATTEMPT']), 'files': []}
    archive = destination / 'evidence.tar.gz'
    with tarfile.open(archive, 'w:gz', compresslevel=1) as bundle:
        for path in sorted(directory.rglob('*')):
            info = path.lstat()
            if stat.S_ISDIR(info.st_mode):
                continue
            if not stat.S_ISREG(info.st_mode) or not path.resolve().is_relative_to(directory.resolve()):
                raise ValueError('Evidence contains a link or special file: ' + path.name)
            name = str(path.relative_to(directory))
            relative(name)
            with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW), 'rb') as stream:
                current = os.fstat(stream.fileno())
                if (current.st_ino, current.st_dev, current.st_size) != (info.st_ino, info.st_dev, info.st_size):
                    raise ValueError('Evidence file changed during publication')
                digest = hashlib.sha256()
                for block in iter(lambda: stream.read(1024 * 1024), b''):
                    digest.update(block)
                stream.seek(0)
                entry = tarfile.TarInfo(name); entry.size = info.st_size; entry.mode = 0o644
                bundle.addfile(entry, stream)
                after = os.fstat(stream.fileno())
                if (after.st_size, after.st_mtime_ns) != (current.st_size, current.st_mtime_ns):
                    raise ValueError('Evidence bytes changed during publication')
            manifest['files'].append({'path': name, 'size': info.st_size, 'sha256': digest.hexdigest()})
    manifest['archiveSHA256'] = sha(archive)
    atomic_json(destination / 'evidence-manifest.json', manifest)


def unpack_evidence(directory, destination):
    manifest = json.loads((directory / 'evidence-manifest.json').read_text())
    archive = directory / 'evidence.tar.gz'
    if sha(archive) != manifest['archiveSHA256']:
        raise ValueError('Evidence archive hash mismatch')
    expected = {item['path']: item for item in manifest['files']}
    if len(expected) != len(manifest['files']):
        raise ValueError('Duplicated evidence file')
    destination.mkdir(parents=True, exist_ok=False)
    seen = set()
    with tarfile.open(archive, 'r:gz') as bundle:
        for member in bundle:
            name = str(relative(member.name))
            if not member.isfile() or name in seen or name not in expected or member.size != expected[name]['size']:
                raise ValueError('Unexpected evidence archive member')
            target = destination / name
            target.parent.mkdir(parents=True, exist_ok=True)
            digest = hashlib.sha256()
            with bundle.extractfile(member) as stream, target.open('xb') as sink:
                for block in iter(lambda: stream.read(1024 * 1024), b''):
                    sink.write(block); digest.update(block)
            if digest.hexdigest() != expected[name]['sha256']:
                raise ValueError('Evidence file hash mismatch')
            seen.add(name)
    if seen != set(expected):
        raise ValueError('Incomplete evidence archive')
    return manifest


def verify_result(record, root, expected_identity, case, scale):
    if (record.get('schema') != 'nexgenvideo/native-case/1' or record.get('identity') != expected_identity
        or record.get('case') != case or record.get('scale') != scale
        or record.get('exitCode') != 0 or record.get('completed') is not True):
        return False
    if case == 'generationbatch':
        return (root / 'generation-batch-review.log').read_text().splitlines().count('SELFTEST_GENERATION_BATCH_REVIEW_OK') == 1
    rows = parse_events((root / f'scale-{round(scale * 100)}.log').read_text())
    return (rows == record.get('events') and validate_processes(case, rows, scale)
            and validate_case(case, rows, root, scale)[0])


def latest_native_jobs(expected):
    names = {('Native generationbatch' if case == 'generationbatch'
              else f'Native {case}-{round(scale * 100)}'): (case, scale) for case, scale in expected}
    latest = {}
    for attempt in range(1, int(os.environ['GITHUB_RUN_ATTEMPT']) + 1):
        page = 1
        seen = set()
        while True:
            jobs = api(f'/actions/runs/{os.environ["GITHUB_RUN_ID"]}/attempts/{attempt}/jobs?per_page=100&page={page}')['jobs']
            for job in jobs:
                name = job.get('name', '').split(' / ')[-1]
                if name not in names:
                    continue
                key = names[name]
                origin = job.get('run_attempt')
                if (type(origin) is not int or not 1 <= origin <= attempt
                    or type(job.get('id')) is not int or job['id'] <= 0):
                    raise ValueError('Native job has an invalid origin attempt or job identity')
                if key in seen:
                    raise ValueError('Duplicate native job for one case and scale')
                seen.add(key)
                previous = latest.get(key)
                if previous and previous[0] == origin and previous[1]['id'] != job['id']:
                    raise ValueError('Conflicting native jobs for one origin attempt')
                if not previous or previous[0] <= origin:
                    latest[key] = (origin, job)
            if len(jobs) < 100:
                break
            page += 1
    return latest


def summarize(artifacts, output, plan_file, identity_file, expected_identity_sha, remote=False):
    if sha(identity_file) != expected_identity_sha:
        raise ValueError('The expected qualification identity changed')
    plan = json.loads(plan_file.read_text()); identity = json.loads(identity_file.read_text())
    harness = execution_source(identity)
    if identity.get('schema') in {'nexgenvideo/native-input/2', 'nexgenvideo/native-input/3'} and (
            harness != os.environ['GITHUB_SHA'] or identity.get('validatorSHA256') != fingerprint()):
        raise ValueError('Qualification source or validator input changed')
    if sha(plan_file) != identity.get('planSHA256'):
        raise ValueError('The expected case/scale plan changed')
    expected = {(entry['case'], entry['scale']) for entry in plan['matrix']['include']}
    if plan['batch']:
        expected.add(('generationbatch', 0))
    latest = {}
    errors = []
    output.mkdir(parents=True, exist_ok=True)
    names = {('native-evidence-generationbatch' if case == 'generationbatch'
              else f'native-evidence-{case}-{round(scale * 100)}'): (case, scale) for case, scale in expected}
    if remote:
        sources = []
        page = 1
        while True:
            batch = api(f'/actions/runs/{os.environ["GITHUB_RUN_ID"]}/artifacts?per_page=100&page={page}')['artifacts']
            sources += [item for item in batch if item['name'].startswith('native-evidence-')]
            if len(batch) < 100:
                break
            page += 1
    else:
        sources = [{'name': path.name, 'path': path} for path in sorted(artifacts.iterdir()) if path.is_dir()]
    for source in sources:
        match = re.fullmatch(r'(.+)-a([1-9][0-9]*)', source['name'])
        if match is None or match[1] not in names or int(match[2]) > int(os.environ['GITHUB_RUN_ATTEMPT']):
            errors.append('Unexpected evidence artifact: ' + source['name'])
            continue
        key, attempt = names[match[1]], int(match[2])
        if key in latest and latest[key][0] == attempt:
            errors.append('Duplicate qualification: ' + source['name'])
        elif key not in latest or latest[key][0] < attempt:
            latest[key] = (attempt, source)
    jobs = latest_native_jobs(expected) if remote else {}
    results = []
    for case, scale in sorted(expected):
        item = latest.get((case, scale))
        valid = False
        job = jobs.get((case, scale))
        try:
            if remote and (not job or not item or job[0] != item[0]
                or job[1].get('run_id') != int(os.environ['GITHUB_RUN_ID'])
                or job[1].get('head_sha') != harness or job[1].get('status') != 'completed'
                or job[1].get('conclusion') != 'success'):
                raise ValueError('The latest native job did not pass with this exact evidence attempt')
            if item:
                with tempfile.TemporaryDirectory(prefix='native-case-', dir=output) as temporary:
                    temporary = Path(temporary)
                    source = item[1]
                    if remote:
                        if (source.get('expired') is not False
                            or source.get('workflow_run', {}).get('id') != int(os.environ['GITHUB_RUN_ID'])
                            or source.get('workflow_run', {}).get('head_sha') != harness
                            or type(source.get('id')) is not int or source['id'] <= 0
                            or not re.fullmatch(r'sha256:[0-9a-f]{64}', source.get('digest', ''))):
                            raise ValueError('Evidence artifact has a different source or is expired')
                        archive = temporary / 'transfer.zip'
                        download_artifact(source['id'], source['digest'], archive)
                        publication = temporary / 'publication'; publication.mkdir()
                        extract_transfer(archive, publication, {'evidence.tar.gz', 'evidence-manifest.json'})
                    else:
                        publication = source['path']
                    target = temporary / 'extracted'
                    manifest = unpack_evidence(publication, target)
                    if (manifest['case'] != case or manifest['scale'] != scale or manifest['identity'] != identity
                        or manifest['runID'] != int(os.environ['GITHUB_RUN_ID']) or manifest['attempt'] != item[0]):
                        raise ValueError('Evidence has a different case, runtime or origin attempt')
                    record = json.loads((target / 'case-result.json').read_text())
                    valid = verify_result(record, target, identity, case, scale)
        except (KeyError, ValueError, OSError, TypeError, tarfile.TarError, zipfile.BadZipFile) as error:
            errors.append(f'{case}/{scale}: {error}')
        results.append({'case': case, 'scale': scale, 'completed': valid,
                        'originAttempt': item[0] if item else None, 'originRunID': int(os.environ['GITHUB_RUN_ID']),
                        'originJobID': job[1].get('id') if job else None})
    complete = not errors and len(results) == len(expected) and all(row['completed'] for row in results)
    report = {'schema': 'nexgenvideo/native-summary/1', 'identity': identity, 'completed': complete,
              'fullWorkspaceAcceptance': plan['fullWorkspaceRequested'] and complete, 'results': results, 'errors': errors}
    atomic_json(output / 'result.json', report)
    if target := os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(target, 'a') as stream:
            stream.write('| Native case | Scale | Result | Origin attempt |\n|---|---:|---|---:|\n')
            for row in results:
                stream.write(f"| {row['case']} | {row['scale']} | {'PASS' if row['completed'] else 'FAIL / missing'} | {row['originAttempt']} |\n")
    return 0 if complete else 1


def main():
    from retained_packaging import consumer_arguments, argument_selectors
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    plan = sub.add_parser('plan'); plan.add_argument('--scope', default='all'); plan.add_argument('--case', default='')
    plan.add_argument('--scale', default='all'); plan.add_argument('--output', type=Path, required=True)
    resolver = sub.add_parser('resolve'); resolver.add_argument('--run-id', type=int, required=True)
    resolver.add_argument('--artifact', default='workspace-ui-app'); resolver.add_argument('--artifact-id', type=int)
    resolver.add_argument('--identity', type=Path, required=True)
    resolver.add_argument('--product-source', default=''); resolver.add_argument('--source-proof', type=Path)
    resolver.add_argument('--source-proof-sha', default=''); resolver.add_argument('--source-run', type=int, default=0)
    resolver.add_argument('--source-artifact', type=int, default=0)
    consumer_arguments(resolver)
    validate = sub.add_parser('validate-inputs')
    consumer_arguments(validate)
    for name in ('artifact', 'run-id', 'product-source', 'source-run', 'unit-filter'):
        validate.add_argument('--' + name, default='')
    bpy = sub.add_parser('resolve-bpy-followup'); bpy.add_argument('--run-id', type=int, required=True)
    bpy.add_argument('--identity', type=Path, required=True)
    for name in ('prepare', 'verify-runtime', 'verify-installed-runtime', 'download-runtime'):
        command = sub.add_parser(name); command.add_argument('directory', type=Path); command.add_argument('identity', type=Path)
        if name == 'verify-runtime': command.add_argument('identity_sha')
    pack = sub.add_parser('archive'); pack.add_argument('directory', type=Path); pack.add_argument('identity', type=Path)
    pack.add_argument('case'); pack.add_argument('scale', type=float); pack.add_argument('destination', type=Path)
    summary = sub.add_parser('summary'); summary.add_argument('artifacts', type=Path); summary.add_argument('output', type=Path)
    summary.add_argument('plan', type=Path); summary.add_argument('identity', type=Path); summary.add_argument('identity_sha'); summary.add_argument('--remote', action='store_true')
    args = parser.parse_args()
    if args.command == 'plan':
        value = selection(args.scope, args.case, args.scale); atomic_json(args.output, value)
        outputs({'matrix': value['matrix'], 'native': bool(value['matrix']['include']), 'batch': value['batch']})
    elif args.command == 'validate-inputs': validate_inputs(args.artifact, args.run_id, args.product_source, args.source_run, args.unit_filter,
                                                         packaging=argument_selectors(args))
    elif args.command == 'resolve': resolve(args.run_id, args.artifact, args.artifact_id, args.identity,
        product_source=args.product_source, proof_directory=args.source_proof, proof_sha=args.source_proof_sha,
        source_run=args.source_run, source_artifact=args.source_artifact, packaging=argument_selectors(args))
    elif args.command == 'resolve-bpy-followup': resolve_bpy_followup(args.run_id, args.identity)
    elif args.command == 'prepare': prepare(args.directory, args.identity)
    elif args.command == 'verify-runtime': verify_runtime(args.directory, args.identity, args.identity_sha)
    elif args.command == 'verify-installed-runtime': verify_installed_runtime(args.directory, args.identity)
    elif args.command == 'download-runtime': download_runtime(args.identity, args.directory)
    elif args.command == 'archive': archive_evidence(args.directory, args.identity, args.case, args.scale, args.destination)
    else: return summarize(args.artifacts, args.output, args.plan, args.identity, args.identity_sha, args.remote)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
