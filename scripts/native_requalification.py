"""Judge the native evidence of an earlier Workspace UI Acceptance run again, without running the app.

The origin run's app and driver produced the evidence; this run's validators judge it. Every artifact is bound
to the origin run by id and digest. An entry whose app process did not exit 0 stays red whatever the validators
say. The result is a normal qualification summary that names both commits."""
import argparse
import json
import os
from pathlib import Path
import re
import sys
import tempfile
import zipfile

REPOSITORY = 'iret77/nexgenvideo'
WORKFLOW = '.github/workflows/workspace-ui-acceptance.yml'
SCHEMA = 'nexgenvideo/native-requalification/1'


class GitHub:
    def get(self, path):
        from workspace_native_ci import api
        return api(path)

    def run(self, run_id):
        return self.get(f'/actions/runs/{run_id}')

    def paged(self, path, key):
        found, page = [], 1
        while True:
            batch = self.get(f'{path}{"&" if "?" in path else "?"}per_page=100&page={page}')[key]
            found += batch
            if len(batch) < 100:
                return found
            page += 1

    def artifacts(self, run_id):
        return self.paged(f'/actions/runs/{run_id}/artifacts', 'artifacts')

    def jobs(self, run_id):
        return self.paged(f'/actions/runs/{run_id}/jobs?filter=all', 'jobs')

    def download(self, artifact, archive):
        from workspace_native_ci import download_artifact
        download_artifact(artifact['id'], artifact['digest'], archive)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def bound_artifact(artifacts, name, run):
    """The single artifact of that name, still downloadable and created by this exact run and commit."""
    matches = [item for item in artifacts if item.get('name') == name]
    require(len(matches) == 1, f'The origin run has no single {name} artifact')
    item = matches[0]
    require(item.get('expired') is False and item.get('workflow_run', {}).get('id') == run['id']
            and item.get('workflow_run', {}).get('head_sha') == run['head_sha']
            and re.fullmatch(r'sha256:[0-9a-f]{64}', item.get('digest') or '') and type(item.get('id')) is int,
            f'The origin artifact {name} is expired or belongs to another run')
    return item


def fetch(github, artifact, directory, expected, required=None):
    from workspace_native_ci import extract_transfer
    archive = directory / f'{artifact["id"]}.zip'
    github.download(artifact, archive)
    target = directory / str(artifact['id'])
    target.mkdir()
    extract_transfer(archive, target, expected, required=required)
    return target


def origin_run(github, run_id):
    run = github.run(run_id)
    require(run.get('id') == run_id and run.get('repository', {}).get('full_name') == REPOSITORY
            and run.get('path') == WORKFLOW and run.get('event') == 'workflow_dispatch'
            and run.get('status') == 'completed', 'The origin is not a completed dispatched Workspace UI Acceptance run')
    jobs = github.jobs(run_id)
    require(any(job.get('name') == 'build' and job.get('conclusion') == 'success' and job.get('head_sha') == run['head_sha']
                for job in jobs), 'The origin run did not build its own app')
    return run, jobs


def lane_attempts(jobs, artifacts, lanes, attempts):
    """Each lane's newest attempt that ran its job and published its evidence. A job that a rerun of failed jobs
    only copied has no artifact of its own attempt, so its original attempt stays the source."""
    latest = {}
    published = {item.get('name') for item in artifacts}
    for job in jobs:
        match = re.fullmatch(r'(?:.* / )?Native lane ([1-9][0-9]*)', job.get('name', ''))
        if match is None or int(match[1]) not in lanes or job.get('status') != 'completed':
            continue
        attempt = job.get('run_attempt')
        require(type(attempt) is int and 1 <= attempt <= attempts, 'A native lane job has an invalid attempt')
        lane = int(match[1])
        if f'native-lane-{lane}-a{attempt}' not in published:
            continue
        if lane not in latest or latest[lane][0] < attempt:
            latest[lane] = (attempt, job)
    return latest


def judge(row, record, folder, identity, origin, attempt, work):
    """Whether one entry's retained evidence passes this commit's validators; reasons name why not."""
    from workspace_native_ci import sha, unpack_evidence
    from workspace_native_case import validate_processes
    from workspace_native_evidence import validate_case
    from workspace_ui_acceptance import parse_events
    case, scale, section = row['case'], row['scale'], row.get('section')
    require(record is not None, 'the origin lane recorded no result for this entry')
    require(type(record.get('exitCode')) is int and record['exitCode'] >= 0 and record['exitCode'] != 124,
            'the origin driver was stopped or crashed')
    require(record.get('manifestSHA256') == sha(folder / 'evidence-manifest.json'), 'the evidence differs from its lane record')
    target = work / ('extracted-' + row['id'])
    manifest = unpack_evidence(folder, target)
    require(manifest.get('case') == case and manifest.get('scale') == scale and manifest.get('section') == section
            and manifest.get('identity') == identity
            and manifest.get('runID') == origin and manifest.get('attempt') == attempt,
            'the evidence belongs to another case, runtime or origin attempt')
    result = json.loads((target / 'case-result.json').read_text())
    require(result.get('schema') == 'nexgenvideo/native-case/1' and result.get('identity') == identity
            and result.get('case') == case and result.get('scale') == scale and result.get('section') == section,
            'the case result belongs to another entry')
    # Only the evidence is judged again: the app process itself must have finished cleanly.
    require(type(result.get('exitCode')) is int and result['exitCode'] == 0, 'the app process did not exit 0')
    require('error' not in result, 'the origin driver failed: ' + str(result.get('error')))
    require(not any(path.name == 'crash-reports' or path.name == 'crash.log' or path.suffix == '.ips'
                    for path in target.rglob('*')), 'the evidence holds a crash report')
    exits = [json.loads(path.read_text()) for path in target.rglob('dialog-native-exit-*.json')]
    require(all(item.get('returncode') == 0 and item.get('pid') == result.get('processID') for item in exits),
            'the file dialog client observed another app exit')
    if case == 'generationbatch':
        log = target / 'generation-batch-review.log'
        return log.read_text().splitlines().count('SELFTEST_GENERATION_BATCH_REVIEW_OK') == 1
    rows = parse_events((target / f'scale-{round(scale * 100)}.log').read_text())
    require(rows and result.get('events') == rows, 'the recorded events differ from the retained log')
    if section is not None:
        from production_section_evidence import validate_section
        return validate_processes(case, rows, scale) and validate_section(case, section, rows, target, scale)[0]
    return validate_processes(case, rows, scale) and validate_case(case, rows, target, scale)[0]


def requalify(origin, output, github=None, validator_commit=None):
    from workspace_native_ci import sha
    github = github or GitHub()
    validator_commit = validator_commit or os.environ['GITHUB_SHA']
    run, jobs = origin_run(github, origin)
    artifacts = github.artifacts(origin)
    output.mkdir(parents=True, exist_ok=True)
    errors, results = [], []
    with tempfile.TemporaryDirectory(prefix='requalification-', dir=output) as temporary:
        work = Path(temporary)
        inputs = [item for item in artifacts if re.fullmatch(rf'native-input-{origin}-[1-9][0-9]*', item.get('name', ''))]
        require(inputs, 'The origin run has no native input artifact')
        identity_name = max(inputs, key=lambda item: int(item['name'].rsplit('-', 1)[1]))['name']
        # The runtime job also retains the in-run bpy source validation beside identity and plan.
        source = fetch(github, bound_artifact(artifacts, identity_name, run), work,
                       {'identity.json', 'plan.json', 'bpy-source-in-run.json'}, required={'identity.json', 'plan.json'})
        identity = json.loads((source / 'identity.json').read_text())
        plan = json.loads((source / 'plan.json').read_text())
        require(sha(source / 'plan.json') == identity.get('planSHA256'), 'The origin plan differs from its identity')
        require(identity.get('schema') == 'nexgenvideo/native-input/1' and identity.get('sourceSHA') == run['head_sha']
                and identity.get('runtimeRunID') == origin and identity.get('runtimeReceiptsArtifactID')
                and not any(key in identity for key in ('retainedRelease', 'packaging', 'harnessSourceSHA')),
                'The origin run tested a supplied app instead of the one it built')
        lanes = {item['lane']: item for item in plan.get('lanes', [])}
        placed = [row['id'] for item in lanes.values() for row in item['entries']]
        require(placed and len(placed) == len(set(placed)), 'The origin plan places an entry twice')
        latest = lane_attempts(jobs, artifacts, set(lanes), run['run_attempt'])
        for lane, plan_lane in sorted(lanes.items()):
            attempt, job = latest.get(lane, (None, None))
            rows = {}
            folder = None
            try:
                require(attempt is not None, 'the lane never completed')
                folder = fetch(github, bound_artifact(artifacts, f'native-lane-{lane}-a{attempt}', run), work,
                               {'lane-result.json'} | {row['id'] + '/' + name for row in plan_lane['entries']
                                                       for name in ('evidence.tar.gz', 'evidence-manifest.json')},
                               required={'lane-result.json'})
                record = json.loads((folder / 'lane-result.json').read_text())
                require(record.get('schema') == 'nexgenvideo/native-lane/1' and record.get('lane') == lane
                        and record.get('runID') == origin and record.get('attempt') == attempt
                        and record.get('identitySHA256') == sha(source / 'identity.json')
                        and record.get('planSHA256') == sha(source / 'plan.json')
                        and isinstance(record.get('entries'), list), 'the lane result belongs to another run, attempt or input')
                for entry in record['entries']:
                    require(isinstance(entry, dict) and entry.get('id') in {row['id'] for row in plan_lane['entries']}
                            and entry['id'] not in rows, 'the lane result lists an unexpected or repeated entry')
                    rows[entry['id']] = entry
            except (KeyError, ValueError, OSError, TypeError, zipfile.BadZipFile, json.JSONDecodeError) as error:
                errors += [f"{row['id']}: {error}" for row in plan_lane['entries']]
                folder = None
            for row in plan_lane['entries']:
                outcome = {'id': row['id'], 'case': row['case'], 'scale': row['scale'], 'completed': False,
                           'originRunID': origin, 'originAttempt': attempt, 'originJobID': (job or {}).get('id')}
                if folder is not None:
                    try:
                        outcome['completed'] = bool(judge(row, rows.get(row['id']), folder / row['id'], identity,
                                                          origin, attempt, work))
                        if not outcome['completed']:
                            errors.append(f"{row['id']}: the validators of {validator_commit[:12]} reject the evidence")
                    except Exception as error:  # One entry's evidence must never stop the others.
                        errors.append(f"{row['id']}: {error}")
                results.append(outcome)
    results.sort(key=lambda item: (item['case'], item['scale']))
    complete = not errors and bool(results) and all(item['completed'] for item in results)
    report = {'schema': 'nexgenvideo/native-summary/1', 'identity': identity, 'completed': complete,
              'fullWorkspaceAcceptance': False, 'results': results, 'errors': errors,
              'requalification': {'schema': SCHEMA, 'originRunID': origin, 'originAttempt': run['run_attempt'],
                                  'originCommit': run['head_sha'], 'validatorCommit': validator_commit}}
    (output / 'result.json').write_text(json.dumps(report, indent=2, sort_keys=True) + '\n')
    if target := os.environ.get('GITHUB_STEP_SUMMARY'):
        with open(target, 'a') as stream:
            stream.write(f'Evidence of run {origin} ({run["head_sha"][:12]}) judged by {validator_commit[:12]}.\n\n')
            stream.write('| Native case | Scale | Result |\n|---|---:|---|\n')
            for item in results:
                stream.write(f"| {item['case']} | {item['scale']} | {'PASS' if item['completed'] else 'FAIL'} |\n")
    return report


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--origin-run', required=True, type=int)
    parser.add_argument('--output', required=True, type=Path)
    arguments = parser.parse_args(argv)
    report = requalify(arguments.origin_run, arguments.output)
    for line in report['errors']:
        print('::error title=Requalification::' + line)
    return 0 if report['completed'] else 1


if __name__ == '__main__':
    sys.exit(main())
