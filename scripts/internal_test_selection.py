"""Plan and verify an internal Release test delta against one reviewed, sealed full run."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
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
PROBE = 'Sources/NexGenVideo/Inspector/Components/AssetProvenanceSection.swift'
HARNESS_FILE = re.compile(r'Sources/NexGenVideo/App/\w+(?:Acceptance|Recognition)\.swift')
HARNESS_DRIVER = 'Sources/NexGenVideo/App/ProductionVisualSourcesDriver.swift'
BUILD_BASE = 'Sources/NexGenVideo/Resources/Info.plist'
ROLES = ('app', 'harness')
# A change lays out the screen when it is view code, a design token, a font, geometry or text shown on screen.
LAYOUT_PATHS = ('Sources/NexGenVideo/UI/',)
LAYOUT_RESOURCES = ('.ttf', '.otf', '.png', '.jpg', '.pdf', '.svg', '.icns', '.strings', '.stringsdict', '.xcstrings')
UI_IMPORT = re.compile(r'^[ \t]*(?:@\w+[ \t]+)*import[ \t]+(?:\w+[ \t]+)?(SwiftUI|AppKit|Cocoa|AVKit|QuartzCore|CoreText|MetalKit|SceneKit|SpriteKit|WebKit|PDFKit|UIKit)\b', re.M)
# Only these are logic, and only without a layout symbol: engine, packs, processes, models, pipeline, generation, stores.
LOGIC_PATHS = ('Engine/', 'Sources/MusicvideoPlugin/', 'Sources/FixtureFictionPlugin/', 'Sources/Bpy', 'Sources/NexGenVideoBpy',
               'Sources/HangDiagnostics/', 'Sources/HangStackSampler/', 'Sources/NexGenVideoDiagnostics/',
               'Sources/NexGenVideo/Models/', 'Sources/NexGenVideo/Agent/Pipeline/', 'Sources/NexGenVideo/Generation/',
               'Sources/NexGenVideo/Audio/', 'Sources/NexGenVideo/Transcription/', 'Sources/NexGenVideo/Telemetry/')
LOGIC_FILE = re.compile(r'\w*(?:Store|Writer|Service|Client|Schema|Contract)(?:\+\w+)?\.swift')
LAYOUT_SYMBOL = re.compile(r'\bAppTheme\b|\bCGFloat\b|\bEdgeInsets\b|\bsome View\b|:\s*View\b|\bViewModifier\b|@ViewBuilder\b|\bNS[A-Z]\w*(?:View|Window|Panel|Font|Color|Image|Layout\w*)\b'
                           r'|\bCALayer\b|\b(?:CG|NS)(?:Rect|Size|Point|EdgeInsets)\b|\bString\(localized:|\bNSLocalizedString\b'
                           r'|\bLocalizedString(?:Key|Resource)\b|\bAttributedString\b')
ATTRIBUTES = r'(?:@\w+(?:\([^)\n]*\))?\s+)*'
# Declarations a rewritten test file may use: a test function without parameters as a member of a top-level type.
TEST_TYPE = re.compile('^' + ATTRIBUTES + r'(?:(?:public|private|fileprivate|internal|open|final)\s+)*(?:struct|class|extension|enum|actor)\s+(\w+)([^{\n]*)')
SWIFT_TEST = re.compile('^    ' + ATTRIBUTES + r'(@Test)\s+(?:(?:@\w+|static|nonisolated|private|fileprivate)\s+)*func\s+(\w+)\(\)')
XC_TEST = re.compile(r'^    (?:(?:@\w+|override|final|nonisolated)\s+)*func\s+(test\w*)\(\)')
TOP_LEVEL = re.compile('^' + ATTRIBUTES + r'((?:(?:public|private|fileprivate|internal|open|final|indirect|nonisolated)\s+)*)'
                       r'(struct|enum|class|actor|protocol|extension|typealias)\s+(\w+)', re.M)
MEMBER = re.compile('^    ' + ATTRIBUTES + r'((?:(?:public|private|fileprivate|internal|open|final|static|class|override|'
                    r'nonisolated|mutating|nonmutating|lazy|weak|unowned|convenience|required|dynamic)\s+)*)'
                    r'(?:func|var|let|subscript|typealias|struct|enum|class|actor)\s+(\w+)', re.M)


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
            and seal['identity']['build'] == producer['build']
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


def declared_tests(path, source):
    """Every test identity a test file declares, by suite, function, file, line and column; other forms fail."""
    module, name = path.split('/')[1], Path(path).name
    suite, case_class, found = None, False, []
    for number, line in enumerate(source.splitlines(), 1):
        if declaration := TEST_TYPE.match(line):
            suite, case_class = declaration[1], 'XCTestCase' in declaration[2]
        if test := SWIFT_TEST.match(line):
            found.append(module + '.' + suite + '/' + test[2] + '()/' + name + ':' + str(number) + ':' + str(test.start(1) + 2))
        elif case_class and (test := XC_TEST.match(line)):
            found.append(module + '.' + suite + ' ' + test[1])
    require(suite and source.count('@Test') == sum('/' in identity for identity in found)
            and len(set(found)) == len(found), 'Unsupported test declaration in rewritten file: ' + path)
    return sorted(found)


def replaced(identity, rewritten):
    """Whether a producer identity belongs to a rewritten test file and so leaves the retained results."""
    if ' ' in identity:
        return any(suite_name(identity) in change['suites'] for change in rewritten.values())
    return identity.rsplit('/', 1)[-1].split(':')[0] in rewritten


def select(inventory, changes, producer):
    require(set(inventory) == set(PHASES), 'Incomplete original test phases')
    suites, individual, added, rewritten = set(), set(), set(), {}
    for path, change in changes.items():
        require(change['symbols'] and change['reason'].strip() and (change['suites'] or change.get('tests')),
                'Missing reviewed dependency or test selection for ' + path)
        suites.update(change['suites'])
        individual.update(change.get('tests', []))
        if 'rewritten' in change:
            require(path.startswith('Tests/') and change['rewritten'] and not change.get('adds')
                    and {suite_name(identity) for identity in change['rewritten']} <= set(change['suites'])
                    and Path(path).name not in rewritten and not added.intersection(change['rewritten']),
                    'Unexpected rewritten test file: ' + path)
            rewritten[Path(path).name] = change
            added.update(change['rewritten'])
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
        current = [identity for identity in passed if not replaced(identity, rewritten)]
        selected = sorted(identity for identity in current if suite_name(identity) in suites or identity in individual)
        require(not any(suite_name(identity) in suites for identity in skips),
                'A selected suite contains a previously skipped test and requires explicit qualification')
        result[name] = dict(execute=selected, retain=sorted(set(current) - set(selected)), skipped=skips)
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


def check_build_base(tree, head, base, built):
    """A follow-up build's only plist change: CFBundleVersion raised from the producer's base to the number it built."""
    for path, blob in base.items():
        require(path == BUILD_BASE and git('ls-tree', tree, '--', path) == '100644 blob ' + blob + '\t' + path,
                'Unreviewed build base: ' + path)
        before, after = git('show', head + ':' + path), git('show', tree + ':' + path)
        old, new = plistlib.loads(before.encode()), plistlib.loads(after.encode())
        require(isinstance(built, str) and re.fullmatch('[1-9][0-9]*', built)
                and old.get('CFBundleVersion') == str(int(built) - 1) and new.get('CFBundleVersion') == built
                and dict(old, CFBundleVersion=built) == new, 'Build base differs from the producer build: ' + path)
        edits = [(a, b) for a, b in zip(before.splitlines(), after.splitlines()) if a != b]
        require(len(before.splitlines()) == len(after.splitlines()) and len(edits) == 1
                and edits[0][0].replace('<string>' + old['CFBundleVersion'] + '</string>', '<string>' + built + '</string>') == edits[0][1],
                'Build base differs from the producer build: ' + path)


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


def impact_at(tree):
    require(re.fullmatch('[a-f0-9]{40}', tree) and git('cat-file', '-t', tree) == 'tree',
            'Selection source tree differs')
    impact = json.loads(git('show', tree + ':' + IMPACT))
    require(impact['schema'] == 'internal-test-impact/v1', 'Release test environment changed')
    return impact


def reviewed_delta(inputs):
    tree = inputs['treeSHA']
    impact = impact_at(tree)
    producer = impact['producer']
    require(producer['runID'] != inputs['runID'] and inputs['toolchain'] == producer['toolchain']
            and inputs['version'] == producer['version'], 'Release test environment changed')
    review_tree(tree, impact)
    return impact


def review_tree(tree, impact, scope=None):
    """Checks the impact against the tree. With `scope`, only those paths: each must be classified and reviewed."""
    head = impact['producer']['sourceSHA']
    require(re.fullmatch('[a-f0-9]{40}', head), 'Invalid original source')
    if subprocess.run(['git', 'cat-file', '-e', head + '^{tree}'], stderr=subprocess.DEVNULL).returncode:
        subprocess.run(['git', 'fetch', '--no-tags', '--depth=1', 'origin', head], check=True, timeout=90)
    require(git('rev-parse', head + '^{tree}') == impact['producer']['treeSHA'], 'Original test checkout differs')
    changed = set(filter(None, git('diff', '--no-renames', '--name-only', '-z', head, tree, '--').split('\0')))
    changes = impact['changes']
    approved = impact['reviewedTooling']
    harness = impact.get('nativeHarness', {})
    base = impact.get('buildBase', {})
    classified = set(changes) | set(approved) | set(harness) | set(base) | {IMPACT}
    require(len(classified) == len(changes) + len(approved) + len(harness) + len(base) + 1,
            'Unreviewed Release test delta: overlap')
    if scope is None:
        require(changed == classified, 'Unreviewed Release test delta: ' + str(sorted(changed ^ classified)))
    else:
        require(scope <= changed and scope <= classified, 'Unreviewed candidate change: ' + str(sorted(scope - classified)))
        changes = {path: change for path, change in changes.items() if path in scope}
        approved = {path: digest for path, digest in approved.items() if path in scope}
        harness = {path: evidence for path, evidence in harness.items() if path in scope}
        base = {path: blob for path, blob in base.items() if path in scope}
    check_native_harness(tree, head, harness)
    check_build_base(tree, head, base, impact['producer'].get('build'))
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
            if 'rewritten' in change:
                # An existing test file changed in place: all its suites run fresh at the positions the tree declares.
                declared, original = declared_tests(path, after.decode()), declared_tests(path, before.decode()) if before else []
                require(before and after != before and change['rewritten'] == declared
                        and sorted(change['suites']) == sorted({suite_name(identity) for identity in declared + original}),
                        'Rewritten test declarations differ: ' + path)
                # Nothing it declares visibly may be used by another test file, whose retained results would go stale.
                names = harness_names(before.decode()) | harness_names(after.decode())
                for revision in (head, tree):
                    users = subprocess.run(['git', 'grep', '-l', '-w', '-E', '|'.join(sorted(names)), revision, '--', 'Tests'],
                                           capture_output=True, text=True, timeout=30)
                    require(names and users.returncode in (0, 1) and not users.stderr
                            and set(users.stdout.splitlines()) <= {revision + ':' + path},
                            'Rewritten test file has another test consumer: ' + path)
                continue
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


def hidden(modifiers):
    return re.search(r'\b(?:private|fileprivate)\b', modifiers) is not None


def harness_names(source):
    """Names a file makes visible to other files: its top-level types and members it adds to outside types."""
    declared, names, extensions = set(), set(), []
    for match in TOP_LEVEL.finditer(source):
        if match[2] == 'extension':
            extensions.append(match)
            continue
        declared.add(match[3])
        if not hidden(match[1]):
            names.add(match[3])
    for match in extensions:
        line_end = source.find('\n', match.start())
        line_end = len(source) if line_end < 0 else line_end
        if match[3] in declared or hidden(match[1]) or source[match.start():line_end].rstrip().endswith('}'):
            continue
        end = source.find('\n}', line_end)
        body = source[line_end:len(source) if end < 0 else end]
        names.update(member[2] for member in MEMBER.finditer(body) if not hidden(member[1]))
    return names


def consumers(tree, names):
    result = subprocess.run(['git', 'grep', '-l', '-w', '-E', '|'.join(sorted(names)), tree, '--', 'Sources', 'Engine'],
                            capture_output=True, text=True, timeout=30)
    require(result.returncode in (0, 1) and not result.stderr, 'Harness consumer search failed')
    return [line.split(':', 1)[1] for line in result.stdout.splitlines()]


def acceptance_only(tree, paths):
    """Harness files plus every App file whose visible names only harness files use, grown until it is closed."""
    files = git('ls-tree', '-r', '--name-only', tree, '--', 'Sources', 'Engine').splitlines()
    harness = set(paths) | {path for path in files if HARNESS_FILE.fullmatch(path)} | {HARNESS_DRIVER}
    candidates = {path for path in files if path.startswith('Sources/NexGenVideo/App/') and path.endswith('.swift')}
    users = {}
    for path in sorted(candidates - harness):
        names = harness_names(git('show', tree + ':' + path))
        users[path] = set(consumers(tree, names)) - {path} if names else set()
    grown = True
    while grown:
        grown = False
        for path, found in users.items():
            if path not in harness and found and found <= harness:
                harness.add(path)
                grown = True
    return harness


def check_harness_consumers(tree, paths):
    if not paths:
        return
    harness = acceptance_only(tree, paths)
    for path in sorted(paths):
        names = harness_names(git('show', tree + ':' + path))
        require(names, 'Harness declares no type: ' + path)
        for consumer in consumers(tree, names):
            require(consumer in harness, 'Harness code has an app consumer: ' + path + ' via ' + consumer)


def layout_class(path, source):
    """Whether a changed app file can change what is laid out on screen, and why; a file without a rule fails."""
    require(path.startswith(('Sources/', 'Engine/')), 'No layout rule for a non-app file: ' + path)
    if path.endswith(LAYOUT_RESOURCES):
        return True, 'on-screen resource (font, image or text)'
    require(path.endswith('.swift'), 'No layout rule for app file ' + path + ': classify its type before it selects native scales')
    if path.startswith(LAYOUT_PATHS):
        return True, 'design system'
    if found := UI_IMPORT.search(source):
        return True, 'imports ' + found[1]
    if found := LAYOUT_SYMBOL.search(source):
        return True, 'uses ' + found[0].strip(': ')
    if path.startswith(LOGIC_PATHS) or LOGIC_FILE.fullmatch(path.rsplit('/', 1)[-1]):
        return False, 'logic: no UI framework, view, theme, font, geometry or on-screen text'
    return True, 'in doubt: no rule names it logic'


def native_entries(by_path, native_matrix):
    """Case x scale entries with the reason for each scale: a long case runs at 100 % only for a layout-relevant change."""
    from workspace_ui_acceptance import LONG_CASES, case_scales
    selecting = {}
    for path, record in sorted(by_path.items()):
        for case in record['cases']:
            selecting.setdefault(case, []).append(path)
    # The change, not only the paths selecting a case, decides 100 %: one layout-relevant file adds it to every long case.
    layout = sorted(path for path, record in by_path.items() if record['layout'])
    reasons = {}
    for case, paths in sorted(selecting.items()):
        for scale in case_scales(case):
            label = case + '-' + str(round(scale * 100))
            if case not in LONG_CASES:
                reasons[label] = 'short case: every scale it runs at; selected by ' + ', '.join(paths)
            elif scale == 1.5:
                reasons[label] = 'long case: 150 % always runs; selected by ' + ', '.join(paths)
            elif layout:
                reasons[label] = 'long case: 100 % because the change touches layout-relevant ' + ', '.join(
                    path + ' (' + by_path[path]['layoutReason'] + ')' for path in layout)
    entries = native_matrix('all', ','.join(sorted(reasons)))['matrix']['include'] if reasons else []
    return sorted((dict(entry, reason=reasons[entry['id']]) for entry in entries), key=lambda entry: entry['id'])


def native_selection(tree, impact, changed=None):
    """Native cases for the app parts a reviewed delta changes; shared harness code relies on its unit suites.

    With changed paths (the candidate's own delta), only the entries of those paths are checked and select cases:
    the base passed its own runs."""
    from workspace_native_ci import selection as native_matrix, split_runs
    from workspace_ui_acceptance import ALL_CASES
    by_path, harness = {}, []
    in_scope = (lambda path: True) if changed is None else changed.__contains__
    for path, change in impact['changes'].items():
        if not in_scope(path):
            continue
        if path.startswith('Tests/'):
            continue
        role, cases, reason = change.get('role', 'app'), change.get('nativeCases'), change.get('nativeReason', '')
        require(role in ROLES, 'Unknown native role: ' + path)
        if role == 'app':
            require(isinstance(cases, list) and reason.strip(), 'App change without native cases: ' + path)
        else:
            harness.append(path)
            cases = cases or []
            require(not cases or reason.strip(), 'Harness case without reason: ' + path)
            if not cases:
                # Without a native case, every changed harness symbol must be exercised by the unit tests that select it.
                # A private symbol is reached only through the file's own entry points, which its unit tests call.
                tests = '\n'.join(git('show', tree + ':' + test) for test in change.get('testFiles', []))
                source = git('show', tree + ':' + path)
                uncovered = [symbol for symbol in change['symbols']
                             if not re.search(r'\b' + re.escape(symbol) + r'\b', tests)
                             and not re.search(r'\b(?:private|fileprivate)\b[^\n{=]*\b(?:func|var|let|case|struct|enum|class)\s+'
                                               + re.escape(symbol) + r'\b', source)]
                require(tests, 'Harness change without unit coverage needs native cases: ' + path)
                require(not uncovered, 'Harness change without unit coverage needs native cases: ' + path
                        + ' (' + ', '.join(uncovered) + ')')
        by_path[path] = dict(role=role, cases=cases, reason=reason if cases or role == 'app' else change['reason'])
    for path, evidence in impact.get('nativeHarness', {}).items():
        if not in_scope(path):
            continue
        role = evidence.get('role', 'harness')
        require(role in ROLES, 'Unknown native role: ' + path)
        if role == 'harness' and path != PROBE:
            harness.append(path)
        by_path[path] = dict(role=role, cases=evidence['cases'], reason=evidence['reason'])
    for path, record in by_path.items():
        require(isinstance(record['cases'], list) and len(set(record['cases'])) == len(record['cases'])
                and set(record['cases']) <= set(ALL_CASES), 'Unknown native case: ' + path)
        record['cases'] = sorted(record['cases'])
    check_harness_consumers(tree, harness)
    if changed is not None:
        for path in sorted(changed):
            if path.startswith(('Sources/', 'Engine/')) and not path.endswith('.swift'):
                layout_class(path, '')
        require(all(path in by_path or not path.startswith(('Sources/', 'Engine/')) or not path.endswith('.swift')
                    for path in changed), 'Unclassified candidate change')
        by_path = {path: record for path, record in by_path.items() if path in changed}
    for path, record in by_path.items():
        record['layout'], record['layoutReason'] = layout_class(path, git('show', tree + ':' + path))
    entries = native_entries(by_path, native_matrix)
    return dict(cases=[entry['id'] for entry in entries], entries=entries, runs=split_runs(entries),
                byPath=dict(sorted(by_path.items())))


def native_cases(tree, base=None):
    impact = impact_at(tree)
    changed = None
    if base:
        require(re.fullmatch('[a-f0-9]{40}', base) and subprocess.run(
            ['git', 'merge-base', '--is-ancestor', impact['producer']['sourceSHA'], base]).returncode == 0,
            'The candidate base must descend from the reviewed test baseline')
        changed = set(filter(None, git('diff', '--no-renames', '--name-only', '-z', base, tree, '--').split('\0')))
        changed.discard(IMPACT)
        require(changed, 'The candidate base already contains the candidate')
    # A base that passed its own runs is not reviewed again: only the candidate's own changes must be.
    review_tree(tree, impact, changed)
    return native_selection(tree, impact, changed)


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
    if sys.argv[1:2] == ['native-cases']:
        native = argparse.ArgumentParser(prog='internal_test_selection.py native-cases', allow_abbrev=False)
        native.add_argument('--tree', required=True)
        native.add_argument('--base', help='The commit the candidate branched from; only its own changes select cases')
        options = native.parse_args(sys.argv[2:])
        selected = native_cases(options.tree, options.base)
        print(json.dumps(selected, indent=2))
        print(','.join(selected['cases']))
        for run in selected['runs']:
            print('run', run['run'], 'of', len(selected['runs']), '(about', run['expectedMinutes'], 'min):', ','.join(run['entries']))
        return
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
