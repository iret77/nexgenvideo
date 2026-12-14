"""Check whether an internal image differs only in isolated Workspace driver bodies and consumers."""
import ast
import hashlib
import re
import subprocess

from candidate_seal import require
from verified_pr_source_checks import git, original_checks

BINDING = 'scripts/internal_release_tests.py'
VERIFIERS = {BINDING, 'scripts/internal_test_carryover.py', 'scripts/test_internal_release_tests.py'}
DISPATCHER = 'Sources/NexGenVideo/App/WorkspaceUIAcceptance.swift'
COMMIT = re.compile('[0-9a-f]{40}')


def producer_bytes(data):
    lines = data.splitlines(keepends=True)
    consumers = {'verify_binding', 'bind', 'sealed_tests'}
    for node in ast.parse(data).body:
        if isinstance(node, ast.FunctionDef) and node.name in consumers:
            require(not node.decorator_list and node.body[0].lineno > node.lineno,
                    'Unexpected test binding function')
            consumers.remove(node.name)
            for i in range(node.body[0].lineno - 1, node.end_lineno):
                lines[i] = b''
    require(not consumers, 'Missing binding verifier')
    return b''.join(lines)


def driver_body(data, symbol):
    header = ('@MainActor\nenum ' + symbol + ' {\n'
              '    static func run(output: URL, scale: Double) async throws -> [String: Any] {\n')
    imports, found, rest = data.decode('utf-8').partition(header)
    require(found and re.fullmatch(r'(?:import \w+\n|\n)+', imports), 'Unknown Workspace entry point')
    body, end, tail = rest.partition('\n    }\n')
    require(end and tail.endswith('\n}\n') and not re.search(r'(?m)^\S', tail[:-2])
            and all(line.startswith(('    private ', '    @MainActor private ', '    }'))
                    for line in tail.splitlines() if re.match(r'^    \S', line)),
            'Unrecognized driver declarations')
    return body.splitlines(), tail


def isolated_change(before, after, symbol):
    old, old_tail = driver_body(before, symbol)
    new, new_tail = driver_body(after, symbol)
    require(old_tail == new_tail and before.split(b'@MainActor')[0] == after.split(b'@MainActor')[0],
            'Only the Workspace run body may change')
    start = 0
    while start < min(len(old), len(new)) and old[start] == new[start]:
        start += 1
    old, new = old[start:], new[start:]
    while old and new and old[-1] == new[-1]:
        old.pop()
        new.pop()
    depths = []
    for changed in (old, new):
        depth = 0
        for line in changed:
            require(not line or line.startswith('        '), 'Not a local driver statement')
            code = re.sub(r'"[^"\\]*"', '', line).split('//', 1)[0]
            require(not re.search(r'["\\@#`;/]|\b(?:func|extension|protocol|enum|class|typealias|struct|static|import)\b', code),
                    'Ambiguous driver edit')
            for brace in re.findall('[{}]', code):
                depth += 1 if brace == '{' else -1
                require(depth >= 0, 'Driver edit leaves the enclosing scope')
        depths.append(depth)
    require(depths[0] == depths[1], 'Driver edit changes the enclosing scope')


def blob(tree, path):
    return subprocess.check_output(['git', 'show', tree + ':' + path], timeout=30)


def verify_delta(producer, candidate):
    old, new = producer['treeSHA'], candidate['treeSHA']
    require(all(COMMIT.fullmatch(v) for v in (producer['sourceSHA'], old, new)) and old != new,
            'Invalid driver comparison')
    if subprocess.run(['git', 'cat-file', '-e', producer['sourceSHA'] + '^{tree}'], stderr=subprocess.DEVNULL).returncode:
        # Seal checkouts are shallow. Fetch only the authenticated producer commit.
        subprocess.run(['git', 'fetch', '--no-tags', '--depth=1', 'origin', producer['sourceSHA']],
                       check=True, timeout=90)
    require(git('rev-parse', producer['sourceSHA'] + '^{tree}') == old, 'Producer tree differs')
    changes = git('diff', '--no-renames', '--name-only', '-z', old, new, '--').rstrip('\0').split('\0')
    drivers, verifiers = [], []
    for path in changes:
        require(git('ls-tree', new, '--', path).startswith('100644 blob '), 'Unrecognized changed file')
        if path in VERIFIERS:
            verifiers.append(path)
            continue
        match = re.fullmatch(r'Sources/NexGenVideo/App/(Production\w+OwnerAcceptance)\.swift', path)
        require(match and git('ls-tree', old, '--', path).startswith('100644 blob '),
                'Release tests required for ' + path)
        symbol = match[1]
        isolated_change(blob(old, path), blob(new, path), symbol)
        for tree in (old, new):
            refs = git('grep', '-l', '-F', symbol, tree, '--', 'Sources', 'Tests', 'scripts', '.github', 'Package.swift')
            require(set(refs.splitlines()) == {tree + ':' + path, tree + ':' + DISPATCHER},
                    'Driver may be referenced by a test or another caller')
            caller = blob(tree, DISPATCHER)
            require(caller.count(symbol.encode()) == caller.count((symbol + '.run(').encode()) == 1,
                    'Unexpected driver entry point')
        drivers.append(path)
    original = producer_bytes(blob(old, BINDING))
    require(original == producer_bytes(blob(new, BINDING)), 'Release test producer changed')
    require(drivers or verifiers, 'Empty comparison')
    return {'driverFiles': drivers, 'verifierFiles': verifiers,
            'producerSHA256': hashlib.sha256(original).hexdigest()}


def carry_over(original, expected):
    require(type(original['prRunID']) is int and original['prRunID'] > 0, 'Invalid original PR check')
    receipt = original_checks(original['prRunID'])[5]
    current = original_checks(expected['prRunID'])[5]
    require(receipt['pullRequest'] == current['pullRequest'] and receipt['baseRef'] == current['baseRef']
            and original == dict(expected, prRunID=receipt['runID'], sourceSHA=receipt['headSHA'],
                                 treeSHA=receipt['treeSHA'], checkoutSHA=receipt['checkoutSHA'])
            and git('merge-base', original['sourceSHA'], expected['sourceSHA']) == original['sourceSHA'],
            'Release tests require the same PR lineage, toolchain, build and test configuration')
    return {'producerInputs': original, 'comparison': verify_delta(original, expected)}
