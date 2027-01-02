"""Refuse an internal image unless named Workspace UI Acceptance runs hold green evidence for every required section.

For each required section the newest named run (its latest attempt) that lists the section decides. That run must
be a dispatch of workspace-ui-acceptance.yml in this repository on a reviewed state of the delivery branch (its
first-parent history or the exact head of a pull request merged into it). It either built its app from its own
head commit, or it requalified such a run's evidence with its own validators; then the origin run's app and driver
count, and the product may not differ between the two commits. The gate recomputes the product fingerprint from
git and never accepts a recorded value alone. Before the build, --allow-running lets the image start beside runs on
products the full gate can accept that are not red so far, unless a completed run already decides against it; the
candidate seal waits for them and applies that gate.

A green section of an earlier product stays valid when ui_section_scope.json, reviewed for exactly this
candidate product and listing the earlier one under `from`, names every product path changed between the two and none
of the entries for these paths names the section."""
import argparse
import fnmatch
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import time
import urllib.error
import zipfile

import product_fingerprint

REPOSITORY = 'iret77/nexgenvideo'
WORKFLOW = '.github/workflows/workspace-ui-acceptance.yml'
RUNTIME_ARTIFACT = 'workspace-ui-app'
REPORT_SCHEMA = 'nexgenvideo/image-ui-gate/1'
REQUALIFICATION_SCHEMA = 'nexgenvideo/native-requalification/1'
# Until workspace_ui_acceptance lists its sections, the gate requires these cases at 100 %.
FALLBACK_CASES = ('planning', 'frames', 'filmreview', 'corefilmreview', 'performance')


REQUIRED_CASES = FALLBACK_CASES
SECTION_ID = re.compile(r'([a-z]+)(?:\.[a-z0-9_]+(?:-[a-z0-9_]+)*)?-(100|125|150)')
SCALE_PERCENT = {1.0: '100', 1.25: '125', 1.5: '150'}


def required_sections(module=None):
    if module is None:
        import workspace_ui_acceptance as module
    sections = getattr(module, 'IMAGE_GATE_SECTIONS', None)
    if sections is None:
        sections = tuple(case + '-100' for case in FALLBACK_CASES)
    sections = tuple(sections)
    if not sections or len(set(sections)) != len(sections) or not all(
            isinstance(name, str) and SECTION_ID.fullmatch(name) and name.endswith('-100') for name in sections):
        raise ValueError('The required image sections are not a list of unique section ids at 100 %')
    # The list may split a case into sections, never drop one of the five flows.
    covered = {SECTION_ID.fullmatch(name).group(1) for name in sections}
    if not set(REQUIRED_CASES) <= covered:
        raise ValueError('The required image sections omit ' + ', '.join(sorted(set(REQUIRED_CASES) - covered)))
    return sections


SCOPE_FILE = Path(__file__).with_name('ui_section_scope.json')


def load_scopes(path=SCOPE_FILE, sections=None):
    """The reviewed reach of each path changed from any of the earlier products to one product, given by fingerprints."""
    value = json.loads(path.read_text())
    sections = sections or required_sections()

    def names(item, key):
        return isinstance(item.get(key), list) and all(isinstance(name, str) and name for name in item[key])

    if (set(value) != {'schema', 'from', 'to', 'scopes'} or value['schema'] != 'nexgenvideo/ui-section-scope/2'
            or not names(value, 'from') or not value['from'] or not isinstance(value['to'], str) or not isinstance(value['scopes'], list)
            or not all(isinstance(item, dict) and set(item) == {'paths', 'sections'} and names(item, 'paths')
                       and names(item, 'sections') and item['paths'] for item in value['scopes'])):
        raise ValueError('ui_section_scope.json is malformed')
    if unknown := [name for item in value['scopes'] for name in item['sections'] if not fnmatch.filter(sections, name)]:
        raise ValueError('ui_section_scope.json names no required section with ' + ', '.join(unknown))
    return value


def carries_over(section, changed, scopes):
    for path in changed:
        entries = [item for item in scopes if any(fnmatch.fnmatchcase(path, name) for name in item['paths'])]
        if not entries or any(fnmatch.fnmatchcase(section, name) for item in entries for name in item['sections']):
            return False
    return True


def parse_runs(value):
    items = [item for item in re.split(r'[\s,]+', value.strip()) if item]
    if not items or not all(re.fullmatch(r'[1-9][0-9]{0,19}', item) for item in items):
        raise ValueError('verified_ui_run_ids needs one or more Workspace UI Acceptance run ids')
    runs = [int(item) for item in items]
    if len(set(runs)) != len(runs):
        raise ValueError('verified_ui_run_ids names a run twice')
    return runs


class GitHub:
    def run(self, run_id):
        from workspace_native_ci import api
        return api(f'/actions/runs/{run_id}')

    def artifacts(self, run_id):
        from workspace_native_ci import api
        found, page = [], 1
        while True:
            batch = api(f'/actions/runs/{run_id}/artifacts?per_page=100&page={page}')['artifacts']
            found += batch
            if len(batch) < 100:
                return found
            page += 1

    def jobs(self, run_id):
        from workspace_native_ci import api
        found, page = [], 1
        while True:
            body = api(f'/actions/runs/{run_id}/jobs?filter=all&per_page=100&page={page}')
            found += body['jobs']
            if len(body['jobs']) < 100:
                return found
            page += 1

    def download(self, artifact, archive):
        from workspace_native_ci import download_artifact
        download_artifact(artifact['id'], artifact['digest'], archive)


def merged_states(candidate, cwd):
    """Commits whose tree was reviewed on the delivery branch: its first-parent history and the exact heads of the
    pull requests merged into it (second parents of its merge commits). Intermediate pull request commits are not."""
    listing = product_fingerprint.git('rev-list', '--first-parent', '--parents', candidate, cwd=cwd).decode().splitlines()
    states = set()
    for line in listing:
        commit, *parents = line.split()
        states.add(commit)
        if len(parents) == 2:
            states.add(parents[1])
    return states


def row_id(row):
    case, scale = row.get('case'), row.get('scale')
    if (not isinstance(case, str) or not re.fullmatch(r'[a-z]+', case) or isinstance(scale, bool)
            or not isinstance(scale, (int, float))):
        raise ValueError('its qualification result has a row without a plain case and a scale')
    percent = SCALE_PERCENT.get(scale)
    if 'id' not in row:
        # Rows before section ids existed carry only their case and scale; other rows (the batch) never name a section.
        return f'{case}-{percent}' if percent else f'{case}@{scale}'
    match = SECTION_ID.fullmatch(row['id']) if isinstance(row['id'], str) else None
    if percent is None and match is None:
        return row['id']
    if match is None or match.group(1) != case or match.group(2) != percent:
        raise ValueError('its qualification result has a row whose id disagrees with its case or scale')
    return row['id']


def read_evidence(github, run, artifacts, workspace):
    """The latest attempt's qualification summary and fingerprint record, from the exact artifact bytes."""
    name = f"native-qualification-a{run['run_attempt']}"
    matches = [item for item in artifacts if item.get('name') == name]
    if len(matches) != 1:
        raise ValueError(f'its latest attempt {run["run_attempt"]} has no single {name} artifact')
    artifact = matches[0]
    if (artifact.get('expired') is not False or artifact.get('workflow_run', {}).get('id') != run['id']
            or artifact.get('workflow_run', {}).get('head_sha') != run['head_sha']
            or not re.fullmatch(r'sha256:[0-9a-f]{64}', artifact.get('digest') or '')):
        raise ValueError(f'its {name} artifact is expired or belongs to another run or commit')
    archive = workspace / f'{run["id"]}.zip'
    github.download(artifact, archive)
    with zipfile.ZipFile(archive) as bundle:
        listed = bundle.namelist()
        names = set(listed)
        if len(listed) != len(names) or not {'result.json', 'product-fingerprint.json'} <= names:
            raise ValueError('its qualification artifact lacks result.json or product-fingerprint.json')
        return json.loads(bundle.read('result.json')), json.loads(bundle.read('product-fingerprint.json'))


def built_run(github, run_id, states):
    """A completed, dispatched Workspace UI Acceptance run on a reviewed state, with its jobs and artifacts."""
    run = github.run(run_id)
    if (run.get('id') != run_id or run.get('repository', {}).get('full_name') != REPOSITORY
            or run.get('path') != WORKFLOW or run.get('event') != 'workflow_dispatch'):
        raise ValueError('it is not a dispatched Workspace UI Acceptance run of ' + REPOSITORY)
    if run.get('status') != 'completed':
        raise ValueError('it has not completed')
    head = run.get('head_sha', '')
    if head not in states:
        raise ValueError(f'its commit {head[:12]} is neither on the first-parent history of the candidate '
                         'nor the head of a pull request merged into it')
    return run, github.jobs(run_id), github.artifacts(run_id)


def running(run_ids, candidate, github=None, cwd=product_fingerprint.ROOT, review=None):
    """The named runs that have not completed; each must test the candidate's product, or the one a review relates to
    it, and have no failed job yet."""
    github = github or GitHub()
    states, candidate_print, found = merged_states(candidate, cwd), product_fingerprint.fingerprint(candidate, cwd), []
    review = review or load_scopes()
    products = {candidate_print, *review['from']} if review['to'] == candidate_print else {candidate_print}
    for run_id in run_ids:
        run = github.run(run_id)
        if run.get('status') == 'completed':
            built_run(github, run_id, states)
            continue
        head = run.get('head_sha', '')
        if (run.get('id') != run_id or run.get('repository', {}).get('full_name') != REPOSITORY
                or run.get('path') != WORKFLOW or run.get('event') != 'workflow_dispatch' or head not in states
                or product_fingerprint.fingerprint(head, cwd) not in products):
            raise ValueError(f'Run {run_id} does not test the product sources of this candidate')
        if any(job.get('run_attempt') == run['run_attempt'] and job.get('conclusion') in ('failure', 'cancelled', 'timed_out')
               and not job.get('name', '').startswith('CI time budget') for job in github.jobs(run_id)):
            raise ValueError(f'Run {run_id} already has a failed job')
        found.append(run_id)
    return found


def wait_for(run_ids, minutes, github=None, sleep=time.sleep):
    github = github or GitHub()
    for remaining in range(minutes * 2, -1, -1):
        if all(github.run(run_id).get('status') == 'completed' for run_id in run_ids):
            return
        if remaining:
            sleep(30)
    raise ValueError(f'The named runs did not complete within {minutes} minutes')


def bind_runtime(run, jobs, artifacts, identity):
    """The identity names the app this run built from its own head commit, bound to its build receipts."""
    run_id, head = run['id'], run['head_sha']
    if not any(job.get('name') == 'build' and job.get('conclusion') == 'success' and job.get('head_sha') == head
               for job in jobs):
        raise ValueError('it has no successful build job of its own head commit')
    if (identity.get('schema') != 'nexgenvideo/native-input/1' or identity.get('sourceSHA') != head
            or identity.get('runtimeRunID') != run_id or identity.get('runtimeArtifactName') != RUNTIME_ARTIFACT
            or not identity.get('runtimeReceiptsArtifactID')
            or any(key in identity for key in ('retainedRelease', 'packaging', 'harnessSourceSHA', 'mountedInternalImage'))):
        raise ValueError('it tested a supplied app instead of the app it built from its own head commit')
    # The receipts live as long as the qualification result; the app archive expires after three days.
    for name, key, required in ((RUNTIME_ARTIFACT, 'runtimeArtifactID', False),
                                ('workspace-ui-receipts', 'runtimeReceiptsArtifactID', True)):
        built = [item for item in artifacts if item.get('id') == identity.get(key)]
        named = [item for item in artifacts if item.get('name') == name]
        if not built and not named and not required:
            continue
        if (len(built) != 1 or built[0].get('name') != name or (required and built[0].get('expired') is not False)
                or built[0].get('workflow_run', {}).get('id') != run_id
                or built[0].get('workflow_run', {}).get('head_sha') != head
                or not re.fullmatch(r'sha256:[0-9a-f]{64}', built[0].get('digest') or '')
                or built[0].get('digest') != identity.get(key.replace('ID', 'Digest'))):
            raise ValueError(f'its tested runtime is not the {name} artifact this run built')


def qualify_run(github, run_id, states, workspace, cwd):
    run, jobs, artifacts = built_run(github, run_id, states)
    head = run['head_sha']
    summary, recorded = read_evidence(github, run, artifacts, workspace)
    identity = summary.get('identity') or {}
    if summary.get('schema') != 'nexgenvideo/native-summary/1' or not isinstance(summary.get('results'), list):
        raise ValueError('its qualification result has an unknown schema')
    requalification = summary.get('requalification')
    if requalification is None:
        # A UI run qualifies what it ran itself.
        product, origin = run, None
        job = 'qualification'
        bind_runtime(run, jobs, artifacts, identity)
    else:
        # A requalification judges another run's evidence with its own validators; that run's app and driver count.
        if (not isinstance(requalification, dict) or requalification.get('schema') != REQUALIFICATION_SCHEMA
                or type(requalification.get('originRunID')) is not int or requalification['originRunID'] == run_id
                or requalification.get('validatorCommit') != head):
            raise ValueError('its requalification record is malformed or names itself')
        job = 'requalification'
        try:
            product, origin_jobs, origin_artifacts = built_run(github, requalification['originRunID'], states)
            if requalification.get('originCommit') != product['head_sha']:
                raise ValueError('its record names another commit')
            bind_runtime(product, origin_jobs, origin_artifacts, identity)
        except ValueError as error:
            raise ValueError(f"its origin run {requalification['originRunID']} does not count: {error}") from None
        if requalification.get('originAttempt') != product['run_attempt']:
            raise ValueError(f"its origin run {product['id']} ran again after it was judged")
        origin = product['id']
    if not any(item.get('name') == job and item.get('run_attempt') == run['run_attempt']
               and item.get('status') == 'completed' and item.get('conclusion') in ('success', 'failure')
               and item.get('head_sha') == head for item in jobs):
        raise ValueError(f'its latest attempt {run["run_attempt"]} has no completed {job} job')
    commit = product['head_sha']
    if recorded.get('schema') != product_fingerprint.SCHEMA or recorded.get('commit') != commit:
        raise ValueError('its product fingerprint record names another commit')
    computed = product_fingerprint.fingerprint(commit, cwd)
    if recorded.get('fingerprint') != computed:
        raise ValueError('its recorded product fingerprint differs from the one recomputed from git')
    if origin is not None and product_fingerprint.fingerprint(head, cwd) != computed:
        raise ValueError('the product changed between its origin run and its validators')
    rows = {}
    for row in summary['results']:
        if not isinstance(row, dict) or not isinstance(row.get('completed'), bool):
            raise ValueError('its qualification result has a malformed row')
        if row_id(row) in rows:
            raise ValueError('its qualification result lists ' + row_id(row) + ' twice')
        rows[row_id(row)] = row['completed']
    return {'runID': run_id, 'runNumber': run['run_number'], 'attempt': run['run_attempt'], 'commit': commit,
            'validatorCommit': head, 'originRunID': origin, 'fingerprint': computed, 'sections': rows}


def evaluate(run_ids, candidate, github=None, cwd=product_fingerprint.ROOT, sections=None, review=None):
    github = github or GitHub()
    sections = sections or required_sections()
    candidate_print = product_fingerprint.fingerprint(candidate, cwd)
    review = review or load_scopes()
    states = merged_states(candidate, cwd)
    runs, refused = [], []
    with tempfile.TemporaryDirectory(prefix='image-ui-gate-') as workspace:
        for run_id in run_ids:
            try:
                runs.append(qualify_run(github, run_id, states, Path(workspace), cwd))
            except (ValueError, KeyError, TypeError, OSError, zipfile.BadZipFile, urllib.error.URLError,
                    subprocess.CalledProcessError, json.JSONDecodeError) as error:
                refused.append({'runID': run_id, 'reason': str(error) or type(error).__name__})
    # The newest run decides, not the newest attempt: a later rerun of an older run never overrides a newer run.
    newest_first = sorted(runs, key=lambda item: (item['runNumber'], item['runID']), reverse=True)
    changed = {item['commit']: product_fingerprint.changed_paths(item['commit'], candidate, cwd) for item in runs}
    verdicts = []
    for section in sections:
        decider = next((item for item in newest_first if section in item['sections']), None)
        if decider is None:
            verdicts.append({'section': section, 'state': 'missing'})
        elif not decider['sections'][section]:
            verdicts.append({'section': section, 'state': 'red', 'runID': decider['runID'], 'attempt': decider['attempt']})
        elif decider['fingerprint'] != candidate_print:
            reviewed = review['to'] == candidate_print and decider['fingerprint'] in review['from']
            state = 'carried' if reviewed and carries_over(section, changed[decider['commit']], review['scopes']) else 'mismatch'
            verdicts.append({'section': section, 'state': state, 'runID': decider['runID'],
                             'attempt': decider['attempt'], 'commit': decider['commit']})
        else:
            verdicts.append({'section': section, 'state': 'green', 'runID': decider['runID'], 'attempt': decider['attempt']})
    accepted = not refused and all(item['state'] in ('green', 'carried') for item in verdicts)
    return {'schema': REPORT_SCHEMA, 'candidate': candidate, 'candidateFingerprint': candidate_print,
            'accepted': accepted, 'sections': verdicts, 'runs': [
                {key: item[key] for key in ('runID', 'attempt', 'commit', 'validatorCommit', 'originRunID', 'fingerprint')}
                for item in runs],
            'refusedRuns': refused}


def settled_faults(run_ids, pending, candidate, github=None, cwd=product_fingerprint.ROOT, sections=None, review=None):
    """What the completed runs already decide against the image, whatever the pending runs still bring."""
    github = github or GitHub()
    completed = [run_id for run_id in run_ids if run_id not in pending]
    if not completed:
        return []
    report = evaluate(completed, candidate, github, cwd, sections, review)
    latest = max(github.run(run_id)['run_number'] for run_id in pending)
    # Only a newer run can still replace the verdict on a section; one without any result may yet come.
    final = [item for item in report['sections'] if item['state'] in ('red', 'mismatch')
             and github.run(item['runID'])['run_number'] > latest]
    return describe({'refusedRuns': report['refusedRuns'], 'sections': final})


def describe(report):
    lines = []
    for item in report['refusedRuns']:
        lines.append(f"Run {item['runID']} cannot serve as evidence: {item['reason']}.")
    for item in report['sections']:
        if item['state'] == 'missing':
            lines.append(f"{item['section']}: no named run holds a result.")
        elif item['state'] == 'mismatch':
            lines.append(f"{item['section']}: run {item['runID']} tested other product sources ({item['commit'][:12]}).")
        elif item['state'] == 'red':
            lines.append(f"{item['section']}: red in run {item['runID']} attempt {item['attempt']}, the newest named run with it.")
    return lines


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--runs', required=True, help='Workspace UI Acceptance run ids, comma or space separated')
    parser.add_argument('--candidate', required=True)
    parser.add_argument('--output', required=True, type=Path)
    timing = parser.add_mutually_exclusive_group()
    timing.add_argument('--allow-running', action='store_true')
    timing.add_argument('--wait-minutes', type=int, default=0)
    arguments = parser.parse_args(argv)
    runs = parse_runs(arguments.runs)
    if arguments.allow_running and (pending := running(runs, arguments.candidate)):
        if faults := settled_faults(runs, pending, arguments.candidate):
            for line in faults:
                print('::error title=Image UI gate::' + line)
            print('Image UI gate: refused')
            return 1
        print('Image UI gate: the candidate seal decides once these runs complete: ' + ', '.join(map(str, pending)))
        return 0
    if arguments.wait_minutes:
        wait_for(runs, arguments.wait_minutes)
    report = evaluate(runs, arguments.candidate)
    arguments.output.parent.mkdir(parents=True, exist_ok=True)
    arguments.output.write_text(json.dumps(report, indent=2, sort_keys=True) + '\n')
    if target := os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(target, 'a') as stream:
            stream.write('| Image section | Result | Deciding run |\n|---|---|---:|\n')
            for item in report['sections']:
                stream.write(f"| {item['section']} | {item['state']} | {item.get('runID', '')} |\n")
    for line in describe(report):
        print('::error title=Image UI gate::' + line)
    print('Image UI gate: ' + ('accepted' if report['accepted'] else 'refused'))
    return 0 if report['accepted'] else 1


if __name__ == '__main__':
    sys.exit(main())
