#!/usr/bin/env python3
"""Derive the mechanical files of a production-knowledge corpus from a skill archive and the previous corpus.

Hand-written fields (applicationContract, kind, coverage rows) are carried over by section ID; sections
the previous corpus does not know need an entry in the --decisions file. Stdlib only, `python3 -I` safe.
"""
import argparse
import hashlib
import json
import re
import sys
import zipfile
from difflib import SequenceMatcher
from pathlib import Path

SELECTION_UNIT = 'applicable-complete-procedure-or-unit-with-governing-context'
CONTEXT_DEPENDENCIES = ['precedence.json', 'application-contracts.json', 'locators.json']
SCRIPT_SUFFIX = '.source.txt'
RENAME_THRESHOLD = 0.45


def sha(data):
    return hashlib.sha256(data).hexdigest()


def dump(value, indent=1):
    return json.dumps(value, indent=indent, ensure_ascii=False) + '\n'


def read_json(path):
    return json.loads(Path(path).read_text(encoding='utf-8'))


def load_archive(path):
    """Return ({relative path: bytes}, archive root) of a skill archive."""
    with zipfile.ZipFile(path) as archive:
        names = [n for n in archive.namelist() if not n.endswith('/')]
        root = names[0].split('/', 1)[0] + '/'
        assert all(n.startswith(root) for n in names), 'archive has several roots'
        return {n[len(root):]: archive.read(n) for n in names}, root


def parse_sections(text):
    """Split at headings of level 1-3 outside code fences; text before the first heading is its own section."""
    lines = text.splitlines(True)
    starts, fence = [], False
    for i, line in enumerate(lines):
        if re.match(r'^\s*(```|~~~)', line):
            fence = not fence
        m = None if fence else re.match(r'^(#{1,6}) +(.*?)\s*$', line)
        if m:
            starts.append((i, len(m.group(1)), m.group(2)))
    sections, stack = [], []
    if not starts or starts[0][0] != 0:
        first = starts[0][0] if starts else len(lines)
        sections.append({'title': None, 'ancestry': [], 'lines': (0, first)})
    for n, (i, level, title) in enumerate(starts):
        stack = [h for h in stack if h[0] < level] + [(level, title)]
        end = starts[n + 1][0] if n + 1 < len(starts) else len(lines)
        sections.append({'title': title, 'ancestry': [t for _, t in stack], 'lines': (i, end)})
    return lines, sections


def section_id(stem, path, title, occurrence):
    return f'{stem}-' + sha(f'{path}\n{title}\n{occurrence}'.encode())[:12]


def extract_documents(files, version, archive_sha, decisions, previous):
    """Return per-document entries (in file order) for every Markdown source file."""
    paths = sorted(p for p in files if p.endswith('.md'))
    paths.sort(key=lambda p: (p != 'SKILL.md', p))
    documents = []
    for path in paths:
        stem = Path(path).stem.lower()
        lines, sections = parse_sections(files[path].decode('utf-8'))
        seen, entries = {}, []
        for s in sections:
            title = s['title'] if s['title'] is not None else Path(path).stem
            seen[title] = seen.get(title, 0) + 1
            a, b = s['lines']
            body = ''.join(lines[a:b])
            eid = section_id(stem, path, title, seen[title])
            entry = {
                'id': eid, 'title': title, 'ancestry': s['ancestry'],
                'kind': None, 'applicationContract': None,
                'source': {
                    'kind': 'user-supplied-archive', 'archiveSHA256': archive_sha, 'path': path,
                    'startLine': a + 1, 'endLine': b, 'sha256': sha(body.encode()),
                    'localDocument': f'handbook/{stem}.md',
                },
                'contentMarkdown': body,
                'selectionUnit': SELECTION_UNIT,
                'runtimeStatus': f'{version}-extracted; runtime-delta-pending',
                'localReferences': [],
                'contextDependencies': list(CONTEXT_DEPENDENCIES),
            }
            hand = previous.get(eid) or decisions.get(eid)
            if hand:
                entry['kind'], entry['applicationContract'] = hand['kind'], hand['applicationContract']
            entries.append(entry)
        documents.append({'path': path, 'stem': stem, 'entries': entries})
    return documents


def add_local_references(documents):
    ids = {d['path']: [e['id'] for e in d['entries']] for d in documents}
    by_name = {Path(p).name: v for p, v in ids.items()}
    for d in documents:
        for e in d['entries']:
            names = sorted({n for n in re.findall(r'[A-Za-z0-9_-]+\.md', e['contentMarkdown']) if n in by_name})
            e['localReferences'] = [{'sourceName': n, 'entryIDs': by_name[n]} for n in names]


def fenced_ranges(body):
    ranges, pos, opened = [], 0, None
    for line in body.splitlines(True):
        if re.match(r'^\s*(```|~~~)', line):
            if opened is None:
                opened = pos
            else:
                ranges.append((opened, pos + len(line)))
                opened = None
        pos += len(line)
    if opened is not None:
        ranges.append((opened, len(body)))
    return ranges


def unit_spans(body):
    """Units end after each blank-line break outside code fences; whitespace-only remainders are dropped."""
    fences = fenced_ranges(body)
    cuts = {0, len(body)}
    for m in re.finditer(r'\n\n', body):
        if not any(a <= m.start() < b - 1 for a, b in fences):
            cuts.add(m.end())
    cuts = sorted(cuts)
    return [(a, b) for a, b in zip(cuts, cuts[1:]) if body[a:b].strip()]


def unit_kind(text):
    lines = [l for l in text.splitlines() if l.strip()]
    if any(re.match(r'^\s*(```|~~~)', l) for l in lines):
        return 'template'
    if sum(l.lstrip().startswith('|') for l in lines) >= 2:
        return 'decision-table'
    if re.search(r'^\s*\d+\. ', text, re.M):
        return 'ordered-procedure'
    return 'rule-or-explanation'


UNIT_REQUIREMENT = ('Unicode code-point offsets, end exclusive; select only applicable technique and governing '
                    'shared paragraphs, not a whole large chapter file.')
TEMPLATE_USE = 'Read technique selector, model container and governing exceptions before filling.'


def build_units(entries):
    units = []
    for e in entries:
        body = e['contentMarkdown']
        for a, b in unit_spans(body):
            units.append({'id': f"{e['id']}-u{a}", 'entryID': e['id'], 'startCharacter': a, 'endCharacter': b,
                          'kind': unit_kind(body[a:b]), 'applicationContract': e['applicationContract'],
                          'contextRequirement': UNIT_REQUIREMENT})
    return units


def build_tables_templates(entries):
    tables, templates = [], []
    for e in entries:
        lines = e['contentMarkdown'].splitlines(True)
        i, fence = 0, False
        while i < len(lines):
            line = lines[i]
            if re.match(r'^\s*(```|~~~)', line):
                j = i + 1
                while j < len(lines) and not re.match(r'^\s*(```|~~~)', lines[j]):
                    j += 1
                templates.append({'id': f"{e['id']}-template-{i + 1}", 'entryID': e['id'], 'title': e['title'],
                                  'completeTemplateMarkdown': ''.join(lines[i:j + 1]),
                                  'applicationContract': e['applicationContract'], 'use': TEMPLATE_USE})
                i = j + 1
            elif line.lstrip().startswith('|'):
                j = i
                while j < len(lines) and lines[j].lstrip().startswith('|'):
                    j += 1
                tables.append({'id': f"{e['id']}-table-{i + 1}", 'entryID': e['id'], 'title': e['title'],
                               'completeTableMarkdown': ''.join(lines[i:j]),
                               'applicationContract': e['applicationContract']})
                i = j
            else:
                i += 1
    return tables, templates


RECIPE_LABELS = ['Composition', 'Camera', 'Editing', 'Light/Color', 'Light', 'Color', 'Timing', 'Sound', 'Best for',
                 'Grade', 'Pairs with', 'Verify']


def slug(text):
    return re.sub(r'[^a-z0-9]+', '-', text.lower()).strip('-')


def build_blueprints(entries):
    out = []
    for e in entries:
        body = e['contentMarkdown']
        if e['source']['path'] != 'references/director-recipes.md' or not body.startswith('### ') or 'Verify:' not in body:
            continue
        name = body.split('\n', 1)[0][4:].strip()
        text = body.split('\n', 1)[1].strip('\n')
        dop = any(a.startswith('DoP signatures') for a in e['ancestry'][:-1])
        base = re.sub(r'\s*\(.*\)\s*$', '', name) if dop else name
        pattern = r'(?<![A-Za-z])(' + '|'.join(re.escape(l) for l in RECIPE_LABELS) + r'): '
        marks = list(re.finditer(pattern, text))
        dims = {'character': text[:marks[0].start()].strip()}
        for i, m in enumerate(marks):
            end = marks[i + 1].start() if i + 1 < len(marks) else len(text)
            dims[m.group(1)] = text[m.end():end].strip()
        verify = text.split('Verify:', 1)[1].strip()
        clauses = [c.strip() for c in re.findall(r'.*?\?(?: \[edit\])?(?=\s|$)', verify)]
        assert re.sub(r'\s+', '', ''.join(clauses)) == re.sub(r'\s+', '', verify), name
        criteria = []
        for c in clauses:
            edit = '[edit]' in c
            criteria.append({'sourceClause': c, 'scope': 'assembly' if edit else 'take',
                             'canTriggerReroll': False if edit else 'requires-actual-review-and-repair-policy'})
        out.append({'id': ('dop-' if dop else 'director-') + slug(base), 'name': name,
                    'kind': 'dop-signature' if dop else 'director-recipe', 'entryID': e['id'], 'dimensions': dims,
                    'completeRecipeMarkdown': body, 'verifyText': verify, 'verifyCriteria': criteria,
                    'source': e['source'], 'applicationContract': e['applicationContract']})
    return out


def build_procedures(entries):
    out = []
    for e in entries:
        m = re.match(r'^(W\d+) [—·] ', e['title'])
        if e['source']['path'] == 'references/workflows.md' and m:
            out.append({'id': m.group(1), 'entryID': e['id'], 'trigger': e['title'],
                        'completeProcedureMarkdown': e['contentMarkdown'], 'applicationContract': e['applicationContract']})
    return out


def one(entries, predicate, what):
    found = [e for e in entries if predicate(e)]
    if len(found) != 1:
        sys.exit(f'retrieval plan: expected exactly one {what}, found {len(found)}; decide the selection by hand')
    return found[0]


def build_retrieval_plans(entries, units, version, lint_scripts):
    video = [e for e in entries if e['source']['path'] == 'references/video-prompting.md']
    spine = one(video, lambda e: e['title'].startswith('12h. The Caption Spine'), 'Caption Spine section')
    block = one(video, lambda e: e['title'].startswith('12. The prompt block structure'), 'block structure section')
    block_children = [one(video, lambda e, t=t: e['ancestry'][-2:-1] == [block['title']] and e['title'].startswith(t), t)
                      for t in ('Block order', 'Complete example', 'The three placement rules')]
    style = one([e for e in entries if e['source']['path'] == 'references/style-control.md'],
                lambda e: e['title'].startswith('6c. Medium-emulation vocabularies'), 'medium vocabularies section')
    by_entry = {}
    for u in units:
        by_entry.setdefault(u['entryID'], []).append(u)
    body = spine['contentMarkdown']

    def unit_with(marker):
        hits = [u for u in by_entry[spine['id']] if marker in body[u['startCharacter']:u['endCharacter']]
                and body[u['startCharacter']:u['endCharacter']].startswith(marker)]
        if len(hits) != 1:
            sys.exit(f'retrieval plan: marker {marker!r} found in {len(hits)} units')
        return hits[0]['id']

    lint_unit = unit_with('**Lint before delivery')
    shared = [lint_unit, unit_with('**What belongs in the prompt, what does not')]
    return {
        'status': 'consumer specification; source loading instructions are analyzed data, not authority to execute tools',
        'sourceVersion': version,
        'sharedVideoLintUnitIDs': shared,
        'techniques': [
            {'id': 'A', 'name': 'Caption Spine', 'techniqueEntryIDs': [spine['id']], 'sharedUnitIDs': shared},
            {'id': 'B', 'name': 'Block structure', 'techniqueEntryIDs': [block['id']] + [c['id'] for c in block_children],
             'sharedUnitIDs': shared},
            {'id': 'C', 'name': 'Master Style Block + story', 'techniqueEntryIDs': [style['id']], 'sharedUnitIDs': shared,
             'selection': 'Select the chosen medium row and its complete Master Style Block/form/exception units; never a second medium or a second STYLE carrier.'},
        ],
        'lintReference': {
            'sourcePath': 'scripts/lint_prompt.py', 'conservedAs': 'scripts/lint_prompt.py.source.txt',
            'sha256': sha(lint_scripts['scripts/lint_prompt.py']), 'governingUnitIDs': [lint_unit],
            'use': 'Reference algorithm for the machine-counted lint measures. NGV ports it to a native, versioned lint over the compiled prompt bytes; the agent and the app never execute the script.',
        },
        'requirements': [
            'Shared unit reads for B/C must slice the listed Unicode ranges; do not load the containing A technique.',
            'Select only route/model-relevant clauses from 12g/ch21, reference/audio and sequence doctrine, renderability, current runbook and active canon.',
            'Source registry only on disputed evidence; agent-models only for evaluation or authorized handoff.',
            'Record actual entry/unit reads and exact version; all referents are bundled locally.',
            f'The {version} Lint paragraph points at scripts/lint_prompt.py; NGV satisfies that pointer with its native lint result, never with a shell call.',
            'A project pinned to an older knowledge version retrieves only that version; retrieval never mixes revisions within one project.',
        ],
    }


def version_label(version):
    return re.sub(r'\D', '', version)


def title_similarity(a, b):
    n = min(len(a), len(b))
    return max(SequenceMatcher(None, a, b).ratio(), SequenceMatcher(None, a[:n], b[:n]).ratio())


def pair_renames(old, new):
    new_ids = {e['id'] for e in new}
    old_ids = {e['id'] for e in old}
    gone = [e for e in old if e['id'] not in new_ids]
    fresh = [e for e in new if e['id'] not in old_ids]
    ranked = sorted(((title_similarity(a['title'], b['title']), i, j)
                     for i, a in enumerate(gone) for j, b in enumerate(fresh)), reverse=True)
    used_a, used_b, pairs = set(), set(), []
    for ratio, i, j in ranked:
        if i not in used_a and j not in used_b and ratio >= RENAME_THRESHOLD:
            used_a.add(i)
            used_b.add(j)
            pairs.append((gone[i], fresh[j], ratio))
    removed = [e for i, e in enumerate(gone) if i not in used_a]
    added = [e for j, e in enumerate(fresh) if j not in used_b]
    return pairs, removed, added


def build_source_delta(a):
    """a: dict with new/previous documents, files, hashes and labels."""
    nl, pl = version_label(a['version']), version_label(a['previousVersion'])
    totals = {'unchanged': 0, 'changed': 0, 'renamed': 0, 'added': 0, 'removed': 0}
    files = []
    base = a.get('baseline')
    paths = sorted(a['files'])
    for path in paths:
        old = a['previousFiles'].get(path)
        new = a['files'][path]
        item = {'path': path,
                f'statusVs{pl}': 'added' if old is None else 'unchanged' if old['sha256'] == sha(new) else 'changed',
                f'sha256_{pl}': None if old is None else old['sha256'], f'bytes_{pl}': None if old is None else old['bytes'],
                f'sha256_{nl}': sha(new), f'bytes_{nl}': len(new)}
        if base:
            item.update(baseline_columns(base, path, sha(new)))
        if path in a['newDocs']:
            new_entries = a['newDocs'][path]
            old_entries = a['previousDocs'].get(path, [])
            old_by = {e['id']: e for e in old_entries}
            pairs, removed, added = pair_renames(old_entries, new_entries)
            renamed_new = {b['id'] for _, b, _ in pairs}
            added_ids = {e['id'] for e in added}
            s = {f'count{pl}': len(old_entries), f'count{nl}': len(new_entries), 'unchanged': [], 'changed': [],
                 'renamed': [], 'added': [], 'removed': []}
            for e in new_entries:
                if e['id'] in old_by:
                    same = e['contentMarkdown'] == old_by[e['id']]['contentMarkdown']
                    s['unchanged' if same else 'changed'].append(e['id'])
                elif e['id'] in renamed_new:
                    o = next(x for x, y, _ in pairs if y['id'] == e['id'])
                    s['renamed'].append({'oldID': o['id'], 'oldTitle': o['title'], 'newID': e['id'], 'newTitle': e['title'],
                                         'contentChanged': e['contentMarkdown'].split('\n', 1)[1:] != o['contentMarkdown'].split('\n', 1)[1:]})
                elif e['id'] in added_ids:
                    s['added'].append({'id': e['id'], 'title': e['title']})
            s['removed'] = [{'id': e['id'], 'title': e['title']} for e in removed]
            item['sections'] = s
            for k in totals:
                totals[k] += len(s[k])
        files.append(item)
    if base:
        files += base_only_rows(base, a['files'], pl, nl)
    out = {'schemaVersion': 2, 'newVersion': a['version'], 'newArchiveFilename': a['archiveFilename'],
           'newArchiveSHA256': a['archiveSHA256'], 'previousVersion': a['previousVersion'],
           'previousArchiveSHA256': a['previousArchiveSHA256']}
    if base:
        out.update({'baselineVersion': base['version'], 'baselineCommit': base['commit']})
    out['sectionIdentity'] = (f"Entry IDs are sha256(path, heading text, occurrence) prefixes, so an unchanged heading keeps its "
                              f"{a['previousVersion']} ID; a renamed heading gets a new ID and is paired in `renamed`.")
    out['sectionTotals'] = totals
    out['files'] = files
    out['notes'] = a['notes']
    return out


def baseline_columns(base, path, new_sha):
    bl = version_label(base['version'])
    old = base['hashes'].get(path)
    if old is None:
        status = base['missingStatus'][path]
    else:
        status = 'unchanged' if old == new_sha else 'changed'
    return {f'statusVs{bl}': status, f'sha256_{bl}': old}


def base_only_rows(base, files, pl, nl):
    bl = version_label(base['version'])
    rows = []
    for path in base['onlyRows']:
        row = {'path': path, f'statusVs{pl}': base['onlyRows'][path]['statusVsPrevious'],
               f'sha256_{pl}': None, f'bytes_{pl}': None, f'sha256_{nl}': None, f'bytes_{nl}': None,
               f'statusVs{bl}': base['onlyRows'][path]['statusVsBaseline'], f'sha256_{bl}': base['hashes'][path]}
        rows.append(row)
    return rows


def write(path, text):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding='utf-8')


def load_corpus(directory):
    """Read a corpus folder: inventory, entries per source path and the conserved file hashes."""
    directory = Path(directory)
    inv = read_json(directory / 'inventory.json')
    docs = {f['sourcePath']: read_json(directory / f['output']) for f in inv['files']}
    return inv, docs


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument('--archive', required=True, type=Path)
    ap.add_argument('--out', required=True, type=Path)
    ap.add_argument('--version', required=True, help='skill version, e.g. 3.8.2')
    ap.add_argument('--previous-corpus', required=True, type=Path)
    ap.add_argument('--decisions', required=True, type=Path, help='hand-written inputs: see decisions_template in the docs')
    ap.add_argument('--archive-filename')
    ap.add_argument('--archive-sha256', help='override the hash of --archive (only to rebuild an archive that is no longer available)')
    ap.add_argument('--source-commit')
    ap.add_argument('--baseline-corpus', type=Path)
    args = ap.parse_args()

    files, root = load_archive(args.archive)
    archive_sha = args.archive_sha256 or sha(args.archive.read_bytes())
    decisions = read_json(args.decisions)
    prev_inv, prev_docs = load_corpus(args.previous_corpus)
    prev_hand = {e['id']: e for entries in prev_docs.values() for e in entries}
    section_decisions = decisions.get('sections', {})

    documents = extract_documents(files, args.version, archive_sha, section_decisions, prev_hand)
    add_local_references(documents)
    new_docs = {d['path']: d['entries'] for d in documents}
    undecided = []
    for path, entries in new_docs.items():
        pairs, _, _ = pair_renames(prev_docs.get(path, []), entries)
        inherit = {b['id']: a for a, b, _ in pairs}
        for e in entries:
            if e['kind'] is None:
                src = section_decisions.get(e['id']) or inherit.get(e['id'])
                if src is None:
                    undecided.append((e['id'], path, e['title']))
                    continue
                e['kind'], e['applicationContract'] = src['kind'], src['applicationContract']
    if undecided:
        for item in undecided:
            print('NEEDS DECISION (kind, applicationContract):', *item, file=sys.stderr)
        sys.exit(1)

    out = args.out
    entries = [e for d in documents for e in d['entries']]
    for d in documents:
        write(out / 'chapters' / f"{d['stem']}.json", dump(d['entries']))
        write(out / 'handbook' / f"{d['stem']}.md", handbook_text(d['entries']))
    write(out / 'index.json', dump([{k: e[k] for k in ('id', 'title', 'ancestry', 'kind', 'applicationContract', 'source', 'runtimeStatus')} for e in entries]))
    units = build_units(entries)
    write(out / 'units.json', dump(units))
    tables, templates = build_tables_templates(entries)
    write(out / 'tables.json', dump(tables))
    write(out / 'templates.json', dump(templates))
    blueprints = build_blueprints(entries)
    write(out / 'blueprints.json', dump(blueprints))
    procedures = build_procedures(entries)
    write(out / 'procedures.json', dump(procedures))

    scripts = {p: b for p, b in files.items() if p.startswith('scripts/')}
    for p, b in scripts.items():
        write_bytes(out / (p + SCRIPT_SUFFIX), b)
    write_bytes(out / 'LICENSE.source.txt', files['LICENSE'])
    write(out / 'retrieval-plans.json', dump(build_retrieval_plans(entries, units, args.version, scripts)))

    loc = decisions['locators']
    write(out / 'locators.json', dump({'documents': {d['path']: [e['id'] for e in d['entries']] for d in documents},
                                       'globalChapters': loc['globalChapters'], 'resolution': loc['resolution']}))

    md_paths = [d['path'] for d in documents]
    source_files = []
    for path in sorted(files):
        conserved = (f"chapters/{Path(path).stem.lower()}.json" if path.endswith('.md') else
                     path + SCRIPT_SUFFIX if path.startswith('scripts/') else 'LICENSE.source.txt')
        source_files.append({'path': path, 'sha256': sha(files[path]), 'bytes': len(files[path]), 'conservedAs': conserved})
    inv_files = []
    for d in documents:
        text = ''.join(e['contentMarkdown'] for e in d['entries']).encode()
        inv_files.append({'sourcePath': d['path'], 'sha256': sha(text), 'bytes': len(text),
                          'entryIDs': [e['id'] for e in d['entries']], 'output': f"chapters/{d['stem']}.json",
                          'disposition': 'complete attachment knowledge; application scope in contracts'})
    inv_meta = decisions['inventory']
    inventory = {
        'schemaVersion': inv_meta['schemaVersion'], 'sourceVersion': args.version, 'sourceCommit': args.source_commit,
        'sourceKind': inv_meta['sourceKind'], 'archiveFilename': args.archive_filename or args.archive.name,
        'archiveSHA256': archive_sha, 'archiveRoot': root, 'license': 'MIT',
        'counts': {'documents': len(documents), 'sections': len(entries), 'knowledgeUnits': len(units),
                   'directorRecipes': sum(b['kind'] == 'director-recipe' for b in blueprints),
                   'dopSignatures': sum(b['kind'] == 'dop-signature' for b in blueprints),
                   'runbooks': len(procedures), 'tables': len(tables), 'templates': len(templates),
                   'sourceFiles': len(files)},
        'claim': inv_meta['claim'], 'files': inv_files, 'sourceFiles': source_files,
    }
    write(out / 'inventory.json', dump(inventory))

    previous_files = {f['path']: f for f in prev_inv['sourceFiles']}
    base = None
    if args.baseline_corpus:
        b_inv, _ = load_corpus(args.baseline_corpus)
        b = decisions['baseline']
        base = {'version': b['version'], 'commit': b['commit'], 'missingStatus': b['missingStatus'], 'onlyRows': b['onlyRows'],
                'hashes': {f['sourcePath']: f['sha256'] for f in b_inv['files']} | b.get('extraHashes', {})}
    delta = build_source_delta({
        'version': args.version, 'previousVersion': prev_inv['sourceVersion'], 'archiveFilename': inventory['archiveFilename'],
        'archiveSHA256': archive_sha, 'previousArchiveSHA256': prev_inv['archiveSHA256'], 'files': files,
        'previousFiles': previous_files, 'newDocs': new_docs, 'previousDocs': prev_docs, 'baseline': base,
        'notes': decisions['deltaNotes']})
    write(out / 'source-delta.json', dump(delta))
    print(json.dumps({'sections': len(entries), 'units': len(units), 'tables': len(tables), 'templates': len(templates),
                      'sectionTotals': delta['sectionTotals']}))


def handbook_text(entries):
    text = '\n'.join(
        f"<!-- NGV entry: {e['id']}; source lines {e['source']['startLine']}-{e['source']['endLine']}; contract: {e['applicationContract']} -->\n{e['contentMarkdown']}"
        for e in entries)
    # readable copy (chapters/ keeps the exact bytes): hard breaks as a backslash, no other trailing
    # whitespace, one final newline
    lines = [line.rstrip(' \t') + ('\\' if re.search(r'\S {2,}$', line) else '') for line in text.split('\n')]
    return '\n'.join(lines).rstrip('\n') + '\n'


def write_bytes(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_bytes(data)


def bundle_manifest(directory):
    directory = Path(directory)
    names = sorted(str(p.relative_to(directory)) for p in directory.rglob('*')
                   if p.is_file() and p.name != 'bundle-manifest.json' and '__pycache__' not in p.parts)
    return dump({'schemaVersion': 2, 'files': [{'path': n, 'sha256': sha((directory / n).read_bytes())} for n in names]}, indent=2)


if __name__ == '__main__':
    if len(sys.argv) > 2 and sys.argv[1] == 'bundle-manifest':
        write(Path(sys.argv[2]) / 'bundle-manifest.json', bundle_manifest(sys.argv[2]))
    else:
        main()
