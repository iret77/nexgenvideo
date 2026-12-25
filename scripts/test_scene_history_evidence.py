import copy
import hashlib
import json
import struct
import unittest
import zlib

import scene_history_evidence as scene_history


def screenshot():
    def chunk(kind, data):
        return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    return (b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 320, 240, 8, 2, 0, 0, 0))
        + chunk(b'IDAT', zlib.compress((b'\0' + b'\x80\x80\x80' * 320) * 240)) + chunk(b'IEND', b''))


def canonical_files(files):
    scene = '11111111-1111-1111-1111-111111111111'
    identifiers = ['00000000-0000-0000-0000-' + str(i).zfill(12) for i in range(9)]
    prefix = 'spatial-history-project.ngv/pipeline/production_design/spatial/'
    matrix = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]
    cube = {'id': 'cube-id', 'name': 'Cube', 'kind': 'MESH', 'matrixWorld': matrix}
    changed = copy.deepcopy(cube); changed['matrixWorld'][3] = 0.5
    states = [[], [cube], [changed], [cube], [changed], [cube], [changed], [cube],
        [cube, {'id': 'sphere-id', 'name': 'Sphere', 'kind': 'MESH', 'matrixWorld': matrix}]]
    targets = {3: 1, 4: 2, 5: 3, 6: 4, 7: 5}
    manifests = []
    for index, identifier in enumerate(identifiers):
        state_index = 1 if index in (3, 5, 7) else 2 if index in (4, 6) else index
        scene_bytes = ('scene-state-' + str(state_index)).encode()
        snapshot = json.dumps({'objects': states[index]}, sort_keys=True).encode()
        receipt = {'sceneSHA256': hashlib.sha256(scene_bytes).hexdigest(),
            'snapshotSHA256': hashlib.sha256(snapshot).hexdigest(), 'resourceClosureSHA256': hashlib.sha256(b'[]').hexdigest()}
        manifest = {'schema': 'spatial-scene-manifest/v1', 'sceneID': scene, 'revision': identifier,
            'resources': [], 'receipt': receipt, **receipt}
        if index:
            manifest['parentRevision'] = identifiers[index - 1]
        if index in targets:
            manifest['restoredFromRevision'] = identifiers[targets[index]]
        path = prefix + 'scenes/' + scene + '/revisions/' + identifier + '/'
        raw = json.dumps(manifest, sort_keys=True).encode()
        files.update({path + 'manifest.v1.json': raw, path + 'scene.blend': scene_bytes, path + 'snapshot.v1.json': snapshot})
        manifests.append(manifest)
    last_path = prefix + 'scenes/' + scene + '/revisions/' + identifiers[-1] + '/manifest.v1.json'
    files[prefix + 'index.v1.json'] = json.dumps({'schema': 'spatial-scene-index/v1', 'scenes': [
        {'id': scene, 'revision': identifiers[-1], 'manifestSHA256': hashlib.sha256(files[last_path]).hexdigest()}]}).encode()
    return scene, identifiers, manifests


def refresh_project(files):
    prefix = 'spatial-history-project.ngv/'
    entries = [{'path': name[len(prefix):], 'bytes': len(raw), 'sha256': hashlib.sha256(raw).hexdigest()}
        for name, raw in sorted(files.items()) if name.startswith(prefix)]
    files['spatial-history-project-files.json'] = json.dumps({'schema': 'nexgenvideo/spatial-history-project/1',
        'project': 'spatial-history-project.ngv', 'outcome': 'completed', 'files': entries}).encode()


def project_files():
    files = {'spatial-history-project.ngv/.ngv-dirty': b''}
    for index in range(30):
        files['spatial-history-project.ngv/pipeline/evidence-' + str(index) + '.json'] = ('project-' + str(index)).encode()
    files.update({'retry.png': screenshot(), 'failure.png': screenshot()})
    return files


def pointer(name, tag=77, up_observed=True):
    posted = [{'type': 5, 'tag': tag, 'postedUptime': 1.1},
        {'type': 1, 'tag': tag, 'postedUptime': 1.2, 'cleanup': False},
        {'type': 2, 'tag': tag, 'postedUptime': 1.3, 'cleanup': False}]
    received = [{'type': 5, 'tag': tag, 'observedUptime': 1.15, 'buttonDown': False},
        {'type': 1, 'tag': tag, 'observedUptime': 1.25, 'buttonDown': True}]
    if up_observed:
        received.append({'type': 2, 'tag': tag, 'observedUptime': 1.35, 'buttonDown': False})
    native = {'kind': 'native-pointer', 'status': 'delivered', 'tag': tag, 'posted': posted, 'received': received,
        'ownedDownPosted': True, 'ownedUpPosted': True, 'cleanupUpPosted': False, 'buttonDownObserved': True,
        'buttonReleased': True, 'localMonitorDownObserved': True, 'localMonitorUpObserved': up_observed}
    return {'kind': 'pointer', 'id': name, 'window': 931, 'nativeInput': native,
        'localMonitorDownObserved': True, 'localMonitorUpObserved': up_observed}


def successful_files():
    files = project_files()
    scene, identifiers, _ = canonical_files(files)
    refresh_project(files)
    callbacks, trace = [], [{'id': 'empty', 'status': 'rejectedHistory'}, {'id': 'busy-reload', 'status': 'rejectedBusy'}]
    for action, source, prior in [('undo', identifiers[2], identifiers[1]), ('redo', identifiers[3], identifiers[2])]:
        admitted = {'id': action + '-click', 'action': action, 'status': 'admitted', 'origin': 'userInterface',
            'busyAtRequest': False, 'sourceRevision': source, 'priorRevision': prior, 'observedUptime': 2}
        committed = dict(admitted, status='committed')
        callback = {'action': action, 'admissionCallbacks': 1, 'admissionFailure': None, 'busyBeforeReload': True,
            'busyAfterReload': True, 'errorAfterRejection': None, 'expectedSourceRevision': source, 'expectedPriorRevision': prior,
            'observerCreatedUptime': 1, 'reloadAttemptUptime': 3, 'admitted': admitted, 'completed': committed,
            'concurrentRejection': {'status': 'rejectedBusy', 'busyAtRequest': True}}
        callbacks.append({'kind': 'verified-state', 'label': 'actual history callback reload order', 'evidence': callback})
        trace.extend([admitted, {'status': 'rejectedBusy'}, committed])
    trace.extend([{'id': 'cancelled', 'status': 'admitted'}, {'id': 'cancelled', 'status': 'failed'}])
    for identifier in ('awaited-undo', 'awaited-redo', 'awaited-undo-again'):
        trace.extend([{'id': identifier, 'status': 'admitted'}, {'id': identifier, 'status': 'committed'}])
    trace.append({'id': 'invalidated-redo', 'status': 'rejectedBusy'})
    def intent(identifier, action, status, origin='userInterface', busy=False):
        return {'id': identifier, 'action': action, 'status': status, 'origin': origin, 'busyAtRequest': busy}
    complete = {'sceneID': scene, 'priorRevision': identifiers[1], 'editedRevision': identifiers[2],
        'undoRevision': identifiers[3], 'redoRevision': identifiers[4],
        'emptyRejection': intent('empty', 'undo', 'rejectedHistory'), 'emptyCanUndo': False, 'emptyRequestID': None,
        'emptyRevisionBefore': identifiers[0], 'emptyRevisionAfter': identifiers[0],
        'busyReloadRejection': intent('busy-reload', 'undo', 'rejectedBusy', busy=True), 'busyReloadNotice': 'Undo was not applied. Try again.',
        'busyReloadRevisions': [identifiers[2], identifiers[2]], 'busyReloadRevisionCounts': [3, 3],
        'invalidatedRedoRejection': intent('invalidated-redo', 'redo', 'rejectedBusy', busy=True),
        'invalidatedRedoNotice': 'Redo is no longer available.', 'invalidatedRedoControlEnabled': False, 'invalidatedRedoCanRedo': False,
        'cancelledIntent': intent('cancelled', 'undo', 'failed'),
        'cancelRevisions': [identifiers[4], identifiers[4]], 'cancelRevisionCounts': [5, 5],
        'awaitedUndoIntent': intent('awaited-undo', 'undo', 'committed', origin='awaitedCall'),
        'awaitedRedoIntent': intent('awaited-redo', 'redo', 'committed', origin='awaitedCall'),
        'historyTrace': {'overflow': False, 'events': trace}}
    events = []
    for name, callback in zip(['spatial.undo', 'spatial.redo'], callbacks):
        events += [pointer(name), callback]
    events += [{'kind': 'verified-state', 'label': 'history admission regression complete', 'evidence': complete}]
    history = {'interactions': events, 'screenshots': ['retry.png', 'failure.png', 'restored.png'], 'canonicalProject': {
        'project': 'spatial-history-project.ngv', 'manifest': 'spatial-history-project-files.json',
        'sha256': hashlib.sha256(files['spatial-history-project-files.json']).hexdigest()}}
    files['restored.png'] = screenshot()
    files['result.json'] = json.dumps({'schema': 'nexgenvideo/scene-history-runtime/1', 'scope': 'scene-history',
        'sourceSHA': 'a' * 40, 'operationShutdown': True, 'appDelegateShutdown': True, 'historyAdmission': history}).encode()
    files['process-result.json'] = json.dumps({'pid': 900, 'sourceSHA': 'a' * 40, 'mode': 'runtime', 'returncode': 0}).encode()
    files['runtime.log'] = b'SELFTEST_BPY_HISTORY_OK\n'
    return files


class SceneHistoryEvidenceTests(unittest.TestCase):
    def test_full_history_success_cannot_be_claimed_from_marker_or_foreign_exit(self):
        files = {'result.json': json.dumps({'scope': 'scene-history', 'sourceSHA': 'a' * 40}).encode(),
            'process-result.json': json.dumps({'pid': 900, 'sourceSHA': 'a' * 40, 'mode': 'runtime', 'returncode': 0}).encode(),
            'runtime.log': b'SELFTEST_BPY_HISTORY_OK\n'}
        with self.assertRaises(ValueError):
            scene_history.scoped_success(files, 'a' * 40, 900)
        with self.assertRaises(ValueError):
            scene_history.scoped_success(files, 'a' * 40, 901)

    def test_complete_scene_history_requires_actual_pointers_lifecycle_and_exact_restored_bytes(self):
        files = successful_files()
        self.assertTrue(scene_history.scoped_success(files, 'a' * 40, 900)['appScopePassed'])
        changed = dict(files); result = json.loads(changed['result.json'])
        result['historyAdmission']['interactions'][0]['nativeInput']['buttonReleased'] = False
        changed['result.json'] = json.dumps(result).encode()
        with self.assertRaises(ValueError):
            scene_history.scoped_success(changed, 'a' * 40, 900)
        changed = dict(files); result = json.loads(changed['result.json'])
        result['historyAdmission']['interactions'][-1]['evidence']['historyTrace']['events'].pop()
        changed['result.json'] = json.dumps(result).encode()
        with self.assertRaises(ValueError):
            scene_history.scoped_success(changed, 'a' * 40, 900)
        for name, value in [('spatial-history-project.ngv/.ngv-dirty', b'changed'), ('failure.png', screenshot()[:-8])]:
            changed = dict(files); changed[name] = value
            with self.subTest(file=name), self.assertRaises(ValueError):
                scene_history.scoped_success(changed, 'a' * 40, 900)
        changed = dict(files)
        scene = next(name for name in changed if name.endswith('000000000003/scene.blend'))
        changed[scene] = b'wrong-restoration'
        refresh_project(changed)
        with self.assertRaises(ValueError):
            scene_history.scoped_success(changed, 'a' * 40, 900)

    def test_history_negatives_and_awaited_completion_require_their_observed_intents(self):
        def nested(key, field, value):
            return lambda record: record[key].__setitem__(field, value)
        def put(key, value):
            return lambda record: record.__setitem__(key, value)
        changes = [nested('emptyRejection', 'status', 'committed'), put('emptyCanUndo', True), put('emptyRequestID', 'request'),
            put('emptyRevisionAfter', 'other'), nested('busyReloadRejection', 'busyAtRequest', False), put('busyReloadNotice', None),
            put('busyReloadRevisions', ['one', 'two']), put('busyReloadRevisionCounts', [3, 4]),
            nested('invalidatedRedoRejection', 'action', 'undo'), put('invalidatedRedoNotice', 'Undo was not applied. Try again.'),
            put('invalidatedRedoControlEnabled', True), put('invalidatedRedoCanRedo', True),
            nested('cancelledIntent', 'status', 'committed'), put('cancelRevisions', ['one', 'two']), put('cancelRevisionCounts', [5, 6]),
            nested('awaitedUndoIntent', 'origin', 'userInterface'), nested('awaitedRedoIntent', 'status', 'admitted'),
            nested('cancelledIntent', 'id', 'not-in-trace'), put('awaitedRedoIntent', None)]
        for index, change in enumerate(changes):
            with self.subTest(index=index):
                files = successful_files(); result = json.loads(files['result.json'])
                change(result['historyAdmission']['interactions'][-1]['evidence'])
                files['result.json'] = json.dumps(result).encode()
                with self.assertRaises(ValueError):
                    scene_history.scoped_success(files, 'a' * 40, 900)

    def test_history_up_hidden_by_control_tracking_is_proven_only_by_a_later_admission(self):
        def outcome(change):
            files = successful_files()
            result = json.loads(files['result.json'])
            events = result['historyAdmission']['interactions']
            undo = events[0]
            hidden = pointer('spatial.undo', up_observed=False)
            undo.clear(); undo.update(hidden)
            change(events)
            files['result.json'] = json.dumps(result).encode()
            return scene_history.scoped_success(files, 'a' * 40, 900)
        self.assertTrue(outcome(lambda events: None)['appScopePassed'])
        def admitted_before_up(events):
            events[1]['evidence']['admitted']['observedUptime'] = 1.28
        def missing_up(events):
            native = events[0]['nativeInput']
            native['posted'] = native['posted'][:2]; native['ownedUpPosted'] = False
        def unobserved_down(events):
            events[0]['nativeInput']['received'] = events[0]['nativeInput']['received'][:1]
        def cleanup_release(events):
            events[0]['nativeInput']['cleanupUpPosted'] = True
        def admission_before_click(events):
            events[0], events[1] = events[1], events[0]
        for change in (admitted_before_up, missing_up, unobserved_down, cleanup_release, admission_before_click):
            with self.subTest(change=change.__name__), self.assertRaises(ValueError):
                outcome(change)

    def test_screenshots_require_full_crc_and_complete_pixel_payload(self):
        raw = screenshot()
        self.assertEqual(scene_history.png_size(raw), [320, 240])
        for value in [raw[:8], raw[:-1], raw[:-13] + b'changed-data!', raw + b'extra']:
            with self.subTest(length=len(value)), self.assertRaises(ValueError):
                scene_history.png_size(value)


if __name__ == '__main__':
    unittest.main()
