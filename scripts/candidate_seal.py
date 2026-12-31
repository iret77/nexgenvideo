"""Seal one release candidate only when its signed product and its native Release tests both passed."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile
import zipfile

from release_attempts import job_history
from retained_app_test_products import api, archive_bytes, checksum, download, on_mac_runner, require, verify_artifact


REPOSITORY = 'iret77/nexgenvideo'
SCHEMA = 'nexgenvideo/release-candidate-seal/1'
SEAL_LABELS = ('ubuntu-24.04',)
SEALED_TESTS = 'sealed-release-tests/v1'
BINDING = 'release-candidate-binding'
TESTS_RESULT = 'release-tests-result'
PRODUCT_MEMBERS = {'manifest.json', 'release-workspace-producer.json', 'notarization-proof.json', 'release-image-check.json'}
TEST_STEP = 'Test the exact release configuration'
LIMIT = 16 * 1024**2
SHA = re.compile('[a-f0-9]{64}')


def canonical(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(',', ':')).encode()).hexdigest()


def job_named(jobs, name, run_id, source, labels, *, conclusion='success'):
    matches = [job for job in jobs if job.get('name') == name]
    require(len(matches) == 1, 'Missing or ambiguous candidate job: ' + name)
    job = matches[0]
    require((on_mac_runner(job) if labels == ('macrunner',) else job.get('labels') == list(labels)) and job.get('status') == 'completed'
            and job.get('conclusion') == conclusion and job.get('run_id') == run_id
            and job.get('head_sha') == source and type(job.get('run_attempt')) is int,
            'Candidate job identity differs: ' + name)
    return job


def release_run(run_id, source):
    run = api(f'actions/runs/{run_id}')
    require(run.get('id') == run_id and run.get('head_sha') == source
            and run.get('path') == '.github/workflows/release.yml' and run.get('event') == 'workflow_dispatch'
            and run.get('repository', {}).get('full_name') == REPOSITORY,
            'Candidate run identity differs')
    return run, job_history(api, run)[-1]


def acquire(run, job, name, members):
    inventory = api(f"actions/runs/{run['id']}/artifacts?name={name}&per_page=100")
    require(inventory.get('total_count') == len(inventory.get('artifacts', [])) == 1,
            'Missing or ambiguous candidate artifact: ' + name)
    item = api('actions/artifacts/' + str(inventory['artifacts'][0]['id']))
    require(isinstance(item.get('digest'), str) and item['digest'].startswith('sha256:')
            and 0 < item.get('size_in_bytes', 0) <= LIMIT, 'Invalid candidate artifact: ' + name)
    verify_artifact(item, run, job, item['id'], item['digest'][7:], name)
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / 'artifact.zip'
        download(item, path)
        require(checksum(path) == item['digest'][7:], 'Candidate artifact changed: ' + name)
        with zipfile.ZipFile(path) as archive:
            names = set(archive.namelist())
            require(len(names) == len(archive.namelist()) and names == members,
                    'Unexpected candidate artifact entries: ' + name)
            files = {member: json.loads(archive_bytes(archive, member, LIMIT)) for member in names}
    return files, {'artifactID': item['id'], 'sha256': item['digest'][7:], 'jobID': job['id']}


def fresh_suite(suite, source):
    require(isinstance(suite, dict) and suite.get('sourceSHA') == source and suite.get('completed') is True
            and suite.get('configuration') == 'release' and suite.get('scope') == 'all' and suite.get('filter') == ''
            and not any(key in suite for key in ('retainedBackends', 'freshTestExecutions', 'reusedTestExecutions'))
            and all('reusedFrom' not in phase for phase in suite.get('phases', [])),
            'Release tests did not complete freshly for this source')
    return suite


def product_evidence(files, manifest, producer):
    from notarization_proof import summary, validate
    proof = validate(files['notarization-proof.json'], producer['dmgSHA256'])
    image = files['release-image-check.json']
    require(proof['mode'] == manifest['notaryMode'] and producer.get('notarization') == summary(proof),
            'Notarization proof differs from the signed candidate')
    expected = image.get('expected', {})
    require(image.get('schema') == 'nexgenvideo/release-image-check/1' and image.get('passed') is True
            and image.get('dmgSHA256') == producer['dmgSHA256']
            and expected.get('build') == manifest['identity']['build']
            and expected.get('version') == manifest['identity']['version']
            and expected.get('sourceSHA') == manifest['sourceSHA'] and expected.get('notaryMode') == proof['mode'],
            'Scripted image check is missing or failed')
    return {'notaryMode': proof['mode'], 'notarizationSubmissionID': proof['submissionID'],
            'appCDHash': proof['app']['cdhash'], 'imageCheckSHA256': canonical(image)}


def ran_tests(run, jobs, source):
    """The Release tests this run executed itself."""
    tester = job_named(jobs, 'release-tests', run['id'], source, ('macrunner',))
    steps = {step.get('name'): step.get('conclusion') for step in tester.get('steps', [])}
    require(steps.get(TEST_STEP) == 'success', 'Native Release tests did not pass')
    result, origin = acquire(run, tester, TESTS_RESULT, {'suite.json'})
    return {'schema': 'fresh-release-tests/v1', 'suite': fresh_suite(result['suite.json'], source),
            'origin': dict(origin, runID=run['id'])}


def signed_tests(run, jobs, identity):
    """The Release tests of an earlier signing run: its own, or the ones it bound at its gate."""
    if [job.get('conclusion') for job in jobs if job.get('name') == 'release-tests'] == ['skipped']:
        from internal_release_tests import recorded_tests
        return recorded_tests(run, jobs, identity)
    return ran_tests(run, jobs, run['head_sha'])


def seal(output):
    environment = os.environ
    require(environment.get('GITHUB_REPOSITORY') == REPOSITORY and environment.get('GITHUB_JOB') == 'candidate-seal',
            'Only the candidate-seal job may seal')
    run_id, harness, attempt = int(environment['GITHUB_RUN_ID']), environment['GITHUB_SHA'], int(environment['GITHUB_RUN_ATTEMPT'])
    run, jobs = release_run(run_id, harness)
    require(run['run_attempt'] == attempt, 'Candidate seal belongs to another attempt')
    require(all(job['conclusion'] != 'success' for listed in job_history(api, run)[:-1] for job in listed
                if job.get('name') == 'candidate-seal'), 'This run already sealed its candidate')
    release = job_named(jobs, 'release', run_id, harness, ('macrunner',))
    files, binding = acquire(run, release, BINDING, PRODUCT_MEMBERS)
    manifest, producer = files['manifest.json'], files['release-workspace-producer.json']
    product = manifest.get('sourceSHA')
    app = producer.get('app', {})
    require(isinstance(product, str) and re.fullmatch('[a-f0-9]{40}', product)
            and producer.get('sourceSHA') == product == app.get('NGVSourceCommit')
            and producer.get('runID') == str(run_id) and producer.get('runAttempt') == str(release['run_attempt'])
            and SHA.fullmatch(producer.get('dmgSHA256', ''))
            and app.get('CFBundleVersion') == manifest.get('identity', {}).get('build')
            and app.get('CFBundleShortVersionString') == manifest['identity'].get('version'),
            'Signed manifest and final DMG product differ')
    evidence = manifest.get('nativeEvidence', {})
    record = {'schema': SCHEMA, 'harnessSourceSHA': harness, 'sourceSHA': product, 'runID': run_id, 'attempt': attempt,
              'signedManifestSHA256': canonical(manifest), 'signedManifestRunID': manifest.get('runID'),
              'identity': manifest['identity'], 'appTreeSHA256': manifest.get('appTreeSHA256'),
              'dmgSHA256': producer['dmgSHA256'], 'notaryMode': manifest.get('notaryMode'),
              'releaseJobID': release['id'], 'binding': binding}
    require(evidence.get('schema') == SEALED_TESTS and product == harness and evidence.get('sourceSHA') == product
            and type(evidence.get('runID')) is int and evidence['runID'] == manifest.get('runID'),
            'Separately sealed candidate lacks its complete product evidence')
    if environment.get('INTERNAL_TEST_RUN'):
        from internal_release_tests import sealed_tests
        require(evidence['runID'] == run_id, 'Original test proof requires a new signed product')
        record['tests'] = sealed_tests(run, jobs, manifest['identity'])
    else:
        if evidence['runID'] == run_id:
            record['tests'] = ran_tests(run, jobs, product)
        else:
            record['tests'] = signed_tests(*release_run(evidence['runID'], product), manifest['identity'])
    record['product'] = product_evidence(files, manifest, producer)
    verify_record(record, harness, run_id, attempt)
    output.mkdir(parents=True, exist_ok=False)
    (output / 'release-candidate-seal.json').write_text(json.dumps(record, indent=2, sort_keys=True) + '\n')
    print('Sealed candidate ' + product + ' DMG ' + producer['dmgSHA256'] + ' with ' + record['tests']['schema'])
    return record


def verify_record(record, harness, run_id, attempt):
    tests = record.get('tests', {}) if isinstance(record, dict) else {}
    require(isinstance(record, dict) and record.get('schema') == SCHEMA and record.get('harnessSourceSHA') == harness
            and record.get('runID') == run_id and record.get('attempt') == attempt
            and SHA.fullmatch(str(record.get('dmgSHA256', ''))) and SHA.fullmatch(str(record.get('signedManifestSHA256', '')))
            and record.get('notaryMode') in ('dmg-only', 'app-and-dmg')
            and isinstance(record.get('identity'), dict) and isinstance(tests.get('schema'), str),
            'Candidate seal is malformed or belongs to another run')
    import internal_release_tests
    if tests['schema'] == internal_release_tests.SCHEMA:
        require(record['sourceSHA'] == harness
                and record['product']['notaryMode'] == record['notaryMode']
                and SHA.fullmatch(tests['binding']['sha256']) and tests['binding']['artifactID'] > 0,
                'Internal candidate lacks its verified product or test binding')
        internal_release_tests.verify_binding(tests, harness, record['signedManifestRunID'], record['identity'])
    else:
        require(tests['schema'] == 'fresh-release-tests/v1' and 'product' in record
                and fresh_suite(tests.get('suite'), record['sourceSHA']) is not None
                and record['product'].get('notaryMode') == record['notaryMode'],
                'Candidate seal lacks fresh Release tests or product evidence')
    return record


def sealed_producer(run_id, source):
    """The producer record of a sealed release run, taken from the exact binding its seal names."""
    record = require_sealed(run_id, source)
    require(record is not None, 'The app does not come from a release run')
    run, jobs = release_run(run_id, source)
    files, binding = acquire(run, job_named(jobs, 'release', run_id, source, ('macrunner',)), BINDING, PRODUCT_MEMBERS)
    producer = files['release-workspace-producer.json']
    require(binding == record.get('binding') and producer.get('dmgSHA256') == record['dmgSHA256']
            and SHA.fullmatch(str(producer.get('diagnosticAppTreeSHA256', ''))),
            'The product binding differs from the sealed candidate')
    return producer


def require_sealed(run_id, source, dmg_sha256=''):
    """An acceptance that takes its app from another run may use a release run only once its seal passed."""
    path = api(f'actions/runs/{run_id}').get('path')
    if path != '.github/workflows/release.yml':
        require(not dmg_sha256, 'A disk image can only come from a release run')
        print(f'Run {run_id} built this app without a release image; there is no seal to check.')
        return None
    run, jobs = release_run(run_id, source)
    job = job_named(jobs, 'candidate-seal', run_id, source, SEAL_LABELS)
    files, _ = acquire(run, job, 'release-candidate-seal', {'release-candidate-seal.json'})
    record = verify_record(files['release-candidate-seal.json'], source, run_id, job['run_attempt'])
    require(not dmg_sha256 or record['dmgSHA256'] == dmg_sha256, 'The seal of this run names another disk image')
    print(f'Run {run_id} sealed the disk image ' + record['dmgSHA256'])
    return record


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument('--output', type=Path)
    action.add_argument('--require-sealed', type=int, metavar='RUN')
    parser.add_argument('--source')
    parser.add_argument('--dmg-sha256', default='')
    arguments = parser.parse_args()
    if arguments.output:
        seal(arguments.output)
    else:
        require_sealed(arguments.require_sealed, arguments.source, arguments.dmg_sha256)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, KeyError, TypeError, OSError, zipfile.BadZipFile) as error:
        raise SystemExit('::error::Candidate is void: ' + str(error))
