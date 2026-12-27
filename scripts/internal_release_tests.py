"""Bind an original Release test run to the identical reviewed tree of an internal image."""
import argparse
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import subprocess

from candidate_seal import (REPOSITORY, SHA, TEST_STEP, TESTS_RESULT, acquire, fresh_suite,
                            job_named, release_run, require)
from run_macos_tests import merged_app_events
from verified_pr_source_checks import git, original_checks, write

SCHEMA = 'verified-tree-release-tests/v1'
BASE = 'iret77/rc-delivery-base-795'
PROOF = 'internal-test-binding'
PHASES = ['xctest', 'engine-swift-testing', 'app-swift-testing']


def dispatch(inputs, producing):
    expected = {'dry_run': 'true', 'artifact_only': 'true', 'internal_image_only': 'true',
                'internal_tests_only': 'true' if producing else 'false',
                'defer_private_audio': 'false', 'notarize_app_separately': 'false'}
    require(all(inputs.get(k, 'false') == v for k, v in expected.items())
            and re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', inputs['version'])
            and re.fullmatch('[1-9][0-9]*', inputs['verified_pr_run_id']),
            'Only an internal image with complete PR checks may retain native tests')
    selector = inputs.get('internal_release_tests_run_id', '')
    require(selector == '' if producing else re.fullmatch('[1-9][0-9]*', selector),
            'Select either the original tests or their verified result')
    allowed = set(expected) | {'version', 'verified_pr_run_id', 'internal_release_tests_run_id'}
    if not producing:
        # The image that reuses the tests is gated on its UI runs; the tests-only producer never names them.
        allowed.add('verified_ui_run_ids')
    baseline = inputs.get('internal_test_baseline_id', '')
    if baseline:
        require(producing and re.fullmatch('[1-9][0-9]*', baseline),
                'Only a tests-only producer can select an original test baseline')
        allowed.add('internal_test_baseline_id')
    require(not any(value for key, value in inputs.items() if key not in allowed),
            'Additional release or recovery inputs are not eligible')
    return int(inputs['verified_pr_run_id']), int(selector) if selector else int(os.environ['GITHUB_RUN_ID'])


def toolchain():
    def version(*args):
        return subprocess.check_output(args, text=True, timeout=30).strip()
    return {'machine': platform.machine(), 'python': platform.python_version(),
            'os': version('sw_vers', '-buildVersion'), 'swift': version('swift', '--version'),
            'xcode': version('xcodebuild', '-version'), 'sdk': version('xcrun', '--sdk', 'macosx', '--show-sdk-build-version')}


def test_inputs(receipt, pr_id, test_id, version):
    require(receipt['runID'] == pr_id and receipt['baseRef'] == BASE
            and receipt['treeSHA'] == git('rev-parse', 'HEAD^{tree}'),
            'Native tests require the exact verified PR tree')
    plist = plistlib.loads(Path('Sources/NexGenVideo/Resources/Info.plist').read_bytes())
    return {'schema': 'internal-test-inputs/v1', 'prRunID': pr_id, 'runID': test_id, 'attempt': 1,
            'sourceSHA': receipt['headSHA'], 'treeSHA': receipt['treeSHA'], 'checkoutSHA': receipt['checkoutSHA'],
            'version': version, 'build': str(int(plist['CFBundleVersion']) + 1), 'toolchain': toolchain()}


def verify_app_processes(phase, head):
    """Every discovered App test ran once, in one of the serialized processes that each prove their own host."""
    processes = phase['processes']
    require(processes and len({process['pid'] for process in processes}) == len(processes),
            'Missing or repeated App test process')
    for process in (phase['discovery'], *processes):
        receipt = process['originalHostReceipt']
        require(process['exitCode'] == 0 and receipt['completed'] is True and receipt['abiSucceeded'] is True
                and receipt['pid'] == process['pid'] and receipt['sourceSHA'] == head,
                'App test host proof differs: ' + process['name'])
    require(all(process['status'] == 'verified-execution' and process['framework']['passed'] is True
                and '--no-parallel' in process['command'] and process['events']['runEnded'] == 1 for process in processes)
            and merged_app_events(phase['events']['discoveredFunctionIDs'],
                                  [process['events'] for process in processes]) == phase['events'],
            'App test processes do not add up to the complete suite')


def verify_suite(suite, head):
    fresh_suite(suite, head)
    frameworks = suite['combinedFrameworks']
    # Runs before the split have one App process without its own record.
    split = 'processes' in suite['phases'][-1]
    app_runs = len(suite['phases'][-1]['processes']) if split else 1
    require(suite['serialAppTests'] is True and suite['testExecutions'] > 0
            and [phase['name'] for phase in suite['phases']] == PHASES
            and all(phase['status'] == 'verified-execution' for phase in suite['phases'])
            and frameworks['passed'] is True and not frameworks['failures']
            and frameworks['startedRuns'] == frameworks['completedRuns'] == {'xctest': 2, 'swiftTesting': 1 + app_runs},
            'Incomplete original Release suite')
    if split:
        verify_app_processes(suite['phases'][-1], head)


def verify_binding(proof, source, run_id, identity):
    inputs = proof['inputs']
    require(proof['schema'] == SCHEMA and proof['sourceSHA'] == source == identity['sourceSHA']
            and proof['runID'] == run_id != inputs['runID'] and inputs['attempt'] == 1
            and inputs['schema'] == 'internal-test-inputs/v1'
            and inputs['treeSHA'] == git('rev-parse', source + '^{tree}')
            and inputs['version'] == identity['version'] and inputs['build'] == identity['build']
            and inputs['prRunID'] > 0 and inputs['runID'] > 0 and inputs['toolchain']
            and proof['origin']['jobID'] == proof['inputOrigin']['jobID']
            and all(origin['artifactID'] > 0 and origin['runID'] == inputs['runID'] and SHA.fullmatch(origin['sha256'])
                    for origin in (proof['origin'], proof['inputOrigin'])),
            'Original tests differ from the sealed candidate')
    tested = inputs
    if 'carryOver' in proof:
        from internal_test_carryover import verify_delta
        retained = proof['carryOver']
        tested = retained['producerInputs']
        require(tested == dict(inputs, **{key: tested[key] for key in ('sourceSHA', 'prRunID', 'checkoutSHA', 'treeSHA')})
                and retained['comparison'] == verify_delta(tested, inputs),
                'Sealed Release test comparison differs')
    if 'selection' in proof['suite']:
        from internal_test_selection import verify_selected
        require('carryOver' not in proof, 'Selected tests require the exact verified tree')
        verify_selected(proof['suite'], tested)
    else:
        verify_suite(proof['suite'], tested['sourceSHA'])


def completed(job, names):
    for name in names:
        matching = [step for step in job['steps'] if step['name'] == name]
        require(len(matching) == 1 and matching[0]['status'] == 'completed'
                and matching[0]['conclusion'] == 'success', 'Missing successful step: ' + name)


def skipped(jobs, name):
    require([job['conclusion'] for job in jobs if job['name'] == name] == ['skipped'],
            'Expected one skipped job: ' + name)


def bind(expected, source, run_id):
    from verified_pr_source_checks import api
    test_id = expected['runID']
    head = api(f'actions/runs/{test_id}')['head_sha']
    run, jobs = release_run(test_id, head)
    require(run['status'] == 'completed' and run['conclusion'] == 'success'
            and run['actor']['login'] == 'iret77' and test_id != run_id, 'Original test run did not pass')
    skipped(jobs, 'release-gate')
    skipped(jobs, 'release')
    tester = job_named(jobs, 'release-tests', test_id, head, ('macrunner',))
    completed(tester, ('Bind original internal test inputs', 'Resolve the locked release dependencies',
                       'Bump version', 'Build the exact release test configuration', 'Stage release test runtime inputs',
                       TEST_STEP, 'Verify release tests did not mutate tracked source',
                       'Retain the Release test result for the candidate seal', 'Retain original internal test inputs'))
    files, inputs = acquire(run, tester, 'internal-test-inputs', {'internal-test-inputs.json'})
    original = files['internal-test-inputs.json']
    require(original['sourceSHA'] == head, 'Release test source does not match the run')
    extra = {}
    if head != expected['sourceSHA']:
        from internal_test_carryover import carry_over
        extra['carryOver'] = carry_over(original, expected)
    else:
        require(original == expected, 'Original Release test inputs differ')
    files, origin = acquire(run, tester, TESTS_RESULT, {'suite.json'})
    if 'selection' in files['suite.json']:
        from internal_test_selection import verify_selected
        require(not extra, 'Selected tests cannot cross another source change')
        verify_selected(files['suite.json'], original, authenticate=True)
    else:
        verify_suite(files['suite.json'], head)
    return {'schema': SCHEMA, 'sourceSHA': source, 'runID': run_id, 'inputs': expected,
            'inputOrigin': dict(inputs, runID=test_id), 'origin': dict(origin, runID=test_id), 'suite': files['suite.json'], **extra}


def sealed_tests(run, jobs, identity):
    source, run_id = run['head_sha'], run['id']
    skipped(jobs, 'release-tests')
    gate = job_named(jobs, 'release-gate', run_id, source, ('macrunner',))
    completed(gate, ('Bind exact PR source checks', 'Verify the original internal Release test run against the merged PR',
                     'Retain the verified internal Release test binding'))
    files, origin = acquire(run, gate, PROOF, {'internal-tests.json'})
    proof = files['internal-tests.json']
    require(origin['sha256'] == os.environ['INTERNAL_TEST_PROOF'] and run['head_branch'] == BASE
            and proof['inputs']['runID'] == int(os.environ['INTERNAL_TEST_RUN'])
            and proof['inputs']['prRunID'] == int(os.environ['INTERNAL_PR_RUN']),
            'Candidate test binding differs from the release gate')
    verify_binding(proof, source, run_id, identity)
    return dict(proof, binding=origin)


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument('action', choices=('record', 'bind'))
    parser.add_argument('--source', type=Path)
    parser.add_argument('--output', type=Path, required=True)
    args = parser.parse_args()
    producing = args.action == 'record'
    source, run_id = os.environ['GITHUB_SHA'], int(os.environ['GITHUB_RUN_ID'])
    require(os.environ['GITHUB_REPOSITORY'] == REPOSITORY and os.environ['GITHUB_RUN_ATTEMPT'] == '1'
            and os.environ['GITHUB_JOB'] == ('release-tests' if producing else 'release-gate')
            and os.environ['GITHUB_REF_TYPE'] == 'branch' and os.environ['GITHUB_ACTOR'] == 'iret77'
            and os.environ['GITHUB_EVENT_NAME'] == 'workflow_dispatch' and git('rev-parse', 'HEAD') == source
            and not git('status', '--porcelain', '--untracked-files=no'), 'Invalid internal release checkout')
    inputs = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_bytes())['inputs']
    pr_id, test_id = dispatch(inputs, producing)
    if producing:
        receipt = original_checks(pr_id)[5]
        require(receipt['headSHA'] == source, 'Test producer is not the verified PR head')
    else:
        verified = json.loads(args.source.read_bytes())
        require(verified['schema'] == 'core-pr-source-composition/v1' and verified['sourceSHA'] == source
                and verified['runID'] == str(run_id) and verified['attempt'] == '1'
                and os.environ['GITHUB_REF_NAME'] == BASE, 'Verified PR composition differs')
        receipt = verified['originalReceipt']
    expected = test_inputs(receipt, pr_id, test_id, inputs['version'])
    if producing and inputs.get('internal_test_baseline_id'):
        from internal_test_selection import prepare
        write(args.output.with_name('internal-test-plan.json'), prepare(expected, inputs['internal_test_baseline_id']))
    write(args.output, expected if producing else bind(expected, source, run_id))


if __name__ == '__main__':
    main()
