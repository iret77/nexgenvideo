import ast
import copy
import os
import hashlib
import plistlib
import sys
import tarfile
import json
import re
import subprocess
import tempfile
import unittest
from pathlib import Path

import yaml


ROOT = Path(__file__).resolve().parents[1]
APP_VERSION = plistlib.loads((ROOT / "Sources/NexGenVideo/Resources/Info.plist").read_bytes())["CFBundleShortVersionString"]
WORKFLOW = ROOT / ".github/workflows/release.yml"
BUNDLE = ROOT / "scripts/bundle.sh"
ASSEMBLE_PACK = ROOT / "scripts/assemble_ngvpack.sh"


def reusable_permission_violations(workflows):
    ranks = {"none": 0, "read": 1, "write": 2}
    failures = []
    for caller_name, caller in workflows.items():
        for job_name, job in caller.get("jobs", {}).items():
            target = job.get("uses", "")
            prefix = "./.github/workflows/"
            if not target.startswith(prefix):
                continue
            callee_name = target.removeprefix(prefix)
            callee = workflows[callee_name]
            granted = job.get("permissions", caller.get("permissions", {}))
            requested = [callee.get("permissions", {})]
            requested += [child["permissions"] for child in callee.get("jobs", {}).values() if "permissions" in child]
            scopes = set().union(*(value.keys() for value in requested))
            for scope in sorted(scopes):
                needed = max(ranks[value.get(scope, "none")] for value in requested)
                if ranks[granted.get(scope, "none")] < needed:
                    failures.append((caller_name, job_name, callee_name, scope))
    return failures


def named_release_steps(text, jobs=("release-build", "release")):
    result = []
    for name in jobs:
        header = "\n  " + name + ":\n"
        release = text[text.index(header) + len(header) :]
        release = re.split(r"(?m)^  [A-Za-z0-9_-]+:\n", release, maxsplit=1)[0]
        steps = release[release.index("    steps:\n") + len("    steps:\n") :]
        for chunk in re.split(r"(?m)^      - ", steps)[1:]:
            match = re.match(r"name: ([^\n]+)", chunk)
            if match:
                result.append((match.group(1), chunk))
    return result


def single_line_run(step):
    match = re.search(r"(?m)^        run: ([^|][^\n]*)$", step)
    if not match:
        raise AssertionError("expected one active single-line run command")
    return match.group(1)


def matching_shell_lines(step, prefix):
    return [line.strip() for line in step.splitlines() if line.strip().startswith(prefix)]


def condition_enabled(condition, artifact_only, dry_run, resumed=False, *, needs_results=None, ancestry_success=True, compiled_targets="", component_continuation=False, cohort_pack_reuse=False, defer_private_audio=False, internal_image_only=False, two_submissions=False,
                      tests_only=False, test_run="", proof=""):
    expression = str(condition or "true").removeprefix("${{").removesuffix("}}").strip()
    legacy = bool(compiled_targets or component_continuation or cohort_pack_reuse)
    if not ancestry_success and not re.search(r"\b(?:always|cancelled|success|failure)\(\)", expression):
        return False
    values = {
        "inputs.artifact_only": artifact_only,
        "inputs.defer_private_audio": defer_private_audio,
        "inputs.internal_image_only": internal_image_only,
        "inputs.internal_tests_only": tests_only,
        "inputs.internal_release_tests_run_id": test_run,
        "needs.release-gate.outputs.test-proof": proof,
        "inputs.compiled_app_targets_json": compiled_targets,
        "inputs.compiler_checkpoint_run_id": "",
        "needs.bpy-source.result": "success",
        "env.NGV_COMPILED_APP_RELEASE": "true" if compiled_targets or cohort_pack_reuse else "",
        "env.NGV_COMPONENT_NOTARY_CONTINUATION": "true" if component_continuation else "",
        "env.NGV_COHORT_PACK_CHECKS_REUSED": "true" if cohort_pack_reuse else "",
        "inputs.dry_run": dry_run,
        "env.REL_DRY": str(dry_run).lower(),
        "needs.release-gate.outputs.publication-resumed": str(resumed).lower(),
        "steps.publication-state.outputs.resumed": str(resumed).lower(),
        "needs.release.result": "success",
        "needs.release-gate.result": "success",
        "needs.release-build.result": "success",
        "needs.diagnostic-acceptance.result": "success",
        "needs.bpy-runtime.result": "success",
        "needs.external-user-acceptance.result": "success",
        "inputs.signed_build_run_id": "",
        "inputs.completed_release_tests_run_id": "",
        "inputs.notary_progress_run_id": "",
        "inputs.retained_product_source_sha": "",
        "inputs.notarize_app_separately": two_submissions,
        "needs.release-gate.outputs.pipeline": "legacy" if legacy else "parallel",
        "needs.release-tests.result": "skipped" if legacy else "success",
        "needs.candidate-seal.result": "success",
        "env.NGV_PARALLEL_CANDIDATE": str(not legacy).lower(),
        "env.NGV_NOTARY_MODE": "app-and-dmg" if legacy or two_submissions else "dmg-only",
        "steps.restore-notary.outputs.dmg_present": "",
        "steps.signed-input.outcome": "skipped" if not legacy else "success",
        "steps.adopt-signed.outcome": "success" if not legacy else "skipped",
    }
    values.update({f"needs.{name}.result": result for name, result in (needs_results or {}).items()})
    expression = re.sub(r"\b(?:inputs|env|needs|steps)\.[\w.-]+",
                        lambda match: repr(values[match.group()]), expression)
    expression = expression.replace("!cancelled()", "true").replace("always()", "true").replace("&&", " and ").replace("||", " or ")
    tree = ast.parse(expression, mode="eval")
    allowed = (ast.Expression, ast.BoolOp, ast.And, ast.Or, ast.Compare, ast.Eq,
               ast.NotEq, ast.Constant, ast.Name, ast.Load)
    if any(not isinstance(node, allowed) for node in ast.walk(tree)):
        raise AssertionError(f"unsupported publication condition: {condition}")
    if any(isinstance(node, ast.Name) and node.id not in ("true", "false")
           for node in ast.walk(tree)):
        raise AssertionError(f"unknown publication condition: {condition}")
    return bool(eval(compile(tree, "<workflow condition>", "eval"),
                     {"__builtins__": {}, "true": True, "false": False}))


def active_publication_steps(workflow, artifact_only, dry_run, resumed=False):
    mutation = re.compile(
        r"\bgh\s+release\s+(?!(?:view|download|list)\b)\w+"
        r"|\bgh\s+(?:pr|repo|workflow|run)\s+(?:create|edit|merge|delete|run|rerun)\b"
        r"|\bgh\s+api\b[\s\S]*?(?:--method|-X)\s+(?:POST|PUT|PATCH|DELETE)\b"
        r"|\bgit\s+(?:push|tag)\b"
        r"|\bscripts/(?:publish_release_metadata\.sh|update_appcast\.py|update_release_metadata\.py)\b"
    )
    active = []
    for job_name, job in workflow["jobs"].items():
        for step in job.get("steps", []):
            if not mutation.search(step.get("run", "")):
                continue
            if (condition_enabled(job.get("if"), artifact_only, dry_run, resumed)
                    and condition_enabled(step.get("if"), artifact_only, dry_run, resumed)):
                active.append((job_name, step.get("name", step["run"])))
    return active


class ReleaseWorkflowTests(unittest.TestCase):
    def test_internal_build_resolves_exact_locked_inputs_before_signing_credentials(self):
        # The lock must describe this manifest: same originHash (SHA-256 of Package.swift) and every remote
        # dependency pinned at the URL the manifest names, so a cold release resolve fetches what was reviewed.
        manifest = (ROOT / 'Package.swift').read_bytes()
        lock = json.loads((ROOT / 'Package.resolved').read_bytes())
        self.assertEqual(lock['originHash'], hashlib.sha256(manifest).hexdigest())
        def normalized(url):
            url = url.lower().rstrip('/')
            return url[:-4] if url.endswith('.git') else url
        manifest_urls = {normalized(url) for url in re.findall(r'\.package\(\s*url:\s*"([^"]+)"', manifest.decode())}
        pinned = {normalized(pin['location']) for pin in lock['pins'] if pin['kind'] == 'remoteSourceControl'}
        self.assertTrue(manifest_urls)
        self.assertLessEqual(manifest_urls, pinned)
        workflow = yaml.safe_load((ROOT / '.github/workflows/release.yml').read_text())
        checked = []
        for job_name, job in workflow['jobs'].items():
            steps = job.get('steps', [])
            names = [step.get('name') for step in steps]
            if 'Resolve the locked release dependencies' not in names:
                continue
            resolve = names.index('Resolve the locked release dependencies')
            self.assertIn('--force-resolved-versions', steps[resolve]['run'])
            self.assertIn('git diff --exit-code -- Package.swift Package.resolved', steps[resolve]['run'])
            if 'Import Developer ID cert into a temporary keychain' in names:
                self.assertLess(resolve, names.index('Import Developer ID cert into a temporary keychain'), job_name)
                checked.append(job_name)
        self.assertEqual(sorted(checked), ['release', 'release-build'])

    def test_boundary_slots_run_after_native_failure_only_with_verified_inputs(self):
        workflow = yaml.load((ROOT / '.github/workflows/bpy-runtime-acceptance.yml').read_text(), Loader=yaml.BaseLoader)
        steps = workflow['jobs']['runtime']['steps']
        prepare = next(step for step in steps if step.get('name') == 'Relocate the exact app and prepare denied resources')
        boundary = next(step for step in steps if step.get('name') == 'Prove both sandbox boundary slots using an explicitly derived fixture')
        self.assertNotIn('continue-on-error', prepare)
        self.assertNotIn('continue-on-error', boundary)
        self.assertIn('scripts/bpy_boundary_acceptance.py', boundary['run'])
        for key in ('HOME', 'CFFIXED_USER_HOME'):
            self.assertEqual(boundary['env'][key], '${{ runner.temp }}/nexgenvideo-test-home')
        condition = boundary.get('if', '${{ success() }}').removeprefix('${{').removesuffix('}}').strip()
        for cancelled in (False, True):
            for prepared in ('success', 'failure', 'skipped'):
                for packaging in ('', 'a' * 40):
                    for byte_proof in ('success', 'failure', 'skipped'):
                        for native in ('success', 'failure', 'skipped'):
                            with self.subTest(cancelled=cancelled, prepared=prepared, packaging=packaging,
                                              byte_proof=byte_proof, native=native):
                                expression = condition
                                values = {f"steps.{prepare['id']}.outcome": prepared,
                                    'steps.app_bytes_before.outcome': byte_proof,
                                    'steps.native.outcome': native,
                                    'inputs.packaging_producer_source_sha': packaging}
                                for token, value in values.items():
                                    expression = expression.replace(token, repr(value))
                                has_status = re.search(r'\b(?:success|failure|cancelled|always)\(\)', condition)
                                expression = expression.replace('!cancelled()', repr(not cancelled))
                                expression = expression.replace('cancelled()', repr(cancelled))
                                expression = expression.replace('success()', repr(native == 'success'))
                                expression = expression.replace('failure()', repr(native == 'failure'))
                                expression = expression.replace('always()', 'True').replace('&&', ' and ').replace('||', ' or ')
                                tree = ast.parse(expression, mode='eval')
                                self.assertTrue(all(isinstance(node, (ast.Expression, ast.BoolOp, ast.And,
                                    ast.Or, ast.Compare, ast.Eq, ast.NotEq, ast.Constant, ast.Load)) for node in ast.walk(tree)))
                                actual = (has_status is not None or native == 'success') and bool(eval(
                                    compile(tree, '<boundary condition>', 'eval'), {'__builtins__': {}}))
                                expected = not cancelled and prepared == 'success' and (not packaging or byte_proof == 'success')
                                self.assertEqual(actual, expected)

    def test_compiled_source_handoff_routes_only_the_authenticated_singleton_and_binds_both_receivers(self):
        action = (ROOT / '.github/actions/prepare-bpy-source/action.yml').read_text()
        self.assertIn('if [ "${NGV_CURRENT_COMPILED_SOURCE_REUSE:-}" = true ]; then', action)
        self.assertNotIn('if [ "${NGV_COMPILED_APP_RELEASE:-}" = true ]', action)
        tree = ast.parse((ROOT / 'scripts/release_checkpoint.py').read_text())
        restore = next(node for node in tree.body if isinstance(node, ast.FunctionDef) and node.name == 'restore')
        guards = [node for node in ast.walk(restore) if isinstance(node, ast.If)
            and any(isinstance(call, ast.Call) and isinstance(call.func, ast.Name) and call.func.id == 'compiled_signed_product'
                for call in ast.walk(node.test))
            and 'NGV_CURRENT_COMPILED_SOURCE_REUSE=true' in ast.get_source_segment(
                (ROOT / 'scripts/release_checkpoint.py').read_text(), node)]
        self.assertEqual(len(guards), 1)
        self.assertIn('NGV_CURRENT_COMPILED_SOURCE_REUSE=true', ast.get_source_segment(
            (ROOT / 'scripts/release_checkpoint.py').read_text(), guards[0]))
        workflow = yaml.load((ROOT / '.github/workflows/bpy-runtime-acceptance.yml').read_text(), Loader=yaml.BaseLoader)
        steps = {step.get('name'): step for step in workflow['jobs']['runtime']['steps']}
        for name, call in [('Prepare qualified source for the original CI app', 'consume_packaging_source'),
                ('Relocate the exact app and prepare denied resources', 'verify_received_source')]:
            step = steps[name]
            self.assertEqual(step['env']['ORIGINAL_RUN'], '${{ inputs.runtime_run_id || github.run_id }}')
            self.assertIn(call + '(', step['run'])
            self.assertIn("binding.get('selectors') != selected", step['run'])
            self.assertIn("binding.get('producerRunID') != int(os.environ['ORIGINAL_RUN'])", step['run'])

    def test_pack_copy_branches_reuse_only_the_closed_candidate_and_never_fallback_after_failure(self):
        workflow = yaml.safe_load(WORKFLOW.read_text())
        steps = {step.get('name'): step for step in workflow['jobs']['release']['steps']}
        scripts = [steps['Load-test — the SIGNED app actually loads the SIGNED pack from an EXTERNAL dir']['run'],
            steps['Verify the exact DMG users install']['run'], BUNDLE.read_text().split('build_dmg() {', 1)[1].split('notarize_dmg() {', 1)[0]]
        pattern = r'if \[ "\$\{NGV_COMPILED_APP_RELEASE:-\}" = true \]; then\n.*?\n\s*fi'
        for script in scripts:
            blocks = re.findall(pattern, script, re.S)
            self.assertEqual(len(blocks), 1)
            for selected in ('', 'true'):
                for failure in (0, 9):
                    with self.subTest(selected=selected, failure=failure, block=blocks[0]), tempfile.TemporaryDirectory() as temporary:
                        calls = Path(temporary) / 'calls'
                        functions = '''python3() { printf 'bridge:%s\\n' "$#" >> "$CALLS"; return "$BRIDGE_RC"; }
codesign() { printf 'codesign\\n' >> "$CALLS"; return "$NATIVE_RC"; }
xcrun() { printf 'stapler\\n' >> "$CALLS"; return "$NATIVE_RC"; }
'''
                        env = os.environ | {'NGV_COMPILED_APP_RELEASE': selected, 'CALLS': str(calls),
                            'BRIDGE_RC': str(failure), 'NATIVE_RC': str(failure), 'ROOT': '/qualified repo',
                            'PACK_BUNDLE': '/qualified copy/musicvideo.ngvpack', 'DMG_PACK': '/qualified copy/musicvideo.ngvpack',
                            'PACK_ZIP': '/qualified copy/musicvideo.ngvpack.zip'}
                        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', functions + blocks[0]],
                            stdin=subprocess.DEVNULL, capture_output=True, env=env, timeout=10)
                        rows = calls.read_text().splitlines()
                        self.assertEqual(result.returncode, failure, result.stderr.decode())
                        if selected:
                            self.assertEqual(rows, ['bridge:10' if '--dmg' in blocks[0] else 'bridge:8'])
                        elif failure:
                            self.assertEqual(len(rows), 1)
                            self.assertIn(rows[0], ('codesign', 'stapler'))
                        else:
                            self.assertTrue(all(row in ('codesign', 'stapler') for row in rows))

    def test_local_reusable_workflow_permissions_are_granted_by_every_caller(self):
        workflows = {path.name: yaml.safe_load(path.read_text()) for path in (ROOT / ".github/workflows").glob("*.yml")}
        self.assertEqual(reusable_permission_violations(workflows), [])
        changed = copy.deepcopy(workflows)
        changed["release.yml"]["jobs"]["external-user-acceptance"]["permissions"].pop("pull-requests")
        self.assertIn(("release.yml", "external-user-acceptance", "external-gui-acceptance.yml", "pull-requests"),
                      reusable_permission_violations(changed))

    def test_reusable_permission_comparison_obeys_job_override_inheritance_and_scope_strength(self):
        callee = {"permissions": {"contents": "read", "pull-requests": "read"}, "jobs": {"run": {}}}
        caller = {"permissions": {"contents": "write", "pull-requests": "write"},
                  "jobs": {"call": {"uses": "./.github/workflows/callee.yml"}}}
        fixture = {"caller.yml": caller, "callee.yml": callee}
        self.assertEqual(reusable_permission_violations(fixture), [])
        caller["jobs"]["call"]["permissions"] = {"contents": "read"}
        self.assertEqual(reusable_permission_violations(fixture),
                         [("caller.yml", "call", "callee.yml", "pull-requests")])
        caller["jobs"]["call"]["permissions"]["pull-requests"] = "none"
        self.assertEqual(reusable_permission_violations(fixture),
                         [("caller.yml", "call", "callee.yml", "pull-requests")])
        caller["jobs"]["call"]["permissions"]["pull-requests"] = "read"
        self.assertEqual(reusable_permission_violations(fixture), [])
        callee["jobs"]["run"]["permissions"] = {"contents": "write"}
        self.assertEqual(reusable_permission_violations(fixture),
                         [("caller.yml", "call", "callee.yml", "contents")])
        caller["jobs"]["call"]["permissions"]["contents"] = "write"
        self.assertEqual(reusable_permission_violations(fixture), [])

    def workflow(self):
        return yaml.safe_load(WORKFLOW.read_text())

    def test_every_release_mode_binds_private_analysis_to_its_actual_signed_runtime(self):
        job = self.workflow()['jobs']['musicvideo-analysis-acceptance']
        for index, mode in enumerate(('fresh', 'compiled', 'signed-resume', 'notary-resume', 'retained')):
            with self.subTest(mode=mode):
                actual = {'runtime_run_id': str(1000 + index), 'runtime_source_sha': str(index + 1) * 40,
                    'runtime_artifact_id': str(2000 + index), 'runtime_artifact_sha256': hashlib.sha256(mode.encode()).hexdigest()}
                values = {'github.run_id': actual['runtime_run_id'], 'github.sha': 'f' * 40,
                    'needs.release.outputs.product_source_sha': actual['runtime_source_sha'],
                    'needs.release.outputs.workspace_artifact_id': actual['runtime_artifact_id'],
                    'needs.release.outputs.workspace_artifact_sha256': actual['runtime_artifact_sha256'],
                    'inputs.retained_product_source_sha': actual['runtime_source_sha'] if mode == 'retained' else '',
                    'inputs.compiled_app_targets_json': '{}' if mode == 'compiled' else '',
                    'inputs.signed_build_run_id': '3000' if mode == 'signed-resume' else '',
                    'inputs.notary_progress_run_id': '4000' if mode == 'notary-resume' else ''}
                self.assertTrue(condition_enabled(job['if'], True, True,
                    compiled_targets=values['inputs.compiled_app_targets_json']))
                self.assertFalse(condition_enabled(job['if'], True, True, defer_private_audio=True,
                    compiled_targets=values['inputs.compiled_app_targets_json']))
                for field, expected in actual.items():
                    expression = job['with'][field].removeprefix('${{').removesuffix('}}').strip()
                    expression = re.sub(r"\b(?:inputs|github|needs)\.[\w.-]+", lambda m: repr(values[m.group()]), expression)
                    expression = expression.replace('&&', ' and ').replace('||', ' or ')
                    tree = ast.parse(expression, mode='eval')
                    allowed = (ast.Expression, ast.BoolOp, ast.And, ast.Or, ast.Compare, ast.Eq, ast.NotEq, ast.Constant)
                    self.assertTrue(all(isinstance(node, allowed) for node in ast.walk(tree)))
                    self.assertEqual(eval(compile(tree, '<runtime producer>', 'eval'), {'__builtins__': {}}), expected)
        workflow = self.workflow()
        self.assertIs(workflow[True]['workflow_dispatch']['inputs']['defer_private_audio']['default'], False)
        pending = workflow['jobs']['private-audio-pending']
        self.assertEqual(pending['runs-on'], 'ubuntu-24.04')
        self.assertTrue(condition_enabled(pending['if'], True, True, defer_private_audio=True))
        self.assertFalse(condition_enabled(pending['if'], True, True))
        self.assertFalse(condition_enabled(pending['if'], False, True, defer_private_audio=True))
        self.assertFalse(condition_enabled(pending['if'], True, False, defer_private_audio=True))
        writer = next(step['run'] for step in pending['steps'] if step.get('name', '').startswith('Bind the pending'))
        code = writer.split("<<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
        from unittest.mock import patch
        for ready in (True, False):
            with self.subTest(runtimeProduced=ready), tempfile.TemporaryDirectory() as directory:
                env = {'GITHUB_SHA': 'a' * 40, 'GITHUB_RUN_ID': '123', 'GITHUB_RUN_ATTEMPT': '1',
                    'RUNNER_TEMP': directory, 'RELEASE_RESULT': 'success' if ready else 'failure',
                    'SEAL_RESULT': 'success' if ready else 'skipped', 'VERIFIED_PR_RUN': '789',
                    'PRODUCT_SOURCE': 'b' * 40 if ready else '', 'RUNTIME_ARTIFACT': '456' if ready else '',
                    'RUNTIME_DIGEST': 'sha256:' + 'c' * 64 if ready else '', 'DMG_DIGEST': 'd' * 64 if ready else ''}
                with patch.dict(os.environ, env, clear=True):exec(compile(code, '<pending scope writer>', 'exec'), {})
                actual = json.loads((Path(directory) / 'private-audio-pending.json').read_bytes())
                self.assertIs(actual['scopeAccepted'], False)
                self.assertIs(actual['allFiveRuntimeScopesAccepted'], False)
                self.assertIs(actual['deliveryAccepted'], False)
                self.assertIs(actual['runtimeProduced'], ready)
                if ready:
                    self.assertEqual(actual['runtimeInputs']['runtime_run_id'], '123')
                    self.assertEqual(actual['runtimeInputs']['verified_pr_run_id'], '789')
                    self.assertEqual(actual['runtimeInputs']['runtime_source_sha'], 'b' * 40)
                    self.assertEqual(actual['runtimeInputs']['runtime_artifact_id'], '456')
                    self.assertEqual(actual['runtimeInputs']['runtime_artifact_sha256'], 'c' * 64)
                    self.assertEqual(actual['dmgSHA256'], 'd' * 64)
                else:self.assertIsNone(actual['runtimeInputs'])
        with tempfile.TemporaryDirectory() as directory:
            bad = {'GITHUB_SHA': 'a' * 40, 'GITHUB_RUN_ID': '123', 'GITHUB_RUN_ATTEMPT': '1',
                'RUNNER_TEMP': directory, 'RELEASE_RESULT': 'success', 'SEAL_RESULT': 'success', 'PRODUCT_SOURCE': 'b' * 40,
                'RUNTIME_ARTIFACT': '456', 'RUNTIME_DIGEST': 'mutable-tag', 'DMG_DIGEST': 'd' * 64}
            with patch.dict(os.environ, bad, clear=True), self.assertRaises(AssertionError):
                exec(compile(code, '<pending scope writer>', 'exec'), {})
            self.assertFalse((Path(directory) / 'private-audio-pending.json').exists())
        upload = next(i for i, step in enumerate(pending['steps']) if step.get('uses', '').startswith('actions/upload-artifact@'))
        self.assertIn('exit 1', pending['steps'][-1]['run'])
        self.assertGreater(len(pending['steps']) - 1, upload)
        self.assertFalse(pending.get('continue-on-error', False))

    def test_artifact_only_has_no_active_publication_including_resume(self):
        workflow = self.workflow()
        inputs = workflow[True]["workflow_dispatch"]["inputs"]
        self.assertEqual(inputs["artifact_only"]["type"], "boolean")
        self.assertIs(inputs["artifact_only"]["default"], False)
        for dry_run in (True, False):
            for resumed in (True, False):
                with self.subTest(dry_run=dry_run, resumed=resumed):
                    self.assertEqual(active_publication_steps(workflow, True, dry_run, resumed), [])
        self.assertEqual(active_publication_steps(workflow, False, True), [
            ("release", "Publish isolated preview plugin channel"),
        ])
        self.assertEqual(set(active_publication_steps(workflow, False, False)), {
            ("release-gate", "Inspect or resume release publication"),
            ("release", "Stage stable plugin publication transaction"),
            ("release", "Stage draft GitHub release"),
            ("publish", "Record completed native acceptance for publication recovery"),
            ("publish", "Publish protected release metadata"),
            ("publish", "Promote stable plugin catalog"),
        })

    def test_publication_discovery_catches_new_steps_and_lost_guards(self):
        workflow = self.workflow()
        workflow["jobs"]["release"]["steps"].append({"run": "gh release create unexpected"})
        self.assertTrue(active_publication_steps(workflow, True, True))
        for job_name, step_name, dry_run in (
            ("release", "Publish isolated preview plugin channel", True),
            ("release-gate", "Inspect or resume release publication", False),
        ):
            changed = copy.deepcopy(self.workflow())
            step = next(step for step in changed["jobs"][job_name]["steps"]
                        if step.get("name") == step_name)
            step.pop("if")
            self.assertIn((job_name, step_name), active_publication_steps(changed, True, dry_run))
        changed = copy.deepcopy(self.workflow())
        changed["jobs"]["publish"].pop("if")
        self.assertTrue(active_publication_steps(changed, True, True))

    def test_parallel_candidate_tests_beside_packaging_and_seals_both(self):
        workflow = self.workflow()
        jobs = workflow["jobs"]
        self.assertEqual(jobs["release-tests"]["needs"], "release-gate")
        self.assertEqual(jobs["release-tests"]["runs-on"], "macrunner")
        self.assertEqual(jobs["release"]["needs"], ["release-gate", "release-build"])
        self.assertTrue(condition_enabled(jobs["release"]["if"], True, True, needs_results={"release-build": "skipped"}))
        self.assertFalse(condition_enabled(jobs["release-build"]["if"], True, True))
        seal = jobs["candidate-seal"]
        self.assertEqual(seal["runs-on"], "ubuntu-24.04")
        self.assertEqual(seal["needs"], ["release-gate", "release-tests", "release"])
        self.assertTrue(condition_enabled(seal["if"], True, True))
        for failed in ("release-tests", "release", "release-gate"):
            for result in ("failure", "cancelled", "skipped"):
                with self.subTest(failed=failed, result=result):
                    self.assertFalse(condition_enabled(seal["if"], True, True, needs_results={failed: result}))
        self.assertTrue(condition_enabled(seal["if"], True, True, compiled_targets="{}"))
        pending = jobs["acceptance-pending"]
        self.assertEqual((pending["needs"], pending["runs-on"]), (["release", "candidate-seal"], "ubuntu-24.04"))
        self.assertFalse(condition_enabled(pending["if"], True, True, internal_image_only=True,
                                           needs_results={"candidate-seal": "skipped"}))
        self.assertIn("candidate-seal", jobs["publish"]["needs"])
        self.assertFalse(condition_enabled(jobs["publish"]["if"], False, False, needs_results={"candidate-seal": "failure"}))
        switch = workflow[True]["workflow_dispatch"]["inputs"]["notarize_app_separately"]
        self.assertEqual((switch["type"], switch["default"]), ("boolean", False))

    def test_image_expectations_and_locks_do_not_come_from_the_build(self):
        workflow = self.workflow()
        gate = {step.get("name"): step for step in workflow["jobs"]["release-gate"]["steps"]}
        derive = gate["Derive the expected build number from the source tree"]["run"]
        script = derive.split("<<'PY' >> \"$GITHUB_OUTPUT\"\n", 1)[1].rsplit("\nPY", 1)[0]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "Sources/NexGenVideo/Resources").mkdir(parents=True)
            (root / "Sources/NexGenVideo/Resources/Info.plist").write_bytes(plistlib.dumps({"CFBundleVersion": "141"}))
            result = subprocess.run([sys.executable, "-c", script], cwd=root, capture_output=True, text=True, check=True)
            self.assertEqual(result.stdout, "build=142\n")
        self.assertEqual(workflow["jobs"]["release-gate"]["outputs"]["expected-build"], "${{ steps.expected-build.outputs.build }}")
        steps = {step.get("name"): step for step in workflow["jobs"]["release"]["steps"]}
        image = steps["Check the installed image against fixed release expectations"]
        self.assertEqual(image["env"]["EXPECTED_BUILD"], "${{ needs.release-gate.outputs.expected-build }}")
        self.assertEqual(image["env"]["EXPECTED_VERSION"], "${{ inputs.version }}")
        for fragment in ('--build "$EXPECTED_BUILD"', '--version "$EXPECTED_VERSION"',
                         '--dmg-sha256 "$(jq -r .dmgSHA256 .build/notarization-proof.json)"'):
            self.assertIn(fragment, image["run"])
        self.assertNotIn("$BUILD_NUMBER", image["run"])
        lock = steps["Resolve the locked release dependencies"]
        self.assertTrue(condition_enabled(lock["if"], True, True, internal_image_only=True))
        self.assertFalse(condition_enabled(lock["if"], True, True, internal_image_only=True, compiled_targets="{}"))
        self.assertIn("--force-resolved-versions resolve", lock["run"])
        self.assertIn("git diff --exit-code -- Package.swift Package.resolved", lock["run"])
        names = list(steps)
        self.assertLess(names.index("Resolve the locked release dependencies"), names.index("Build and sign app"))

    def test_pipeline_and_notarization_mode_come_from_the_dispatch(self):
        workflow = self.workflow()
        gate = {step.get("name"): step for step in workflow["jobs"]["release-gate"]["steps"]}["Select the candidate pipeline"]
        mode = {step.get("name"): step for step in workflow["jobs"]["release"]["steps"]}["Select the notarization mode"]
        names = list(gate["env"])
        for selected, switch, expected in ((None, "false", "parallel"), (None, "true", "parallel"),
                                           ("SIGNED_BUILD_RUN", "false", "legacy"), ("COMPILED_APP_TARGETS", "false", "legacy"),
                                           ("NOTARY_PROGRESS_RUN", "true", None)):
            with self.subTest(selected=selected, switch=switch), tempfile.TemporaryDirectory() as directory:
                output = Path(directory) / "output"
                environment = dict(os.environ, GITHUB_OUTPUT=str(output), **{name: "" for name in names})
                environment["NOTARIZE_APP_SEPARATELY"] = switch
                if selected: environment[selected] = "42"
                result = subprocess.run(["bash", "-c", gate["run"]], env=environment, capture_output=True, text=True, timeout=10)
                self.assertEqual(result.returncode == 0, expected is not None, result.stdout + result.stderr)
                if expected:
                    self.assertEqual(output.read_text(), "pipeline=" + expected + "\n")
        for switch, expected in (("true", "app-and-dmg"), ("false", "dmg-only")):
            with self.subTest(switch=switch), tempfile.TemporaryDirectory() as directory:
                target = Path(directory) / "env"
                subprocess.run(["bash", "-c", mode["run"]], env=dict(os.environ, GITHUB_ENV=str(target),
                               NOTARIZE_APP_SEPARATELY=switch), check=True, capture_output=True, timeout=10)
                self.assertEqual(target.read_text(), "NGV_NOTARY_MODE=" + expected + "\n")

    def test_dmg_ticket_proof_precedes_the_app_staple_and_no_step_relies_on_gatekeeper(self):
        steps = self.workflow()["jobs"]["release"]["steps"]
        names = [step.get("name") for step in steps]
        order = ["Start the single qualified bpy source acquisition", "Build and sign app",
                 "Verify the qualified bpy corresponding source", "Record signed build before notarization",
                 "Retain signed build input", "Adopt the recorded signed build", "Build and sign DMG",
                 "Notarize and staple DMG", "Prove the DMG ticket covers the exact app and pack",
                 "Staple the DMG ticket to the runtime app copy", "Verify the exact DMG users install",
                 "Check the installed image against fixed release expectations",
                 "Transfer the verified installed DMG app for workspace acceptance",
                 "Archive exact diagnostic app and symbols", "Retain the candidate binding for the seal"]
        indices = [names.index(name) for name in order]
        self.assertEqual(indices, sorted(indices))
        proof = names.index("Prove the DMG ticket covers the exact app and pack")
        for step in steps[:proof]:
            self.assertNotRegex(step.get("run", ""), r"stapler staple [^\n]*NexGenVideo\.app")
        for job in self.workflow()["jobs"].values():
            for step in job.get("steps", []):
                self.assertNotRegex(step.get("run", ""), r"\bspctl\b|offline_gatekeeper|gatekeeper_enabled")
        journey = next(step for step in steps if step.get("id") == "journey-artifact")["with"]["path"].split()
        self.assertEqual(journey, [".build/NexGenVideo.dmg", ".build/notarization-proof.json"])

    def test_mode_combinations_use_the_real_input_and_catalog_shell(self):
        workflow = self.workflow()
        validate = next(step["run"] for step in workflow["jobs"]["release-gate"]["steps"]
                        if step.get("name") == "Validate release input")
        resolve = next(step["run"] for step in workflow["jobs"]["release"]["steps"]
                       if step.get("name") == "Resolve version + mode")
        for artifact_only in (False, True, ""):
            for dry_run in (False, True):
                with self.subTest(artifact_only=artifact_only, dry_run=dry_run), tempfile.TemporaryDirectory() as directory:
                    environment = dict(os.environ, REL_VERSION=APP_VERSION,
                                       ARTIFACT_ONLY=str(artifact_only).lower(),
                                       DRY_RUN=str(dry_run).lower(), GITHUB_ENV=f"{directory}/env")
                    result = subprocess.run(["bash", "-c", validate], env=environment,
                                            capture_output=True, text=True, timeout=5)
                    self.assertEqual(result.returncode == 0, not artifact_only or dry_run)
                    if result.returncode:
                        self.assertIn("artifact_only requires dry_run=true", result.stdout)
                        continue
                    substitutions = {
                        "inputs.version": APP_VERSION, "inputs.dry_run": str(dry_run).lower(),
                        "github.run_id": "123", "github.server_url": "https://github.com",
                        "github.repository": "iret77/nexgenvideo",
                    }
                    shell = re.sub(r"\$\{\{\s*([\w.]+)\s*\}\}",
                                   lambda match: substitutions[match.group(1)], resolve)
                    subprocess.run(["bash", "-c", shell], env=environment, check=True,
                                   capture_output=True, text=True, timeout=5)
                    actual = Path(environment["GITHUB_ENV"]).read_text()
                    channel = "preview-123" if dry_run and not artifact_only else "plugins"
                    self.assertIn(f"PLUGIN_CHANNEL_TAG={channel}\n", actual)
                    self.assertIn(f"PLUGIN_CATALOG_URL=https://github.com/iret77/nexgenvideo/releases/download/{channel}/catalog.json\n", actual)
        for selector in ("SIGNED_BUILD_RUN", "NOTARY_PROGRESS_RUN"):
            for artifact_only, dry_run, accepted in ((True, True, True), (False, False, True), (False, True, False)):
                with self.subTest(selector=selector, artifact_only=artifact_only, dry_run=dry_run):
                    environment = dict(os.environ)
                    environment.update(REL_VERSION=APP_VERSION, ARTIFACT_ONLY=str(artifact_only).lower(),
                                       DRY_RUN=str(dry_run).lower(), RELEASE_TEST_RUN="", SIGNED_BUILD_RUN="",
                                       NOTARY_PROGRESS_RUN="")
                    environment[selector] = "123"
                    result = subprocess.run(["bash", "-c", validate], env=environment,
                                            capture_output=True, text=True, timeout=5)
                    self.assertEqual(result.returncode == 0, accepted, result.stdout + result.stderr)
                    if not accepted:
                        self.assertIn("Preview channels are run-specific", result.stdout)
        for artifact_only, dry_run in ((True, True), (True, False), (False, True), (False, False)):
            with self.subTest(deferredAudio=True, artifact_only=artifact_only, dry_run=dry_run):
                environment = dict(os.environ, REL_VERSION=APP_VERSION, ARTIFACT_ONLY=str(artifact_only).lower(),
                    DRY_RUN=str(dry_run).lower(), DEFER_PRIVATE_AUDIO='true')
                result = subprocess.run(['bash', '-c', validate], env=environment,
                    capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode == 0, artifact_only and dry_run, result.stdout + result.stderr)

    def test_internal_image_requires_reviewed_private_rc(self):
        steps = self.workflow()['jobs']['release-gate']['steps']
        validate = next(step['run'] for step in steps if step.get('name') == 'Validate release input')
        inputs = dict(REL_VERSION=APP_VERSION, INTERNAL_IMAGE_ONLY='true', ARTIFACT_ONLY='true', DRY_RUN='true',
                      DEFER_PRIVATE_AUDIO='false', VERIFIED_PR_RUN='123', GITHUB_REF_NAME='iret77/rc-delivery-base-795',
                      VERIFIED_UI_RUNS='51611634706, 51394702681')
        for change in ({}, {'ARTIFACT_ONLY': 'false'}, {'DRY_RUN': 'false'}, {'VERIFIED_PR_RUN': ''},
                       {'VERIFIED_UI_RUNS': ''}, {'VERIFIED_UI_RUNS': ' , '},
                       {'DEFER_PRIVATE_AUDIO': 'true'}, {'GITHUB_REF_NAME': 'main'}, {'COMPILED_APP_TARGETS': '{}'},
                       {'RETAINED_PRODUCT_SOURCE': 'old'}, {'RELEASE_TEST_RUN': '124'}, {'RELEASE_ENGINE_RUN': '125'}):
            with self.subTest(change=change):
                result = subprocess.run(['bash', '-c', validate], env={**os.environ, **inputs, **change},
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode == 0, not change, result.stdout + result.stderr)

    def test_ui_run_ids_belong_only_to_an_internal_image(self):
        steps = self.workflow()['jobs']['release-gate']['steps']
        validate = next(step['run'] for step in steps if step.get('name') == 'Validate release input')
        inputs = dict(REL_VERSION=APP_VERSION, INTERNAL_IMAGE_ONLY='false', ARTIFACT_ONLY='true', DRY_RUN='true',
                      DEFER_PRIVATE_AUDIO='false')
        for change, accepted in (({}, True), ({'VERIFIED_UI_RUNS': '51611634706'}, False)):
            with self.subTest(change=change):
                result = subprocess.run(['bash', '-c', validate], env={**os.environ, **inputs, **change},
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode == 0, accepted, result.stdout + result.stderr)

    def test_the_image_ui_gate_runs_before_every_build_step(self):
        workflow = self.workflow()
        self.assertNotIn('override', ' '.join(workflow[True]['workflow_dispatch']['inputs']).lower())
        steps = workflow['jobs']['release-gate']['steps']
        names = [step.get('name') or step.get('uses', '') for step in steps]
        gate = names.index("Require green Workspace UI Acceptance sections on the candidate's product sources")
        self.assertEqual(steps[gate]['if'], 'inputs.internal_image_only')
        self.assertIn('scripts/image_ui_gate.py', steps[gate]['run'])
        self.assertIn('verified_ui_run_ids', steps[gate]['env']['VERIFIED_UI_RUNS'])
        checkout = next(index for index, name in enumerate(names) if name.startswith('actions/checkout'))
        before = [name for name in names[checkout + 1:gate] if name != './.github/actions/setup-macos-source']
        self.assertEqual(before, [])

    def test_compiler_checkpoint_cannot_replace_signed_inputs_or_select_other_runs(self):
        steps = self.workflow()['jobs']['release-gate']['steps']
        validate = next(step['run'] for step in steps if step.get('name') == 'Validate release input')
        inputs = dict(REL_VERSION='1.8.0', INTERNAL_IMAGE_ONLY='true', ARTIFACT_ONLY='true', DRY_RUN='true',
                      VERIFIED_PR_RUN='123', GITHUB_REF_NAME='iret77/rc-delivery-base-795', VERIFIED_UI_RUNS='51611634706',
                      COMPILER_CHECKPOINT_RUN='45207102608', DEFER_PRIVATE_AUDIO='false')
        for change in ({}, {'COMPILER_CHECKPOINT_RUN': '1'}, {'INTERNAL_IMAGE_ONLY': 'false'},
                       {'SIGNED_BUILD_RUN': '9'}, {'NOTARY_PROGRESS_RUN': '9'}, {'RELEASE_TEST_RUN': '9'}):
            with self.subTest(change=change):
                result = subprocess.run(['bash', '-c', validate], env={**os.environ, **inputs, **change},
                                        capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode == 0, not change, result.stdout + result.stderr)

    def test_internal_test_producer_cannot_sign_or_publish(self):
        jobs = self.workflow()['jobs']
        for internal, artifact, dry in [(True, True, True), (False, False, False)]:
            for name in ('release-gate', 'release-build', 'release-tests', 'release', 'candidate-seal', 'publish'):
                with self.subTest(job=name, internal=internal):
                    self.assertEqual(condition_enabled(jobs[name]['if'], artifact, dry, tests_only=True,
                                     internal_image_only=internal, needs_results={'release-gate': 'skipped'}),
                                     name == 'release-tests')

    def test_internal_tests_require_gate_proof_and_fresh_product(self):
        jobs = self.workflow()['jobs']
        settings = dict(internal_image_only=True, test_run='345', proof='a' * 64)
        self.assertFalse(condition_enabled(jobs['release-tests']['if'], True, True, **settings))
        self.assertTrue(condition_enabled(jobs['release']['if'], True, True, **settings))
        for delta in ({}, {'proof': ''}, {'test_run': ''}, {'internal_image_only': False},
                      {'needs_results': {'release-tests': 'failure'}},
                      {'needs_results': {'release-tests': 'skipped', 'release': 'failure'}}):
            options = dict(settings, needs_results={'release-tests': 'skipped'}) | delta
            with self.subTest(change=delta):
                self.assertEqual(condition_enabled(jobs['candidate-seal']['if'], True, True, **options), not delta)
        for job in ('release-tests', 'release'):
            build = next(s for s in jobs[job]['steps'] if s.get('name') == 'Build file dialog XCTest')
            self.assertEqual(condition_enabled(build.get('if'), True, True), job == 'release-tests')
            self.assertFalse(condition_enabled(build.get('if'), True, True, tests_only=True))

    def test_internal_image_stays_pending_after_packaging(self):
        jobs = self.workflow()['jobs']
        for job in ('diagnostic-acceptance', 'bpy-runtime', 'external-user-acceptance',
                    'chat-hang-replay', 'musicvideo-analysis-acceptance', 'publish'):
            self.assertFalse(condition_enabled(jobs[job]['if'], True, True, internal_image_only=True), job)
        self.assertTrue(condition_enabled(jobs['release']['if'], True, True, internal_image_only=True))
        self.assertTrue(condition_enabled(jobs['acceptance-pending']['if'], True, True, internal_image_only=True))
        self.assertFalse(condition_enabled(jobs['acceptance-pending']['if'], True, True))
        self.assertEqual(jobs['acceptance-pending']['steps'][-1]['run'].strip().splitlines()[-1], 'exit 1')

    def test_artifact_only_keeps_distribution_and_native_gates(self):
        workflow = self.workflow()
        release = workflow["jobs"]["release"]
        self.assertTrue(condition_enabled(release.get("if"), True, True))
        steps = {step.get("name"): step for job in ("release-build", "release")
                 for step in workflow["jobs"][job]["steps"]}
        for name in (
            "Build and sign app", "Assemble format packs (.ngvpack + catalog entry)",
            "Notarize and staple downloadable format packs",
            "Load-test — the SIGNED app actually loads the SIGNED pack from an EXTERNAL dir",
            "Build and sign DMG", "Notarize and staple DMG",
            "Prove the DMG ticket covers the exact app and pack",
            "Staple the DMG ticket to the runtime app copy",
            "Verify the exact DMG users install", "Check the installed image against fixed release expectations",
            "Record unpublished candidate bytes", "Upload unpublished candidate",
        ):
            self.assertTrue(condition_enabled(steps[name].get("if"), True, True), name)
            self.assertFalse(steps[name].get("continue-on-error", False), name)
        for name in ("Prepare App notarization intent", "Submit App notarization exactly once", "Notarize and staple app"):
            self.assertFalse(condition_enabled(steps[name].get("if"), True, True), name)
            self.assertTrue(condition_enabled(steps[name].get("if"), True, True, two_submissions=True), name)
        self.assertFalse(condition_enabled(steps["Staple the DMG ticket to the runtime app copy"]["if"], True, True,
                                           two_submissions=True))
        reuse = steps["Verify retained signature, shared links and actual external pack load evidence"]
        self.assertFalse(condition_enabled(reuse.get("if"), True, True))
        self.assertTrue(condition_enabled(reuse.get("if"), True, True, component_continuation=True))
        self.assertEqual(reuse["run"], "python3 scripts/compiled_component_reuse.py verify-native")
        self.assertFalse(reuse.get("continue-on-error", False))
        for name in (
            "Verify pack links the SHARED engine (guards the PackEntry-cast regression)",
            "Load-test — the SIGNED app actually loads the SIGNED pack from an EXTERNAL dir",
        ):
            self.assertTrue(condition_enabled(steps[name].get("if"), True, True), name)
            self.assertFalse(condition_enabled(steps[name].get("if"), True, True, component_continuation=True), name)
            self.assertFalse(condition_enabled(steps[name].get("if"), True, True, cohort_pack_reuse=True), name)
        cohort = steps['Bind the original cohort pack checks to these exact restored bytes']
        self.assertFalse(condition_enabled(cohort.get('if'), True, True))
        self.assertFalse(condition_enabled(cohort.get('if'), True, True, component_continuation=True))
        self.assertTrue(condition_enabled(cohort.get('if'), True, True, cohort_pack_reuse=True))
        self.assertFalse(condition_enabled(reuse.get('if'), True, True, cohort_pack_reuse=True))
        self.assertEqual(cohort['run'], 'python3 scripts/retained_packaging.py verify-cohort-pack-checks')
        self.assertFalse(cohort.get('continue-on-error', False))
        for name in ("Notarize and staple app", "Build and sign DMG", "Notarize and staple DMG",
                     "Verify the exact DMG users install"):
            self.assertTrue(condition_enabled(steps[name].get("if"), True, True, component_continuation=True), name)
            self.assertTrue(condition_enabled(steps[name].get("if"), True, True, cohort_pack_reuse=True), name)
        upload = steps["Upload unpublished candidate"]["with"]
        for path in (".build/NexGenVideo.dmg", ".build/plugins/*.ngvpack.zip",
                     ".build/plugins/*.entry.json", ".build/artifact-only-candidate.json",
                     ".build/bpy-source/NexGenVideo-bpy-5.2.2-corresponding-source.manifest.json"):
            self.assertIn(path, upload["path"].splitlines())
        self.assertNotIn(".build/bpy-source/NexGenVideo-bpy-5.2.2-corresponding-source.tar", upload["path"])
        self.assertEqual(upload["if-no-files-found"], "error")
        for name in ("diagnostic-acceptance", "bpy-runtime", "external-user-acceptance"):
            job = workflow["jobs"][name]
            self.assertEqual(job["needs"], ["release", "candidate-seal"])
            self.assertFalse(condition_enabled(job.get("if"), True, True, needs_results={"candidate-seal": "skipped"}), name)
            self.assertTrue(condition_enabled(job.get("if"), True, True), name)
            self.assertFalse(job.get("continue-on-error", False), name)
        external = workflow["jobs"]["external-user-acceptance"]["with"]
        self.assertEqual(external["artifact_mode"], "dmg")
        self.assertEqual(external["expected_dmg_sha256"], "${{ needs.release.outputs.dmg_sha256 }}")
        self.assertIs(workflow["jobs"]["bpy-runtime"]["with"]["distribution"], True)
        diagnostic = workflow["jobs"]["diagnostic-acceptance"]["steps"]
        by_name = {step.get("name"): step for step in diagnostic}
        for name, command in (
            ("Exercise native Export Cancel, Retry and Reveal actions",
             "python3 scripts/export_actions_acceptance.py NexGenVideo.app --output evidence/export-actions.json"),
            ("Verify asynchronous termination, cancellation and restart",
             'python3 scripts/app_termination_acceptance.py NexGenVideo.app --output evidence/termination --product-source "$PRODUCT_SOURCE"'),
        ):
            self.assertEqual(by_name[name]["run"], command)
            self.assertFalse(by_name[name].get("continue-on-error", False))
        self.assertEqual(by_name["Verify asynchronous termination, cancellation and restart"]["if"], "${{ !cancelled() }}")
        self.assertEqual(by_name["Verify asynchronous termination, cancellation and restart"]["env"]["PRODUCT_SOURCE"],
                         "${{ needs.release.outputs.product_source_sha }}")
        self.assertNotIn("if", by_name["Exercise native Export Cancel, Retry and Reveal actions"])
        pricing = by_name["Verify generation batch pricing recovery"]
        self.assertNotIn("if", pricing)
        for required in ("set -euo pipefail", "NGV_SELFTEST_GENERATION_BATCH_RECOVERY=1",
                         "NexGenVideo.app/Contents/MacOS/NexGenVideo", "grep -qx 'SELFTEST_GENERATION_BATCH_RECOVERY_OK'"):
            self.assertIn(required, pricing["run"])
        self.assertFalse(pricing.get("continue-on-error", False))
        upload = next(step for step in diagnostic if step.get("with", {}).get("name") == "diagnostic-runtime-acceptance")
        self.assertEqual(upload["if"], "always()")
        for path in ("evidence/*.json", "evidence/*.log", "evidence/*.png",
                     "evidence/helper-recovery-recordings.zip", "evidence/termination/"):
            self.assertIn(path, upload["with"]["path"].splitlines())
        inputs = workflow[True]["workflow_dispatch"]["inputs"]
        self.assertEqual(inputs["verified_pr_run_id"]["type"], "string")
        self.assertEqual(inputs["verified_pr_run_id"]["default"], "")
        gates = {step.get("name"): step for step in workflow["jobs"]["release-gate"]["steps"]}
        binding = gates["Bind exact PR source checks"]
        self.assertEqual(binding["if"], "inputs.verified_pr_run_id != ''")
        self.assertFalse(binding.get("continue-on-error", False))
        self.assertIn('scripts/verified_pr_source_checks.py prepare --run-id "$VERIFIED_PR_RUN"', binding["run"])
        self.assertEqual(binding["env"]["VERIFIED_PR_RUN"], "${{ inputs.verified_pr_run_id }}")
        for name in ("Enforce AppTheme", "Verify private fixture bundle tooling"):
            self.assertEqual(gates[name]["if"], "inputs.verified_pr_run_id == ''")
        preflight_condition = gates["Release source preflight"]["if"]
        self.assertEqual(preflight_condition, "${{ steps.publication-state.outputs.resumed != 'true' }}")
        self.assertNotIn("verified_pr_run_id", preflight_condition)
        for artifact_only, dry_run in ((True, True), (False, False)):
            self.assertTrue(condition_enabled(preflight_condition, artifact_only, dry_run, False))
        for name in ("chat-hang-replay", "musicvideo-analysis-acceptance"):
            job = workflow["jobs"][name]
            self.assertEqual(job["needs"], ["release", "diagnostic-acceptance", "bpy-runtime"])
            self.assertTrue(condition_enabled(job.get("if"), True, True))
            self.assertFalse(condition_enabled(job.get("if"), False, False))
            self.assertEqual(job["with"]["runtime_artifact"], "workspace-ui-app")
        private = workflow["jobs"]["musicvideo-analysis-acceptance"]
        self.assertEqual(private["permissions"]["pull-requests"], "read")
        self.assertEqual(private["with"]["verified_pr_run_id"], "${{ inputs.verified_pr_run_id }}")
        self.assertEqual(private["secrets"], {"NGV_GHCR_TOKEN": "${{ secrets.NGV_GHCR_TOKEN }}"})
        analysis = yaml.safe_load((ROOT / ".github/workflows/private-example-analysis.yml").read_text())
        self.assertEqual(analysis["permissions"]["actions"], "read")
        self.assertEqual(analysis["permissions"]["pull-requests"], "read")
        private_gates = {step.get("name"): step for step in analysis["jobs"]["source-gate"]["steps"]}
        self.assertEqual(private_gates["Bind exact PR source checks"]["if"], "inputs.verified_pr_run_id != ''")
        self.assertIn('scripts/verified_pr_source_checks.py prepare --run-id "$VERIFIED_PR_RUN"',
                      private_gates["Bind exact PR source checks"]["run"])
        self.assertFalse(private_gates["Bind exact PR source checks"].get("continue-on-error", False))
        self.assertEqual(private_gates["Verify fixture bundle tooling"]["if"], "inputs.verified_pr_run_id == ''")

    def release_transfer_fixture(self, directory):
        root = Path(directory)
        (root / 'scripts').symlink_to(ROOT / 'scripts', target_is_directory=True)
        install = root / 'installed'
        app = install / 'NexGenVideo.app'
        executable = app / 'Contents/MacOS/NexGenVideo'
        executable.parent.mkdir(parents=True)
        executable.write_bytes(b'installed-final-app')
        executable.chmod(0o755)
        info = {'CFBundleIdentifier': 'de.h5ventures.nexgenvideo', 'CFBundleExecutable': 'NexGenVideo',
                'CFBundleShortVersionString': APP_VERSION, 'CFBundleVersion': '123',
                'NGVSourceCommit': 'a' * 40, 'LSMinimumSystemVersion': '26.0'}
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        (app / 'Contents/Current').symlink_to('MacOS')
        staged_pack = install / 'plugins/musicvideo.ngvpack'
        staged_pack.mkdir(parents=True)
        (staged_pack / 'pack').write_bytes(b'final-notarized-pack')
        original_pack = root / 'checked-pack/musicvideo.ngvpack'
        original_pack.mkdir(parents=True)
        (original_pack / 'pack').write_bytes(b'final-notarized-pack')
        build = root / '.build'
        (build / 'bpy-source').mkdir(parents=True)
        (build / 'bpy-source/bpy-source-receipt.json').write_text(json.dumps({'sourceSHA': 'a' * 40, 'publicSourceAsset': {
            'filename': 'NexGenVideo-bpy-5.2.2-corresponding-source.tar', 'size': len(b'candidate-input'),
            'sha256': hashlib.sha256(b'candidate-input').hexdigest()}}))
        (build / 'NexGenVideo.dmg').write_bytes(b'exact-final-dmg')
        (build / 'musicvideo.ngvpack.zip').write_bytes(b'exact-final-pack-zip')
        stale = build / 'NexGenVideo.app/Contents/MacOS/NexGenVideo'
        stale.parent.mkdir(parents=True)
        stale.write_bytes(b'wrong-earlier-build')
        def tree(path):
            return subprocess.check_output([sys.executable, str(ROOT / 'scripts/external-gui/acceptance.py'),
                                            'tree-sha256', '--app', str(path)], text=True).strip()
        environment = dict(os.environ, RUNNER_TEMP=str(root / 'runner-temp'), GITHUB_SHA='a' * 40,
                           GITHUB_RUN_ID='77', GITHUB_RUN_ATTEMPT='2',
                           NGV_RELEASE_INSTALL_CHECK=str(install),
                           NGV_RELEASE_DMG_SHA256=hashlib.sha256((build / 'NexGenVideo.dmg').read_bytes()).hexdigest(),
                           NGV_RELEASE_MOUNTED_APP_TREE_SHA256=tree(app),
                           NGV_RELEASE_PACK_BUNDLE=str(original_pack),
                           NGV_RELEASE_PACK_TREE_SHA256=tree(original_pack),
                           NGV_RELEASE_MOUNTED_PACK_TREE_SHA256=tree(original_pack),
                           NGV_RELEASE_PACK_ZIP=str(build / 'musicvideo.ngvpack.zip'),
                           NGV_RELEASE_PACK_ZIP_SHA256=hashlib.sha256((build / 'musicvideo.ngvpack.zip').read_bytes()).hexdigest(),
                           NGV_RELEASE_DIAGNOSTIC_APP_TREE_SHA256=tree(app))
        return root, environment

    def test_final_dmg_workspace_transfer_keeps_the_installed_bytes_and_existing_format(self):
        workflow = self.workflow()
        steps = workflow['jobs']['release']['steps']
        by_name = {s.get('name'): s for s in steps}
        name = 'Transfer the verified installed DMG app for workspace acceptance'
        shell = by_name[name]['run']
        self.assertFalse(by_name[name].get('continue-on-error', False))
        self.assertTrue(condition_enabled(by_name[name].get('if'), True, True))
        self.assertLess(steps.index(by_name['Verify the exact DMG users install']), steps.index(by_name[name]))
        self.assertLess(steps.index(by_name[name]), steps.index(by_name['Bind the exact DMG for the external user journey']))
        self.assertNotRegex(shell, r'swift build|bundle\.sh|sign_app\.sh|notarytool')
        installed_checks = by_name['Verify the exact DMG users install']['run']
        self.assertIn('NGV_SELFTEST_EXPECT_APP_INCOMPATIBLE=1', installed_checks)
        self.assertIn('NGV_SELFTEST_EXPECT_ENGINE_INCOMPATIBLE=1', installed_checks)
        self.assertLess(installed_checks.index('NGV_RELEASE_MOUNTED_APP_TREE_SHA256='),
                        installed_checks.index('ditto "$MOUNT_POINT/NexGenVideo.app" "$INSTALL_APP"'))
        self.assertLess(installed_checks.index('bash scripts/relaunch_selftest.sh'),
                        installed_checks.index('echo "NGV_RELEASE_INSTALL_CHECK='))
        pack_pin = installed_checks.index('NGV_RELEASE_PACK_TREE_SHA256=')
        self.assertLess(installed_checks.index('/usr/bin/ditto -x -k "$PACK_ZIP" "$PACK_EXTRACT"'), pack_pin)
        self.assertLess(pack_pin, installed_checks.index('/usr/bin/xattr -r -w'))
        self.assertLess(installed_checks.index('NGV_RELEASE_PACK_ZIP_SHA256='),
                        installed_checks.index('/usr/bin/ditto -x -k "$PACK_ZIP" "$PACK_EXTRACT"'))
        self.assertEqual(installed_checks.count('NGV_RELEASE_PACK_TREE_SHA256='), 2)
        self.assertLess(installed_checks.index('ditto "$MOUNT_POINT/musicvideo.ngvpack"'), installed_checks.index('cleanup_mount\n'))
        self.assertIn('PACK_BUNDLE="$INSTALL_CHECK/plugins/musicvideo.ngvpack"', installed_checks)
        self.assertIn('"$PACK_ZIP_BUNDLE")" = "$NGV_RELEASE_MOUNTED_PACK_TREE_SHA256"', installed_checks)
        upload = by_name['Upload final DMG app for selected workspace acceptance']['with']
        self.assertEqual(upload['name'], 'workspace-ui-app')
        self.assertEqual({Path(n).name for n in upload['path'].splitlines()},
                         {'workspace-ui.tar.gz', 'workspace-ui-input.json', 'bpy-source-receipt.json'})
        self.assertEqual(upload['if-no-files-found'], 'error')
        with tempfile.TemporaryDirectory() as directory:
            root, environment = self.release_transfer_fixture(directory)
            subprocess.run(['bash', '-c', shell], cwd=root, env=environment, check=True,
                           capture_output=True, text=True, timeout=15)
            transfer = root / 'runner-temp/release-workspace-transfer'
            self.assertEqual({p.name for p in transfer.iterdir()},
                             {'workspace-ui.tar.gz', 'workspace-ui-input.json', 'bpy-source-receipt.json'})
            receipt = json.loads((transfer / 'workspace-ui-input.json').read_text())
            self.assertEqual(set(receipt), {'schema', 'sourceSHA', 'archiveSHA256', 'appTreeSHA256'})
            self.assertEqual(receipt['schema'], 'nexgenvideo/workspace-ui-input/1')
            self.assertEqual(receipt['sourceSHA'], 'a' * 40)
            self.assertEqual(receipt['archiveSHA256'], hashlib.sha256((transfer / 'workspace-ui.tar.gz').read_bytes()).hexdigest())
            self.assertEqual(receipt['appTreeSHA256'], environment['NGV_RELEASE_MOUNTED_APP_TREE_SHA256'])
            with tarfile.open(transfer / 'workspace-ui.tar.gz') as archive:
                self.assertEqual(archive.extractfile('NexGenVideo.app/Contents/MacOS/NexGenVideo').read(), b'installed-final-app')
                self.assertEqual(archive.getmember('NexGenVideo.app/Contents/MacOS/NexGenVideo').mode & 0o777, 0o755)
                self.assertTrue(archive.getmember('NexGenVideo.app/Contents/Current').issym())
                self.assertEqual(archive.extractfile('plugins/musicvideo.ngvpack/pack').read(), b'final-notarized-pack')
            proof = json.loads((root / '.build/release-workspace-producer.json').read_text())
            self.assertEqual(proof['dmgSHA256'], environment['NGV_RELEASE_DMG_SHA256'])
            self.assertEqual(proof['app']['treeSHA256'], receipt['appTreeSHA256'])
            self.assertEqual(proof['archiveSHA256'], receipt['archiveSHA256'])
            self.assertEqual(proof['runtimeInputSHA256'], hashlib.sha256((transfer / 'workspace-ui-input.json').read_bytes()).hexdigest())
            self.assertEqual(proof['bpySourceReceiptSHA256'], hashlib.sha256((transfer / 'bpy-source-receipt.json').read_bytes()).hexdigest())
            self.assertEqual(proof['packArchiveSHA256'], environment['NGV_RELEASE_PACK_ZIP_SHA256'])
            self.assertEqual(proof['packTreeSHA256'], environment['NGV_RELEASE_PACK_TREE_SHA256'])
            self.assertEqual(proof['mountedPackTreeSHA256'], environment['NGV_RELEASE_MOUNTED_PACK_TREE_SHA256'])
            self.assertEqual(proof['packOrigin'], 'mounted-dmg')
            self.assertEqual((proof['runID'], proof['runAttempt']), ('77', '2'))

    def test_final_dmg_transfer_rejects_changed_dmg_app_pack_and_source(self):
        shell = next(s['run'] for s in self.workflow()['jobs']['release']['steps']
                     if s.get('name') == 'Transfer the verified installed DMG app for workspace acceptance')
        for mutation in ('dmg', 'app', 'pack', 'pack-zip', 'mounted-pack', 'source', 'mode', 'symlink'):
            with self.subTest(mutation=mutation), tempfile.TemporaryDirectory() as directory:
                root, environment = self.release_transfer_fixture(directory)
                paths = {'dmg': root / '.build/NexGenVideo.dmg',
                         'app': root / 'installed/NexGenVideo.app/Contents/MacOS/NexGenVideo',
                         'pack': root / 'installed/plugins/musicvideo.ngvpack/pack',
                         'pack-zip': root / '.build/musicvideo.ngvpack.zip'}
                if mutation == 'source': environment['GITHUB_SHA'] = 'b' * 40
                elif mutation == 'mounted-pack': environment['NGV_RELEASE_MOUNTED_PACK_TREE_SHA256'] = '0' * 64
                elif mutation == 'mode': paths['app'].chmod(0o700)
                elif mutation == 'symlink':
                    link = root / 'installed/NexGenVideo.app/Contents/Current'
                    link.unlink()
                    link.symlink_to('Info.plist')
                else: paths[mutation].write_bytes(paths[mutation].read_bytes() + b'changed')
                result = subprocess.run(['bash', '-c', shell], cwd=root, env=environment,
                                        capture_output=True, text=True, timeout=15)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse((root / '.build/release-workspace-producer.json').exists())

    def test_unpublished_candidate_keeps_the_transferred_dmg_identity(self):
        steps = {s.get('name'): s for s in self.workflow()['jobs']['release']['steps']}
        transfer = steps['Transfer the verified installed DMG app for workspace acceptance']['run']
        record = steps['Record unpublished candidate bytes']['run']
        script = record.split("python3 - <<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
        for changed in (False, True, 'source'):
            with self.subTest(changed=changed), tempfile.TemporaryDirectory() as directory:
                root, environment = self.release_transfer_fixture(directory)
                subprocess.run(['bash', '-c', transfer], cwd=root, env=environment, check=True,
                               capture_output=True, text=True, timeout=15)
                build = root / '.build'
                plugins = build / 'plugins'
                plugins.mkdir()
                archive = plugins / 'musicvideo.ngvpack.zip'
                archive.write_bytes((build / 'musicvideo.ngvpack.zip').read_bytes())
                (plugins / 'musicvideo.entry.json').write_text(json.dumps({
                    'zip': archive.name, 'sha256': hashlib.sha256(archive.read_bytes()).hexdigest(),
                }))
                for name in ('NexGenVideo-bpy-5.2.2-corresponding-source.tar',
                             'NexGenVideo-bpy-5.2.2-corresponding-source.manifest.json'):
                    (build / 'bpy-source' / name).write_bytes(b'candidate-input')
                environment.update(REL_VERSION=APP_VERSION, BUILD_NUMBER='123',
                                   PLUGIN_CATALOG_URL='https://example.test/catalog.json')
                if changed is True:
                    (build / 'NexGenVideo.dmg').write_bytes(b'changed-after-transfer')
                if changed == 'source':
                    (build / 'bpy-source/NexGenVideo-bpy-5.2.2-corresponding-source.tar').write_bytes(b'candidate-inpuT')
                result = subprocess.run([sys.executable, '-c', script], cwd=root, env=environment,
                                        capture_output=True, text=True, timeout=15)
                candidate = build / 'artifact-only-candidate.json'
                self.assertEqual(result.returncode == 0, not changed)
                self.assertEqual(candidate.exists(), not changed)
                if changed is True:
                    self.assertIn('candidate DMG differs from the checked workspace producer', result.stderr)
                elif changed:
                    self.assertIn('corresponding source differs from its pinned public asset', result.stderr)
                else:
                    record = json.loads(candidate.read_text())
                    self.assertEqual(record['correspondingSource']['sha256'], hashlib.sha256(b'candidate-input').hexdigest())
                    self.assertNotIn('bpy-source/NexGenVideo-bpy-5.2.2-corresponding-source.tar',
                                     [asset['path'] for asset in record['assets']])

    def test_compiled_release_routes_keep_both_checkouts_pristine(self):
        jobs = yaml.safe_load(WORKFLOW.read_text())['jobs']
        orders = {
            'release-build': ['Require pristine source before compiled product restoration',
                'Restore the exact new App compiler products', 'Verify the complete new App and XCTest scope',
                'Assemble and sign the new App with unchanged retained components',
                'Record compiled App signed input without invoking a build',
                'Require pristine source after compiled signed input'],
            'release': ['Require pristine source before compiled signed input binding', 'Bind signed build input',
                'Restore exact signed build', 'Require pristine source after compiled signed input restoration',
                'Verify pack assembly did not mutate tracked source', 'Verify DMG checks did not mutate tracked source',
                'Stage stable plugin publication transaction']}
        for job, order in orders.items():
            steps = jobs[job]['steps']; names = [step.get('name') for step in steps]
            by_name = {step.get('name'): step for step in steps}
            indices = [names.index(name) for name in order]
            self.assertEqual(indices, sorted(indices))
            self.assertEqual(by_name['Bump version']['if'], "inputs.compiled_app_targets_json == ''")
            for selected in ('', '{}'):
                self.assertEqual(condition_enabled(by_name['Bump version']['if'], True, True,
                    compiled_targets=selected), not bool(selected))
                for name in order:
                    if not name.startswith('Require pristine source'):
                        continue
                    step = by_name[name]
                    self.assertEqual(condition_enabled(step.get('if'), True, True,
                        compiled_targets=selected), bool(selected))
                    self.assertIn('git status --porcelain --untracked-files=no', step['run'])
                    self.assertNotIn('continue-on-error', step)
            for step in steps:
                run = step.get('run', '')
                if 'verify_tracked_source_state.sh' in run and 'compiled_app_targets_json' not in step.get('if', ''):
                    self.assertIn("${{ inputs.compiled_app_targets_json != '' }}", run)
                    self.assertIn('git status --porcelain --untracked-files=no', run)
                    self.assertIn('scripts/verify_tracked_source_state.sh Sources/NexGenVideo/Resources/Info.plist', run)
        self.assertIn("CFBundleVersion=value['build']", (ROOT / 'scripts/app_release_v2.py').read_text())
        self.assertIn('manifest["identity"]["build"]', (ROOT / 'scripts/release_checkpoint.py').read_text())

    def test_compiled_release_guards_reject_staged_and_unstaged_source_changes(self):
        jobs = yaml.safe_load(WORKFLOW.read_text())['jobs']
        guards = []
        for job in ('release-build', 'release'):
            for step in jobs[job]['steps']:
                run = step.get('run', '')
                if 'git status --porcelain --untracked-files=no' in run:
                    guards.append((step['name'], run.split('          BASE=', 1)[0].split('BASE=', 1)[0]))
        self.assertEqual(len(guards), 10)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            files = {'Sources/NexGenVideo/Resources/Info.plist': b'original plist', 'other.txt': b'original source',
                     'scripts/verify_tracked_source_state.sh': (ROOT / 'scripts/verify_tracked_source_state.sh').read_bytes()}
            for name, raw in files.items():
                target = root / name; target.parent.mkdir(parents=True, exist_ok=True); target.write_bytes(raw)
            (root / 'scripts/verify_tracked_source_state.sh').chmod(0o755)
            def git(*args):
                return subprocess.run(['git', *args], cwd=root, capture_output=True, text=True, check=True)
            git('init', '--quiet'); git('add', '.')
            git('-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.test', 'commit', '--quiet', '-m', 'fixture')
            for name, command in guards:
                for changed, staged in ((None, False), ('Sources/NexGenVideo/Resources/Info.plist', False),
                        ('Sources/NexGenVideo/Resources/Info.plist', True), ('other.txt', False), ('other.txt', True)):
                    for path, raw in files.items(): (root / path).write_bytes(raw)
                    git('add', '.')
                    if changed:
                        (root / changed).write_bytes(b'changed')
                        if staged: git('add', changed)
                    expression = "${{ inputs.compiled_app_targets_json != '' }}"
                    for mode in (('true', 'false') if expression in command else ('true',)):
                        shell = command.replace(expression, mode)
                        result = subprocess.run(['bash', '-euo', 'pipefail', '-c', shell], cwd=root,
                                                capture_output=True, text=True, timeout=10)
                        expected = changed is None if mode == 'true' else (
                            changed == 'Sources/NexGenVideo/Resources/Info.plist' and not staged)
                        with self.subTest(guard=name, changed=changed, staged=staged, mode=mode):
                            self.assertEqual(result.returncode == 0, expected, result.stdout + result.stderr)

    def test_staged_release_tests_share_the_testable_build_configuration(self):
        text = WORKFLOW.read_text()
        tests = dict(named_release_steps(text, ("release-tests",)))
        packaging = dict(named_release_steps(text, ("release",)))
        for name, command in (("Build the exact release test configuration",
                               'swift build --jobs 1 --cache-path "$NGV_SWIFTPM_CACHE_PATH" -c release '
                               '--scratch-path "$RUNNER_TEMP/release-tests" --build-tests -Xswiftc -enable-testing'),
                              ("Stage release test runtime inputs",
                               'scripts/stage_test_runtime.sh release "$RUNNER_TEMP/release-tests"')):
            self.assertEqual(single_line_run(tests[name]), command)
            self.assertNotRegex(tests[name], r"(?m)^        (?:if|continue-on-error):")
        parallel_test = tests["Test the exact release configuration"]
        for fragment in ('python3 scripts/run_macos_tests.py --cache-path "$NGV_SWIFTPM_CACHE_PATH"',
                         '-c release --scratch-path "$RUNNER_TEMP/release-tests" --swiftc-flag=-enable-testing',
                         '--serialize-app-tests', '--evidence "$RUNNER_TEMP/release-test-evidence" 2>&1 | tee release-test.log',
                         'scripts/verify_swift_test_output.py --log release-test.log --swift-testing-runs 2 --xctest-runs 2'):
            self.assertIn(fragment, parallel_test)
        self.assertNotIn("--retained-release-engine", parallel_test)
        self.assertIn("name: release-tests-result", tests["Retain the Release test result for the candidate seal"])
        for name, command in (("Build and sign app", "scripts/bundle.sh release --sign"),
                              ("Assemble format packs (.ngvpack + catalog entry)",
                               'scripts/assemble_ngvpack.sh plugins/musicvideo.json release .build/plugins "${SIGN_IDENTITY:-}"')):
            self.assertEqual(re.findall(r"(?m)^        if: (.+)$", packaging[name]), ["env.NGV_PARALLEL_CANDIDATE == 'true'"])
            self.assertIn(command, packaging[name])
            self.assertNotIn("$RUNNER_TEMP", packaging[name])
        self.assertNotIn("Build the exact release test configuration", packaging)
        steps = named_release_steps(text, ("release-build",))
        names = [name for name, _ in steps]
        by_name = dict(steps)

        build_name = "Build the exact release test configuration"
        stage_name = "Stage release test runtime inputs"
        test_name = "Test the exact release configuration"
        bundle_name = "Build and sign app"
        pack_name = "Assemble format packs (.ngvpack + catalog entry)"
        build = (
            'swift build --jobs 1 --cache-path "$NGV_SWIFTPM_CACHE_PATH" -c release '
            '--scratch-path "$RUNNER_TEMP/release-tests" --build-tests -Xswiftc -enable-testing'
        )
        stage = 'scripts/stage_test_runtime.sh release "$RUNNER_TEMP/release-tests"'
        test = (
            'TEST_COMMAND=(python3 scripts/run_macos_tests.py --cache-path "$NGV_SWIFTPM_CACHE_PATH" \\'
        )
        bundle = "scripts/bundle.sh release --sign"
        pack = 'scripts/assemble_ngvpack.sh plugins/musicvideo.json release .build/plugins "${SIGN_IDENTITY:-}"'

        for name in (build_name, stage_name, test_name, bundle_name, pack_name):
            self.assertEqual(names.count(name), 1)
            if name in (build_name, stage_name, test_name):
                self.assertIn("        if: inputs.completed_release_tests_run_id == '' && inputs.compiled_app_targets_json == ''", by_name[name])
            else:
                self.assertEqual(re.findall(r"(?m)^        if: (.+)$", by_name[name]), ["inputs.compiled_app_targets_json == ''"])
            self.assertNotRegex(by_name[name], r"(?m)^        continue-on-error:")
        self.assertEqual(single_line_run(by_name[build_name]), build)
        self.assertEqual(single_line_run(by_name[stage_name]), stage)
        self.assertEqual(matching_shell_lines(by_name[test_name], "TEST_COMMAND=(python3 scripts/run_macos_tests.py "), [test])
        self.assertIn('-c release --scratch-path "$RUNNER_TEMP/release-tests" --swiftc-flag=-enable-testing',
                      by_name[test_name])
        self.assertIn('--evidence "$RUNNER_TEMP/release-test-evidence")',
                      by_name[test_name])
        self.assertIn('"${TEST_COMMAND[@]}" 2>&1 | tee release-test.log', by_name[test_name])
        self.assertIn('scripts/verify_swift_test_output.py --log release-test.log --swift-testing-runs 2 --xctest-runs 2',
                      by_name[test_name])
        self.assertIn('name: release-test-evidence', by_name['Upload release test evidence'])
        self.assertEqual(matching_shell_lines(by_name[bundle_name], "scripts/bundle.sh "), [bundle])
        bundle_verification = "scripts/verify_bpy_bundle.sh .build/NexGenVideo.app --distribution"
        self.assertEqual(
            matching_shell_lines(by_name[bundle_name], "scripts/verify_bpy_bundle.sh "),
            [bundle_verification],
        )
        self.assertLess(by_name[bundle_name].index(bundle), by_name[bundle_name].index(bundle_verification))
        self.assertEqual(
            matching_shell_lines(by_name[pack_name], "scripts/assemble_ngvpack.sh "),
            [pack],
        )
        self.assertLess(names.index(build_name), names.index(stage_name))
        self.assertLess(names.index(stage_name), names.index(test_name))
        self.assertLess(names.index(test_name), names.index(bundle_name))
        self.assertLess(names.index(bundle_name), names.index(pack_name))
        self.assertNotIn("-enable-testing", BUNDLE.read_text())
        self.assertNotIn("--scratch-path", BUNDLE.read_text())
        self.assertNotIn("-enable-testing", ASSEMBLE_PACK.read_text())
        self.assertNotIn("--scratch-path", ASSEMBLE_PACK.read_text())
        self.assertNotIn("$RUNNER_TEMP", by_name[pack_name])

        compile_block = BUNDLE.read_text().split('echo "==> Building ($CONFIG)"', 1)[1].split('BIN_DIRECTORY=', 1)[0]
        for config in ("release", "debug"):
            with self.subTest(config=config), tempfile.TemporaryDirectory() as directory:
                capture = Path(directory) / "arguments"
                shell = 'set -euo pipefail\nswift() { printf \'%s\\0\' "$@" > "$NGV_TEST_BUILD_ARGUMENTS"; }\n' + compile_block
                environment = {**os.environ, "CONFIG": config, "NGV_SWIFTPM_CACHE_PATH": "/exact/cache",
                               "NGV_TEST_BUILD_ARGUMENTS": str(capture)}
                subprocess.run(["bash", "-c", shell], env=environment, check=True, capture_output=True, timeout=10)
                arguments = [item.decode() for item in capture.read_bytes().split(b"\0")[:-1]]
                expected = ["build", "--cache-path", "/exact/cache"]
                if config == "release": expected += ["--jobs", "1"]
                self.assertEqual(arguments, expected + ["-c", config])

    def test_native_products_survive_staging_and_execution_failures(self):
        steps = self.workflow()['jobs']['release-build']['steps']
        names = [step.get('name') for step in steps]
        by_name = {step.get('name'): step for step in steps}
        ordered = ['Record native test product paths before compilation',
                   'Build the exact release test configuration',
                   'Checkpoint successful native compiler products before staging',
                   'Upload native compiler products before staging',
                   'Confirm compiler product upload before staging',
                   'Stage release test runtime inputs',
                   'Retain staged runtime products before native tests',
                   'Upload staged runtime products before native tests',
                   'Test the exact release configuration']
        self.assertEqual(sorted(ordered, key=names.index), ordered)
        for name in ordered:
            self.assertEqual(names.count(name), 1)
            self.assertNotIn('continue-on-error', by_name[name])
            condition = "inputs.completed_release_tests_run_id == '' && inputs.compiled_app_targets_json == ''"
            if name in ordered[1:5]:
                condition += " && inputs.compiler_checkpoint_run_id == ''"
            self.assertEqual(by_name[name]['if'], condition)
        restore = 'Restore the original release test compiler products'
        self.assertEqual(by_name[restore]['if'], "inputs.compiler_checkpoint_run_id != ''")
        self.assertLess(names.index(ordered[0]), names.index(restore))
        self.assertLess(names.index(restore), names.index(ordered[5]))
        confirm = by_name['Confirm compiler product upload before staging']
        self.assertEqual(confirm['env']['GH_TOKEN'], '${{ github.token }}')
        self.assertEqual(confirm['env']['CHECKPOINT_ID'], '${{ steps.native_compiler_products.outputs.artifact-id }}')
        self.assertEqual(confirm['env']['CHECKPOINT_DIGEST'], '${{ steps.native_compiler_products.outputs.artifact-digest }}')
        metadata = by_name['Preserve native checkpoint records after success or failure']
        self.assertEqual(metadata['if'], "always() && inputs.completed_release_tests_run_id == '' && inputs.compiled_app_targets_json == ''")
        self.assertNotIn('NGV_RELEASE_TEST_PRODUCTS_ROOT', metadata['with']['path'])
        self.assertIn('*.json', metadata['with']['path'])
        partial = by_name['Preserve every available native product after failure']
        self.assertEqual(partial['if'], "always() && (failure() || cancelled()) && inputs.completed_release_tests_run_id == '' && inputs.compiled_app_targets_json == '' && env.NGV_RELEASE_TEST_PRODUCTS_ROOT != ''")
        self.assertEqual(partial['with']['path'], '${{ env.NGV_RELEASE_TEST_PRODUCTS_ROOT }}/')
        self.assertTrue(partial['with']['include-hidden-files'])
        for name in ('Upload native compiler products before staging', 'Upload staged runtime products before native tests'):
            self.assertEqual(by_name[name]['with']['if-no-files-found'], 'error')
            self.assertTrue(by_name[name]['with']['include-hidden-files'])
        runtime = by_name['Upload staged runtime products before native tests']['with']['path']
        self.assertIn('runtime-*', runtime)
        self.assertNotIn('compiler-products.zip', runtime)
        self.assertIn('--serialize-app-tests', by_name['Test the exact release configuration']['run'])

    def test_compiled_products_skip_legacy_compilers_but_require_full_new_app_tests_and_pack_verification(self):
        workflow = self.workflow()
        jobs = workflow['jobs']
        steps = {step.get('name'): step for step in jobs['release-build']['steps']}
        legacy = ('Build the exact release test configuration', 'Stage release test runtime inputs',
                  'Test the exact release configuration', 'Build and sign app',
                  'Assemble format packs (.ngvpack + catalog entry)', 'Record signed build before notarization')
        compiled = ('Restore the exact new App compiler products', 'Verify the complete new App and XCTest scope',
                    'Assemble and sign the new App with unchanged retained components',
                    'Record compiled App signed input without invoking a build')
        for selected in ('', 'exact-reviewed-products'):
            with self.subTest(selected=selected):
                for name in legacy:
                    self.assertEqual(condition_enabled(steps[name]['if'], True, True, compiled_targets=selected), not bool(selected))
                for name in compiled:
                    self.assertEqual(condition_enabled(steps[name]['if'], True, True, compiled_targets=selected), bool(selected))
                self.assertFalse(condition_enabled(jobs['bpy-source']['if'], True, True, compiled_targets=selected))
                self.assertEqual(condition_enabled(jobs['release-tests']['if'], True, True, compiled_targets=selected), not bool(selected))
                self.assertEqual(condition_enabled(jobs['release-build']['if'], True, True, compiled_targets=selected), bool(selected))
                if selected:
                    self.assertTrue(condition_enabled(jobs['release-build']['if'], True, True,
                        needs_results={'bpy-source': 'skipped'}, ancestry_success=False, compiled_targets=selected))
        names = [step.get('name') for step in jobs['release-build']['steps']]
        self.assertLess(names.index(compiled[1]), names.index(compiled[2]))
        self.assertNotIn('continue-on-error', steps[compiled[1]])
        retention = steps['Record all available compiled App assembly outputs without qualifying partial products']
        self.assertEqual(retention['if'], "always() && inputs.compiled_app_targets_json != ''")
        self.assertLess(names.index(compiled[3]), names.index(retention['name']))
        signing_upload = steps['Preserve original signing inputs and the complete new App assembly receipt']
        self.assertIn('${{ runner.temp }}/release-signed-input/', signing_upload['with']['path'])
        for name in ('Preserve original signing inputs and the complete new App assembly receipt',
                'Preserve all original compiled inputs and native execution evidence'):
            upload = steps[name]
            self.assertEqual(upload['if'], "always() && inputs.compiled_app_targets_json != ''")
            self.assertIn('${{ runner.temp }}/compiled-app-release/retained-current-xctest/', upload['with']['path'])
            self.assertTrue(upload['with']['include-hidden-files'])
        partial = steps['Preserve complete new App and symbols plus every partial signed archive after failure']
        self.assertEqual(partial['if'], "always() && (failure() || cancelled()) && inputs.compiled_app_targets_json != ''")
        for path in ('unqualified-app-products.tar', 'assembly-retention.json', 'release-signed-input/',
                '.build/NexGenVideo.app/', '.build/NexGenVideo.dSYM/'):
            self.assertIn(path, partial['with']['path'])
        self.assertTrue(partial['with']['include-hidden-files'])
        pack_steps = {step.get('name'): step for step in jobs['release']['steps']}
        self.assertTrue(condition_enabled(pack_steps['Verify the exact retained stapled format pack']['if'],
            True, True, compiled_targets='exact-reviewed-products'))
        self.assertFalse(condition_enabled(pack_steps['Notarize and staple downloadable format packs']['if'],
            True, True, compiled_targets='exact-reviewed-products'))
        self.assertIn('NGV_SELFTEST_PACK=', pack_steps['Load-test — the SIGNED app actually loads the SIGNED pack from an EXTERNAL dir']['run'])

    def test_engine_resume_preserves_fresh_app_commands_and_failure_propagation(self):
        workflow = self.workflow()
        steps = {step.get("name"): step for step in workflow["jobs"]["release-build"]["steps"]}
        shell = steps["Test the exact release configuration"]["run"]
        for retained, status in ((None, 0), ("", 0), ("41830485668", 0), ("41830485668", 7)):
            with self.subTest(retained=retained, status=status), tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                shim = root / "python3"
                shim.write_text("#!" + sys.executable + "\nimport json, os, sys\n"
                                "with open(os.environ['ARG_LOG'], 'a') as f: f.write(json.dumps(sys.argv[1:])+'\\n')\n"
                                "sys.exit(int(os.environ['TEST_STATUS']) if sys.argv[1].endswith('run_macos_tests.py') else 0)\n")
                shim.chmod(0o755)
                environment = dict(os.environ, PATH=str(root) + os.pathsep + os.environ["PATH"],
                                   ARG_LOG=str(root / "args.jsonl"), TEST_STATUS=str(status),
                                   RELEASE_ENGINE_RUN=retained or "", RUNNER_TEMP=str(root / "runtime with spaces"),
                                   NGV_SWIFTPM_CACHE_PATH="dependency cache with spaces")
                if retained is None:
                    environment.pop("RELEASE_ENGINE_RUN", None)
                result = subprocess.run(["bash", "-c", shell], env=environment, cwd=root,
                                        capture_output=True, text=True, timeout=10)
                calls = [json.loads(line) for line in (root / "args.jsonl").read_text().splitlines()]
                expected = ["scripts/run_macos_tests.py", "--cache-path", environment["NGV_SWIFTPM_CACHE_PATH"],
                            "-c", "release", "--scratch-path", environment["RUNNER_TEMP"] + "/release-tests",
                            "--swiftc-flag=-enable-testing", "--serialize-app-tests", "--evidence",
                            environment["RUNNER_TEMP"] + "/release-test-evidence"]
                if retained:
                    expected += ["--retained-release-engine", environment["RUNNER_TEMP"] + "/release-engine"]
                self.assertEqual(calls[0], expected)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertEqual(len(calls), 1 if status else 2)
                if not status:
                    self.assertEqual(calls[1], ["scripts/verify_swift_test_output.py", "--log", "release-test.log",
                                               "--swift-testing-runs", "2", "--xctest-runs", "2"])

        gate = {step.get("name"): step for step in workflow["jobs"]["release-gate"]["steps"]}
        for changes in ({}, {"ARTIFACT_ONLY": "false"}, {"DRY_RUN": "false"},
                        {"RELEASE_TEST_RUN": "123"}, {"SIGNED_BUILD_RUN": "123"}, {"NOTARY_PROGRESS_RUN": "123"}):
            with self.subTest(changes=changes):
                environment = dict(os.environ, REL_VERSION="1.8.0", ARTIFACT_ONLY="true", DRY_RUN="true",
                                   RELEASE_ENGINE_RUN="41830485668", RELEASE_TEST_RUN="", SIGNED_BUILD_RUN="",
                                   NOTARY_PROGRESS_RUN="")
                environment.update(changes)
                result = subprocess.run(["bash", "-c", gate["Validate release input"]["run"]],
                                        env=environment, capture_output=True, text=True, timeout=5)
                self.assertEqual(result.returncode == 0, not changes, result.stdout + result.stderr)

    def test_all_notary_submissions_use_the_retrying_helper(self):
        workflow = WORKFLOW.read_text()
        bundle = BUNDLE.read_text()

        self.assertNotIn("notarytool submit", workflow)
        self.assertNotIn("notarytool submit", bundle)
        self.assertEqual(workflow.count('scripts/notarize.sh "$PACK_ZIP"'), 1)
        self.assertEqual(bundle.count('"$ROOT/scripts/notarize.sh"'), 2)


if __name__ == "__main__":
    unittest.main()
