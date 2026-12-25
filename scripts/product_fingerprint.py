"""Fingerprint the product sources of a commit: everything that ends up in the app, its pack and its image."""
import argparse
import fnmatch
import hashlib
import json
from pathlib import Path
import re
import subprocess

ROOT = Path(__file__).resolve().parents[1]
SCHEMA = 'nexgenvideo/product-fingerprint/1'

PRODUCT_TREES = ('Sources', 'Engine', 'plugins', 'Runtime', 'Metal', 'Vendor', 'assets', '.github/actions/setup-xcode-27')
# The bundling scripts and every file they reach through $ROOT/scripts/ (test_product_fingerprint keeps this closed).
BUNDLING_FILES = (
    'Package.swift', 'Package.resolved',
    'scripts/bundle.sh', 'scripts/assemble_ngvpack.sh', 'scripts/bundle_bpy_boundary_probe.sh',
    'scripts/bundle_bpy_runtime.sh', 'scripts/bpy_bundle_layout.py', 'scripts/compile_metal_resources.sh',
    'scripts/compiled_app_release.py', 'scripts/compiled_component_reuse.py', 'scripts/dmg-settings.py',
    'scripts/Install NexGenVideo.txt', 'scripts/NexGenVideo.entitlements', 'scripts/notarize.sh',
    'scripts/plan_dmg_capacity.py', 'scripts/sign_app.sh', 'scripts/stage_app_resources.sh',
    'scripts/stage_bpy_runtime.sh', 'scripts/stage_runtime_dependencies.sh', 'scripts/validate_pipeline_contract.py',
    'scripts/verify_bpy_runtime.py', 'scripts/verify_dmg_copy.py',
)
# The image and the UI run stage the bpy runtime before bundle.sh copies it into the app.
BUNDLING_ENTRY_POINTS = ('scripts/bundle.sh', 'scripts/assemble_ngvpack.sh', 'scripts/stage_bpy_runtime.sh')
DRIVER_PATTERN = 'Sources/NexGenVideo/App/*Acceptance*'
# Acceptance drivers that product code reaches outside an acceptance environment switch: the switches
# and probe hooks themselves, the pack-migration cancel record and the gate writer's diagnostics.
PRODUCT_DRIVERS = frozenset({
    'Sources/NexGenVideo/App/GenericNLEAcceptance.swift',
    'Sources/NexGenVideo/App/MusicvideoHostFlowAcceptance.swift',
    'Sources/NexGenVideo/App/ProductionPackRecoveryAcceptance.swift',
    'Sources/NexGenVideo/App/ProductionPlanningDiagnosticAcceptance.swift',
    'Sources/NexGenVideo/App/SettingsOwnerAcceptance.swift',
    'Sources/NexGenVideo/App/SmartSearchOwnerAcceptance.swift',
    'Sources/NexGenVideo/App/WorkspaceUIAcceptance.swift',
})
# Self-tests and drivers outside the pattern that call acceptance drivers only behind their own switch.
# They stay product sources; only their calls into drivers do not make those drivers product.
SWITCHED_CALLERS = frozenset({
    'Sources/NexGenVideo/App/AgentReviewChildOwnerFixture.swift',
    'Sources/NexGenVideo/App/ExampleAudioAnalysisSelfTest.swift',
    'Sources/NexGenVideo/App/GenerationBatchReviewSelfTest.swift',
    'Sources/NexGenVideo/App/ManualGenerationDiscovery.swift',
    'Sources/NexGenVideo/App/PostproductionRenderedEvidence.swift',
    'Sources/NexGenVideo/App/ProductionBibleToolFixture.swift',
    'Sources/NexGenVideo/App/ProductionCoverOwnerEvidence.swift',
    'Sources/NexGenVideo/App/ProductionV2RecordingRuntime.swift',
    'Sources/NexGenVideo/App/ProductionVisualSourcesDriver.swift',
    'Sources/NexGenVideo/ThreeD/BpyRuntimeSelfTest.swift',
})

BUILD_PLIST = 'Sources/NexGenVideo/Resources/Info.plist'
BUILD_NUMBER = re.compile(rb'(?<=<key>CFBundleVersion</key>\n\t<string>)[1-9][0-9]*(?=</string>\n)')


def is_driver(path):
    return fnmatch.fnmatchcase(path, DRIVER_PATTERN) and '/' not in path[len('Sources/NexGenVideo/App/'):]


def is_product(path):
    if is_driver(path):
        return path in PRODUCT_DRIVERS
    return path in BUNDLING_FILES or any(path == tree or path.startswith(tree + '/') for tree in PRODUCT_TREES)


def git(*arguments, cwd=ROOT):
    return subprocess.run(['git', *arguments], cwd=cwd, check=True, capture_output=True, timeout=120).stdout


def tree(commit, cwd=ROOT):
    """(mode, object, path) of every product entry in the commit's tree, read from git and never from a checkout."""
    if not re.fullmatch(r'[0-9a-f]{40}', commit):
        raise ValueError('A full commit SHA is required')
    listing = git('ls-tree', '-r', '-z', '--full-tree', commit, '--', *PRODUCT_TREES, *BUNDLING_FILES, cwd=cwd)
    entries = []
    for record in filter(None, listing.split(b'\0')):
        meta, path = record.split(b'\t', 1)
        mode, kind, obj = meta.decode().split(' ')
        path = path.decode('utf-8', 'surrogateescape')
        if is_product(path):
            entries.append((mode, kind, obj, path))
    if not any(path == 'Package.swift' for *_, path in entries):
        raise ValueError('The commit has no product sources')
    return sorted(entries, key=lambda entry: entry[3].encode('utf-8', 'surrogateescape'))


def without_build_number(obj, cwd=ROOT):
    """The plist object with its one build number blanked; any other form of the number keeps the object as it is."""
    content = git('cat-file', 'blob', obj, cwd=cwd)
    if content.count(b'CFBundleVersion') != 1 or len(BUILD_NUMBER.findall(content)) != 1:
        return obj
    return 'unnumbered-' + hashlib.sha256(BUILD_NUMBER.sub(b'', content)).hexdigest()


def fingerprint(commit, cwd=ROOT, build_number=True):
    """With build_number=False two commits that differ only in the app's build number are the same product."""
    value = hashlib.sha256()
    for mode, kind, obj, path in tree(commit, cwd):
        if path == BUILD_PLIST and not build_number:
            obj = without_build_number(obj, cwd)
        value.update(f'{mode} {kind} {obj}\t'.encode() + path.encode('utf-8', 'surrogateescape') + b'\0')
    return value.hexdigest()


def record(commit, cwd=ROOT):
    return {'schema': SCHEMA, 'commit': commit, 'fingerprint': fingerprint(commit, cwd)}


SWIFT_DECLARATION = re.compile(
    r'^(?:@[\w.]+(?:\([^)\n]*\))?\s+)*(?:(?:public|internal|fileprivate|private|nonisolated|final|static|indirect)\s+)*'
    r'(?:enum|struct|class|actor|protocol|func|let|var|typealias|macro)\s+([A-Za-z_]\w*)', re.M)
SWIFT_EXTENSION = re.compile(r'^((?:@[\w.]+\s+)*(?:(?:public|internal|fileprivate|private|nonisolated)\s+)*)extension\s+([A-Za-z_][\w.]*)', re.M)


def swift_code(text):
    """Swift source without comments and string text; string interpolations stay, since they are code."""
    out, index, length = [], 0, len(text)

    def literal(start, quote):
        position = start
        while position < length and not text.startswith(quote, position):
            if quote == '"' and text[position] == '\n':
                return position
            if text.startswith('\\(', position):
                depth, position = 1, position + 2
                begin = position
                while position < length and depth:
                    depth += {'(': 1, ')': -1}.get(text[position], 0)
                    position += 1
                out.append(' ' + swift_code(text[begin:position - 1]) + ' ')
                continue
            position += 2 if text[position] == '\\' else 1
        return position + len(quote)

    while index < length:
        if text.startswith('//', index):
            end = text.find('\n', index)
            index = length if end < 0 else end
        elif text.startswith('/*', index):
            depth, index = 1, index + 2
            while index < length and depth:
                if text.startswith('/*', index):
                    depth, index = depth + 1, index + 2
                elif text.startswith('*/', index):
                    depth, index = depth - 1, index + 2
                else:
                    index += 1
            out.append(' ')
        elif text.startswith('"""', index):
            out.append('""')
            index = literal(index + 3, '"""')
        elif text[index] == '"':
            out.append('""')
            index = literal(index + 1, '"')
        else:
            out.append(text[index])
            index += 1
    return ''.join(out)


def driver_reach(root=ROOT):
    """Drivers whose top-level declarations product code names, and driver extensions of non-driver types."""
    sources = {str(path.relative_to(root)): swift_code(path.read_text(encoding='utf-8'))
               for path in sorted((root / 'Sources').rglob('*.swift'))}
    declared = {}
    for path, text in sources.items():
        for match in SWIFT_DECLARATION.finditer(text):
            declared.setdefault(match.group(1), set()).add(path)
    drivers = {path for path in sources if is_driver(path)}
    owned = {}
    for name, paths in declared.items():
        if paths <= drivers and len(paths) == 1:
            owned[name] = next(iter(paths))
    reached = {}
    if owned:
        pattern = re.compile(r'\b(' + '|'.join(sorted(map(re.escape, owned), key=len, reverse=True)) + r')\b')
        for path, text in sources.items():
            if path in drivers or path in SWITCHED_CALLERS:
                continue
            for match in pattern.finditer(text):
                reached.setdefault(owned[match.group(1)], set()).add(path)
    foreign = []
    for path in sorted(drivers):
        for match in SWIFT_EXTENSION.finditer(sources[path]):
            modifiers, extended = match.group(1), match.group(2).split('.')[0]
            if re.search(r'\b(private|fileprivate)\b', modifiers):
                continue
            if not declared.get(extended, set()) or not declared[extended] <= drivers:
                foreign.append((path, extended))
    return reached, foreign


def bundling_closure(root=ROOT):
    reference = re.compile(r'\$(?:\{ROOT\}|ROOT)/(scripts/[^"\s)]+(?: [A-Z][A-Za-z]+\.txt)?)')
    seen, pending = set(), list(BUNDLING_ENTRY_POINTS)
    while pending:
        path = pending.pop()
        if path in seen:
            continue
        seen.add(path)
        file = root / path
        if file.suffix == '.sh' and file.is_file():
            pending += [match.group(1) for match in reference.finditer(file.read_text(encoding='utf-8'))]
    return seen


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    recorder = commands.add_parser('record', help='Write the fingerprint of a commit as UI acceptance evidence')
    recorder.add_argument('--commit', required=True)
    recorder.add_argument('--output', required=True, type=Path)
    shower = commands.add_parser('show')
    shower.add_argument('commit')
    arguments = parser.parse_args()
    if arguments.command == 'record':
        arguments.output.parent.mkdir(parents=True, exist_ok=True)
        arguments.output.write_text(json.dumps(record(arguments.commit), sort_keys=True) + '\n')
    else:
        print(fingerprint(arguments.commit))


if __name__ == '__main__':
    main()
