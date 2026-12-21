import json
import os
import subprocess
import sys
import unittest
from pathlib import Path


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


def run_commands(text):
    commands = []
    for block in text.split("run: ")[1:]:
        first = block.split("\n", 1)[0]
        if first.strip() == "|":
            body = []
            for line in block.split("\n")[1:]:
                if line.strip() and not line.startswith("            "):
                    break
                body.append(line.strip())
            commands.append("\n".join(line for line in body if line))
        else:
            commands.append(first.strip())
    return commands


class CIWorkflowTests(unittest.TestCase):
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
                   for job in ("build_test", "ui_render", "diagnostic-startup")},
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
        self.assertIn("runs-on: macos-26", startup)
        self.assertIn("name: NexGenVideo-app", startup)
        self.assertIn("scripts/export_actions_acceptance.py candidate/NexGenVideo.app", startup)
        self.assertIn("evidence/export-actions.json", startup)
        self.assertIn("if: always()", startup)

        release = DIAGNOSTIC_ACCEPTANCE.read_text()
        self.assertIn("runs-on: macos-26", release)
        self.assertIn("scripts/export_actions_acceptance.py NexGenVideo.app", release)
        self.assertIn("evidence/export-actions.json", release)

    def test_generation_review_reuses_workspace_runtime_and_survives_ui_failure(self):
        step = "      - name: Verify generation batch pointer and keyboard review on macOS 26\n"
        self.assertNotIn(step, CI.read_text())
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        acceptance = workspace.split("  acceptance:\n", 1)[1]
        self.assertIn("runs-on: macos-26", acceptance)
        self.assertIn("artifact-ids: ${{ needs.build.outputs.app_artifact_id }}", acceptance)
        self.assertLess(acceptance.index("tar -xzf"), acceptance.index("scripts/workspace_ui_acceptance.py"))
        self.assertLess(acceptance.index("scripts/workspace_ui_acceptance.py"), acceptance.index(step))
        review, upload = acceptance.split(step, 1)[1].split("      - uses: actions/upload-artifact@v4", 1)
        self.assertIn("if: ${{ !cancelled() }}", review)
        self.assertNotIn("continue-on-error", review)
        self.assertIn('"$RUNNER_TEMP/workspace-ui/NexGenVideo.app/Contents/MacOS/NexGenVideo"', review)
        self.assertIn('NGV_SELFTEST_GENERATION_BATCH_EVIDENCE="$RUNNER_TEMP/evidence"', review)
        self.assertIn("NGV_SELFTEST_GENERATION_BATCH_REVIEW=1", review)
        self.assertIn("-ApplePersistenceIgnoreState YES", review)
        self.assertIn('test "$status" -eq 0', review)
        self.assertIn("grep -qx 'SELFTEST_GENERATION_BATCH_REVIEW_OK'", review)
        self.assertIn("if: always()", upload)
        for suffix in ("json", "log", "png"):
            self.assertIn("${{ runner.temp }}/evidence/generation-*." + suffix, upload)
        self.assertIn("${{ runner.temp }}/evidence/scale-*-fullflow-sanity.json", upload)

    def test_workspace_unit_regressions_are_optional_filtered_and_staged(self):
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        for trigger in ("workflow_dispatch", "workflow_call"):
            inputs = workspace.split(f"  {trigger}:\n", 1)[1].split("\n\n", 1)[0].split("  workflow_call:", 1)[0]
            self.assertIn("unit_test_filter:", inputs)
            self.assertIn("type: string", inputs)
            self.assertIn("default: ''", inputs)
        build = workspace.split("  build:\n", 1)[1].split("  acceptance:\n", 1)[0]
        self.assertLess(build.index("name: Build acceptance app"), build.index("name: Run selected unit regressions"))
        selected = build.split("      - name: Run selected unit regressions\n", 1)[1]
        self.assertIn("if: inputs.unit_test_filter != ''", selected)
        self.assertIn("NGV_UNIT_TEST_FILTER: ${{ inputs.unit_test_filter }}", selected)
        run = selected.split("        run: |\n", 1)[1]
        self.assertNotIn("${{", run)
        self.assertLess(run.index("--build-tests"), run.index("scripts/stage_test_runtime.sh debug"))
        self.assertLess(run.index("scripts/stage_test_runtime.sh debug"), run.index("swift test"))
        self.assertIn('swift test --cache-path "$NGV_SWIFTPM_CACHE_PATH" --skip-build --filter "$NGV_UNIT_TEST_FILTER"', run)
        self.assertNotIn("scripts/bundle.sh", run)

    def test_workspace_native_acceptance_keeps_the_uploaded_app_after_unit_failure(self):
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        build, acceptance = workspace.split("  build:\n", 1)[1].split("  acceptance:\n", 1)
        self.assertLess(build.index("name: Build acceptance app"), build.index("name: Upload acceptance app"))
        self.assertLess(build.index("name: Upload acceptance app"), build.index("name: Run selected unit regressions"))
        upload = build.split("      - name: Upload acceptance app\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("id: upload_app", upload)
        self.assertIn("uses: actions/upload-artifact@v4", upload)
        self.assertIn("name: workspace-ui-app", upload)
        self.assertIn("path: ${{ runner.temp }}/workspace-ui.tar.gz", upload)
        self.assertIn("if-no-files-found: error", upload)
        self.assertIn("app_ready: ${{ steps.upload_app.outcome == 'success' && steps.upload_app.outputs.artifact-id != '' }}", build)
        self.assertIn("app_artifact_id: ${{ steps.upload_app.outputs.artifact-id }}", build)
        self.assertIn("needs: build", acceptance)
        self.assertIn("if: ${{ !cancelled() && needs.build.outputs.app_ready == 'true' }}", acceptance)
        download = acceptance.split("      - uses: actions/download-artifact@v4\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("artifact-ids: ${{ needs.build.outputs.app_artifact_id }}", download)
        self.assertIn("merge-multiple: true", download)
        self.assertNotIn("name:", download)
        self.assertNotIn("run-id:", download)
        self.assertNotIn("repository:", download)
        self.assertNotIn("continue-on-error", build)

    def test_workspace_scope_is_validated_before_build_and_passed_as_quoted_argument(self):
        workspace = (WORKFLOWS / "workspace-ui-acceptance.yml").read_text()
        for trigger in ("workflow_dispatch", "workflow_call"):
            inputs = workspace.split(f"  {trigger}:\n", 1)[1].split("\n\n", 1)[0].split("  workflow_call:", 1)[0]
            self.assertIn("acceptance_scope:", inputs)
            self.assertIn("default: all", inputs)
        source = workspace.split("  source:\n", 1)[1].split("  build:\n", 1)[0]
        self.assertIn("NGV_ACCEPTANCE_SCOPE: ${{ inputs.acceptance_scope }}", source)
        self.assertIn('case "$NGV_ACCEPTANCE_SCOPE" in', source)
        self.assertIn("all|filmreview)", source)
        self.assertIn("exit 1", source)
        runtime = workspace.split("      - name: Exercise native workspace and panel controls\n", 1)[1].split("      - name:", 1)[0]
        self.assertIn("NGV_ACCEPTANCE_SCOPE: ${{ inputs.acceptance_scope }}", runtime)
        self.assertIn('--scope "$NGV_ACCEPTANCE_SCOPE"', runtime)
        self.assertNotIn("${{", runtime.split("        run: |\n", 1)[1])

    def test_only_the_light_pull_request_check_starts_automatically(self):
        for path in sorted(WORKFLOWS.glob("*.yml")):
            automatic = set(triggers(path)) & AUTOMATIC_TRIGGERS
            with self.subTest(workflow=path.name):
                if path == PR_CHECKS:
                    self.assertEqual(automatic, {"pull_request"})
                else:
                    self.assertEqual(automatic, set())
        text = PR_CHECKS.read_text()
        header = text.split("jobs:", 1)[0].splitlines()
        self.assertFalse(any(line.strip().startswith(("paths:", "paths-ignore:")) for line in header))
        self.assertNotIn("runs-on: macos", text)
        self.assertNotIn("runs-on: xcode", text)
        self.assertNotIn("runs-on: macrunner", text)
        self.assertNotIn("uses: ./.github/workflows/", text)

    def test_macos_builds_use_macrunner_and_runtime_acceptance_keeps_the_macos_26_floor(self):
        for path in sorted(WORKFLOWS.glob("*.yml")):
            lines = path.read_text().splitlines()
            for index, line in enumerate(lines):
                if not line.strip().startswith("runs-on:"):
                    continue
                runner = line.split(":", 1)[1].strip()
                with self.subTest(workflow=path.name, line=index + 1):
                    self.assertIn(runner, {"ubuntu-24.04", "macrunner", "macos-26"})
                    if runner == "macos-26":
                        self.assertIn("ci-lint: allow-CI005", lines[index - 1])
                        job = []
                        for body in lines[index + 1:]:
                            if body.startswith("  ") and not body.startswith("   ") and body.strip():
                                break
                            job.append(body)
                        job = "\n".join(job)
                        for build_step in ("swift build", "swift test", "scripts/bundle.sh", "setup-xcode-27"):
                            self.assertNotIn(build_step, job)

    def test_pull_request_check_mirrors_the_ci_light_job(self):
        light = CI.read_text().split("  source_gate:\n", 1)[1].split("\n  ui_render:\n", 1)[0]
        pr = PR_CHECKS.read_text().split("jobs:", 1)[1]
        self.assertIn("    name: Light Checks\n", light)
        self.assertIn("    name: Light Checks\n", pr)
        commands = run_commands(pr)
        self.assertTrue(commands)
        for command in commands:
            with self.subTest(command=command):
                self.assertIn(command, run_commands(light))

    def test_ci_batch_is_the_manual_heavy_entry_point(self):
        text = CI_BATCH.read_text()
        self.assertEqual(triggers(CI_BATCH), ["workflow_dispatch"])
        self.assertIn("cancel-in-progress: true", text)
        called = [line.split("./.github/workflows/", 1)[1].strip()
                  for line in text.splitlines() if "uses: ./.github/workflows/" in line]
        self.assertEqual(
            set(called),
            {"ci.yml", "chat-hang-replay.yml", "recorded-hang-replay.yml",
             "signing-preflight.yml", "workspace-ui-acceptance.yml", "private-example-analysis.yml"},
        )
        for name in called:
            with self.subTest(workflow=name):
                self.assertIn("workflow_call", triggers(WORKFLOWS / name))
        analysis = text.split("  musicvideo-analysis-acceptance:\n", 1)[1]
        self.assertIn("needs: workspace-ui-acceptance", analysis)
        self.assertIn(
            "if: ${{ !cancelled() && inputs.musicvideo_analysis_acceptance }}",
            analysis,
        )
        self.assertIn(
            "runtime_artifact: ${{ inputs.workspace_ui_acceptance && 'workspace-ui-app' || '' }}",
            analysis,
        )
        self.assertIn("NGV_GHCR_TOKEN: ${{ secrets.NGV_GHCR_TOKEN }}", analysis)


if __name__ == "__main__":
    unittest.main()
