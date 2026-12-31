"""Plan, bind and preserve independently resumable native qualifications."""
import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
import subprocess
import sys
import tarfile
import tempfile
import urllib.request
import zipfile

from workspace_native_case import atomic_json, validate_processes
from workspace_native_evidence import validate_case
from workspace_ui_acceptance import ALL_CASES, ACCEPTANCE_SCOPES, SCALES, case_scales, parse_events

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


def require_selected(names, allowed, scope, expected):
    repeated = sorted({name for name in names if names.count(name) > 1})
    unknown = [name for name in names if name not in allowed]
    if repeated:
        raise ValueError('Repeated native selection: ' + ', '.join(repeated))
    if unknown:
        raise ValueError(f'Not in the selected scope {scope}: {", ".join(map(repr, unknown))}; expected only {expected}')


def selection(scope, case='', scale='all'):
    choices = {'generationbatch': (), **ACCEPTANCE_SCOPES, **{name: (name,) for name in ALL_CASES}}
    if scope not in choices:
        raise ValueError('Unknown native scope: ' + scope)
    scales = SCALES if scale == 'all' else (float(scale),)
    if not scales or any(value not in SCALES for value in scales):
        raise ValueError(f'Unknown native interface scale {scale}; expected all, 1, 1.25 or 1.5')
    full = scope == 'all' and not case and scale == 'all'
    batch = scope == 'generationbatch' or full
    cases = choices[scope]
    if case:
        from workspace_ui_sections import SECTIONS, parse
        selected = [name.strip() for name in case.split(',')]
        if any(re.fullmatch(r'[\w.]+-(100|125|150)', name) for name in selected):
            eligible = {entry['id']: entry for entry in selection(scope)['matrix']['include']}
            # A whole-case id of a migrated case names all its sections at that scale.
            named = []
            for name in selected:
                parsed = parse(name)
                if parsed and parsed[1] is None and parsed[0] in SECTIONS:
                    sections = [row_id for row_id, row in eligible.items()
                                if row['case'] == parsed[0] and str(round(row['scale'] * 100)) == parsed[2]]
                    if not sections:
                        raise ValueError('The selected scale omits a requested native case: ' + name)
                    named += sections
                else:
                    named.append(name)
            if scale != 'all':
                raise ValueError(f'IDs such as {named[0]} already name their scale; leave the scale at all')
            require_selected(named, eligible, scope, 'case-scale or section IDs')
            entries = [eligible[name] for name in named]
            return {'matrix': {'include': entries}, 'batch': False, 'fullWorkspaceRequested': False,
                    'scope': scope, 'cases': list(dict.fromkeys(row['case'] for row in entries)),
                    'scales': sorted({row['scale'] for row in entries})}
        allowed = set(cases)
        if scope in {'all', 'generationbatch'} and scale == 'all':
            allowed.add('generationbatch')
        require_selected(selected, allowed, scope, 'case names')
        batch = 'generationbatch' in selected
        cases = tuple(name for name in selected if name != 'generationbatch')
    from workspace_ui_sections import entries as case_entries
    entries = [row for name in cases for value in scales if value in case_scales(name) for row in case_entries(name, value)]
    omitted = [name for name in cases if name not in {entry['case'] for entry in entries}]
    if omitted and (case or not entries):
        raise ValueError('The selected scale omits a requested native case: ' + ', '.join(
            f'{name} runs at {", ".join(f"{value:g}" for value in case_scales(name))}' for name in omitted))
    return {'matrix': {'include': entries}, 'batch': batch, 'fullWorkspaceRequested': full,
            'scope': scope, 'cases': list(cases), 'scales': list(scales)}


LANES = 2
# Median seconds per case of its latest passed native runs, for entries without a measurement of their own.
MEASURED_SECONDS = {'filmreview': 1611, 'hoststates': 1052, 'corefilmreview': 803, 'performance': 491,
                    'frames': 420, 'genericnle': 552, 'appnle': 248, 'performanceroles': 369, 'storyboard': 80, 'generationbatch': 60,
                    'decisions': 40, 'planning': 37, 'aienhanced': 37, 'animatedstill': 35,
                    'framecontinuation': 35, 'nativeextension': 35, 'medialibrary': 33, 'embeddedtools': 22,
                    'ledger': 40, 'chronologynegative': 32, 'analysis': 31, 'modelchoice': 25, 'workspace': 19,
                    'phasestates': 12, 'provenance': 7}
DIALOG_CASES = frozenset({'aienhanced', 'analysis', 'animatedstill', 'appnle', 'captionrevision', 'corefilmreview', 'exportformats',
                          'exportrecovery', 'filmreview', 'framecontinuation', 'frames', 'genericnle', 'hoststates', 'layeredtimeline',
                          'mediabrowser', 'medialibrary', 'nativeextension', 'performance', 'performanceroles'})
BIBLE_CASES = frozenset({'embeddedtools', 'corefilmreview', 'filmreview', 'performance', 'performanceroles'})
MODEL_CASES = frozenset({'filmreview', 'performance'})
TEARDOWN_SECONDS = 20
# Start (90 s) and finish (50 s) of one file dialog test.
DIALOG_SESSION_SECONDS = 140
# Crash reports (45 s), unified log (60 s) and one file dialog test around the inner limit.
ENTRY_GRACE_SECONDS = 300
MODEL_LIMIT_SECONDS = 1200
SWEEP_TERM_SECONDS = 10
SWEEP_KILL_SECONDS = 5
SWEEP_LIST_SECONDS = 30
# A process query that starts at the end of a wait may still take this long.
SWEEP_QUERY_SECONDS = 1
SWEEP_SECONDS = SWEEP_LIST_SECONDS + SWEEP_TERM_SECONDS + SWEEP_KILL_SECONDS + 2 * SWEEP_QUERY_SECONDS
STOP_SECONDS = 10
PREFERENCE_SECONDS = 60
ARCHIVE_SECONDS = 180
# Per entry outside its own limit: a sweep before and after, one for Dictation, TERM and KILL of a hung case, and its evidence archive.
ENTRY_OVERHEAD_SECONDS = 3 * SWEEP_SECONDS + 2 * STOP_SECONDS + ARCHIVE_SECONDS
# Runtime restore (45), setup (8), file dialog restore and parser environment (10), upload (2).
LANE_PREPARATION_MINUTES = 65


def inner_limit(case, section=None):
    from workspace_native_case import BATCH_LIMIT_SECONDS, timeout_for
    if section is not None:
        return timeout_for(case, section) + TEARDOWN_SECONDS
    if case == 'generationbatch':
        return BATCH_LIMIT_SECONDS + TEARDOWN_SECONDS
    if case == 'generationrecovery':
        import generation_recovery_acceptance as generation
        return len(generation.STAGES) * (generation.STAGE_LIMIT_SECONDS + TEARDOWN_SECONDS)
    if case == 'exportrecovery':
        import export_recovery_acceptance as export
        return (export.PREPARE_LIMIT_SECONDS + export.STAGE_LIMIT_SECONDS + len(export.STAGES) * TEARDOWN_SECONDS
                + (len(export.STAGES) - 1) * DIALOG_SESSION_SECONDS)
    return timeout_for(case) + TEARDOWN_SECONDS


def entry_ceiling(case, section=None):
    return (inner_limit(case, section) + ENTRY_GRACE_SECONDS + ENTRY_OVERHEAD_SECONDS
            + (MODEL_LIMIT_SECONDS if case in MODEL_CASES else 0) + (PREFERENCE_SECONDS if case == 'generationbatch' else 0))


# A section without a measurement: it prepares its project without clicks (about a minute) before its own native part.
SECTION_SECONDS = 150
# Median seconds per section over its 10 to 18 passed runs up to run 52745210255.
MEASURED_SECTIONS = {
    'corefilmreview': {'startup': 18, 'storyboard': 40, 'shotplanning': 38, 'references': 116, 'shotlist': 100,
                       'prerender': 58, 'take': 144, 'film': 211, 'reopen': 139},
    'filmreview': {'startup': 125, 'storyboard': 47, 'shotplanning': 46, 'audio': 50, 'references': 150, 'shotlist': 59,
                   'prerender': 97, 'take': 179, 'film': 318, 'cover': 169, 'reopen': 190},
    'performance': {'shotlist': 59, 'prerender': 101, 'take': 190, 'alignment': 190, 'film': 414, 'reopen': 244},
    'planning': {'documents': 20, 'script': 5, 'storyboard': 7, 'board': 5}}


# Entry seconds measured with the current code: 150 % in run 49781740883, the other scales in run 49689865214.
ENTRY_SECONDS = {'filmreview-150': 1215, 'hoststates-150': 866, 'performanceroles-150': 349,
                 'performanceroles-100': 333, 'planning-100': 31, 'planning-125': 38, 'planning-150': 50}
# A long case at 100 % without its own measurement: its 150 % time scaled as performanceroles measured (333 / 359).
LONG_100_RATIO = 0.925


def entry_seconds(row):
    """Expected seconds of one entry: its own measurement, else its case's; an unmeasured case counts with its ceiling."""
    from workspace_ui_acceptance import LONG_CASES
    if row.get('section'):
        return MEASURED_SECTIONS.get(row['case'], {}).get(row['section'], SECTION_SECONDS)
    if row['id'] in ENTRY_SECONDS:
        return ENTRY_SECONDS[row['id']]
    if row['case'] in LONG_CASES and row['scale'] == 1.0 and row['case'] + '-150' in ENTRY_SECONDS:
        return round(ENTRY_SECONDS[row['case'] + '-150'] * LONG_100_RATIO)
    if row['case'] + '-150' in ENTRY_SECONDS:
        return ENTRY_SECONDS[row['case'] + '-150']
    return MEASURED_SECONDS.get(row['case'], inner_limit(row['case']))


def assign_lanes(value, count=LANES):
    rows = [dict(row) for row in value['matrix']['include']]
    if value['batch']:
        rows.append({'id': 'generationbatch', 'case': 'generationbatch', 'scale': 0})
    # Longest first onto the least loaded lane; an unmeasured case counts with its whole ceiling.
    estimate = entry_seconds
    loads = [[0, number, []] for number in range(1, count + 1)]
    for row in sorted(rows, key=lambda row: (-estimate(row), row['id'])):
        lane = min(loads, key=lambda item: (item[0], item[1]))
        lane[0] += estimate(row); lane[2].append(row)
    # The batch switches the global keyboard navigation default on, so no other entry of its lane runs after it.
    for lane in loads:
        lane[2].sort(key=lambda row: row['case'] == 'generationbatch')
    return [{'lane': number, 'entries': entries, 'estimatedSeconds': load,
             'timeoutMinutes': LANE_PREPARATION_MINUTES + -(-sum(entry_ceiling(row['case'], row.get('section')) for row in entries) // 60)}
            for load, number, entries in loads if entries]


def native_plan(scope, case='', scale='all'):
    value = selection(scope, case, scale)
    value['lanes'] = assign_lanes(value)
    return value


def lane_matrix(value):
    return {'include': [{'lane': lane['lane'], 'entries': ','.join(row['id'] for row in lane['entries']),
                         'timeout': lane['timeoutMinutes'],
                         'dialog': any(row['case'] in DIALOG_CASES for row in lane['entries']),
                         'bible': any(row['case'] in BIBLE_CASES for row in lane['entries'])}
                        for lane in value['lanes']]}


def api(path):
    request = urllib.request.Request('https://api.github.com/repos/' + REPOSITORY + path,
        headers={'Accept': 'application/vnd.github+json', 'Authorization': 'Bearer ' + os.environ['GH_TOKEN'],
                 'X-GitHub-Api-Version': '2022-11-28'})
    with urllib.request.urlopen(request, timeout=30) as response:
        return json.load(response)


def require_artifact(run, artifact, source_sha, run_id, name):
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


def validate_inputs(artifact, run_id, product_source, source_run, unit_filter):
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


BUILT_INPUT_FIELDS = {
    'schema', 'sourceSHA', 'runtimeRunID', 'runtimeArtifactID', 'runtimeArtifactDigest', 'runtimeArtifactName',
    'validatorSHA256', 'sourceComposition', 'runtimeReceiptsArtifactID', 'runtimeReceiptsArtifactDigest',
    'sourceReuse', 'sourceReuseSHA256', 'planSHA256', 'archiveSHA256', 'appTreeSHA256', 'runtimeInputSHA256',
    'sourceReceiptSHA256', 'sourceArchiveSHA256', 'sourceManifestSHA256', 'sourceClosure'}


def execution_source(identity):
    if identity.get('schema') == 'nexgenvideo/native-input/2':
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
    if set(identity) - BUILT_INPUT_FIELDS:
        raise ValueError('Runtime identity carries fields outside its schema')
    return identity['sourceSHA']


RECEIPTS_ARTIFACT = 'workspace-ui-receipts'


def require_receipts_artifact(artifact, source_sha, run_id):
    if (artifact.get('name') != RECEIPTS_ARTIFACT or artifact.get('expired') is not False
        or run_id != int(os.environ['GITHUB_RUN_ID'])
        or artifact.get('workflow_run', {}).get('id') != run_id
        or artifact.get('workflow_run', {}).get('head_sha') != source_sha
        or not re.fullmatch(r'sha256:[0-9a-f]{64}', artifact.get('digest', ''))
        or type(artifact.get('id')) is not int or artifact['id'] <= 0):
        raise ValueError('Runtime receipts must come from this run and source')


def resolve(run_id, name, artifact_id, destination, *, product_source='', proof_directory=None,
            proof_sha='', source_run=0, source_artifact=0, receipts_artifact_id=0):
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
    require_artifact(run, artifact, source_sha, run_id, name)
    identity = {'schema': 'nexgenvideo/native-input/1', 'sourceSHA': source_sha, 'runtimeRunID': run_id,
                'runtimeArtifactID': artifact['id'], 'runtimeArtifactDigest': artifact['digest'],
                'runtimeArtifactName': name, 'validatorSHA256': fingerprint()}
    if composition is not None:
        identity['sourceComposition'] = composition
    if receipts_artifact_id:
        # Only an app built in this run hands over its receipts; the lanes bind the large bytes to them.
        if product_source or name != 'workspace-ui-app':
            raise ValueError('Runtime receipts are only valid for an app built in this run')
        receipts = api('/actions/artifacts/' + str(receipts_artifact_id))
        require_receipts_artifact(receipts, source_sha, run_id)
        identity.update(runtimeReceiptsArtifactID=receipts['id'], runtimeReceiptsArtifactDigest=receipts['digest'])
    if product_source:
        from verify_diagnostic_candidate import verify_signed_desktop
        if name != 'workspace-ui-app':
            raise ValueError('Retained desktop requires the release workspace runtime')
        subprocess.run(['git', 'merge-base', '--is-ancestor', source_sha, 'HEAD'], check=True, timeout=30)
        subprocess.run(['git', 'diff', '--exit-code', 'HEAD', '--'], check=True, stdout=subprocess.DEVNULL, timeout=30)
        changed = subprocess.check_output(['git', 'diff', '--no-renames', '--name-only', '-z', source_sha, 'HEAD'], timeout=30).decode()
        jobs = api(f'/actions/runs/{run_id}/attempts/{run["run_attempt"]}/jobs?per_page=100')
        mounted = verify_signed_desktop(run, jobs, artifact, run_id, source_sha, artifact['id'],
                              artifact['digest'].removeprefix('sha256:'), list(filter(None, changed.split('\0'))))
        if mounted is not None:
            identity['mountedInternalImage'] = mounted
        producer = next(job for job in jobs['jobs'] if job['name'] == 'release')
        identity.update(schema='nexgenvideo/native-input/2', harnessSourceSHA=harness,
            retainedRelease={'productSourceSHA': source_sha, 'harnessSourceSHA': harness,
                'producerRunID': run_id, 'producerAttempt': run['run_attempt'], 'producerJobID': producer['id'],
                'runtimeArtifactID': artifact['id'], 'runtimeArtifactDigest': artifact['digest'],
                'changedHarnessPaths': sorted(filter(None, changed.split('\0')))})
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


def download_artifact(artifact_id, expected_digest, archive):
    import retained_app_test_products as retained
    artifact = retained.api(f'actions/artifacts/{artifact_id}')
    if artifact.get('id') != artifact_id or artifact.get('digest') != expected_digest:
        raise ValueError('GitHub names another digest for the exact artifact')
    retained.download(artifact, archive)


def extract_transfer(archive, directory, expected, *, required=None):
    with zipfile.ZipFile(archive) as bundle:
        members = [item for item in bundle.infolist()
                   if not (item.is_dir() and any(name.startswith(item.filename) for name in expected))]
        names = [item.filename for item in members]
        if (len(set(names)) != len(names) or not set(names) <= expected
                or not (required if required is not None else expected) <= set(names)):
            raise ValueError('The artifact transfer contains unexpected files')
        for member in members:
            if member.is_dir() or stat.S_IFMT(member.external_attr >> 16) not in {0, stat.S_IFREG}:
                raise ValueError('The artifact transfer contains a link or special member')
            target = directory / relative(member.filename)
            target.parent.mkdir(parents=True, exist_ok=True)
            with bundle.open(member) as source, target.open('xb') as sink:
                for block in iter(lambda: source.read(1024 * 1024), b''):
                    sink.write(block)


RUNTIME_FILES = frozenset({'workspace-ui.tar.gz', 'workspace-ui-input.json', 'bpy-source-receipt.json'})
RECEIPT_FILES = frozenset({'workspace-ui-input.json', 'bpy-source-receipt.json'})


def download_runtime(identity_file, directory):
    identity = json.loads(identity_file.read_text())
    directory.mkdir(parents=True, exist_ok=True)
    archive = directory.parent / 'native-runtime-transfer.zip'
    if 'runtimeReceiptsArtifactID' in identity:
        # The app bytes stay with the build artifact; every lane binds them to these receipts.
        download_artifact(identity['runtimeReceiptsArtifactID'], identity['runtimeReceiptsArtifactDigest'], archive)
        extract_transfer(archive, directory, set(RECEIPT_FILES))
        runtime_receipt(directory, identity, archive=False)
        return
    download_artifact(identity['runtimeArtifactID'], identity['runtimeArtifactDigest'], archive)
    extract_transfer(archive, directory, set(RUNTIME_FILES))
    runtime_receipt(directory, identity)


def download_app(directory, identity_file, expected_identity):
    """The app every lane exercises; its bytes are checked against the frozen identity before anything is unpacked."""
    if sha(identity_file) != expected_identity:
        raise ValueError('The immutable native identity changed')
    identity = json.loads(identity_file.read_text())
    directory.mkdir(parents=True, exist_ok=True)
    archive = directory.parent / 'native-app-transfer.zip'
    download_artifact(identity['runtimeArtifactID'], identity['runtimeArtifactDigest'], archive)
    extract_transfer(archive, directory, set(RUNTIME_FILES))
    archive.unlink()


def runtime_receipt(directory, identity, archive=True):
    receipt = json.loads((directory / 'workspace-ui-input.json').read_text())
    if (not isinstance(receipt, dict)
        or set(receipt) != {'schema', 'sourceSHA', 'archiveSHA256', 'appTreeSHA256'}
        or receipt['schema'] != 'nexgenvideo/workspace-ui-input/1'
        or receipt['sourceSHA'] != identity['sourceSHA']
        or not all(isinstance(receipt[key], str) and re.fullmatch('[a-f0-9]{64}', receipt[key])
                   for key in ('archiveSHA256', 'appTreeSHA256'))
        or (archive and receipt['archiveSHA256'] != sha(directory / 'workspace-ui.tar.gz'))):
        raise ValueError('The runtime producer receipt does not bind this source and archive')
    return receipt


def in_run_source(directory, identity, identity_file):
    """Carry over the build job's full validation of the pinned source pair in this run."""
    from consume_bpy_distributable_source import LOCK_PATH, public_asset, qualified_handoff
    if identity.get('schema') != 'nexgenvideo/native-input/1' or 'retainedRelease' in identity:
        raise ValueError('Only an app built in this run carries its source validation over')
    raw = (directory / 'bpy-source-receipt.json').read_bytes()
    public = public_asset(json.loads(LOCK_PATH.read_text()))
    receipt = qualified_handoff(json.loads(raw), public, identity['sourceSHA'])
    evidence = {'schema': 'nexgenvideo/bpy-source-in-run/1', 'state': 'VALIDATED_BY_RUN_BUILD',
                'semanticSourceValidationPerformed': True, 'validatedByJob': 'build', 'consumerSourceSHA': identity['sourceSHA'],
                'receiptSHA256': hashlib.sha256(raw).hexdigest(), 'publicSourceAsset': public,
                'validation': receipt['validation'], 'origin': receipt['origin'],
                'receiptsArtifactID': identity['runtimeReceiptsArtifactID'],
                'receiptsArtifactDigest': identity['runtimeReceiptsArtifactDigest'],
                'runID': os.environ['GITHUB_RUN_ID'], 'attempt': os.environ['GITHUB_RUN_ATTEMPT']}
    path = identity_file.parent / 'bpy-source-in-run.json'
    if path.exists() or path.is_symlink():
        raise ValueError('Source validation evidence destination is occupied')
    atomic_json(path, evidence)
    identity['sourceReuse'] = evidence
    identity['sourceReuseSHA256'] = sha(path)
    return receipt


def prepare(directory, identity_file):
    identity = json.loads(identity_file.read_text())
    folded = 'runtimeReceiptsArtifactID' in identity
    if folded:
        qualified = in_run_source(directory, identity, identity_file)
    else:
        from consume_bpy_distributable_source import consume, verify_reuse
        qualified = consume(directory / 'qualified-source', identity['sourceSHA'], directory / 'bpy-source-receipt.json')
        if (directory / 'qualified-source/bpy-source-consumer-reused.json').exists():
            path = identity_file.parent / 'bpy-source-consumer-reused.json'
            identity['sourceReuse'] = verify_reuse(directory / 'qualified-source', identity['sourceSHA'], path)
            identity['sourceReuseSHA256'] = sha(path)
    validation = qualified['validation']
    receipt = runtime_receipt(directory, identity, archive=not folded)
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
    present = list(directory.iterdir())
    if ({path.name for path in present} != RUNTIME_FILES
            or any(path.is_symlink() or not path.is_file() for path in present)):
        raise ValueError('The native runtime transfer contains unexpected files')
    if sha(directory / 'workspace-ui.tar.gz') != identity['archiveSHA256']:
        raise ValueError('The immutable native runtime changed')
    if (sha(directory / 'workspace-ui-input.json') != identity['runtimeInputSHA256']
            or sha(directory / 'bpy-source-receipt.json') != identity['sourceReceiptSHA256']):
        raise ValueError('The native runtime receipts changed')
    if runtime_receipt(directory, identity)['appTreeSHA256'] != identity['appTreeSHA256']:
        raise ValueError('The native runtime receipt names another app tree')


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


class TimedReader:
    """Hands a file to the archive until the time reserved for the archive is used up."""
    def __init__(self, stream, deadline):
        self.stream, self.deadline = stream, deadline

    def read(self, size=-1):
        import time
        if time.monotonic() >= self.deadline:
            raise TimeoutError(f'The evidence archive exceeded its {ARCHIVE_SECONDS} seconds')
        return self.stream.read(size)


def archive_evidence(directory, identity_file, case, scale, destination, section=None):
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
                            'identity': identity, 'completed': False, 'exitCode': None, 'error': 'Native process did not finish',
                            **({'section': section} if section else {})})
    manifest = {'schema': 'nexgenvideo/native-evidence/1', 'identity': identity, 'case': case, 'scale': scale,
                'runID': int(os.environ['GITHUB_RUN_ID']), 'attempt': int(os.environ['GITHUB_RUN_ATTEMPT']), 'files': []}
    if section is not None:
        manifest['section'] = section
    import time
    deadline = time.monotonic() + ARCHIVE_SECONDS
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
                timed = TimedReader(stream, deadline)
                for block in iter(lambda: timed.read(1024 * 1024), b''):
                    digest.update(block)
                stream.seek(0)
                entry = tarfile.TarInfo(name); entry.size = info.st_size; entry.mode = 0o644
                bundle.addfile(entry, timed)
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


def verify_result(record, root, expected_identity, case, scale, section=None):
    if (record.get('schema') != 'nexgenvideo/native-case/1' or record.get('identity') != expected_identity
        or record.get('case') != case or record.get('scale') != scale or record.get('section') != section
        or record.get('exitCode') != 0 or record.get('completed') is not True):
        return False
    if case == 'generationbatch':
        return (root / 'generation-batch-review.log').read_text().splitlines().count('SELFTEST_GENERATION_BATCH_REVIEW_OK') == 1
    rows = parse_events((root / f'scale-{round(scale * 100)}.log').read_text())
    if section is not None:
        from production_section_evidence import validate_section
        return rows == record.get('events') and validate_processes(case, rows, scale) and validate_section(case, section, rows, root, scale)[0]
    return (rows == record.get('events') and validate_processes(case, rows, scale)
            and validate_case(case, rows, root, scale)[0])


def lane_processes(roots, limit=SWEEP_LIST_SECONDS):
    """Processes of this lane's app, XCTest or entry paths, never this runner itself or its ancestors."""
    listing = subprocess.run(['/bin/ps', '-axww', '-o', 'pid=,ppid=,command='], stdin=subprocess.DEVNULL,
                             capture_output=True, text=True, timeout=limit, check=True).stdout
    parents, rows = {}, []
    for line in listing.splitlines():
        parts = line.split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            parents[int(parts[0])] = int(parts[1]); rows.append((int(parts[0]), parts[2]))
    ancestors, cursor = set(), os.getpid()
    while cursor > 0 and cursor not in ancestors:
        ancestors.add(cursor); cursor = parents.get(cursor, 0)
    return [(pid, command) for pid, command in rows
            if pid not in ancestors and any(root in command for root in roots)]


def stop_leftovers(roots, phase):
    import signal
    import time
    found = lane_processes(roots)
    records = [{'pid': pid, 'command': command[:400], 'phase': phase, 'signal': 'TERM'} for pid, command in found]
    for record in records:
        try:
            os.kill(record['pid'], signal.SIGTERM)
        except ProcessLookupError:
            record['signal'] = None
    deadline = time.monotonic() + SWEEP_TERM_SECONDS
    left = lambda: max(SWEEP_QUERY_SECONDS, deadline - time.monotonic())
    remaining = [record for record in records if record['signal']]
    while remaining and time.monotonic() < deadline:
        time.sleep(0.2)
        try:
            alive = {pid for pid, _ in lane_processes(roots, left())}
        except subprocess.TimeoutExpired:
            continue  # Unknown counts as alive.
        remaining = [record for record in remaining if record['pid'] in alive]
    for record in remaining:
        try:
            os.kill(record['pid'], signal.SIGKILL); record['signal'] = 'KILL'
        except ProcessLookupError:
            pass
    # A killed process stays listed until it is reaped.
    deadline = time.monotonic() + SWEEP_KILL_SECONDS
    while lane_processes(roots, left()):
        if time.monotonic() >= deadline:
            raise RuntimeError('A native process of this lane survived SIGKILL')
        time.sleep(0.2)
    return records


# macOS Dictation (com.apple.inputmethod.ironwood) keeps its window above every later app until its process ends.
DICTATION = '/DictationIM.app/Contents/MacOS/'


def end_dictation():
    """Ends a Dictation process an earlier entry left on this machine; macOS starts a new one, without a window, on demand."""
    import signal
    import time
    ended = [pid for pid, _ in lane_processes([DICTATION])]
    waiting = ended
    for sent, limit in ((signal.SIGTERM, SWEEP_TERM_SECONDS), (signal.SIGKILL, SWEEP_KILL_SECONDS)):
        for pid in waiting:
            try:
                os.kill(pid, sent)
            except ProcessLookupError:
                pass
            except PermissionError:
                raise RuntimeError(f'Dictation process {pid} belongs to another user') from None
        deadline = time.monotonic() + limit
        while waiting and time.monotonic() < deadline:
            time.sleep(0.2)
            try:
                alive = {pid for pid, _ in lane_processes([DICTATION], max(SWEEP_QUERY_SECONDS, deadline - time.monotonic()))}
            except subprocess.TimeoutExpired:
                continue  # Unknown counts as alive.
            waiting = [pid for pid in waiting if pid in alive]
    if waiting:
        raise RuntimeError('Dictation from an earlier entry could not be ended')
    return ended


def provide_models(cache, home, limit):
    import shutil
    import time
    deadline = time.monotonic() + limit
    left = lambda: deadline - time.monotonic()
    if not (cache / 'Library').exists():
        cache.mkdir(parents=True, exist_ok=True)
        subprocess.run([sys.executable, str(ROOT / 'scripts/analysis_models.py'), 'provide', str(cache)],
                       stdin=subprocess.DEVNULL, check=True, timeout=left())
    try:
        subprocess.run(['/bin/cp', '-c', '-R', str(cache / 'Library'), str(home)], stdin=subprocess.DEVNULL,
                       check=True, timeout=left())
    except (OSError, subprocess.SubprocessError):
        shutil.rmtree(home / 'Library', ignore_errors=True)
        subprocess.run(['/bin/cp', '-R', str(cache / 'Library'), str(home)], stdin=subprocess.DEVNULL, check=True, timeout=left())
    # The installer accepts the copies only after their pinned size and SHA-256 check in this home.
    subprocess.run([sys.executable, str(ROOT / 'scripts/analysis_models.py'), 'provide', str(home)],
                   stdin=subprocess.DEVNULL, check=True, timeout=left())


def run_entry(row, executable, identity_file, root, publication, bible_python, cache, roots):
    import shutil
    import signal
    import time
    case, scale, section = row['case'], row['scale'], row.get('section')
    base = root / row['id']
    home, evidence = base / 'home', base / 'evidence'
    temporary, scoped = None, [*roots, str(home), str(evidence)]
    result = {'id': row['id'], 'case': case, 'scale': scale, 'exitCode': None, 'elapsedSeconds': None,
              'manifestSHA256': None, 'leftoverProcesses': []}
    if section is not None:
        result['section'] = section
    started = time.monotonic()
    try:
        home.mkdir(parents=True); evidence.mkdir()
        temporary = Path(tempfile.mkdtemp(prefix='ngv-', dir='/tmp'))
        scoped.append(str(temporary))
        environment = {**os.environ, 'HOME': str(home), 'CFFIXED_USER_HOME': str(home), 'TMPDIR': str(temporary) + '/',
                       'NGV_NATIVE_IDENTITY_FILE': str(identity_file)}
        result['leftoverProcesses'] += stop_leftovers(scoped, 'before')
        result['endedDictation'] = end_dictation()
        if case in MODEL_CASES:
            provide_models(cache, home, MODEL_LIMIT_SECONDS)
        if case == 'generationbatch':
            subprocess.run(['defaults', 'write', '-g', 'AppleKeyboardUIMode', '-int', '2'], env=environment,
                           stdin=subprocess.DEVNULL, check=True, timeout=PREFERENCE_SECONDS)
            command = [sys.executable, str(ROOT / 'scripts/workspace_native_case.py'), str(executable), str(evidence)]
        else:
            python = bible_python if case in BIBLE_CASES else sys.executable
            if case in BIBLE_CASES and not python:
                raise ValueError('The typed Bible parser environment is required for ' + case)
            command = [str(python), str(ROOT / 'scripts/workspace_ui_acceptance.py'), str(executable), str(evidence),
                       '--case', case, '--scale', str(scale)] + (['--section', section] if section else [])
        process = subprocess.Popen(command, stdin=subprocess.DEVNULL, env=environment, start_new_session=True)
        try:
            result['exitCode'] = process.wait(timeout=inner_limit(case, section) + ENTRY_GRACE_SECONDS)
        except subprocess.TimeoutExpired:
            for sent in (signal.SIGTERM, signal.SIGKILL):
                try:
                    os.killpg(process.pid, sent)
                except ProcessLookupError:
                    break
                try:
                    process.wait(timeout=STOP_SECONDS); break
                except subprocess.TimeoutExpired:
                    continue
            result['exitCode'] = 124
    except Exception as error:  # One entry's failure must never stop the lane's other entries.
        result['error'] = str(error)
        if result['exitCode'] in (None, 0):
            result['exitCode'] = 1
    for step in ('after', 'archive'):
        try:
            if step == 'after':
                result['leftoverProcesses'] += stop_leftovers(scoped, 'after')
            else:
                archive_evidence(evidence, identity_file, case, float(scale), publication / row['id'], section=section)
                result['manifestSHA256'] = sha(publication / row['id'] / 'evidence-manifest.json')
        except Exception as error:
            result['error'] = (result.get('error', '') + ' ' + str(error)).strip()
            result['exitCode'] = result['exitCode'] or 1
    result['elapsedSeconds'] = round(time.monotonic() - started, 1)
    for path in filter(None, (base, temporary)):
        shutil.rmtree(path, ignore_errors=True)
    return result


def run_lane(plan_file, identity_file, expected_identity_sha, lane, listed, executable, output, publication,
             bible_python=None):
    if sha(identity_file) != expected_identity_sha:
        raise ValueError('The runtime qualification identity changed')
    identity = json.loads(identity_file.read_text())
    plan = json.loads(plan_file.read_text())
    if sha(plan_file) != identity.get('planSHA256') or plan.get('lanes') != assign_lanes(plan):
        raise ValueError('The lane plan changed')
    selected = [item for item in plan['lanes'] if item['lane'] == lane]
    if len(selected) != 1 or ','.join(row['id'] for row in selected[0]['entries']) != listed:
        raise ValueError('The lane entries differ from the frozen plan')
    if any(name.startswith('NGV_EXAMPLE_') for name in os.environ):
        raise ValueError('Private example inputs cannot enter public native evidence')
    output.mkdir(parents=True, exist_ok=False); publication.mkdir(parents=True, exist_ok=False)
    runner = Path(os.environ['RUNNER_TEMP'])
    roots = sorted({str(Path(executable).parents[2]), str(Path(executable).resolve().parents[2]),
                    str(runner / 'file-dialog-ui'), str((runner / 'file-dialog-ui').resolve())})
    record = {'schema': 'nexgenvideo/native-lane/1', 'lane': lane, 'runID': int(os.environ['GITHUB_RUN_ID']),
              'attempt': int(os.environ['GITHUB_RUN_ATTEMPT']), 'identitySHA256': expected_identity_sha,
              'planSHA256': identity['planSHA256'], 'entries': []}
    for row in selected[0]['entries']:
        record['entries'].append(run_entry(row, executable, identity_file, output, publication, bible_python,
                                           output / 'analysis-models', roots))
        atomic_json(publication / 'lane-result.json', record)
        print(json.dumps(record['entries'][-1], sort_keys=True), flush=True)
    atomic_json(publication / 'lane-result.json', record)
    if target := os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(target, 'a') as stream:
            stream.write(f'| Lane {lane} entry | Exit | Elapsed s | Leftover processes |\n|---|---:|---:|---:|\n')
            for row in record['entries']:
                stream.write(f"| {row['id']} | {row['exitCode']} | {row['elapsedSeconds']} | {len(row['leftoverProcesses'])} |\n")
    return 0 if all(row['exitCode'] == 0 and row['manifestSHA256'] for row in record['entries']) else 1


# A failed-only rerun lists each passed job again under the new attempt, with a new job ID and that attempt as
# run_attempt, but with the runner, start, end and result of the job that ran: such a copy keeps its origin.
EXECUTION = ('runner_id', 'runner_name', 'started_at', 'completed_at', 'conclusion')


def copied_job(job, previous):
    return (previous is not None and bool(previous[1].get('started_at')) and previous[1].get('runner_id') is not None
            and all(job.get(field) == previous[1].get(field) for field in EXECUTION))


def latest_lane_jobs(lanes):
    names = {f'Native lane {lane}': lane for lane in lanes}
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
                    raise ValueError('Duplicate native job for one lane')
                seen.add(key)
                previous = latest.get(key)
                if origin == attempt and copied_job(job, previous):
                    continue
                if previous and previous[0] == origin and previous[1]['id'] != job['id']:
                    raise ValueError('Conflicting native jobs for one origin attempt')
                if not previous or previous[0] <= origin:
                    latest[key] = (origin, job)
            if len(jobs) < 100:
                break
            page += 1
    return latest


def lane_entries(record, lane, plan_lane, attempt):
    if (not isinstance(record, dict) or record.get('schema') != 'nexgenvideo/native-lane/1'
            or record.get('lane') != lane or record.get('runID') != int(os.environ['GITHUB_RUN_ID'])
            or record.get('attempt') != attempt or not isinstance(record.get('entries'), list)):
        raise ValueError('Lane result belongs to another lane, run or attempt')
    expected = {row['id']: row for row in plan_lane['entries']}
    rows = {}
    for row in record['entries']:
        if (not isinstance(row, dict) or row.get('id') not in expected or row['id'] in rows
                or row.get('case') != expected[row['id']]['case'] or row.get('scale') != expected[row['id']]['scale']):
            raise ValueError('Lane result lists an unexpected or repeated entry')
        rows[row['id']] = row
    return rows


def summarize(artifacts, output, plan_file, identity_file, expected_identity_sha, remote=False):
    if sha(identity_file) != expected_identity_sha:
        raise ValueError('The expected qualification identity changed')
    plan = json.loads(plan_file.read_text()); identity = json.loads(identity_file.read_text())
    harness = execution_source(identity)
    if identity.get('schema') == 'nexgenvideo/native-input/2' and (
            harness != os.environ['GITHUB_SHA'] or identity.get('validatorSHA256') != fingerprint()):
        raise ValueError('Qualification source or validator input changed')
    if sha(plan_file) != identity.get('planSHA256'):
        raise ValueError('The expected case/scale plan changed')
    expected = {entry['id'] for entry in plan['matrix']['include']}
    if plan['batch']:
        expected.add('generationbatch')
    lanes = {item['lane']: item for item in plan.get('lanes', [])}
    placed = [row['id'] for item in lanes.values() for row in item['entries']]
    if plan.get('lanes') != assign_lanes(plan) or len(placed) != len(set(placed)) or set(placed) != expected:
        raise ValueError('The lane plan does not place every expected entry exactly once')
    latest = {}
    errors = []
    output.mkdir(parents=True, exist_ok=True)
    if remote:
        sources = []
        page = 1
        while True:
            batch = api(f'/actions/runs/{os.environ["GITHUB_RUN_ID"]}/artifacts?per_page=100&page={page}')['artifacts']
            sources += [item for item in batch if item['name'].startswith('native-lane-')]
            if len(batch) < 100:
                break
            page += 1
    else:
        sources = [{'name': path.name, 'path': path} for path in sorted(artifacts.iterdir()) if path.is_dir()]
    for source in sources:
        match = re.fullmatch(r'native-lane-([1-9][0-9]*)-a([1-9][0-9]*)', source['name'])
        if match is None or int(match[1]) not in lanes or int(match[2]) > int(os.environ['GITHUB_RUN_ATTEMPT']):
            errors.append('Unexpected evidence artifact: ' + source['name'])
            continue
        key, attempt = int(match[1]), int(match[2])
        if key in latest and latest[key][0] == attempt:
            errors.append('Duplicate qualification: ' + source['name'])
        elif key not in latest or latest[key][0] < attempt:
            latest[key] = (attempt, source)
    jobs = latest_lane_jobs(set(lanes)) if remote else {}
    outcome = {}
    for lane, plan_lane in sorted(lanes.items()):
        item, job = latest.get(lane), jobs.get(lane)
        ids = [row['id'] for row in plan_lane['entries']]
        for row in plan_lane['entries']:
            outcome[row['id']] = {'id': row['id'], 'case': row['case'], 'scale': row['scale'], 'completed': False,
                                  **({'section': row['section']} if row.get('section') else {}),
                                  'originAttempt': item[0] if item else None,
                                  'originRunID': int(os.environ['GITHUB_RUN_ID']),
                                  'originJobID': job[1].get('id') if job else None}
        try:
            if remote and (not job or not item or job[0] != item[0]
                or job[1].get('run_id') != int(os.environ['GITHUB_RUN_ID'])
                or job[1].get('head_sha') != harness or job[1].get('status') != 'completed'):
                raise ValueError('The latest lane job did not complete with this exact evidence attempt')
            if not item:
                raise ValueError('Missing lane evidence')
            with tempfile.TemporaryDirectory(prefix='native-lane-', dir=output) as temporary:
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
                    extract_transfer(archive, publication, {'lane-result.json'} | {
                        entry + '/' + name for entry in ids for name in ('evidence.tar.gz', 'evidence-manifest.json')},
                        required={'lane-result.json'})
                else:
                    publication = source['path']
                rows = lane_entries(json.loads((publication / 'lane-result.json').read_text()), lane, plan_lane, item[0])
                for row in plan_lane['entries']:
                    case, scale = row['case'], row['scale']
                    try:
                        recorded = rows.get(row['id'])
                        if recorded is None or recorded.get('exitCode') != 0:
                            raise ValueError('The lane did not record a passing exit for this entry')
                        folder = publication / row['id']
                        if recorded.get('manifestSHA256') != sha(folder / 'evidence-manifest.json'):
                            raise ValueError('Entry evidence differs from its lane record')
                        target = temporary / ('extracted-' + row['id'])
                        manifest = unpack_evidence(folder, target)
                        if (manifest['case'] != case or manifest['scale'] != scale or manifest.get('section') != row.get('section')
                            or manifest['identity'] != identity
                            or manifest['runID'] != int(os.environ['GITHUB_RUN_ID']) or manifest['attempt'] != item[0]):
                            raise ValueError('Evidence has a different case, runtime or origin attempt')
                        record = json.loads((target / 'case-result.json').read_text())
                        outcome[row['id']]['completed'] = verify_result(record, target, identity, case, scale, row.get('section'))
                    except (KeyError, ValueError, OSError, TypeError, tarfile.TarError) as error:
                        errors.append(f'{row["id"]}: {error}')
        except (KeyError, ValueError, OSError, TypeError, tarfile.TarError, zipfile.BadZipFile) as error:
            errors += [f'{row["id"]}: {error}' for row in plan_lane['entries']]
    results = sorted(outcome.values(), key=lambda row: (row['case'], row['scale'], row['id']))
    complete = not errors and len(results) == len(expected) and all(row['completed'] for row in results)
    report = {'schema': 'nexgenvideo/native-summary/1', 'identity': identity, 'completed': complete,
              'fullWorkspaceAcceptance': plan['fullWorkspaceRequested'] and complete, 'results': results, 'errors': errors}
    atomic_json(output / 'result.json', report)
    if target := os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(target, 'a') as stream:
            stream.write('| Native case | Scale | Result | Origin attempt |\n|---|---:|---|---:|\n')
            for row in results:
                stream.write(f"| {row['id']} | {row['scale']} | {'PASS' if row['completed'] else 'FAIL / missing'} | {row['originAttempt']} |\n")
    return 0 if complete else 1


SOURCE_LIMIT_SECONDS = 900


def acquire_source(directory, status):
    """Run the full pinned source acquisition and validation detached from the app compile."""
    import time
    started = time.monotonic()
    record = {'exitCode': None}
    try:
        record['exitCode'] = subprocess.run(
            [sys.executable, str(ROOT / 'scripts/consume_bpy_distributable_source.py'), '--output-directory',
             str(directory), '--source-sha', os.environ['GITHUB_SHA']], stdin=subprocess.DEVNULL,
            timeout=SOURCE_LIMIT_SECONDS, check=False).returncode
        if record['exitCode'] == 0:
            subprocess.run([sys.executable, str(ROOT / 'scripts/verify_bpy_distributable_source.py'),
                            str(directory / 'NexGenVideo-bpy-5.2.2-corresponding-source.tar'),
                            str(directory / 'NexGenVideo-bpy-5.2.2-corresponding-source.manifest.json')],
                           stdin=subprocess.DEVNULL, timeout=SOURCE_LIMIT_SECONDS, check=True)
    except (OSError, subprocess.SubprocessError) as error:
        record.update(exitCode=1, error=str(error))
    record['elapsedSeconds'] = round(time.monotonic() - started, 1)
    atomic_json(status, record)


def wait_source(status, log, process, limit=SOURCE_LIMIT_SECONDS * 2):
    import time
    def alive():
        try:
            os.kill(int(process.read_text()), 0)
            return True
        except ProcessLookupError:
            return False
    deadline = time.monotonic() + limit
    while not status.exists() and time.monotonic() < deadline and alive():
        time.sleep(1)
    print(log.read_text(errors='replace') if log.exists() else 'No source acquisition log')
    if not status.exists():
        raise ValueError('The qualified bpy source acquisition did not finish')
    record = json.loads(status.read_text())
    print(json.dumps(record, sort_keys=True))
    return 0 if record.get('exitCode') == 0 else 1


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest='command', required=True)
    plan = sub.add_parser('plan'); plan.add_argument('--scope', default='all'); plan.add_argument('--case', default='')
    plan.add_argument('--scale', default='all'); plan.add_argument('--output', type=Path, required=True)
    resolver = sub.add_parser('resolve'); resolver.add_argument('--run-id', type=int, required=True)
    resolver.add_argument('--artifact', default='workspace-ui-app'); resolver.add_argument('--artifact-id', type=int)
    resolver.add_argument('--receipts-artifact-id', type=int, default=0)
    resolver.add_argument('--identity', type=Path, required=True)
    resolver.add_argument('--product-source', default=''); resolver.add_argument('--source-proof', type=Path)
    resolver.add_argument('--source-proof-sha', default=''); resolver.add_argument('--source-run', type=int, default=0)
    resolver.add_argument('--source-artifact', type=int, default=0)
    validate = sub.add_parser('validate-inputs')
    for name in ('artifact', 'run-id', 'product-source', 'source-run', 'unit-filter'):
        validate.add_argument('--' + name, default='')
    bpy = sub.add_parser('resolve-bpy-followup'); bpy.add_argument('--run-id', type=int, required=True)
    bpy.add_argument('--identity', type=Path, required=True)
    for name in ('prepare', 'verify-runtime', 'verify-installed-runtime', 'download-runtime', 'download-app'):
        command = sub.add_parser(name); command.add_argument('directory', type=Path); command.add_argument('identity', type=Path)
        if name in {'verify-runtime', 'download-app'}: command.add_argument('identity_sha')
    pack = sub.add_parser('archive'); pack.add_argument('directory', type=Path); pack.add_argument('identity', type=Path)
    pack.add_argument('case'); pack.add_argument('scale', type=float); pack.add_argument('destination', type=Path)
    lane = sub.add_parser('run-lane'); lane.add_argument('--plan', type=Path, required=True)
    lane.add_argument('--identity', type=Path, required=True); lane.add_argument('--identity-sha', required=True)
    lane.add_argument('--lane', type=int, required=True); lane.add_argument('--entries', required=True)
    lane.add_argument('--executable', type=Path, required=True); lane.add_argument('--output', type=Path, required=True)
    lane.add_argument('--publication', type=Path, required=True); lane.add_argument('--bible-python', default='')
    acquire = sub.add_parser('acquire-source'); acquire.add_argument('directory', type=Path); acquire.add_argument('status', type=Path)
    waiter = sub.add_parser('wait-source'); waiter.add_argument('status', type=Path); waiter.add_argument('log', type=Path)
    waiter.add_argument('process', type=Path)
    summary = sub.add_parser('summary'); summary.add_argument('artifacts', type=Path); summary.add_argument('output', type=Path)
    summary.add_argument('plan', type=Path); summary.add_argument('identity', type=Path); summary.add_argument('identity_sha'); summary.add_argument('--remote', action='store_true')
    args = parser.parse_args()
    if args.command == 'plan':
        value = native_plan(args.scope, args.case, args.scale); atomic_json(args.output, value)
        outputs({'lanes': lane_matrix(value), 'native': bool(value['lanes'])})
    elif args.command == 'validate-inputs': validate_inputs(args.artifact, args.run_id, args.product_source, args.source_run, args.unit_filter)
    elif args.command == 'resolve': resolve(args.run_id, args.artifact, args.artifact_id, args.identity,
        product_source=args.product_source, proof_directory=args.source_proof, proof_sha=args.source_proof_sha,
        source_run=args.source_run, source_artifact=args.source_artifact, receipts_artifact_id=args.receipts_artifact_id)
    elif args.command == 'resolve-bpy-followup': resolve_bpy_followup(args.run_id, args.identity)
    elif args.command == 'prepare': prepare(args.directory, args.identity)
    elif args.command == 'verify-runtime': verify_runtime(args.directory, args.identity, args.identity_sha)
    elif args.command == 'verify-installed-runtime': verify_installed_runtime(args.directory, args.identity)
    elif args.command == 'download-runtime': download_runtime(args.identity, args.directory)
    elif args.command == 'download-app': download_app(args.directory, args.identity, args.identity_sha)
    elif args.command == 'archive': archive_evidence(args.directory, args.identity, args.case, args.scale, args.destination)
    elif args.command == 'run-lane':
        return run_lane(args.plan, args.identity, args.identity_sha, args.lane, args.entries, args.executable,
                        args.output, args.publication, args.bible_python or None)
    elif args.command == 'acquire-source': acquire_source(args.directory, args.status)
    elif args.command == 'wait-source': return wait_source(args.status, args.log, args.process)
    else: return summarize(args.artifacts, args.output, args.plan, args.identity, args.identity_sha, args.remote)
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
