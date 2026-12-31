import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import textwrap
import time
import unittest
from pathlib import Path
import test_bpy_runtime_acceptance as scope_fixtures


ROOT = Path(__file__).resolve().parents[1]
WORKFLOWS = ROOT / ".github/workflows"
CI = WORKFLOWS / "ci.yml"
DIAGNOSTIC_ACCEPTANCE = WORKFLOWS / "diagnostic-acceptance.yml"
PR_CHECKS = WORKFLOWS / "pr-checks.yml"
CI_BATCH = WORKFLOWS / "ci-batch.yml"
AUTOMATIC_TRIGGERS = {"push", "pull_request", "pull_request_target", "schedule", "merge_group"}


def triggers(path):
    lines = path.read_text().splitlines()
    keys = []
    for line in lines[lines.index("on:") + 1:]:
        if line and not line.startswith(" "):
            break
        stripped = line.strip()
        if line.startswith("  ") and not line.startswith("   ") and stripped and not stripped.startswith("#"):
            keys.append(stripped.split(":", 1)[0])
    return keys


RC_SOURCE_RUNNER = (
    "${{ github.event_name == 'pull_request' && github.actor == 'iret77' && github.repository == 'iret77/nexgenvideo' && "
    "github.event.pull_request.head.repo.full_name == github.repository && github.base_ref == 'iret77/rc-delivery-base-795' "
    "&& (vars.MACRUNNER_FALLBACK || 'macrunner') || 'ubuntu-24.04' }}"
)
FALLBACK_MAC_RUNNER = "${{ vars.MACRUNNER_FALLBACK || 'macrunner' }}"


def run_commands(text):
    commands = []
    lines = text.splitlines()
    for index, line in enumerate(lines):
        match = re.fullmatch(r"( +)(- )?run:(?: (.*))?", line)
        if not match:
            continue
        first = match[3] or ""
        indent = len(match[1]) + len(match[2] or "")
        if not first.strip() or first.strip().startswith(("|", ">")) and first.strip() not in ("|", "|-", "|+"):
            raise ValueError("Unsupported run body requires an explicit comparison implementation")
        if first.strip() in ("|", "|-", "|+"):
            body = []
            for line in lines[index + 1:]:
                if line.strip() and len(line) - len(line.lstrip()) <= indent:
                    break
                body.append(line)
            commands.append(textwrap.dedent("\n".join(body)).strip())
        else:
            commands.append(first.strip())
    return commands


class CIWorkflowTests(unittest.TestCase):
    def test_workspace_source_reuse_requires_full_composition_and_preserves_dynamic_guards(self):
        text = (WORKFLOWS / 'workspace-ui-acceptance.yml').read_text()
        for section in ('workflow_dispatch:', 'workflow_call:'):
            block = text.split(section, 1)[1].split('\npermissions:', 1)[0]
            self.assertIn('verified_pr_run_id:', block)
            self.assertIn('runtime_source_sha:', block)
        source = text.split('  source:\n', 1)[1].split('  build:\n', 1)[0]
        self.assertLess(source.index('Bind complete original PR source checks'), source.index('Verify case isolation'))
        self.assertIn('scripts/verified_pr_source_checks.py prepare --run-id "$NGV_PR_SOURCE_RUN"', source)
        self.assertIn('native-source-checks/receipt.json', source)
        self.assertIn('path: ${{ runner.temp }}/native-source-checks/*', source)
        steps = re.split(r'(?m)^      - ', source)
        subset = [step for step in steps if 'unittest discover' in step or 'run: python3 scripts/lint_app_theme.py' in step]
        self.assertGreater(len(subset), 20)
        for step in subset:
            self.assertIn("if: inputs.verified_pr_run_id == ''", step)
        plan = next(step for step in steps if step.startswith('name: Validate, select and assign'))
        distribution = next(step for step in steps if step.startswith('name: Require distributable'))
        self.assertNotIn('if:', plan); self.assertNotIn('if:', distribution)
        runtime = text.split('  runtime:\n', 1)[1].split('  acceptance:\n', 1)[0]
        for flag in ('--product-source', '--source-proof', '--source-proof-sha', '--source-run', '--source-artifact'):
            self.assertIn(flag, runtime)
        self.assertIn('pull-requests: read', text)
        self.assertNotIn('continue-on-error', text)
        composite = (ROOT / '.github/actions/prepare-native-runtime/action.yml').read_text()
        self.assertIn('scripts/workspace_native_ci.py verify-runtime', composite)
        self.assertIn('= "$EXPECTED_APP_SOURCE"', composite)
        self.assertNotIn('= "$GITHUB_SHA"', composite)
        self.assertIn('"$ACTUAL_APP_TREE" = "$EXPECTED_APP_TREE"', composite)

    def test_multiline_command_comparison_observes_real_body_and_nested_indentation(self):
        block = "        run: |\n          for manifest in plugins/*.json; do\n            validate original\n          done\n      - name: next\n        run: echo next\n"
        commands = run_commands(block)
        self.assertEqual(commands, ["for manifest in plugins/*.json; do\n  validate original\ndone", "echo next"])
        self.assertNotEqual(commands, run_commands(block.replace("validate original", "validate changed")))
        self.assertNotIn("", commands)
        for marker in ("|", "|-", "|+"):
            for header in ("        run:", "      - run:"):
                text = block.replace("        run: |", header + " " + marker)
                self.assertEqual(run_commands(text), commands)
        self.assertEqual(run_commands("      - run: echo direct\n"), ["echo direct"])
        for marker in (">", ">-", ">+", "|2", "|-2", ""):
            with self.assertRaises(ValueError):
                run_commands(block.replace("run: |", "run: " + marker))
        with self.assertRaises(ValueError):
            run_commands(block.replace("run: |", "run:"))

    def test_ui_render_diagnostics_upload_on_failure_without_qualifying_partial_captures(self):
        job = CI.read_text().split("  ui_render:\n", 1)[1].split("  bpy-source:\n", 1)[0]
        render = job.split("      - name: Render Agent UI specification\n", 1)[1].split("      - name:", 1)[0]
        for renderer in ("render_agent_chat_spec.py", "render_generation_batch_review_spec.py", "render_workbench_reference.py"):
            self.assertEqual(render.count(f"python3 scripts/{renderer} --output"), 1)
        self.assertNotIn("continue-on-error", job)
        success = job.split("      - name: Upload Agent UI render evidence\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("name: agent-chat-spec-${{ github.run_id }}", success)
        self.assertNotIn("if: always()", success)
        diagnostic = job.split("      - name: Upload Agent UI renderer diagnostics\n", 1)[1]
        self.assertIn("if: always()", diagnostic)
        self.assertIn("name: agent-ui-render-diagnostics-${{ github.run_id }}-a${{ github.run_attempt }}", diagnostic)
        for path in ("agent-chat-spec/diagnostics", "agent-chat-spec/*.png", "workbench-reference/diagnostics", "workbench-reference/*.png"):
            self.assertIn("${{ runner.temp }}/" + path, diagnostic)
        self.assertIn("if-no-files-found: error", diagnostic)
        self.assertIn("retention-days: 14", diagnostic)

    def test_bpy_host_crash_cleanup_rejects_an_orphan_in_the_first_mode(self):
        workflow = (WORKFLOWS / "bpy-runtime-acceptance.yml").read_text()
        step = workflow.split("      - name: Prove pre-lease and post-exec host-crash cleanup\n", 1)[1]
        step = step.split("      - name:", 1)[0]
        run = textwrap.dedent(step.split("        run: |\n", 1)[1])
        cases = ((True, False, False, False, False), (False, False, False, False, False),
                 (False, True, False, False, False), (False, False, True, False, False),
                 (False, False, False, True, False), (False, False, False, False, True))
        for orphan, ordinary_failure, capture_orphan, capture_failure, scope_failure in cases:
            with self.subTest(first_mode_orphan=orphan, ordinary_failure=ordinary_failure,
                              capture_orphan=capture_orphan, capture_failure=capture_failure, scope_failure=scope_failure), \
                 tempfile.TemporaryDirectory() as directory:
                root = Path(directory)
                (root / "scope-events.json").write_text(json.dumps(scope_fixtures.StorageScopeProofTests().events()))
                app = root / "relocated/NexGenVideo.app/Contents/MacOS/NexGenVideo"
                app.parent.mkdir(parents=True)
                app.write_text(textwrap.dedent("""\
                    #!/usr/bin/env python3
                    import json, os, signal, uuid
                    from pathlib import Path
                    mode = os.environ["NGV_SELFTEST_BPY_HOST_CRASH"]
                    with open(os.environ["FAKE_APP_CALLS"], "a") as calls:
                        calls.write(mode + "\\n")
                    Path(os.environ["FAKE_MODE"]).write_text(mode + "\\n")
                    if os.environ["FAKE_ORDINARY_FAILURE"] == "1":
                        raise SystemExit(1)
                    proof = dict(schema=1, mode=mode, state="running", pid=os.getpid(),
                                 sourceSHA=os.environ["EXPECTED_SOURCE"], jobID=str(uuid.uuid4()),
                                 supervisorPID=100000000)
                    if mode == "before-authorization":
                        proof["authorizationID"] = str(uuid.uuid4())
                    else:
                        proof["workerPID"] = 100000001
                    Path(os.environ["NGV_SELFTEST_BPY_HOST_CRASH_EVIDENCE"]).write_text(json.dumps(proof))
                    os.kill(os.getpid(), signal.SIGKILL)
                    """))
                (root / "scripts").mkdir()
                shutil.copyfile(ROOT / "scripts/bpy_runtime_acceptance.py", root / "scripts/bpy_runtime_acceptance_impl.py")
                for name in ("run_macos_tests.py", "isolated_test_home.py", "file_dialog_ui.py", "verify_swift_test_output.py"):
                    shutil.copyfile(ROOT / "scripts" / name, root / "scripts" / name)
                (root / "scripts/bpy_runtime_acceptance.py").write_text(textwrap.dedent("""\
                    from contextlib import contextmanager
                    import json, os
                    from pathlib import Path
                    import bpy_runtime_acceptance_impl as harness

                    @contextmanager
                    def macos_log_fixture(output):
                        def record(event):
                            with open(os.environ["FAKE_CAPTURE_CALLS"], "a") as calls:
                                calls.write(event + ":" + output.name + "\\n")
                        record("enter")
                        if os.environ["FAKE_CAPTURE_FAILURE"] == "1":
                            raise AssertionError("synthetic macOS log startup failure")
                        try:
                            yield
                        finally:
                            record("exit")
                            process = json.loads((output / "process.json").read_text())
                            events = json.loads(Path(os.environ["FAKE_SCOPE_EVENTS"]).read_text())
                            for event in events:
                                if event["processID"] == 123:
                                    event["processID"] = process["pid"]
                                event["processImagePath"] = event["processImagePath"].replace(
                                    "/fixture", str(Path(os.environ["RUNNER_TEMP"]) / "relocated"))
                                if os.environ["FAKE_SCOPE_FAILURE"] == "1":
                                    event["eventMessage"] = event["eventMessage"].replace("errno=1", "errno=0")
                            (output / "open-events.ndjson").write_text("\\n".join(json.dumps(event) for event in events))

                    harness.capture_open_logs = macos_log_fixture
                    harness.main()
                    """))
                app.chmod(0o755)
                binary = root / "bin"
                binary.mkdir()
                pgrep = binary / "pgrep"
                pgrep.write_text(textwrap.dedent("""\
                    #!/bin/bash
                    set -euo pipefail
                    if [[ "$*" == *"/usr/bin/log stream"* ]]; then
                      [ "$FAKE_CAPTURE_ORPHAN" = 1 ] && [ "$(cat "$FAKE_MODE")" = before-authorization ]
                      exit $?
                    fi
                    if [ "$FAKE_FIRST_ORPHAN" = 1 ] && [ "$(cat "$FAKE_MODE")" = before-authorization ]; then
                      exit 0
                    fi
                    exit 1
                    """))
                pgrep.chmod(0o755)
                sleep = binary / "sleep"
                sleep.write_text("#!/bin/sh\nexit 0\n")
                sleep.chmod(0o755)
                env = dict(os.environ, RUNNER_TEMP=str(root), PATH=str(binary) + os.pathsep + os.environ["PATH"],
                           FAKE_APP_CALLS=str(root / "calls"), FAKE_MODE=str(root / "mode"),
                           FAKE_CAPTURE_CALLS=str(root / "capture-calls"),
                           FAKE_CAPTURE_ORPHAN="1" if capture_orphan else "0",
                           FAKE_CAPTURE_FAILURE="1" if capture_failure else "0",
                           FAKE_SCOPE_EVENTS=str(root / "scope-events.json"), FAKE_SCOPE_FAILURE="1" if scope_failure else "0",
                           FAKE_FIRST_ORPHAN="1" if orphan else "0", EXPECTED_SOURCE="a" * 40,
                           FAKE_ORDINARY_FAILURE="1" if ordinary_failure else "0",
                           NGV_BPY_DIAGNOSTIC_DEADLINE=str(time.time() + 1200))
                result = subprocess.run(
                    ["bash", "--noprofile", "--norc", "-c", run], cwd=root, env=env,
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=10,
                )
                failed = orphan or ordinary_failure or capture_orphan or capture_failure or scope_failure
                self.assertEqual(result.returncode, 1 if failed else 0, result.stdout)
                expected = [] if capture_failure else ["before-authorization"] if failed else ["before-authorization", "after-authorization"]
                actual = (root / "calls").read_text().splitlines() if (root / "calls").exists() else []
                self.assertEqual(actual, expected)
                captures = (["enter:host-crash-before-authorization"] if capture_failure else
                            [event + ":host-crash-" + mode for mode in expected for event in ("enter", "exit")])
                self.assertEqual((root / "capture-calls").read_text().splitlines(), captures)
                if orphan:
                    self.assertIn("orphan bpy process after before-authorization", result.stdout)
                if ordinary_failure:
                    self.assertIn("host probe failed before its crash was armed", result.stdout)
                if capture_orphan:
                    self.assertIn("orphan open diagnostic capture after before-authorization", result.stdout)
                if capture_failure:
                    self.assertIn("synthetic macOS log startup failure", result.stdout)
                if scope_failure:
                    self.assertIn("mount accessible before bookmark scope", result.stdout)

    def test_merge_gate_requires_every_selected_job(self):
        text = CI.read_text().split("  merge_gate:\n", 1)[1]
        code = text.split("          python3 - <<'PYTHON'\n", 1)[1].split("          PYTHON", 1)[0]
        code = "\n".join(line[10:] for line in code.splitlines())
        for required in (True, False):
            needs = {
                "source_gate": {"result": "success", "outputs": {
                    key: str(required).lower() for key in ("build_required", "bundle_required", "ui_required")
                }},
                **{job: {"result": "success" if required else "skipped"}
                   for job in ("build_test", "ui_render", "diagnostic-startup", "bpy-source", "bpy-runtime")},
            }
            def check():
                return subprocess.run([sys.executable, "-c", code], env={**os.environ, "NEEDS_JSON": json.dumps(needs)}, capture_output=True)
            self.assertEqual(check().returncode, 0)
            for job in needs:
                previous = needs[job]["result"]
                unexpected = "skipped" if required or job == "source_gate" else "success"
                for result in ("failure", "cancelled", unexpected):
                    with self.subTest(required=required, job=job, result=result):
                        needs[job]["result"] = result
                        self.assertNotEqual(check().returncode, 0)
                needs[job]["result"] = previous
            needs["source_gate"]["outputs"].pop("bundle_required")
            self.assertNotEqual(check().returncode, 0)

    def test_debug_bundle_reuses_the_build_job_and_keeps_load_checks(self):
        text = CI.read_text()
        build = text.split("  build_test:\n", 1)[1].split("  diagnostic-startup:\n", 1)[0]
        self.assertIn("--build-tests", build)
        self.assertIn("scripts/bundle.sh debug", build)
        self.assertIn("scripts/assemble_ngvpack.sh", build)
        self.assertIn("NGV_SELFTEST_PACK=", build)
        self.assertIn("NGV_SELFTEST_EXPECT_ENGINE_INCOMPATIBLE=1", build)
        self.assertIn("NGV_SELFTEST_EXPECT_APP_INCOMPATIBLE=1", build)
        self.assertIn("scripts/relaunch_selftest.sh", build)
        self.assertNotIn("render_agent_chat_spec.py", build)
        self.assertNotIn("pull_request:", (ROOT / ".github/workflows/bundle.yml").read_text())

    def test_native_export_actions_run_for_pr_bundle_and_signed_release(self):
        ci = CI.read_text()
        startup = ci.split("  diagnostic-startup:\n", 1)[1].split("  merge_gate:\n", 1)[0]
        self.assertIn("runs-on: macrunner", startup)
        self.assertIn("name: NexGenVideo-app", startup)
        self.assertIn("scripts/export_actions_acceptance.py candidate/NexGenVideo.app", startup)
        self.assertIn("evidence/export-actions.json", startup)
        self.assertIn("if: always()", startup)

        release = DIAGNOSTIC_ACCEPTANCE.read_text()
        self.assertIn("runs-on: macrunner", release)
        self.assertIn("scripts/export_actions_acceptance.py NexGenVideo.app", release)
        self.assertIn("evidence/export-actions.json", release)

    def test_generation_review_is_independent_and_uses_the_same_immutable_runtime(self):
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        self.assertNotIn("  batch-review:\n", workspace)
        lanes = workspace.split("\n  acceptance:\n", 1)[1].split("\n  qualification:\n", 1)[0]
        self.assertIn("needs: [source, runtime]", lanes)
        self.assertIn("runs-on: " + FALLBACK_MAC_RUNNER, lanes)
        self.assertIn("uses: ./.github/actions/prepare-native-runtime", lanes)
        self.assertIn("identity-sha: ${{ needs.runtime.outputs.identity_sha }}", lanes)
        self.assertIn("scripts/workspace_native_ci.py run-lane", lanes)
        self.assertNotIn("continue-on-error", lanes)
        runner = (ROOT / "scripts/workspace_native_ci.py").read_text()
        entry = runner.split("def run_entry(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn("scripts/workspace_native_case.py", entry)
        self.assertIn("'defaults', 'write', '-g', 'AppleKeyboardUIMode', '-int', '2'", entry)
        self.assertLess(entry.index("if case == 'generationbatch':"), entry.index("AppleKeyboardUIMode"))
        self.assertIn("archive_evidence(evidence, identity_file, case, float(scale)", entry)
        driver = (ROOT / "scripts/workspace_native_case.py").read_text()
        self.assertIn("NGV_SELFTEST_GENERATION_BATCH_REVIEW", driver)
        self.assertIn("SELFTEST_GENERATION_BATCH_REVIEW_OK", driver)
        self.assertIn("process.wait(timeout=BATCH_LIMIT_SECONDS)", driver)

    def test_workspace_jobs_outlast_the_runtime_restore_and_their_inner_native_limits(self):
        import math
        import export_recovery_acceptance as export
        import generation_recovery_acceptance as generation
        import workspace_native_ci as native
        from workspace_native_case import BATCH_LIMIT_SECONDS, SECTION_TIMEOUT_SECONDS, timeout_for
        from workspace_ui_acceptance import ALL_CASES
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        def job(name, following):
            return workspace.split("\n  " + name + ":\n", 1)[1].split("\n  " + following + ":\n", 1)[0]
        def minutes(block):
            return int(re.search(r"^    timeout-minutes: (\d+)$", block, re.MULTILINE).group(1))
        # Largest retained runtime download observed on macrunner: 873 s for 1.68 GB; teardown is terminate plus kill.
        restore, setup, teardown, install = 45, 8, 20, 20
        self.assertGreater(restore * 60, 2 * 873)
        limits = {case: timeout_for(case) + teardown for case in ALL_CASES}
        limits["generationrecovery"] = len(generation.STAGES) * (generation.STAGE_LIMIT_SECONDS + teardown)
        limits["exportrecovery"] = export.PREPARE_LIMIT_SECONDS + export.STAGE_LIMIT_SECONDS + len(export.STAGES) * teardown \
            + (len(export.STAGES) - 1) * native.DIALOG_SESSION_SECONDS
        limits["generationbatch"] = BATCH_LIMIT_SECONDS + teardown
        lanes = job("acceptance", "qualification")
        self.assertIn("      - uses: ./.github/actions/prepare-native-runtime\n        timeout-minutes: %d\n" % restore, lanes)
        self.assertIn("    timeout-minutes: ${{ matrix.timeout }}\n", lanes)
        self.assertIn("matrix: ${{ fromJSON(needs.source.outputs.lanes) }}", lanes)
        for args in [("all",), ("all", "filmreview,performance,generationbatch"), ("hoststates",)]:
            plan = native.native_plan(*args)
            for lane in plan["lanes"]:
                with self.subTest(plan=args, lane=lane["lane"]):
                    inner = 0
                    for row in lane["entries"]:
                        # A section runs in its own process with the section limit; every other entry with its case's.
                        limit = SECTION_TIMEOUT_SECONDS + teardown if row.get("section") else limits[row["case"]]
                        # The lane's own per-entry guard never cuts an entry before its inner limit and teardown.
                        self.assertEqual(native.inner_limit(row["case"], row.get("section")), limit)
                        inner += limit + (install * 60 if row["case"] in {"filmreview", "performance"} else 0)
                    self.assertGreaterEqual(lane["timeoutMinutes"], restore + setup + math.ceil(inner / 60) + 2)
                    self.assertEqual(native.lane_matrix(plan)["include"][plan["lanes"].index(lane)]["timeout"], lane["timeoutMinutes"])
        runtime = job("runtime", "acceptance")
        self.assertIn("      - name: Download and require the exact GitHub artifact digest\n        timeout-minutes: %d\n" % restore, runtime)
        self.assertGreater(minutes(runtime), restore + setup)

    def test_workspace_unit_regressions_are_optional_filtered_and_staged(self):
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        for trigger in ("workflow_dispatch", "workflow_call"):
            inputs = workspace.split(f"  {trigger}:\n", 1)[1].split("\n\n", 1)[0].split("  workflow_call:", 1)[0]
            self.assertIn("unit_test_filter:", inputs)
            self.assertIn("type: string", inputs)
            self.assertIn("default: ''", inputs)
        build = workspace.split("  build:\n", 1)[1].split("  runtime:\n", 1)[0]
        self.assertLess(build.index("name: Build acceptance app"), build.index("name: Run selected unit regressions"))
        selected = build.split("      - name: Run selected unit regressions\n", 1)[1]
        self.assertIn("if: inputs.unit_test_filter != ''", selected)
        self.assertIn("NGV_UNIT_TEST_FILTER: ${{ inputs.unit_test_filter }}", selected)
        run = selected.split("        run: |\n", 1)[1].split("      - name:", 1)[0]
        self.assertNotIn("${{", run)
        self.assertLess(run.index("--build-tests"), run.index("scripts/stage_test_runtime.sh debug"))
        self.assertLess(run.index("scripts/stage_test_runtime.sh debug"), run.index("scripts/run_macos_tests.py"))
        self.assertIn('python3 scripts/run_macos_tests.py --cache-path "$NGV_SWIFTPM_CACHE_PATH"', run)
        self.assertIn('--filter "$NGV_UNIT_TEST_FILTER" --evidence "$RUNNER_TEMP/workspace-unit-tests"', run)
        self.assertIn('name: workspace-unit-tests-${{ github.run_id }}', selected)
        self.assertNotIn("scripts/bundle.sh", run)

    def test_workspace_native_acceptance_keeps_the_uploaded_app_after_unit_failure(self):
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        build = workspace.split("  build:\n", 1)[1].split("  runtime:\n", 1)[0]
        runtime = workspace.split("  runtime:\n", 1)[1].split("  acceptance:\n", 1)[0]
        self.assertLess(build.index("name: Build acceptance app"), build.index("name: Upload acceptance app"))
        self.assertLess(build.index("name: Upload acceptance app"), build.index("name: Upload acceptance app receipts"))
        self.assertLess(build.index("name: Upload acceptance app receipts"), build.index("name: Run selected unit regressions"))
        self.assertIn("app_artifact_id: ${{ steps.upload_app.outputs.artifact-id }}", build)
        self.assertIn("receipts_artifact_id: ${{ steps.upload_receipts.outputs.artifact-id }}", build)
        self.assertIn("steps.upload_receipts.outputs.artifact-id != ''", build)
        receipts = build.split("      - name: Upload acceptance app receipts\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("name: workspace-ui-receipts", receipts)
        self.assertIn("${{ runner.temp }}/workspace-transfer/workspace-ui-input.json", receipts)
        self.assertIn("${{ runner.temp }}/workspace-transfer/bpy-source-receipt.json", receipts)
        self.assertNotIn("workspace-ui.tar.gz", receipts)
        self.assertIn("needs.build.outputs.app_ready == 'true'", runtime)
        self.assertIn("NGV_RUNTIME_ARTIFACT_ID: ${{ needs.build.outputs.app_artifact_id }}", runtime)
        self.assertIn("NGV_RUNTIME_RECEIPTS_ID: ${{ needs.build.outputs.receipts_artifact_id }}", runtime)
        self.assertIn('--receipts-artifact-id "$NGV_RUNTIME_RECEIPTS_ID"', runtime)
        self.assertIn("scripts/workspace_native_ci.py download-runtime", runtime)
        self.assertIn("identity_sha: ${{ steps.prepare.outputs.identity_sha256 }}", runtime)
        self.assertNotIn("continue-on-error", build)

    def test_workspace_build_validates_the_bpy_source_pair_alongside_the_compile(self):
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        self.assertNotIn("bpy-qualified-source.yml", workspace)
        self.assertNotIn("managed-bpy-source-receipt-", workspace)
        build = workspace.split("\n  build:\n", 1)[1].split("\n  runtime:\n", 1)[0]
        self.assertIn("    needs: source\n", build)
        order = ["name: Acquire and validate the original qualified bpy source alongside the compile",
                 "name: Stage verified runtime", "name: Compile the acceptance app products",
                 "name: Require the fully validated original bpy source pair", "name: Build acceptance app"]
        self.assertEqual([build.index(name) for name in order], sorted(build.index(name) for name in order))
        start = build.split(order[0], 1)[1].split("      - name:", 1)[0]
        self.assertIn("nohup python3 scripts/workspace_native_ci.py acquire-source .build/bpy-source", start)
        self.assertIn("< /dev/null &", start)
        wait = build.split(order[3], 1)[1].split("      - name:", 1)[0]
        self.assertRegex(wait, r"(?m)^        timeout-minutes: \d+$")
        self.assertIn("scripts/workspace_native_ci.py wait-source", wait)
        self.assertIn('swift build --cache-path "$NGV_SWIFTPM_CACHE_PATH" -c debug', build.split(order[2], 1)[1].split("      - name:", 1)[0])
        self.assertIn("cp .build/bpy-source/bpy-source-receipt.json", build.split(order[4], 1)[1])
        runner = (ROOT / "scripts/workspace_native_ci.py").read_text()
        acquire = runner.split("def acquire_source(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn("consume_bpy_distributable_source.py", acquire)
        self.assertNotIn("--receipt", acquire)
        self.assertIn("verify_bpy_distributable_source.py", acquire)
        self.assertLess(acquire.index("consume_bpy_distributable_source.py"), acquire.index("verify_bpy_distributable_source.py"))
        self.assertIn("timeout=SOURCE_LIMIT_SECONDS", acquire)
        waiter = runner.split("def wait_source(", 1)[1].split("\ndef ", 1)[0]
        self.assertIn("record.get('exitCode') == 0", waiter)

    def test_workspace_case_and_scale_are_validated_before_any_native_launch(self):
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        source = workspace.split("  source:\n", 1)[1].split("  build:\n", 1)[0]
        self.assertIn("scripts/workspace_native_ci.py plan", source)
        self.assertIn("test_workspace_native_ci.py", source)
        self.assertIn("test_generation_batch_busy_evidence.py", source)
        self.assertIn("NGV_ACCEPTANCE_CASE: ${{ inputs.acceptance_case }}", source)
        self.assertIn("lanes: ${{ steps.plan.outputs.lanes }}", source)
        native = workspace.split("\n  acceptance:\n", 1)[1].split("\n  qualification:\n", 1)[0]
        self.assertIn("needs: [source, runtime]", native)
        self.assertIn("max-parallel: 2", native)
        self.assertIn("fail-fast: false", native)
        self.assertIn("matrix: ${{ fromJSON(needs.source.outputs.lanes) }}", native)
        self.assertIn("name: Native lane ${{ matrix.lane }}", native)
        self.assertIn('--lane "$NGV_NATIVE_LANE" --entries "$NGV_NATIVE_ENTRIES"', native)
        self.assertIn('--plan "$RUNNER_TEMP/native-identity/plan.json"', native)
        self.assertIn('--identity "$NGV_NATIVE_IDENTITY_FILE" --identity-sha "$NGV_NATIVE_IDENTITY_SHA"', native)
        upload = native.split("      - uses: actions/upload-artifact@v4\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("name: native-lane-${{ matrix.lane }}-a${{ github.run_attempt }}", upload)
        self.assertIn("if: ${{ always() && steps.runtime.outcome == 'success' }}", upload)
        self.assertIn("compression-level: 0", upload)
        self.assertIn("if: matrix.dialog", native)
        self.assertIn("if: matrix.bible", native)
        self.assertNotIn("/evidence/scale-*", native)
        gate = workspace.split("\n  qualification:\n", 1)[1]
        self.assertIn("needs: [source, runtime, acceptance]", gate)
        self.assertIn("scripts/workspace_native_ci.py summary", gate)
        self.assertIn('"$NGV_NATIVE_IDENTITY_SHA" --remote', gate)
        self.assertIn("GH_TOKEN: ${{ github.token }}", gate)
        self.assertNotIn("pattern: native-evidence-*", gate)
        self.assertIn("cancel-in-progress: false", workspace)

    def test_only_source_checks_start_automatically(self):
        allowed = {PR_CHECKS, WORKFLOWS / "ci-lint.yml"}
        for path in sorted(WORKFLOWS.glob("*.yml")):
            automatic = set(triggers(path)) & AUTOMATIC_TRIGGERS
            with self.subTest(workflow=path.name):
                self.assertEqual(automatic, {"pull_request"} if path in allowed else set())
        for path in sorted(allowed):
            with self.subTest(workflow=path.name):
                text = path.read_text()
                header = text.split("jobs:", 1)[0].splitlines()
                self.assertFalse(any(line.strip().startswith(("paths:", "paths-ignore:")) for line in header))
                runners = [line.split(":", 1)[1].strip() for line in text.splitlines()
                           if line.strip().startswith("runs-on:")]
                # PR Checks adds the Linux flow data scope, the owner-only Flow Data job and its time budget report.
                self.assertEqual(runners, [RC_SOURCE_RUNNER, "ubuntu-24.04", FALLBACK_MAC_RUNNER, "ubuntu-24.04"]
                                 if path == PR_CHECKS else [RC_SOURCE_RUNNER])
                self.assertNotIn("uses: ./.github/workflows/", text)

    def test_every_macos_job_uses_macrunner(self):
        for path in sorted(WORKFLOWS.glob("*.yml")):
            lines = path.read_text().splitlines()
            for index, line in enumerate(lines):
                if not line.strip().startswith("runs-on:"):
                    continue
                runner = line.split(":", 1)[1].strip()
                with self.subTest(workflow=path.name, line=index + 1):
                    self.assertIn(runner, {"ubuntu-24.04", FALLBACK_MAC_RUNNER, RC_SOURCE_RUNNER} if path.name in {"pr-checks.yml", "ci-lint.yml"}
                                  else {"ubuntu-24.04", FALLBACK_MAC_RUNNER} if path.name == "workspace-ui-acceptance.yml"
                                  else {"ubuntu-24.04", "macrunner", FALLBACK_MAC_RUNNER} if path.name in {"release.yml", "diagnostic-acceptance.yml"} else {"ubuntu-24.04", "macrunner"})

    def test_pull_request_check_mirrors_the_ci_light_job(self):
        light = CI.read_text().split("  source_gate:\n", 1)[1].split("\n  ui_render:\n", 1)[0]
        pr = PR_CHECKS.read_text().split("jobs:", 1)[1]
        self.assertIn("    name: Light Checks\n", light)
        self.assertIn("    name: Light Checks\n", pr)
        commands = run_commands(pr.split("      - name: Identify changed optimized app inputs", 1)[0])
        self.assertTrue(commands)
        for command in commands:
            with self.subTest(command=command):
                self.assertIn(command, run_commands(light))
        # The tooling suite starts in the background beside the compile, with the exact CI command.
        suite = "python3 -m unittest discover -s scripts -p 'test_*.py' -v"
        self.assertIn(suite, run_commands(light))
        start = pr.split("      - name: Start CI and fixture tooling\n", 1)[1].split("\n      - ", 1)[0]
        # The step shell runs with -e: the status must be captured, and the function must run in the background.
        self.assertIn("            " + suite + ' > "$RUNNER_TEMP/fixture-tooling.log" 2>&1 || status=$?\n', start)
        self.assertIn('echo "$status" > "$RUNNER_TEMP/fixture-tooling.status.partial"', start)
        self.assertTrue(start.rstrip().endswith("tooling < /dev/null > /dev/null 2>&1 &"))
        self.assertIn("HOME: ${{ runner.temp }}/nexgenvideo-test-home", start)
        self.assertLess(pr.index("- name: Start CI and fixture tooling"), pr.index("- name: Compile the optimized app"))
        self.assertLess(pr.index("- name: Compile the optimized app"), pr.index("- name: Verify CI and fixture tooling"))
        verify = pr.split("      - name: Verify CI and fixture tooling\n", 1)[1].split("\n      - name:", 1)[0]
        self.assertIn('exit "$(cat "$status")"', verify)

    def test_delivery_pr_compiles_the_optimized_app_when_its_inputs_change(self):
        pr = PR_CHECKS.read_text()
        self.assertIn('git diff --exit-code --quiet "$BASE_SHA" HEAD -- Sources Engine Package.swift Package.resolved', pr)
        steps = pr.split("      - name: Compile the optimized app\n", 1)[1].split("\n      - name:", 1)[0]
        self.assertIn("if: steps.app_inputs.outputs.changed == 'true'", steps)
        # One scheduler job (PR #820); the scratch path stays outside the checkout the tooling suite reads.
        self.assertIn('swift build --cache-path "$NGV_SWIFTPM_CACHE_PATH" --scratch-path "$RUNNER_TEMP/pr-release-build" '
                      '--jobs 1 -c release --target NexGenVideo || status=$?', steps)
        self.assertIn("kern.memorystatus_vm_pressure_level", steps)
        self.assertIn('exit "$status"', steps)

    def test_ci_batch_is_the_manual_heavy_entry_point(self):
        text = CI_BATCH.read_text()
        self.assertEqual(triggers(CI_BATCH), ["workflow_dispatch"])
        self.assertIn("cancel-in-progress: false", text)
        called = [line.split("./.github/workflows/", 1)[1].strip()
                  for line in text.splitlines() if "uses: ./.github/workflows/" in line]
        self.assertEqual(
            set(called),
            {"ci.yml", "chat-hang-replay.yml", "recorded-hang-replay.yml",
             "signing-preflight.yml", "workspace-ui-acceptance.yml", "private-example-analysis.yml",
             "external-gui-acceptance.yml", "settings-owner-acceptance.yml", "smart-search-owner-acceptance.yml",
             "bpy-source-closure.yml", "bpy-runtime-acceptance.yml"},
        )
        for name in called:
            with self.subTest(workflow=name):
                self.assertIn("workflow_call", triggers(WORKFLOWS / name))
        analysis = text.split("  musicvideo-analysis-acceptance:\n", 1)[1]
        self.assertIn("needs: [validate, ci]", analysis)
        self.assertIn(
            "if: ${{ !cancelled() && needs.validate.result == 'success' && needs.ci.result == 'success' && needs.validate.outputs.mode == 'initial' && inputs.musicvideo_analysis_acceptance }}",
            analysis,
        )
        self.assertIn(
            "runtime_artifact: workspace-ui-app",
            analysis,
        )
        self.assertIn("NGV_GHCR_TOKEN: ${{ secrets.NGV_GHCR_TOKEN }}", analysis)
        validation = text.split("  validate:\n", 1)[1].split("  ci:\n", 1)[0]
        code = validation.split("          python3 - <<'PYTHON'\n", 1)[1].split("          PYTHON", 1)[0]
        code = "\n".join(line[10:] for line in code.splitlines())
        defaults = {"NGV_MODE": "initial", "NGV_FOLLOWUP": "none", "NGV_RUNTIME_RUN": "",
                    "NGV_SETTINGS_SCOPE": "all", "NGV_INTERFACE_SCALE": "all", "NGV_QUALIFICATION_RUN": "",
                    "NGV_SOURCE_RUN": "", "NGV_VERIFIED_PR": "", "NGV_RELEASE_BINDING": ""}
        valid = [({}, "initial"),
                 ({"NGV_VERIFIED_PR": "123"}, "initial"),
                 ({"NGV_MODE": "followup", "NGV_FOLLOWUP": "externalgui",
                   "NGV_RUNTIME_RUN": "123", "NGV_INTERFACE_SCALE": "1.25"}, "followup"),
                 ({"NGV_MODE": "followup", "NGV_FOLLOWUP": "settings",
                   "NGV_RUNTIME_RUN": "123", "NGV_SETTINGS_SCOPE": "settings100"}, "followup"),
                 ({"NGV_MODE": "followup", "NGV_FOLLOWUP": "smartsearch",
                   "NGV_RUNTIME_RUN": "123"}, "followup"),
                 ({"NGV_MODE": "followup", "NGV_FOLLOWUP": "bpy",
                   "NGV_RUNTIME_RUN": "123"}, "followup"),
                 ({"NGV_MODE": "qualification"}, "qualification"),
                 ({"NGV_MODE": "qualification", "NGV_QUALIFICATION_RUN": "123"}, "qualification"),
                 ({"NGV_MODE": "qualification", "NGV_SOURCE_RUN": "456"}, "qualification"),
                 ({"NGV_MODE": "qualification", "NGV_SOURCE_RUN": "456",
                   "NGV_QUALIFICATION_RUN": "123"}, "qualification")]
        followup = {"NGV_MODE": "followup", "NGV_FOLLOWUP": "externalgui", "NGV_RUNTIME_RUN": "123"}
        valid += [({"NGV_MODE": "followup", "NGV_FOLLOWUP": "settings", "NGV_RUNTIME_RUN": "123",
                    "NGV_SETTINGS_SCOPE": scope}, "followup")
                  for scope in ("all", "settings125", "settings150")]
        signed_settings = {"NGV_MODE": "followup", "NGV_FOLLOWUP": "settings", "NGV_RUNTIME_RUN": "123",
                           "NGV_SETTINGS_SCOPE": "settings150", "NGV_VERIFIED_PR": "456",
                           "NGV_RELEASE_BINDING": json.dumps({"runID": 123})}
        valid.append((signed_settings, "followup"))
        invalid = [{"NGV_MODE": ""}, {"NGV_MODE": "unknown"}, {"NGV_MODE": "followup"},
                   *[{"NGV_VERIFIED_PR": value} for value in ("0", "-1", " 123", "abc", "1.5")],
                   {**followup, "NGV_VERIFIED_PR": "123"},
                   {"NGV_MODE": "qualification", "NGV_VERIFIED_PR": "123"},
                   *[{"NGV_VERIFIED_PR": "123", key: "456"} for key in
                     ("NGV_QUALIFICATION_RUN", "NGV_SOURCE_RUN")],
                   {"NGV_RUNTIME_RUN": "123"}, {"NGV_FOLLOWUP": "settings"},
                   {"NGV_SETTINGS_SCOPE": "settings125"}, {"NGV_INTERFACE_SCALE": "1"},
                   *[{**followup, "NGV_RUNTIME_RUN": value} for value in ("", "0", "-1", " 123", "abc", "1.5")],
                   {**followup, "NGV_FOLLOWUP": "unknown"},
                   {**followup, "NGV_SETTINGS_SCOPE": "settings100"},
                   {**followup, "NGV_INTERFACE_SCALE": "2"},
                   {**followup, "NGV_FOLLOWUP": "settings", "NGV_INTERFACE_SCALE": "1"},
                   {**followup, "NGV_FOLLOWUP": "smartsearch", "NGV_SETTINGS_SCOPE": "settings100"},
                   {**followup, "NGV_FOLLOWUP": "bpy", "NGV_SETTINGS_SCOPE": "settings100"},
                   {**followup, "NGV_FOLLOWUP": "bpy", "NGV_INTERFACE_SCALE": "1"},
                   {**followup, "NGV_FOLLOWUP": "settings", "NGV_SETTINGS_SCOPE": "unknown"},
                   {**followup, "NGV_FOLLOWUP": "settings", "NGV_SETTINGS_SCOPE": "settings"},
                   {"NGV_QUALIFICATION_RUN": "123"}, {**followup, "NGV_QUALIFICATION_RUN": "123"},
                   {"NGV_SOURCE_RUN": "456"}, {**followup, "NGV_SOURCE_RUN": "456"},
                   *[{"NGV_MODE": "qualification", "NGV_QUALIFICATION_RUN": value}
                     for value in ("0", "-1", " 123", "abc", "1.5")],
                   *[{"NGV_MODE": "qualification", "NGV_SOURCE_RUN": value}
                     for value in ("0", "-1", " 123", "abc", "1.5")],
                   {"NGV_MODE": "qualification", "NGV_FOLLOWUP": "externalgui"},
                   {"NGV_MODE": "qualification", "NGV_RUNTIME_RUN": "123"},
                   {"NGV_MODE": "qualification", "NGV_SETTINGS_SCOPE": "settings100"},
                   {"NGV_MODE": "qualification", "NGV_INTERFACE_SCALE": "1"}]
        invalid += [signed_settings | {key: value} for key, value in
                    (("NGV_MODE", "initial"), ("NGV_FOLLOWUP", "externalgui"), ("NGV_RUNTIME_RUN", "124"),
                     ("NGV_VERIFIED_PR", ""), ("NGV_RELEASE_BINDING", "[]"),
                     ("NGV_RELEASE_BINDING", json.dumps({"runID": "123"})))]
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "outputs"
            for values, mode in valid:
                with self.subTest(valid=values):
                    output.write_text("")
                    result = subprocess.run([sys.executable, "-c", code], capture_output=True,
                        env={**os.environ, **defaults, **values, "GITHUB_OUTPUT": str(output)})
                    self.assertEqual(result.returncode, 0, result.stderr.decode())
                    self.assertEqual(output.read_text(), "mode=" + mode + "\n")
            for values in invalid:
                with self.subTest(invalid=values):
                    output.write_text("")
                    result = subprocess.run([sys.executable, "-c", code], capture_output=True,
                        env={**os.environ, **defaults, **values, "GITHUB_OUTPUT": str(output)})
                    self.assertNotEqual(result.returncode, 0)
                    self.assertTrue(result.stderr.strip())
                    self.assertEqual(output.read_text(), "")

    def test_settings_scopes_select_exact_stable_cases(self):
        text = (WORKFLOWS / "settings-owner-acceptance.yml").read_text()
        selection = text.split("      - name: Select independently resumable native cases\n", 1)[1].split("\n  acceptance:", 1)[0]
        from settings_owner_acceptance import NATIVE_LIMIT_SECONDS as settings_limit
        acceptance = text.split("\n  acceptance:", 1)[1]
        self.assertIn("    timeout-minutes: ${{ matrix.timeout_minutes }}\n", acceptance)
        self.assertEqual(acceptance.count("        timeout-minutes: ${{ matrix.native_minutes }}\n"), 1)
        self.assertEqual(acceptance.count("        timeout-minutes: ${{ matrix.restore_minutes }}\n"), 2)
        code = selection.split("          python3 - <<'PY'\n", 1)[1].split("          PY", 1)[0]
        code = "\n".join(line[10:] for line in code.splitlines())
        scales = {"settings100": 1, "settings125": 1.25, "settings150": 1.5}
        selections = {"all": set(scales), **{case: {case} for case in scales}}
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / "outputs"
            for scope, expected in selections.items():
                with self.subTest(scope=scope):
                    output.write_text("")
                    result = subprocess.run([sys.executable, "-c", code], capture_output=True,
                        env={**os.environ, "NGV_ACCEPTANCE_SCOPE": scope, "GITHUB_OUTPUT": str(output)})
                    self.assertEqual(result.returncode, 0, result.stderr.decode())
                    selected = json.loads(output.read_text().removeprefix("matrix="))["include"]
                    self.assertEqual({case["id"] for case in selected}, expected)
                    self.assertEqual(len(selected), len(expected))
                    for case in selected:
                        self.assertEqual(case["scale"], scales[case["id"]])
                        self.assertGreaterEqual(case["native_minutes"] * 60, settings_limit + 60)
                        # The slowest restore (runtime plus bpy corresponding source) needed about 1200 s on macrunner.
                        self.assertGreaterEqual(case["restore_minutes"] * 60, 2 * 1200)
                        self.assertGreater(case["timeout_minutes"],
                                           case["restore_minutes"] + case["native_minutes"] + case["restart_minutes"])
            for scope in ("settings", "settings200", "unknown", ""):
                output.write_text("")
                result = subprocess.run([sys.executable, "-c", code], capture_output=True,
                    env={**os.environ, "NGV_ACCEPTANCE_SCOPE": scope, "GITHUB_OUTPUT": str(output)})
                with self.subTest(invalid=scope):
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(output.read_text(), "")

    def test_ci_app_producers_transfer_the_settings_baseline_they_built(self):
        for name in ("ci.yml", "workspace-ui-acceptance.yml"):
            with self.subTest(workflow=name):
                text = (WORKFLOWS / name).read_text()
                build = text.index("python3 scripts/settings_baseline_pack.py --config debug\n")
                transfer = text.index('tar -czf "$RUNNER_TEMP/workspace-transfer/workspace-ui.tar.gz"')
                self.assertLess(build, transfer)
                self.assertIn("plugins/acceptance-baseline/musicvideo.ngvpack\n", text[transfer:transfer + 250])
        acceptance = (WORKFLOWS / "settings-owner-acceptance.yml").read_text()
        self.assertIn('--built-baseline "$RUNNER_TEMP/settings-runtime/plugins/acceptance-baseline/musicvideo.ngvpack"', acceptance)
        self.assertIn('bash scripts/relaunch_selftest.sh "$RUNNER_TEMP/settings-runtime/NexGenVideo.app" "$NGV_BASELINE_BUNDLE"', acceptance)
        # The Settings button itself starts this restart; ci.yml and release.yml press the one on Home.
        self.assertIn('"$RUNNER_TEMP/settings-runtime/plugins/musicvideo.ngvpack" settings 2>&1', acceptance)

    def test_the_restart_check_runs_without_an_accepted_published_pack(self):
        for name in ("ci.yml", "release.yml"):
            with self.subTest(workflow=name):
                lines = (WORKFLOWS / name).read_text().splitlines()
                start = next(i for i, line in enumerate(lines) if "bash scripts/relaunch_selftest.sh" in line)
                call = "\n".join(line.strip() for line in lines[start:start + 4])
                self.assertTrue(call.startswith("bash scripts/relaunch_selftest.sh"), "The restart check depends on another command.")
                run = max(i for i, line in enumerate(lines[:start]) if line.strip() == "run: |")
                name_line = max(i for i, line in enumerate(lines[:run]) if line.lstrip().startswith("- "))
                self.assertFalse([line for line in lines[name_line:run] if line.strip().startswith("if:") and "previous" in line.lower()])
                # A condition or loop still open at the call leaves the lines before it incomplete.
                before = "\n".join(line[10:] for line in lines[run + 1:start])
                complete = subprocess.run(["bash", "-n"], input=before, capture_output=True, text=True, timeout=10)
                self.assertEqual(complete.returncode, 0, "The restart check is conditional: " + complete.stderr)
                self.assertNotRegex(before, r"(?m)^\s*exit 0\b")
                with tempfile.TemporaryDirectory() as directory:
                    script = Path(directory) / "scripts/relaunch_selftest.sh"
                    script.parent.mkdir()
                    script.write_text('echo "$2"\n')
                    for previous, expected in (("", ".build/plugins/acceptance-baseline/musicvideo.ngvpack"), ("/published", "/published")):
                        environment = {**os.environ, "PREVIOUS_PACK": previous, "INSTALL_APP": "app", "PACK_BUNDLE": "pack"}
                        result = subprocess.run(["bash", "-euc", call], cwd=directory, env=environment,
                                                capture_output=True, text=True, check=True, timeout=10)
                        self.assertEqual(result.stdout.strip(), expected)

    def test_settings_preflight_requires_all_identity_fields_and_exact_execution(self):
        text = (WORKFLOWS / "settings-owner-acceptance.yml").read_text()
        def block(name):
            step = text.split("      - name: " + name + "\n", 1)[1].split("      - ", 1)[0]
            code = step.split("          python3 - <<'PY'\n", 1)[1].split("          PY", 1)[0]
            return "\n".join(line[10:] for line in code.splitlines())
        fields = block("Require complete signed Settings preflight inputs")
        bind = block("Bind the selected release to this workflow execution")
        empty = {"NGV_BINDING": "", "NGV_IDENTITY": "", "NGV_IDENTITY_SHA": ""}
        complete = {"NGV_BINDING": '{"runID":123}', "NGV_IDENTITY": "456", "NGV_IDENTITY_SHA": "a" * 64}
        for values in (empty, complete):
            result = subprocess.run([sys.executable, "-c", fields], capture_output=True, env=os.environ | values)
            self.assertEqual(result.returncode, 0, result.stderr.decode())
        invalid = [complete | {key: ""} for key in complete]
        invalid += [empty | {key: "1"} for key in ("NGV_IDENTITY", "NGV_IDENTITY_SHA")]
        invalid += [complete | {"NGV_IDENTITY": "0"}, complete | {"NGV_IDENTITY_SHA": "invalid"}]
        for values in invalid:
            result = subprocess.run([sys.executable, "-c", fields], capture_output=True, env=os.environ | values)
            with self.subTest(partial=values):
                self.assertNotEqual(result.returncode, 0)
        with tempfile.TemporaryDirectory() as directory:
            import hashlib
            identity = Path(directory) / "settings-release-input/identity.json"
            identity.parent.mkdir()
            record = {"binding": {"runID": 123}, "executionRunID": "789", "harnessSourceSHA": "b" * 40, "attempt": "1"}
            identity.write_text(json.dumps(record))
            env = {"RUNNER_TEMP": directory, "NGV_BINDING": complete["NGV_BINDING"],
                   "NGV_IDENTITY_SHA": hashlib.sha256(identity.read_bytes()).hexdigest(),
                   "GITHUB_RUN_ID": "789", "GITHUB_SHA": "b" * 40, "GITHUB_RUN_ATTEMPT": "1"}
            result = subprocess.run([sys.executable, "-c", bind], capture_output=True, env=os.environ | env)
            self.assertEqual(result.returncode, 0, result.stderr.decode())
            for key, value in (("GITHUB_RUN_ID", "790"), ("GITHUB_SHA", "c" * 40), ("GITHUB_RUN_ATTEMPT", "2"),
                               ("NGV_BINDING", '{"runID":124}'), ("NGV_IDENTITY_SHA", "d" * 64)):
                result = subprocess.run([sys.executable, "-c", bind], capture_output=True, env=os.environ | env | {key: value})
                with self.subTest(substitution=key):
                    self.assertNotEqual(result.returncode, 0)


if __name__ == "__main__":
    unittest.main()
