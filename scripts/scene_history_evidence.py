"""Validate the retained native evidence of the scoped scene Undo and Redo journey."""

from collections import Counter
import hashlib
import json
import math
from pathlib import PurePosixPath
import struct
import zlib

REVISIONS = 9
MOUSE_DOWN, MOUSE_UP = 1, 2


def require(value, message):
    if not value:
        raise ValueError(message)


def project_closure(files):
    record = json.loads(files['spatial-history-project-files.json'])
    require(record.get('schema') == 'nexgenvideo/spatial-history-project/1'
        and record.get('project') == 'spatial-history-project.ngv' and record.get('outcome') == 'completed',
        'Canonical History project evidence differs')
    entries = record['files']
    require(isinstance(entries, list) and len(entries) >= 30 and len({e['path'] for e in entries}) == len(entries),
        'Incomplete or duplicate canonical project closure')
    prefix = record['project'] + '/'
    require({name for name in files if name.startswith(prefix)} == {prefix + e['path'] for e in entries},
        'Canonical project file inventory differs')
    for entry in entries:
        relative = PurePosixPath(entry['path'])
        require(not relative.is_absolute() and '..' not in relative.parts, 'Unsafe project-relative path')
        raw = files[prefix + entry['path']]
        require(len(raw) == entry['bytes'] and hashlib.sha256(raw).hexdigest() == entry['sha256'],
            'Canonical project bytes differ')
    return record


def png_size(raw):
    require(raw.startswith(b'\x89PNG\r\n\x1a\n'), 'Invalid screenshot signature')
    offset, chunks, payload, dimensions = 8, [], bytearray(), None
    while offset < len(raw):
        require(offset + 12 <= len(raw), 'Truncated screenshot chunk')
        length = struct.unpack('>I', raw[offset:offset + 4])[0]
        kind = raw[offset + 4:offset + 8]
        require(length <= 64 * 1024 * 1024 and offset + 12 + length <= len(raw), 'Oversized or truncated PNG')
        data = raw[offset + 8:offset + 8 + length]
        require(zlib.crc32(kind + data) & 0xffffffff == struct.unpack('>I', raw[offset + 8 + length:offset + 12 + length])[0],
            'Screenshot CRC differs')
        chunks.append(kind)
        if kind == b'IHDR':
            require(chunks == [b'IHDR'] and length == 13, 'Invalid screenshot header')
            width, height, depth, color, compression, filtering, interlace = struct.unpack('>IIBBBBB', data)
            require(320 <= width <= 8192 and 240 <= height <= 8192 and depth == 8 and color in (2, 6)
                and compression == filtering == interlace == 0, 'Unsupported or incomplete screenshot geometry')
            dimensions = (width, height, 3 if color == 2 else 4)
        if kind == b'IDAT':
            payload.extend(data)
        offset += 12 + length
        if kind == b'IEND':
            require(length == 0 and offset == len(raw), 'Trailing or invalid screenshot bytes')
            break
    require(dimensions is not None and chunks[-1] == b'IEND' and payload, 'Incomplete screenshot')
    width, height, channels = dimensions
    expected = (1 + width * channels) * height
    require(expected <= 64 * 1024 * 1024, 'Screenshot pixel budget exceeded')
    decoder = zlib.decompressobj()
    pixels = decoder.decompress(payload, expected + 1)
    require(decoder.eof and not decoder.unused_data and not decoder.unconsumed_tail and len(pixels) == expected
        and all(pixels[y * (1 + width * channels)] <= 4 for y in range(height)), 'Incomplete screenshot pixel stream')
    return [width, height]


def canonical_history(files):
    prefix = 'spatial-history-project.ngv/pipeline/production_design/spatial/'
    index = json.loads(files[prefix + 'index.v1.json'])
    require(index.get('schema') == 'spatial-scene-index/v1' and len(index.get('scenes', [])) == 1,
        'History index must retain exactly the actual scene')
    head = index['scenes'][0]
    scene_prefix = prefix + 'scenes/' + head['id'] + '/revisions/'
    paths = [name for name in files if name.startswith(scene_prefix) and name.endswith('/manifest.v1.json')]
    require(len(paths) == REVISIONS, 'Canonical History revision count differs')
    revisions = {}
    for path in paths:
        manifest = json.loads(files[path])
        require(manifest.get('schema') == 'spatial-scene-manifest/v1' and manifest.get('sceneID') == head['id']
            and path == scene_prefix + manifest['revision'] + '/manifest.v1.json'
            and manifest['revision'] not in revisions, 'Canonical scene/revision identity differs')
        directory = str(PurePosixPath(path).parent) + '/'
        for name, key in [('scene.blend', 'sceneSHA256'), ('snapshot.v1.json', 'snapshotSHA256')]:
            require(hashlib.sha256(files[directory + name]).hexdigest() == manifest[key]
                == manifest['receipt'][key], 'Actual canonical scene/snapshot bytes differ')
        require(manifest.get('resources') == [] and manifest['resourceClosureSHA256']
            == manifest['receipt']['resourceClosureSHA256'] == hashlib.sha256(b'[]').hexdigest(),
            'Unexpected History fixture resource closure')
        revisions[manifest['revision']] = {'manifest': manifest, 'snapshot': json.loads(files[directory + 'snapshot.v1.json'])}
    require(head['revision'] in revisions and head['manifestSHA256'] == hashlib.sha256(
        files[scene_prefix + head['revision'] + '/manifest.v1.json']).hexdigest(), 'Canonical head manifest differs')
    ordered, current = [], head['revision']
    while current is not None:
        require(current in revisions and current not in {r['manifest']['revision'] for r in ordered},
            'Broken or cyclic canonical History parent chain')
        ordered.append(revisions[current]); current = revisions[current]['manifest'].get('parentRevision')
    require(len(ordered) == REVISIONS, 'Unlinked canonical History revisions')
    ordered.reverse()
    snapshots = [r['snapshot']['objects'] for r in ordered]
    require(snapshots[0] == [] and len(snapshots[1]) == len(snapshots[2]) == 1
        and snapshots[1][0]['id'] == snapshots[2][0]['id']
        and snapshots[1][0]['matrixWorld'] != snapshots[2][0]['matrixWorld'], 'Initial real cube/edit states differ')
    for target, original in [(3, 1), (4, 2), (5, 3), (6, 4), (7, 5)]:
        restored, previous = ordered[target]['manifest'], ordered[original]['manifest']
        require(restored.get('restoredFromRevision') == previous['revision']
            and all(restored[key] == previous[key] for key in ('sceneSHA256', 'snapshotSHA256', 'resourceClosureSHA256')),
            'Restoration did not retain the exact original scene/snapshot/resource bytes')
    require(ordered[8]['manifest'].get('restoredFromRevision') is None and len(snapshots[8]) == 2
        and next((v for v in snapshots[8] if v['id'] == snapshots[1][0]['id']), None) == snapshots[1][0],
        'The final real edit did not retain the restored cube and invalidate Redo')
    return ordered


def history_pointer_release(pointer, callback):
    # Control tracking can consume the Up before local monitors; the control's own later admission proves delivery.
    native = pointer.get('nativeInput')
    require(type(native) is dict and native.get('status') == 'delivered' and native.get('error') is None
        and native.get('ownedDownPosted') is True and native.get('ownedUpPosted') is True
        and native.get('cleanupUpPosted') is False and native.get('buttonDownObserved') is True
        and native.get('buttonReleased') is True and pointer.get('localMonitorDownObserved') is True,
        'The History pointer lacks a complete owned button lifecycle')
    tag = native.get('tag')
    finite = lambda value: type(value) in (int, float) and math.isfinite(value)
    posted = [e for e in native.get('posted', []) if e.get('type') in (MOUSE_DOWN, MOUSE_UP)]
    require(type(tag) is int and [e.get('type') for e in posted] == [MOUSE_DOWN, MOUSE_UP]
        and all(e.get('tag') == tag and e.get('cleanup') is False and finite(e.get('postedUptime')) for e in posted)
        and posted[0]['postedUptime'] < posted[1]['postedUptime'], 'The owned Down/Up pair differs')
    down_at, up_at = posted[0]['postedUptime'], posted[1]['postedUptime']
    received = [e for e in native.get('received', []) if e.get('type') in (MOUSE_DOWN, MOUSE_UP)]
    require(all(e.get('tag') == tag and finite(e.get('observedUptime')) for e in received),
        'Foreign or untimed button events were observed')
    downs = [e for e in received if e['type'] == MOUSE_DOWN]
    require(len(downs) == 1 and downs[0].get('buttonDown') is True
        and down_at <= downs[0]['observedUptime'] <= up_at, 'The tagged Down was not observed before the posted Up')
    if pointer.get('localMonitorUpObserved') is True:
        require(any(e['type'] == MOUSE_UP and e['observedUptime'] >= up_at for e in received),
            'The local Up observation precedes its posting')
    admitted = callback['admitted']
    require(finite(callback.get('observerCreatedUptime')) and callback['observerCreatedUptime'] <= down_at
        and finite(admitted.get('observedUptime')) and admitted['observedUptime'] >= up_at,
        'The History admission is not bound to the posted Up')


def require_history_observations(record, trace):
    def intent(key, action, status, origin=None, busy=None):
        value = record.get(key)
        require(type(value) is dict and value.get('action') == action and value.get('status') == status
            and (origin is None or value.get('origin') == origin) and (busy is None or value.get('busyAtRequest') is busy)
            and isinstance(value.get('id'), str) and value['id']
            and any(e.get('id') == value['id'] and e.get('status') == status for e in trace),
            'History negative or completion intent differs: ' + key)
    def unchanged(key):
        pair = record.get(key)
        require(type(pair) is list and len(pair) == 2 and pair[0] == pair[1] and pair[0] is not None,
            'History negative changed canonical history: ' + key)
    intent('emptyRejection', 'undo', 'rejectedHistory')
    require(record.get('emptyCanUndo') is False and record.get('emptyRequestID') is None
        and isinstance(record.get('emptyRevisionBefore'), str) and record.get('emptyRevisionAfter') == record['emptyRevisionBefore'],
        'Empty history was not rejected without a revision change')
    intent('busyReloadRejection', 'undo', 'rejectedBusy', busy=True)
    require(record.get('busyReloadNotice') == 'Undo was not applied. Try again.', 'Busy reload rejection has no retry notice')
    unchanged('busyReloadRevisions'); unchanged('busyReloadRevisionCounts')
    intent('invalidatedRedoRejection', 'redo', 'rejectedBusy', busy=True)
    require(record.get('invalidatedRedoNotice') == 'Redo is no longer available.' and record.get('invalidatedRedoControlEnabled') is False
        and record.get('invalidatedRedoCanRedo') is False, 'Invalidated Redo was not rejected without a retry instruction')
    intent('cancelledIntent', 'undo', 'failed')
    unchanged('cancelRevisions'); unchanged('cancelRevisionCounts')
    intent('awaitedUndoIntent', 'undo', 'committed', origin='awaitedCall')
    intent('awaitedRedoIntent', 'redo', 'committed', origin='awaitedCall')


def scoped_success(files, source, pid):
    require(not any(name in files for name in ('process-failure.json', 'spatial-history-failure.json',
        'runtime-failure-observation.json')), 'Success cannot retain a native failure report')
    value = json.loads(files['result.json'])
    process = json.loads(files['process-result.json'])
    require(process == {'pid': pid, 'sourceSHA': source, 'mode': 'runtime', 'returncode': 0}, 'Scoped exit differs')
    require(value.get('schema') == 'nexgenvideo/scene-history-runtime/1' and value.get('scope') == 'scene-history'
        and value.get('sourceSHA') == source and value.get('operationShutdown') is True
        and value.get('appDelegateShutdown') is True and b'SELFTEST_BPY_HISTORY_OK\n' in files['runtime.log'],
        'Scene-history completion or shutdown evidence is missing')
    history = value['historyAdmission']
    events = history['interactions']
    pointers = [e for e in events if e.get('kind') == 'pointer']
    require([e.get('id') for e in pointers] == ['spatial.undo', 'spatial.redo'], 'Both genuine History pointer paths are required')
    callbacks = [e['evidence'] for e in events if e.get('label') == 'actual history callback reload order']
    require([e.get('action') for e in callbacks] == ['undo', 'redo'], 'Both actual admission callbacks are required')
    order = [e.get('id') if e.get('kind') == 'pointer' else e['evidence']['action'] for e in events
        if e.get('kind') == 'pointer' or e.get('label') == 'actual history callback reload order']
    require(order == ['spatial.undo', 'undo', 'spatial.redo', 'redo'], 'Each History admission must follow its own click')
    for pointer, callback in zip(pointers, callbacks):
        history_pointer_release(pointer, callback)
    for item in callbacks:
        admitted, committed, rejected = item['admitted'], item['completed'], item['concurrentRejection']
        require(item.get('admissionCallbacks') == 1 and item.get('admissionFailure') is None
            and item.get('busyBeforeReload') is True and item.get('busyAfterReload') is True
            and item.get('errorAfterRejection') is None and admitted['status'] == 'admitted'
            and admitted['origin'] == 'userInterface' and admitted['busyAtRequest'] is False
            and committed['id'] == admitted['id'] and committed['status'] == 'committed'
            and admitted['action'] == committed['action'] == item['action']
            and admitted['sourceRevision'] == committed['sourceRevision'] == item['expectedSourceRevision']
            and admitted['priorRevision'] == committed['priorRevision'] == item['expectedPriorRevision']
            and rejected['status'] == 'rejectedBusy' and rejected['busyAtRequest'] is True
            and item['observerCreatedUptime'] <= admitted['observedUptime'] <= item['reloadAttemptUptime'],
            'Genuine admission, reload exclusion or committed intent differs')
    complete = [e['evidence'] for e in events if e.get('label') == 'history admission regression complete']
    require(len(complete) == 1, 'Missing final History regression evidence')
    record = complete[0]
    require(record['historyTrace'].get('overflow') is False, 'History trace overflow')
    trace = record['historyTrace'].get('events', [])
    require_history_observations(record, trace)
    require(Counter(e.get('status') for e in trace) == Counter(
        rejectedHistory=1, rejectedBusy=4, admitted=6, committed=5, failed=1), 'Incomplete real History intent lifecycle')
    for callback in callbacks:
        identifier = callback['admitted']['id']
        actual = [e for e in trace if e.get('id') == identifier]
        require([e.get('status') for e in actual] == ['admitted', 'committed']
            and all(e.get('action') == callback['action'] and e.get('sourceRevision') == callback['expectedSourceRevision']
                and e.get('priorRevision') == callback['expectedPriorRevision'] for e in actual),
            'The actual clicked History intent lost or duplicated its lifecycle')
    project_closure(files)
    canonical = canonical_history(files)
    require(record['sceneID'] == canonical[0]['manifest']['sceneID']
        and [record[key] for key in ('priorRevision', 'editedRevision', 'undoRevision', 'redoRevision')]
        == [canonical[i]['manifest']['revision'] for i in (1, 2, 3, 4)], 'History completion and actual canonical revisions differ')
    project = history.get('canonicalProject', {})
    require(project.get('project') == 'spatial-history-project.ngv'
        and project.get('manifest') == 'spatial-history-project-files.json'
        and project.get('sha256') == hashlib.sha256(files['spatial-history-project-files.json']).hexdigest(),
        'Native scope and exact retained project receipt differ')
    for name in history.get('screenshots', []):
        png_size(files[name])
    require(len(history.get('screenshots', [])) >= 3, 'Missing actual restored History screenshots')
    windows = {e['window'] for e in pointers}
    require(len(windows) == 1, 'History pointer windows differ')
    return {'windowNumber': windows.pop(), 'appScopePassed': True}


def scoped_files(root):
    require(root.is_dir() and not root.is_symlink(), 'Missing scoped native evidence')
    result, total = {}, 0
    for path in root.rglob('*'):
        require(not path.is_symlink(), 'Symlink in scoped evidence')
        if path.is_dir():
            continue
        raw = path.read_bytes()
        total += len(raw)
        require(total <= 256 * 1024 * 1024 and len(result) < 8192, 'Scoped native evidence bound exceeded')
        result[path.relative_to(root).as_posix()] = raw
    return result
