"""Synthetic parser fixtures; these tests never stand in for native session acceptance."""
import copy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest

import yaml

from embedded_production_tools_evidence import REQUIRED, schema_values, validate
from test_agent_structured_results_evidence import png
from workspace_native_ci import selection


def fixture(root):
    def put(name, value):
        (root / name).write_text(json.dumps(value))
    bound = {'type': 'object', 'properties': {'items': {'type': 'integer', 'maximum': 9223372036854775807}}}
    tools = [{'name': name, 'inputSchema': copy.deepcopy(bound)} for name in sorted(REQUIRED)]
    preparation = {'draft': {'sha256': 'd' * 64}, 'graph': {'sha256': 'e' * 64}}
    shots = [{'id': 'red', 'source_mode': 'imported'}, {'id': 'blue', 'source_mode': 'imported'}]
    proposal = {'expectedDraftFingerprint': 'd' * 64, 'expectedAssetGraphFingerprint': 'e' * 64,
                'shots': [{'execution': shot} for shot in shots]}
    plan = {'executionPlan': {'shots': shots}}
    put('shotlist.json', plan)
    (root / 'shotlist.yaml').write_text(yaml.safe_dump(plan))
    sha = hashlib.sha256((root / 'shotlist.yaml').read_bytes()).hexdigest()
    put('asset-preparation.json', preparation)
    put('review-manifest.json', {'id': 'manifest', 'pages': [{'id': 'page'}], 'snapshot': {'projection': plan,
        'shots': [{'shotID': shot['id'], 'review': {'evidence': [{'path': 'shotlist/v1.v5.yaml', 'sha256': sha}]}} for shot in shots]}})
    sessions, exchanges, lines = [], [], []
    for number, (name, args) in enumerate([('prepare_production_assets', {'assets': []}),
                                         ('write_shotlist', {'proposal': proposal}), ('get_render_review_inputs', {})]):
        runtime = 'runtime-' + str(number)
        sessions.append({'sessionID': 'chat', 'runtimeID': runtime, 'tools': copy.deepcopy(tools),
            'mcpConfig': {'mcpServers': {'nexgen': {'headers': {'X-NexGen-Agent-Session': 'chat', 'X-NexGen-Agent-Runtime': runtime}}}}})
        def exchange(method, params, result=None, status=200, runtime=runtime):
            request = {'jsonrpc': '2.0', 'id': len(exchanges) + 1, 'method': method, 'params': params}
            response = {'id': request['id'], **({'result': result or {}} if status == 200 else {'error': {'code': -32600}})}
            exchanges.append({'request': request, 'response': response, 'status': status, 'sessionID': 'chat', 'runtimeID': runtime})
        exchange('initialize', {})
        exchange('tools/list', {}, {'tools': copy.deepcopy(tools)})
        params = {'name': name, 'arguments': args, '_meta': {'claudecode/toolUseId': 'use-' + str(number)}}
        if number == 2:
            exchange('tools/call', params, status=409, runtime='stale')
        result = {'content': [{'type': 'text', 'text': 'Actual response parser stand-in'}]}
        exchange('tools/call', params, result)
        lines.append(json.dumps({'type': 'assistant', 'message': {'model': 'fixture-review-model', 'content': [
            {'type': 'tool_use', 'id': params['_meta']['claudecode/toolUseId'], 'name': 'mcp__nexgen__' + name, 'input': args}]}}))
        lines.append(json.dumps({'type': 'user', 'message': {'content': [{'type': 'tool_result',
            'tool_use_id': params['_meta']['claudecode/toolUseId'], 'is_error': False, 'content': result['content']}]}}))
    put('sessions.json', sessions); put('mcp-exchanges.json', exchanges); put('model-lines.json', lines)
    for index, name in enumerate(('references-prepared', 'references-approved', 'shotlist-written', 'review-proposed')):
        gates = {phase: {'approved': False} for phase in ('bible', 'shotlist', 'sanity', 'frames', 'render_review')}
        gates['bible']['approved'] = index > 0
        for phase in ('shotlist', 'sanity', 'frames'):
            gates[phase]['approved'] = index == 3
        put(name + '.json', {'nextPhase': ['bible', 'shotlist', 'shotlist', 'render_review'][index],
                            'shotlistExists': index > 1, 'gates': {'gates': gates}})
    images = ['references.png', 'shotlist.png', 'review.png']
    for image in images:
        (root / image).write_bytes(png())
    result = {'scale': 1.5, 'viewport': [960, 640], 'backend': 'claudeCode', 'liveAgent': False, 'cliProcess': False,
        'turns': 3, 'reviewState': 'awaitingApproval', 'manifestID': 'manifest', 'pageCount': 1, 'native': {'screenshots': images}}
    put('embedded-tools-result.json', result)
    return result


class EmbeddedProductionToolsEvidenceTests(unittest.TestCase):
    def test_numeric_schema_values_cannot_be_null_lost_strings_or_booleans(self):
        source = {'maximum': 9223372036854775807, 'properties': {'nested': {'minimum': -9223372036854775808}}}
        schema_values(source, copy.deepcopy(source))
        for value in (None, True, '9223372036854775807', 9223372036854775806):
            broken = copy.deepcopy(source); broken['maximum'] = value
            with self.subTest(value=value), self.assertRaises(ValueError):
                schema_values(source, broken)
        with self.assertRaises(ValueError):
            schema_values(source, {})

    def test_retained_actual_session_and_artifacts_are_joined(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            expected = fixture(root)
            self.assertEqual(validate(root), expected)

    def test_schema_inventory_identity_result_sequence_and_exact_bytes_are_required(self):
        for defect in ('null', 'missing', 'foreign-session', 'stale-accepted', 'changed-model-input',
                       'replacement-result', 'unapproved-references', 'early-shotlist', 'foreign-plan', 'changed-bytes'):
            with self.subTest(defect=defect), tempfile.TemporaryDirectory() as directory:
                root = Path(directory); fixture(root)
                path = root / 'mcp-exchanges.json'
                value = json.loads(path.read_text())
                if defect == 'null': value[1]['response']['result']['tools'][0]['inputSchema']['properties']['items']['maximum'] = None
                elif defect == 'missing': value[1]['response']['result']['tools'].pop()
                elif defect == 'foreign-session': value[5]['sessionID'] = 'another-chat'
                elif defect == 'stale-accepted': value[8]['status'] = 200
                elif defect == 'changed-model-input':
                    path = root / 'model-lines.json'; value = json.loads(path.read_text())
                    line = json.loads(value[4]); line['message']['content'][0]['input'] = {'extra': True}; value[4] = json.dumps(line)
                elif defect == 'replacement-result': value[9]['response']['result']['content'] = []
                elif defect in ('unapproved-references', 'early-shotlist'):
                    path = root / 'references-approved.json'; value = json.loads(path.read_text())
                    if defect == 'early-shotlist': value['shotlistExists'] = True
                    else: value['gates']['gates']['bible']['approved'] = False
                elif defect == 'foreign-plan':
                    path = root / 'review-manifest.json'; value = json.loads(path.read_text()); value['snapshot']['projection'] = {}
                elif defect == 'changed-bytes':
                    (root / 'shotlist.yaml').write_text('executionPlan: {}\n')
                path.write_text(json.dumps(value))
                with self.assertRaises(ValueError): validate(root)

    def test_render_review_writer_is_refused_even_in_both_inventories(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory); fixture(root)
            writer = {'name': 'write_render_review', 'inputSchema': {'type': 'object'}}
            sessions = json.loads((root / 'sessions.json').read_text())
            exchanges = json.loads((root / 'mcp-exchanges.json').read_text())
            sessions[0]['tools'].append(writer); exchanges[1]['response']['result']['tools'].append(writer)
            (root / 'sessions.json').write_text(json.dumps(sessions))
            (root / 'mcp-exchanges.json').write_text(json.dumps(exchanges))
            with self.assertRaisesRegex(ValueError, 'inventory differs'): validate(root)

    def test_one_case_at_150_percent_is_in_the_combined_plan(self):
        plan = selection('all')['matrix']['include']
        expected = [{'id': 'embeddedtools-150', 'case': 'embeddedtools', 'scale': 1.5}]
        self.assertEqual([row for row in plan if row['case'] == 'embeddedtools'], expected)
        self.assertEqual(selection('embeddedtools')['matrix']['include'], expected)
        with self.assertRaises(ValueError): selection('embeddedtools', scale='1')
