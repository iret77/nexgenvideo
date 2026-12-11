"""Validate the offline 3.6.0 knowledge dataset without running NexGenVideo."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import zipfile

parser = argparse.ArgumentParser()
parser.add_argument('--archive', type=Path)
args = parser.parse_args()
root = Path(__file__).resolve().parent


def read(name, base=root):
    return json.loads((base / name).read_text(encoding='utf-8'))


def digest(data):
    return hashlib.sha256(data).hexdigest()


inventory = read('inventory.json')
assert inventory['sourceCommit'] is None
assert inventory['sourceVersion'] == '3.6.0'
contracts = {c['id']: c for c in read('application-contracts.json')}
entries, originals = {}, {}
for item in inventory['files']:
    chapter = read(item['output'])
    complete = ''.join(e['contentMarkdown'] for e in chapter)
    assert [e['id'] for e in chapter] == item['entryIDs']
    assert digest(complete.encode()) == item['sha256']
    assert len(complete.encode()) == item['bytes']
    originals[item['sourcePath']] = complete.encode()
    line = 1
    for e in chapter:
        assert e['id'] not in entries
        entries[e['id']] = e
        assert e['applicationContract'] in contracts
        assert e['source']['path'] == item['sourcePath']
        assert e['source']['archiveSHA256'] == inventory['archiveSHA256']
        assert e['source']['startLine'] == line
        assert digest(e['contentMarkdown'].encode()) == e['source']['sha256']
        line += len(e['contentMarkdown'].splitlines())
        assert e['source']['endLine'] == line - 1
        assert (root / e['source']['localDocument']).is_file()
originals['LICENSE'] = (root / 'LICENSE.source.txt').read_bytes()
originals['scripts/lint_prompt.py'] = (root / 'scripts' / 'lint_prompt.py.source.txt').read_bytes()
assert set(originals) == {x['path'] for x in inventory['sourceFiles']}
for f in inventory['sourceFiles']:
    assert digest(originals[f['path']]) == f['sha256'], f['path']
    assert len(originals[f['path']]) == f['bytes']
    assert (root / f['conservedAs']).is_file()
if args.archive:
    assert digest(args.archive.read_bytes()) == inventory['archiveSHA256']
    with zipfile.ZipFile(args.archive) as archive:
        names = [n for n in archive.namelist() if not n.endswith('/')]
        assert all(n.startswith(inventory['archiveRoot']) for n in names)
        actual = {n.removeprefix(inventory['archiveRoot']): archive.read(n) for n in names}
        assert actual == originals

counts = inventory['counts']
assert len(entries) == counts['sections']
assert len(inventory['files']) == counts['documents'] == sum(p.endswith('.md') for p in originals)
assert len(originals) == counts['sourceFiles']
assert {e['id'] for e in read('index.json')} == set(entries)
for e in entries.values():
    for dep in e['contextDependencies']:
        assert (root / dep).is_file()
    for ref in e['localReferences']:
        assert ref['entryIDs'] and set(ref['entryIDs']) <= set(entries)
for path, ids in read('locators.json')['documents'].items():
    assert path in originals and set(ids) <= set(entries)

recipes = read('blueprints.json')
assert len({r['id'] for r in recipes}) == len(recipes) == counts['directorRecipes'] + counts['dopSignatures'] == 42
assert sum(r['kind'] == 'director-recipe' for r in recipes) == counts['directorRecipes'] == 31
assert sum(r['kind'] == 'dop-signature' for r in recipes) == counts['dopSignatures'] == 11
source_recipes = {e['id'] for e in entries.values() if e['source']['path'] == 'references/director-recipes.md' and e['contentMarkdown'].startswith('### ') and 'Verify:' in e['contentMarkdown']}
assert {r['entryID'] for r in recipes} == source_recipes
for older in ['ai-film-production-3.4', 'ai-film-production-3.1.1']:
    baseline = root.parent / older / 'blueprints.json'
    if baseline.exists():
        assert {r['id'] for r in recipes} == {r['id'] for r in json.loads(baseline.read_text(encoding='utf-8'))}, older
for r in recipes:
    assert r['completeRecipeMarkdown'] == entries[r['entryID']]['contentMarkdown']
    assert r['verifyText'] == r['completeRecipeMarkdown'].split('Verify:', 1)[1].strip()
    assert r['dimensions']['Verify'] == r['verifyText']
    assert re.sub(r'\s+', '', ''.join(c['sourceClause'] for c in r['verifyCriteria'])) == re.sub(r'\s+', '', r['verifyText'])
    for c in r['verifyCriteria']:
        if '[edit]' in c['sourceClause']:
            assert c['scope'] == 'assembly' and c['canTriggerReroll'] is False
        else:
            assert c['scope'] == 'take'
procedures = read('procedures.json')
assert [p['id'] for p in procedures] == [f'W{n}' for n in range(1, 11)] and len(procedures) == counts['runbooks']
for p in procedures:
    assert p['completeProcedureMarkdown'] == entries[p['entryID']]['contentMarkdown']
w10 = next(p for p in procedures if p['id'] == 'W10')['completeProcedureMarkdown']
assert len(re.findall(r'^\d+\. ', w10, re.M)) == 9 and 'animatic' in w10.lower()
w3 = next(p for p in procedures if p['id'] == 'W3')['completeProcedureMarkdown']
assert 'Draft' in w3 and 'Final' in w3
for filename, key in [('tables.json', 'completeTableMarkdown'), ('templates.json', 'completeTemplateMarkdown')]:
    data = read(filename)
    assert len({x['id'] for x in data}) == len(data) == counts[filename.split('.')[0]]
    for x in data:
        assert x[key] in entries[x['entryID']]['contentMarkdown']
units = {u['id']: u for u in read('units.json')}
assert len(units) == counts['knowledgeUnits']
for u in units.values():
    body = entries[u['entryID']]['contentMarkdown']
    assert 0 <= u['startCharacter'] < u['endCharacter'] <= len(body)
    assert body[u['startCharacter']:u['endCharacter']].strip()
    assert u['id'] == f"{u['entryID']}-u{u['startCharacter']}"
retrieval = read('retrieval-plans.json')
assert retrieval['sourceVersion'] == inventory['sourceVersion']
assert {t['id'] for t in retrieval['techniques']} == {'A', 'B', 'C'}


def unit_text(uid):
    u = units[uid]
    return entries[u['entryID']]['contentMarkdown'][u['startCharacter']:u['endCharacter']]


for t in retrieval['techniques']:
    assert set(t['techniqueEntryIDs']) <= set(entries)
    assert set(t['sharedUnitIDs']) <= set(units)
    if t['id'] in ['B', 'C']:
        assert all(not entries[eid]['title'].startswith('12h.') for eid in t['techniqueEntryIDs'])
        assert any('Lint before delivery' in unit_text(uid) for uid in t['sharedUnitIDs'])
lint = retrieval['lintReference']
assert digest((root / lint['conservedAs']).read_bytes()) == lint['sha256'] == digest(originals[lint['sourcePath']])
assert all('lint_prompt.py' in unit_text(uid) for uid in lint['governingUnitIDs'])

delta = read('source-delta.json')
assert delta['newArchiveSHA256'] == inventory['archiveSHA256']
assert delta['previousArchiveSHA256'] == read('inventory.json', root.parent / 'ai-film-production-3.4')['archiveSHA256']
inv34 = read('inventory.json', root.parent / 'ai-film-production-3.4')
sha34 = {f['path']: f['sha256'] for f in inv34['sourceFiles']}
inv311 = read('inventory.json', root.parent / 'ai-film-production-3.1.1')
sha311 = {f['sourcePath']: f['sha256'] for f in inv311['files']}
delta_paths = {f['path'] for f in delta['files']}
old34 = {e['id']: e['contentMarkdown'] for x in inv34['files'] for e in read(x['output'], root.parent / 'ai-film-production-3.4')}
delta_status = {}
assert delta_paths == set(originals) | set(sha34) | set(sha311), delta_paths ^ (set(originals) | set(sha34) | set(sha311))
for f in delta['files']:
    p = f['path']
    if p in originals:
        assert f['sha256_360'] == digest(originals[p])
        assert f['statusVs34'] == ('added' if p not in sha34 else 'unchanged' if sha34[p] == f['sha256_360'] else 'changed'), p
    assert f['sha256_34'] == sha34.get(p), p
    if p in sha311:
        assert f['sha256_311'] == sha311[p], p
    if 'sections' in f:
        s = f['sections']
        ids = [e['id'] for e in entries.values() if e['source']['path'] == p]
        new_side = s['unchanged'] + s['changed'] + [r['newID'] for r in s['renamed']] + [a['id'] for a in s['added']]
        assert sorted(new_side) == sorted(ids) and len(ids) == s['count360'], p
        old_file = next(x for x in inv34['files'] if x['sourcePath'] == p)
        old_ids = [e['id'] for e in read(old_file['output'], root.parent / 'ai-film-production-3.4')]
        assert old_ids == old_file['entryIDs'], p
        old_side = s['unchanged'] + s['changed'] + [r['oldID'] for r in s['renamed']] + [x['id'] for x in s['removed']]
        assert sorted(old_side) == sorted(old_ids) and len(old_ids) == s['count34'], p
        for eid in s['unchanged']:
            assert entries[eid]['contentMarkdown'] == old34[eid], eid
        for eid in s['changed']:
            assert entries[eid]['contentMarkdown'] != old34[eid], eid
        for r in s['renamed']:
            assert entries[r['newID']]['title'] == r['newTitle'] and r['contentChanged'] == (entries[r['newID']]['contentMarkdown'].split('\n', 1)[1:] != old34[r['oldID']].split('\n', 1)[1:]), r['newID']
        status = {eid: 'unchanged' for eid in s['unchanged']} | {eid: 'changed' for eid in s['changed']} | {a['id']: 'added' for a in s['added']}
        status |= {r['newID']: 'renamed from "' + r['oldTitle'] + '"' + ('' if r['contentChanged'] else ' (content unchanged)') for r in s['renamed']}
        delta_status.update(status)

coverage = (root / 'coverage.md').read_text(encoding='utf-8')
rows = {}
for line in coverage.splitlines():
    m = re.match(r'^\| `([^`]+)` \|(.*)\|\s*$', line)
    if m:
        cells = [c.strip().replace('\\|', '|') for c in re.split(r'(?<!\\)\|', m.group(2))]
        assert len(cells) == 7, (m.group(1), len(cells))
        assert m.group(1) not in rows, m.group(1)
        rows[m.group(1)] = cells
assert set(entries) | {'LICENSE', 'scripts/lint_prompt.py'} == set(rows), set(entries) ^ set(rows)
dispositions = ('runtime consumer', 'pack policy', 'evidence', 'documentation only')
for key, cells in rows.items():
    assert any(cells[3].startswith(d + ':') for d in dispositions), (key, cells[3])
    assert all(cells), key
    if key in entries:
        assert cells[0] == entries[key]['title'] and cells[1] == entries[key]['applicationContract'], key
        assert cells[2] == delta_status[key], (key, cells[2])

spec = (root / 'migration-3.6.spec.md').read_text(encoding='utf-8')
packages = set(re.findall(r'^### (WP\d+)\b', spec, re.M))
for c in contracts.values():
    assert c['migrationWorkPackages'] and set(c['migrationWorkPackages']) <= packages, c['id']
for key, cells in rows.items():
    for wp in re.findall(r'WP\d+', ' '.join(cells)):
        assert wp in packages, (key, wp)
spec34 = (root.parent / 'ai-film-production-3.4' / 'migration-3.4.spec.md').read_text(encoding='utf-8')
req34 = [f'3.4-§{n}' for n in re.findall(r'^## (\d+)\. ', spec34, re.M)]
acc34 = spec34.split('## Acceptance for the follow-up implementation', 1)[1]
req34 += [f'3.4-A{n + 1}' for n in range(len(re.findall(r'^- ', acc34, re.M)))]
for r in req34:
    assert re.search(r'^\| ' + re.escape(r) + r' \|', spec, re.M), r

manifest = read('bundle-manifest.json')
files = {str(p.relative_to(root)) for p in root.rglob('*') if p.is_file() and p.name != 'bundle-manifest.json' and '__pycache__' not in p.parts}
assert files == {x['path'] for x in manifest['files']}
for item in manifest['files']:
    assert digest((root / item['path']).read_bytes()) == item['sha256'], item['path']
print(json.dumps({'result': 'pass', 'sourceVersion': inventory['sourceVersion'], 'archiveCompared': bool(args.archive), 'counts': counts, 'sectionDeltaVs34': delta['sectionTotals'], 'coverageRows': len(rows), 'carried34Requirements': len(req34), 'workPackages': sorted(packages, key=lambda x: int(x[2:])), 'bundleFiles': len(files), 'appExecuted': False}, indent=2))
