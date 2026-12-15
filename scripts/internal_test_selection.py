"""Plan and verify an internal Release test delta against one reviewed, sealed full run."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import zipfile

from candidate_seal import (LIMIT, SEAL_LABELS, TEST_STEP, TESTS_RESULT, acquire, canonical, job_named,
                            release_run, require, verify_record)
from internal_release_tests import BASE, PHASES, completed, toolchain, verify_suite
from retained_app_test_products import api, archive_bytes, checksum, download, verify_artifact
from verified_pr_source_checks import git
from verify_swift_test_output import assess_output

IMPACT = 'scripts/fixtures/internal-test-impact.json'
SCHEMA = 'internal-release-selection/v1'
XCTEST = PHASES[0]


def xctest_ids(lines):
    ids = {}
    for kind in ('started', 'passed'):
        pattern = r"^Test Case '-\[(\S+ \S+)\]' " + kind + (r'\.$' if kind == 'started' else r' \(')
        ids[kind] = sorted(re.findall(pattern, lines, re.M))
    require(ids['started'] == ids['passed'] and len(set(ids['passed'])) == len(ids['passed']) > 0,
            'XCTest case names must each start and pass once')
    return ids['passed']


def xctest_inventory(run, tester, producer):
    origin = producer['logs']
    item = api('actions/artifacts/' + str(origin['artifactID']))
    verify_artifact(item, run, tester, origin['artifactID'], origin['sha256'], 'release-test-evidence')
    require(0 < item['size_in_bytes'] <= LIMIT, 'Invalid original Release test log archive')
    with tempfile.TemporaryDirectory() as folder:
        path = Path(folder) / 'logs.zip'
        download(item, path)
        require(checksum(path) == origin['sha256'], 'Original Release log digest differs')
        with zipfile.ZipFile(path) as archive:
            names = [name for name in archive.namelist() if name.endswith('/release-test-evidence/xctest/console.log')]
            require(len(names) == 1, 'Expected exactly one original XCTest log')
            return xctest_ids(archive_bytes(archive, names[0], LIMIT).decode())


def phase_inventory(phase):
    require(phase['status'] == 'verified-execution' and phase['exitCode'] == 0
            and phase['framework']['passed'] is True and not phase['framework']['failures'],
            'Incomplete phase ' + phase['name'])
    if phase['name'] == XCTEST:
        ids = phase['passedCaseIDs']
        require(len(ids) == phase['testCaseExecutions'], 'XCTest execution count differs')
        return dict(passed=ids, skipped=[])
    events = phase['events']
    ids, skips = events['endedFunctionIDs'], events['skippedFunctionIDs']
    require(events['runStarted'] == events['runEnded'] == 1 and events['startedFunctionIDs'] == ids
            and events['functionExecutions'] == len(ids) and events['discoveredFunctionIDs'] == sorted(ids + skips)
            and not set(ids).intersection(skips), 'Swift Testing identity or completion mismatch')
    return dict(passed=ids, skipped=skips)


def baseline(producer):
    run_id, head = producer['runID'], producer['sourceSHA']
    run, jobs = release_run(run_id, head)
    failures = [job['name'] for job in jobs if job['conclusion'] not in ('success', 'skipped')]
    require(run['status'] == 'completed' and run['actor']['login'] == 'iret77' and run['head_branch'] == BASE
            and ((run['conclusion'] == 'success' and not failures)
                 or (run['conclusion'] == 'failure' and failures == ['acceptance-pending'])),
            'Only an original sealed internal candidate with successful native tests is eligible')
    tester = job_named(jobs, 'release-tests', run_id, head, ('macrunner',))
    require(tester['id'] == producer['jobID'], 'Unexpected original test job')
    completed(tester, ('Resolve the locked release dependencies', 'Bump version',
                       'Build the exact release test configuration', 'Stage release test runtime inputs', TEST_STEP,
                       'Verify release tests did not mutate tracked source', 'Retain the Release test result for the candidate seal'))
    sealer = job_named(jobs, 'candidate-seal', run_id, head, SEAL_LABELS)
    files, seal_origin = acquire(run, sealer, 'release-candidate-seal', ({'release-candidate-seal.json'},))
    seal = verify_record(files['release-candidate-seal.json'], head, run_id)
    tests = seal['tests']
    files, origin = acquire(run, tester, TESTS_RESULT, ({'suite.json'},))
    suite = files['suite.json']
    require(seal_origin == dict(producer['seal'], jobID=sealer['id'])
            and origin == dict(producer['result'], jobID=tester['id'])
            and seal['sourceSHA'] == head and seal['identity']['version'] == producer['version']
            and tests['schema'] == 'fresh-release-tests/v1' and tests['origin'] == dict(origin, runID=run_id)
            and tests['suite'] == suite, 'Original test artifacts do not match the candidate seal')
    verify_suite(suite, head)
    suite['phases'][0]['passedCaseIDs'] = xctest_inventory(run, tester, producer)
    inventory = {phase['name']: phase_inventory(phase) for phase in suite['phases']}
    require(sum(len(record['passed']) for record in inventory.values()) == suite['testExecutions'],
            'Original executions differ from the sealed count')
    return inventory


def suite_name(identity):
    return identity.split('/')[0].split(' ')[0].split('.')[-1]


def select(inventory, changes, producer):
    require(set(inventory) == set(PHASES), 'Incomplete original test phases')
    suites, individual, added = set(), set(), set()
    for path, change in changes.items():
        require(change['symbols'] and change['reason'].strip() and (change['suites'] or change.get('tests')),
                'Missing reviewed dependency or test selection for ' + path)
        suites.update(change['suites'])
        individual.update(change.get('tests', []))
        for identity in change.get('adds', []):
            require(path.startswith('Tests/') and suite_name(identity) in change['suites'] and identity not in added,
                    'Unexpected new test identity')
            added.add(identity)
    result = {}
    for name in PHASES:
        record = inventory[name]
        passed, skips = record['passed'], record['skipped']
        require(passed and sorted(set(passed)) == passed and sorted(set(skips)) == skips
                and not set(passed).intersection(skips) and (name != XCTEST or not skips)
                and producer['inventory'][name] == dict(passed=canonical(passed),
                                                        skipped=None if name == XCTEST else canonical(skips)),
                'Original test inventory differs for ' + name)
        selected = sorted(identity for identity in passed if suite_name(identity) in suites or identity in individual)
        require(not any(suite_name(identity) in suites for identity in skips),
                'A selected suite contains a previously skipped test and requires explicit qualification')
        result[name] = dict(execute=selected, retain=sorted(set(passed) - set(selected)), skipped=skips)
    for identity in added:
        require(not any(identity in group for phase in result.values() for group in phase.values()),
                'New test already exists')
        phase = XCTEST if ' ' in identity else PHASES[1] if identity.startswith('NexGenEngineTests.') else PHASES[2]
        result[phase]['execute'].append(identity)
    for phase in result.values():
        phase['execute'].sort()
    executed = {identity for phase in result.values() for identity in phase['execute']}
    require(executed and individual <= executed and suites <= {suite_name(i) for i in executed},
            'Unknown or empty test selection')
    return result


def declares(source, symbol):
    return re.search(r'\b(?:func|var|let|case|struct|enum|class|actor|protocol|extension|typealias)\s+'
                     + re.escape(symbol) + r'\b', source) is not None


def probe_only(before, after):
    probe = re.compile(r'^(\s*\.reviewAcceptanceProbe\("[.\w]+"), '
                       r'(?:state: (\w+)|text: (\w+) \? "expanded" : "collapsed")\)$')
    original, updated = before.splitlines(), after.splitlines()
    if len(original) != len(updated):
        return False
    edits = [(probe.fullmatch(a), probe.fullmatch(b)) for a, b in zip(original, updated) if a != b]
    return bool(edits) and all(a and b and a[1] == b[1] and a[2] is not None and a[2] == b[3] for a, b in edits)


def check_native_harness(tree, head, harness):
    entry = git('show', tree + ':Sources/NexGenVideo/App/WorkspaceUIAcceptance.swift')
    for path, evidence in harness.items():
        symbols, cases = evidence['symbols'], evidence['cases']
        probe = path == 'Sources/NexGenVideo/Inspector/Components/AssetProvenanceSection.swift'
        require((probe or re.fullmatch(r'Sources/NexGenVideo/App/\w+(?:Acceptance|Recognition)\.swift', path))
                and git('ls-tree', tree, '--', path) == '100644 blob ' + evidence['blob'] + '\t' + path,
                'Unreviewed native harness: ' + path)
        source = git('show', tree + ':' + path)
        if probe:
            require(probe_only(git('show', head + ':' + path), source), 'Changed product behavior: ' + path)
        require(evidence['reason'].strip() and cases and all('case "' + case + '"' in entry for case in cases)
                and symbols and all(re.fullmatch(r'\w+', symbol) and declares(source, symbol) for symbol in symbols),
                'Missing native case or harness dependency: ' + path)
        for revision in (head, tree):
            matches = subprocess.run(['git', 'grep', '-l', '-E', '|'.join(symbols), revision, '--', 'Tests'],
                                     capture_output=True, timeout=30)
            require(matches.returncode == 1 and not matches.stderr and not matches.stdout,
                    'Native harness has a possible unit test consumer: ' + path)


def reviewed_delta(inputs):
    tree = inputs['treeSHA']
    require(re.fullmatch('[a-f0-9]{40}', tree) and git('cat-file', '-t', tree) == 'tree',
            'Selection source tree differs')
    impact = json.loads(git('show', tree + ':' + IMPACT))
    producer = impact['producer']
    require(impact['schema'] == 'internal-test-impact/v1' and producer['runID'] != inputs['runID']
            and inputs['toolchain'] == producer['toolchain'] and inputs['version'] == producer['version'],
            'Release test environment changed')
    head = producer['sourceSHA']
    require(re.fullmatch('[a-f0-9]{40}', head), 'Invalid original source')
    if subprocess.run(['git', 'cat-file', '-e', head + '^{tree}'], stderr=subprocess.DEVNULL).returncode:
        subprocess.run(['git', 'fetch', '--no-tags', '--depth=1', 'origin', head], check=True, timeout=90)
    require(git('rev-parse', head + '^{tree}') == producer['treeSHA'], 'Original test checkout differs')
    changed = set(filter(None, git('diff', '--no-renames', '--name-only', '-z', head, tree, '--').split('\0')))
    changes = impact['changes']
    approved = impact['reviewedTooling']
    harness = impact.get('nativeHarness', {})
    classified = set(changes) | set(approved) | set(harness) | {IMPACT}
    require(len(classified) == len(changes) + len(approved) + len(harness) + 1 and changed == classified,
            'Unreviewed Release test delta: ' + str(sorted(changed ^ classified)))
    check_native_harness(tree, head, harness)
    for path, digest in approved.items():
        require(path.startswith(('scripts/', '.github/workflows/'))
                and git('rev-parse', tree + ':' + path) == digest, 'Unreviewed tooling change: ' + path)
    for path, change in changes.items():
        require(path.startswith(('Sources/', 'Engine/', 'Tests/')) and path.endswith('.swift')
                and git('ls-tree', tree, '--', path) == '100644 blob ' + change['blob'] + '\t' + path,
                'Unreviewed source change: ' + path)
        source = git('show', tree + ':' + path)
        require(all(declares(source, symbol) for symbol in change['symbols']), 'Missing affected symbol: ' + path)
        if path.startswith('Tests/'):
            before = (subprocess.check_output(['git', 'show', head + ':' + path], timeout=30)
                      if git('ls-tree', head, '--', path) else b'')
            after = subprocess.check_output(['git', 'show', tree + ':' + path], timeout=30)
            require(after.startswith(before) and change.get('adds'), 'Existing test source must remain unchanged')
            for identity in change['adds']:
                filename, number, column = identity.split('/')[-1].split(':')
                line = after.decode().splitlines()[int(number) - 1]
                require(filename == Path(path).name and line[int(column) - 1:].startswith('Test ')
                        and identity.split('/')[1] in line, 'New test declaration differs')
        else:
            references = change['testReferences']
            require(references and all(re.fullmatch(r'\w+', name) for name in references),
                    'Missing test dependency boundary')
            callers = git('grep', '-l', '-w', '-E', '|'.join(references), tree, '--', 'Tests').splitlines()
            excluded = change.get('exclusions', {})
            require(sorted(caller.split(':', 1)[1] for caller in callers) == sorted(change['testFiles'] + list(excluded)),
                    'Unclassified test caller: ' + path)
            for test_file, exclusion in excluded.items():
                require(test_file not in changed and exclusion['reason'].strip()
                        and git('rev-parse', tree + ':' + test_file) == exclusion['blob'],
                        'Excluded caller changed: ' + test_file)
            for test_file in change['testFiles']:
                tests = git('show', tree + ':' + test_file)
                affected = change['suites'] + [suite_name(identity) for identity in change.get('tests', [])]
                require(any(suite in tests for suite in affected), 'Unknown test consumer: ' + test_file)
    return impact


def plan(inputs, impact, inventory):
    phases = select(inventory, impact['changes'], impact['producer'])
    return dict(schema=SCHEMA, inputs=inputs, producer=impact['producer'], impactSHA256=canonical(impact),
                inventory=inventory, phases=phases)


def prepare(inputs, run_id):
    require(inputs['treeSHA'] == git('rev-parse', 'HEAD^{tree}'), 'Plan does not cover this checkout')
    impact = reviewed_delta(inputs)
    require(str(impact['producer']['runID']) == run_id, 'Unexpected test baseline')
    selection = plan(inputs, impact, baseline(impact['producer']))
    for path, evidence in impact.get('nativeHarness', {}).items():
        print(path, ', '.join(evidence['symbols']), '=> native only', ', '.join(evidence['cases']), evidence['reason'])
    for path, change in impact['changes'].items():
        print(path, ', '.join(change['symbols']), '=>', ', '.join(change['suites'] + change.get('tests', [])), change['reason'])
        for excluded, record in change.get('exclusions', {}).items():
            print('Excluded', excluded, record['reason'])
    for name, record in selection['phases'].items():
        print(name, 'execute', record['execute'], 'retain', len(record['retain']), 'from', run_id,
              'previously skipped', record['skipped'])
    return selection


def phase_filters(selection):
    filters = {}
    for name, record in selection['phases'].items():
        retained = {suite_name(identity) for identity in record['retain']}
        terms = set()
        for identity in record['execute']:
            suite = suite_name(identity)
            if suite not in retained:
                terms.add(re.escape(suite))
            elif name == XCTEST:
                terms.add(re.escape(identity.replace(' ', '/')) + '$')
            else:
                terms.add(re.escape(identity.rsplit('/', 1)[0]))
        if terms:
            filters[name] = '|'.join(sorted(terms))
    return filters


def verify_selected(suite, inputs, *, authenticate=False):
    impact = reviewed_delta(inputs)
    selection = suite['selection']
    inventory = baseline(impact['producer']) if authenticate else selection['inventory']
    require(selection == plan(inputs, impact, inventory), 'Internal Release selection changed')
    filters = phase_filters(selection)
    require(suite['sourceSHA'] == inputs['sourceSHA'] and suite['configuration'] == 'release'
            and suite['scope'] == 'internal-selection' and suite['completed'] is True
            and suite['serialAppTests'] is True and suite['filter'] == filters
            and [phase['name'] for phase in suite['phases']] == [name for name in PHASES if name in filters],
            'Incomplete selected Release suite')
    expected = dict(xctest=2 if XCTEST in filters else 0, swiftTesting=len(set(filters) - {XCTEST}))
    framework = suite['combinedFrameworks']
    require(framework['passed'] is True and not framework['failures']
            and framework['startedRuns'] == framework['completedRuns'] == framework['expectedRuns'] == expected,
            'Selected framework run counts differ')
    fresh = 0
    for phase in suite['phases']:
        name = phase['name']
        command = phase['command']
        require(command.count('--filter') == 1 and command[command.index('--filter') + 1] == filters[name]
                and 'reusedFrom' not in phase, 'Unverified phase execution')
        current = phase_inventory(phase)
        require(not current['skipped'] and current['passed'] == selection['phases'][name]['execute'],
                'Selected tests did not each pass once: ' + name)
        if name == PHASES[2]:
            receipt = phase['originalHostReceipt']
            require(receipt['completed'] is True and receipt['abiSucceeded'] is True
                    and receipt['sourceSHA'] == inputs['sourceSHA'] and receipt['pid'] == phase['pid']
                    and '--no-parallel' in command, 'Selected App host proof differs')
        fresh += len(current['passed'])
    retained = sum(len(record['retain']) for record in selection['phases'].values())
    require(fresh > 0 and suite['testExecutions'] == suite['freshTestExecutions'] == fresh
            and suite['reusedTestExecutions'] == retained, 'Execution count mismatch')


def main():
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument('--preview', action='store_true')
    parser.add_argument('suite', type=Path, nargs='?')
    parser.add_argument('log', type=Path, nargs='?')
    args = parser.parse_args()
    if args.preview:
        require(not args.suite and not args.log and os.environ['GITHUB_SHA'] == git('rev-parse', 'HEAD'),
                'Preview requires its original checkout')
        producer = json.loads(Path(IMPACT).read_bytes())['producer']
        inputs = dict(treeSHA=git('rev-parse', 'HEAD^{tree}'), toolchain=toolchain(),
                      runID=int(os.environ['GITHUB_RUN_ID']), version=producer['version'])
        prepare(inputs, str(producer['runID']))
        return
    require(args.suite and args.log, 'The serialized result and original console log are required')
    suite = json.loads(args.suite.read_bytes())
    verify_selected(suite, suite['selection']['inputs'])
    counts = suite['combinedFrameworks']['expectedRuns']
    actual = assess_output(args.log, swift_testing_runs=counts['swiftTesting'], xctest_runs=counts['xctest'],
                           xctest_filtered=True)
    require(actual == suite['combinedFrameworks'], 'Release log and selected framework proof differ')
    print('Verified', suite['freshTestExecutions'], 'fresh and', suite['reusedTestExecutions'], 'retained tests')


if __name__ == '__main__':
    main()
