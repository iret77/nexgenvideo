"""Validate retained native embedded-session evidence, independently of the phase manifest."""
import hashlib
import json
import math
from pathlib import Path

import yaml

from review_child_owner_evidence import require, read, local


REQUIRED = {'write_shotlist', 'prepare_production_assets', 'get_render_review_inputs',
            'write_script', 'write_shot_planning_draft', 'write_storyboard_bundle'}
# The host proposes the Render Review; the agent has no writer for it.
ABSENT = 'write_render_review'
BOUNDS = {'minimum', 'maximum', 'minItems', 'maxItems', 'minLength', 'maxLength'}


def schema_values(source, published):
    """A schema value cannot disappear, change type, or turn a numeric bound into null."""
    if isinstance(source, dict):
        require(isinstance(published, dict) and source.keys() == published.keys(), 'published schema keys differ')
        for key, value in source.items():
            if key in BOUNDS:
                require(type(published[key]) in (int, float) and math.isfinite(published[key]), 'non-numeric published bound')
            schema_values(value, published[key])
    elif isinstance(source, list):
        require(isinstance(published, list) and len(source) == len(published), 'published schema array differs')
        for left, right in zip(source, published):
            schema_values(left, right)
    else:
        require((type(source) is type(published) or (type(source) in (int, float) and type(published) in (int, float)))
                and source == published, 'published schema value changed')


def validate(directory, expected_scale=1.5):
    root = Path(directory)
    result = read(root / 'embedded-tools-result.json')
    require(type(expected_scale) in (int, float) and expected_scale == 1.5
            and type(result.get('scale')) in (int, float) and result['scale'] == expected_scale
            and result.get('viewport') == [960, 640] and result.get('backend') == 'claudeCode'
            and result.get('liveAgent') is False and result.get('cliProcess') is False
            and result.get('turns') == 3 and result.get('reviewState') == 'awaitingApproval', 'native scope or completion differs')
    sessions, exchanges, lines = [read(root / name) for name in ('sessions.json', 'mcp-exchanges.json', 'model-lines.json')]
    require(len(sessions) == 3 and len(exchanges) == 10 and len(lines) == 6, 'embedded session exchange coverage differs')
    require(len({session['sessionID'] for session in sessions}) == 1
            and len({session['runtimeID'] for session in sessions}) == 3, 'chat identity or phase runtime rotation differs')
    expected_tools = ['prepare_production_assets', 'write_shotlist', 'get_render_review_inputs']
    successful = []
    offset = 0
    for number, (session, tool) in enumerate(zip(sessions, expected_tools)):
        definitions = {item['name']: item['inputSchema'] for item in session['tools']}
        require(REQUIRED <= definitions.keys() and ABSENT not in definitions, 'host session inventory differs')
        config = session['mcpConfig']['mcpServers']['nexgen']
        require(config['headers'] == {'X-NexGen-Agent-Session': session['sessionID'], 'X-NexGen-Agent-Runtime': session['runtimeID']},
                'actual launch configuration lost embedded identity')
        initialize, inventory = exchanges[offset:offset + 2]
        require(initialize['request']['method'] == 'initialize' and inventory['request']['method'] == 'tools/list', 'actual MCP discovery absent')
        for exchange in (initialize, inventory):
            require(exchange['status'] == 200 and 'error' not in exchange['response']
                    and exchange['sessionID'] == session['sessionID'] and exchange['runtimeID'] == session['runtimeID'], 'MCP discovery identity differs')
        published = {item['name']: item['inputSchema'] for item in inventory['response']['result']['tools']}
        require(published.keys() == definitions.keys() and REQUIRED <= published.keys() and ABSENT not in published, 'published session inventory differs')
        for name, schema in definitions.items():
            schema_values(schema, published[name])
        offset += 2
        if tool == 'get_render_review_inputs':
            stale = exchanges[offset]
            require(stale['status'] == 409 and stale['response'].get('error')
                    and stale['runtimeID'] != session['runtimeID'] and stale['sessionID'] == session['sessionID']
                    and stale['request']['params']['name'] == tool, 'changed-runtime identity was not refused')
            offset += 1
        call = exchanges[offset]
        offset += 1
        request, response = call['request'], call['response']
        require(call['status'] == 200 and call['sessionID'] == session['sessionID'] and call['runtimeID'] == session['runtimeID']
                and request['method'] == 'tools/call' and request['params']['name'] == tool
                and response.get('id') == request['id'] and 'error' not in response
                and response['result'].get('isError', False) is False, 'actual MCP tool call failed or belongs to another runtime')
        model, returned = [json.loads(line) for line in lines[number * 2:number * 2 + 2]]
        require(model['type'] == 'assistant' and model['message']['model'] == 'fixture-review-model', 'controlled model boundary differs')
        use = model['message']['content'][0]
        require(use['type'] == 'tool_use' and use['id'] == request['params']['_meta']['claudecode/toolUseId']
                and use['name'] == 'mcp__nexgen__' + tool and use['input'] == request['params']['arguments'], 'model tool identity or input differs')
        returned_tool = returned['message']['content'][0]
        require(returned['type'] == 'user' and returned_tool['tool_use_id'] == use['id'] and returned_tool['is_error'] is False
                and returned_tool['content'] == response['result']['content'], 'actual tool result was replaced in the decoded response')
        successful.append(call)
    preparation = read(root / 'asset-preparation.json')
    proposal = successful[1]['request']['params']['arguments']['proposal']
    require(proposal['expectedDraftFingerprint'] == preparation['draft']['sha256']
            and proposal['expectedAssetGraphFingerprint'] == preparation['graph']['sha256'], 'Shot List did not use the prepared References')
    plan = read(root / 'shotlist.json')
    require(yaml.safe_load((root / 'shotlist.yaml').read_text()) == plan, 'retained canonical Shot List bytes differ')
    shots = plan['executionPlan']['shots']
    require(len(shots) == 2 and len({shot['id'] for shot in shots}) == 2
            and all(shot['source_mode'] == 'imported' for shot in shots)
            and [shot['execution']['id'] for shot in proposal['shots']] == [shot['id'] for shot in shots], 'actual Shot List differs from the submitted plan')
    manifest = read(root / 'review-manifest.json')
    require(manifest['id'] == result['manifestID'] and manifest['snapshot']['projection'] == plan
            and {shot['shotID'] for shot in manifest['snapshot']['shots']} == {shot['id'] for shot in shots}
            and len(manifest['pages']) == result['pageCount'] > 0, 'review proposal does not cover the current actual Shot List')
    sha = hashlib.sha256((root / 'shotlist.yaml').read_bytes()).hexdigest()
    require(all(any(ref['path'].startswith('shotlist/') and ref['sha256'] == sha
                    for ref in shot['review']['evidence']) for shot in manifest['snapshot']['shots']),
            'review lost the exact canonical Shot List hash')
    states = [read(root / (name + '.json')) for name in ('references-prepared', 'references-approved', 'shotlist-written', 'review-proposed')]
    require([state['nextPhase'] for state in states] == ['bible', 'shotlist', 'shotlist', 'render_review']
            and [state['shotlistExists'] for state in states] == [False, False, True, True], 'independent References to Shot List order differs')
    require(states[0]['gates']['gates']['bible']['approved'] is False
            and all(state['gates']['gates']['bible']['approved'] is True for state in states[1:])
            and states[2]['gates']['gates']['shotlist']['approved'] is False
            and all(states[3]['gates']['gates'][phase]['approved'] is True for phase in ('shotlist', 'sanity', 'frames'))
            and states[3]['gates']['gates']['render_review']['approved'] is False, 'host gate sequence or unapproved review differs')
    native = result['native']
    require(len(native['screenshots']) == 3 and all(local(root, image).is_file() for image in native['screenshots']), 'native review and planning captures absent')
    return result
