from datetime import datetime, timedelta, timezone
import io
import json
from pathlib import Path
import tempfile
import unittest
from contextlib import redirect_stdout
from unittest.mock import patch

import yaml

import ci_time_budget as budget


ROOT = Path(__file__).resolve().parents[1]
START = datetime(2026, 12, 20, 12, 0, tzinfo=timezone.utc)


def at(offset):
    return (START + timedelta(seconds=offset)).strftime("%Y-%m-%dT%H:%M:%SZ")


def job(name, created, started, completed, steps=(), runner="macrunner", conclusion="success"):
    """A synthetic GitHub job; steps are (name, seconds) run back to back from the job start."""
    rows, clock = [], started
    for step, duration in steps:
        rows.append({"name": step, "status": "completed", "conclusion": "success",
                     "started_at": at(clock), "completed_at": at(clock + duration)})
        clock += duration
    return {"name": name, "status": "completed", "conclusion": conclusion, "labels": [runner],
            "created_at": at(created), "started_at": at(started), "completed_at": at(completed), "steps": rows}


def budgets(baseline=None, minutes=10, jobs=("Light Checks",), variant="default"):
    stage = {"budgetMinutes": minutes, "jobs": list(jobs), "baselines": {}}
    if baseline is not None:
        stage["baselines"][variant] = baseline
    return {"schema": 1, "slowerTolerance": 0.2, "minimumGrowthSeconds": 30, "stages": {"pr-checks": stage}}


def baseline_of(jobs, names=("Light Checks",)):
    entry = {"runId": 7, "reason": "synthetic", "recordedFrom": at(0)}
    entry.update(budget.measure(budget.stage_jobs(jobs, list(names), set())))
    return entry


class EvaluationTests(unittest.TestCase):
    def test_queue_wait_counts_toward_the_budget(self):
        config = budgets(baseline_of([job("Light Checks", 0, 0, 480)]))
        within = [job("Light Checks", 0, 60, 600)]
        self.assertFalse(budget.evaluate(config, "pr-checks", "", within)["failed"])
        # 480 s of run time matches the baseline, but 121 s of queue wait pushes the stage past 10 minutes.
        queued = [job("Light Checks", 0, 121, 601)]
        result = budget.evaluate(config, "pr-checks", "", queued)
        self.assertTrue(result["failed"])
        self.assertEqual(result["findings"], ["over budget by 1 s"])
        self.assertIn("Light Checks waited 2.0 min for a runner", result["growth"])

    def test_a_run_without_stage_jobs_or_without_a_baseline_is_a_defect(self):
        reference = baseline_of([job("Light Checks", 0, 0, 100)])
        missing = budget.evaluate(budgets(reference), "pr-checks", "", [job("Renamed Checks", 0, 0, 100)])
        self.assertTrue(missing["failed"])
        self.assertIn("no stage job to measure", missing["findings"][0])
        unrecorded = budget.evaluate(budgets(), "pr-checks", "", [job("Light Checks", 0, 0, 100)])
        self.assertTrue(unrecorded["failed"])
        self.assertIn("no baseline recorded for pr-checks", unrecorded["findings"][0])

    def test_a_stage_more_than_twenty_percent_slower_than_its_baseline_fails_within_budget(self):
        reference = baseline_of([job("Light Checks", 0, 0, 500, [("Compile", 500)])])
        roomy = budgets(reference, minutes=60)
        self.assertFalse(budget.evaluate(roomy, "pr-checks", "", [job("Light Checks", 0, 0, 599, [("Compile", 599)])])["failed"])
        result = budget.evaluate(roomy, "pr-checks", "", [job("Light Checks", 0, 0, 601, [("Compile", 601)])])
        self.assertTrue(result["failed"])
        self.assertIn("more than 20 % slower than baseline run 7", result["findings"][0])
        self.assertEqual(result["growth"], ["Light Checks ran 10.0 min instead of 8.3 min",
                                            "Light Checks / Compile grew from 500s to 601s"])

    def test_grown_and_new_steps_are_named_and_small_absolute_growth_is_ignored(self):
        reference = baseline_of([job("Light Checks", 0, 0, 200, [("Checkout", 10), ("Tests", 100), ("Upload", 90)])])
        current = [job("Light Checks", 0, 0, 316, [("Checkout", 29), ("Tests", 131), ("Upload", 90), ("Compile", 45),
                                                    ("Tiny", 21)])]
        result = budget.evaluate(budgets(reference, minutes=60), "pr-checks", "", current)
        self.assertEqual(result["growth"], ["Light Checks ran 5.3 min instead of 3.3 min",
                                            "Light Checks / Tests grew from 100s to 131s",
                                            "Light Checks / Compile is new (45s)"])
        self.assertTrue(result["failed"])

    def test_repeated_step_names_are_compared_in_run_order(self):
        steps = [("Run actions/checkout@v4", 10), ("Run actions/checkout@v4", 100)]
        reference = baseline_of([job("Light Checks", 0, 0, 110, steps)])
        self.assertEqual(set(reference["jobs"]["Light Checks"]["steps"]),
                         {"Run actions/checkout@v4", "Run actions/checkout@v4 #2"})
        current = [job("Light Checks", 0, 0, 200, [("Run actions/checkout@v4", 100), ("Run actions/checkout@v4", 100)])]
        result = budget.evaluate(budgets(reference, minutes=60), "pr-checks", "", current)
        self.assertEqual(result["growth"], ["Light Checks ran 3.3 min instead of 1.8 min",
                                            "Light Checks / Run actions/checkout@v4 grew from 10s to 100s"])

    def test_stage_selection_skips_the_guard_skipped_jobs_and_includes_reusable_children(self):
        jobs = [job("release", 0, 10, 100), job("bpy-source / closure", 0, 5, 400),
                job("acceptance-pending", 0, 100, 1000), job("ci-time-budget", 0, 400, 3000),
                dict(job("release-tests", 0, 0, 0), conclusion="skipped", started_at=None)]
        names = ["release", "bpy-source", "release-tests", "ci-time-budget"]
        selected = budget.stage_jobs(jobs, names, {"ci-time-budget"})
        self.assertEqual([row["name"] for row in selected], ["release", "bpy-source / closure"])
        everything = budget.stage_jobs(jobs, [], {"ci-time-budget"})
        self.assertEqual([row["name"] for row in everything], ["release", "bpy-source / closure", "acceptance-pending"])
        self.assertEqual(budget.measure(selected)["wallSeconds"], 400)
        running = dict(job("release", 0, 10, 100), status="in_progress", completed_at=None)
        with self.assertRaisesRegex(budget.BudgetError, "has not finished"):
            budget.stage_jobs([running], ["release"], set())

    def test_steps_on_another_runner_kind_are_not_compared(self):
        reference = baseline_of([job("Light Checks", 0, 0, 100, [("Tests", 100)])])
        current = [job("Light Checks", 0, 0, 300, [("Tests", 300)], runner="ubuntu-24.04")]
        result = budget.evaluate(budgets(reference, minutes=60), "pr-checks", "", current)
        self.assertIn("Light Checks ran on ubuntu-24.04, the baseline on macrunner; its steps are not compared.",
                      result["lines"])
        self.assertNotIn("Light Checks / Tests grew from 100s to 300s", result["growth"])

    def test_variants_use_only_their_own_baseline(self):
        reference = baseline_of([job("Light Checks", 0, 0, 100, [("Tests", 100)])])
        config = budgets(reference, minutes=60, variant="signed-scene-editing")
        slow = [job("Light Checks", 0, 0, 1000, [("Tests", 1000)])]
        self.assertTrue(budget.evaluate(config, "pr-checks", "signed-scene-editing", slow)["failed"])
        other = budget.evaluate(config, "pr-checks", "signed-release", [job("Light Checks", 0, 0, 100, [("Tests", 100)])])
        self.assertTrue(other["failed"])
        self.assertEqual(other["findings"], ["no baseline recorded for pr-checks/signed-release; "
                                             "record this run's baseline in a PR that says why"])

    def test_job_run_time_growth_is_named_even_when_its_steps_each_grew_little(self):
        reference = baseline_of([job("release", 0, 0, 2000, [("Build", 1000), ("Notarize", 1000)]),
                                 job("release-tests", 0, 0, 2500, [("Test", 2500)])], names=("release", "release-tests"))
        config = budgets(reference, minutes=45, jobs=("release", "release-tests"))
        current = [job("release", 0, 0, 2040, [("Build", 1020), ("Notarize", 1020)]),
                   job("release-tests", 0, 0, 2720, [("Test", 2720)])]
        result = budget.evaluate(config, "pr-checks", "", current)
        self.assertTrue(result["failed"])
        self.assertEqual(result["growth"], ["release-tests ran 2720s instead of 2500s (within the tolerance)",
                                            "release-tests / Test grew from 2500s to 2720s (within the tolerance)",
                                            "release ran 2040s instead of 2000s (within the tolerance)"])
        # A job that grew beyond the tolerance is named although each of its steps shrank or is new.
        split = [job("release", 0, 0, 2000, [("Build", 1000), ("Notarize", 1000)]),
                 job("release-tests", 0, 0, 3100, [("Test", 1550), ("Test again", 1550)])]
        growth = budget.evaluate(budgets(reference, minutes=60, jobs=("release", "release-tests")),
                                 "pr-checks", "", split)["growth"]
        self.assertIn("release-tests ran 51.7 min instead of 41.7 min", growth)

    def test_an_over_budget_stage_without_tolerated_growth_names_its_largest_growth(self):
        reference = baseline_of([job("Light Checks", 0, 0, 590, [("Tests", 150), ("Compile", 440)])])
        current = [job("Light Checks", 0, 0, 660, [("Tests", 160), ("Compile", 500)])]
        result = budget.evaluate(budgets(reference), "pr-checks", "", current)
        self.assertTrue(result["failed"])
        self.assertEqual(result["growth"], ["Light Checks ran 660s instead of 590s (within the tolerance)",
                                            "Light Checks / Compile grew from 440s to 500s (within the tolerance)",
                                            "Light Checks / Tests grew from 150s to 160s (within the tolerance)"])


class CommandTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        root = Path(self.directory.name)
        reference = baseline_of([job("Light Checks", 0, 0, 500, [("Compile", 500)])])
        self.budgets = root / "budgets.json"
        self.budgets.write_text(json.dumps(budgets(reference)))
        self.summary = root / "summary.md"
        self.calls = []

    def run_check(self, jobs, *extra, publish_fails=False):
        def github(path, body=None):
            self.calls.append((path, body))
            if body is None:
                return {"total_count": len(jobs), "jobs": jobs}
            if publish_fails:
                raise budget.BudgetError("GitHub API request failed: " + path)
            return {"id": 1}
        output = io.StringIO()
        with patch.object(budget, "github", side_effect=github), patch.object(budget.time, "sleep"), \
                redirect_stdout(output):
            code = budget.main(["check", "--stage", "pr-checks", "--run-id", "41", "--attempt", "2",
                                "--budgets", str(self.budgets), "--summary", str(self.summary),
                                "--exclude-job", "CI time budget", *extra])
        return code, output.getvalue()

    def test_a_defect_fails_the_command_or_is_published_as_a_failing_check_run(self):
        slow = [job("Light Checks", 0, 300, 1000, [("Compile", 700)]), job("CI time budget", 0, 1000, 1010)]
        code, output = self.run_check(slow)
        self.assertEqual(code, 1)
        self.assertIn("::error title=CI time budget::over budget by 6.7 min", output)
        self.assertEqual(self.calls[0][0], "/repos/iret77/nexgenvideo/actions/runs/41/attempts/2/jobs?per_page=100&page=1")
        self.assertIn("Light Checks / Compile grew from 500s to 700s", self.summary.read_text())
        self.calls.clear()
        code, _ = self.run_check(slow, "--check-run-sha", "a" * 40)
        self.assertEqual(code, 0)
        path, body = self.calls[-1]
        self.assertEqual(path, "/repos/iret77/nexgenvideo/check-runs")
        self.assertEqual((body["name"], body["head_sha"], body["status"], body["conclusion"]),
                         ("CI time budget (pr-checks)", "a" * 40, "completed", "failure"))
        self.assertIn("over budget by 6.7 min", body["output"]["title"])
        self.assertIn("Light Checks / Compile grew from 500s to 700s", body["output"]["summary"])

    def test_a_stage_within_budget_publishes_a_passing_check_run(self):
        code, _ = self.run_check([job("Light Checks", 0, 10, 510, [("Compile", 500)])], "--check-run-sha", "b" * 40)
        self.assertEqual(code, 0)
        self.assertEqual(self.calls[-1][1]["conclusion"], "success")

    def test_unevaluable_timings_are_published_as_a_failure_and_otherwise_exit_two(self):
        running = [dict(job("Light Checks", 0, 10, 510), status="in_progress", completed_at=None)]
        code, output = self.run_check(running, "--check-run-sha", "c" * 40)
        self.assertEqual(code, 0)
        self.assertEqual(self.calls[-1][1]["conclusion"], "failure")
        self.assertIn("Stage job Light Checks has not finished", self.calls[-1][1]["output"]["summary"])
        self.calls.clear()
        code, output = self.run_check(running)
        self.assertEqual(code, 2)
        self.assertIn("cannot evaluate run timings", output)

    def test_an_unpublishable_verdict_is_retried_then_annotated_without_failing_the_measured_run(self):
        slow = [job("Light Checks", 0, 300, 1000, [("Compile", 700)])]
        code, output = self.run_check(slow, "--check-run-sha", "d" * 40, publish_fails=True)
        self.assertEqual(code, 0)
        self.assertEqual([path for path, body in self.calls if body is not None], ["/repos/iret77/nexgenvideo/check-runs"] * 3)
        self.assertIn("::error title=CI time budget::the verdict could not be published as a check run: pr-checks: "
                      "over budget by 6.7 min", output)

    def test_a_check_run_answer_that_is_not_json_is_retried(self):
        answers = [json.JSONDecodeError("cut", "{", 1), {"id": 1}]
        with patch.object(budget, "github", side_effect=answers) as github, patch.object(budget.time, "sleep"):
            self.assertTrue(budget.publish_check_run("owner/repo", "a" * 40, "name", False, "title", "summary"))
        self.assertEqual(github.call_count, 2)

    def test_timestamps_need_an_offset_in_either_notation(self):
        self.assertEqual(budget.seconds("2026-12-20T12:00:00Z", "2026-12-20T14:00:40+02:00"), 40)
        for value in ("2026-12-20T12:00:00", "yesterday", None):
            with self.subTest(value=value), self.assertRaises(budget.BudgetError):
                budget.timestamp(value)

    def test_a_recorded_baseline_round_trips_through_the_check(self):
        jobs = [job("Light Checks", 3, 20, 520, [("Tests", 150), ("Compile", 350)])]
        config = json.loads(self.budgets.read_text())
        config["stages"]["pr-checks"]["jobs"] = []
        self.budgets.write_text(json.dumps(config))
        source = Path(self.directory.name) / "jobs.json"
        source.write_text(json.dumps({"jobs": [*jobs, job("ci-time-budget", 520, 530, 900)]}))
        output = io.StringIO()
        with redirect_stdout(output):
            self.assertEqual(budget.main(["record", "--stage", "pr-checks", "--run-id", "99", "--jobs-json", str(source),
                                          "--budgets", str(self.budgets), "--reason", "synthetic round trip"]), 0)
        entry = json.loads(output.getvalue())["default"]
        self.assertEqual((entry["runId"], entry["wallSeconds"], entry["executionSeconds"]), (99, 517, 500))
        self.assertEqual(list(entry["jobs"]), ["Light Checks"])
        self.assertEqual(entry["jobs"]["Light Checks"]["steps"], {"Tests": 150, "Compile": 350})
        config = json.loads(self.budgets.read_text())
        config["stages"]["pr-checks"]["baselines"]["default"] = entry
        result = budget.evaluate(budget.validate_budgets(config), "pr-checks", "", jobs)
        self.assertFalse(result["failed"])
        self.assertEqual(result["growth"], [])


class RepositoryWiringTests(unittest.TestCase):
    def setUp(self):
        self.budgets = budget.load_budgets(ROOT / ".github/ci-time-budgets.json")
        self.workflows = {name: yaml.safe_load((ROOT / ".github/workflows" / name).read_text())
                          for name in ("pr-checks.yml", "release.yml", "diagnostic-acceptance.yml")}

    def test_stage_budgets_follow_the_ci_time_rule_and_every_stage_has_a_baseline(self):
        stages = self.budgets["stages"]
        self.assertEqual({name: stage["budgetMinutes"] for name, stage in stages.items()},
                         {"pr-checks": 15, "internal-image": 45, "signed-check": 20})
        self.assertEqual(self.budgets["slowerTolerance"], 0.2)
        for name, stage in stages.items():
            with self.subTest(stage=name):
                self.assertTrue(stage["baselines"])
                for entry in stage["baselines"].values():
                    self.assertTrue(entry["reason"])
                    self.assertTrue(entry["jobs"])
                    if stage["jobs"]:
                        for name in entry["jobs"]:
                            self.assertTrue(any(name == job or name.startswith(job + " / ") for job in stage["jobs"]))

    def guard(self, workflow, job_id):
        guard = self.workflows[workflow]["jobs"][job_id]
        self.assertEqual(guard["runs-on"], "ubuntu-24.04")
        self.assertEqual(guard["permissions"], {"actions": "read", "checks": "write", "contents": "read"})
        command = guard["steps"][-1]["run"]
        self.assertTrue('--run-id "$RUN_ID" --attempt "$RUN_ATTEMPT" --check-run-sha "$CHECK_SHA"' in command or
                        '--run-id "$RUN_ID" --attempt "$RUN_ATTEMPT" ${CHECK_SHA:+--check-run-sha "$CHECK_SHA"}' in command)
        self.assertNotIn("continue-on-error", guard["steps"][-1])
        return guard, command

    def test_pr_checks_report_after_the_light_checks_job(self):
        jobs = self.workflows["pr-checks.yml"]["jobs"]
        guard, command = self.guard("pr-checks.yml", "time_budget")
        self.assertEqual(guard["needs"], ["light_checks", "flow_data"])
        self.assertIn("needs.light_checks.result == 'failure'", guard["if"])
        self.assertIn("--stage pr-checks", command)
        self.assertIn('--exclude-job "%s"' % guard["name"], command)
        # Same-repository PRs publish a check run; a fork PR (read-only token) fails this job instead.
        self.assertEqual(guard["steps"][-1]["env"]["CHECK_SHA"], "${{ github.event.pull_request.head.repo.full_name == "
                         "github.repository && github.event.pull_request.head.sha || '' }}")
        self.assertIn('${CHECK_SHA:+--check-run-sha "$CHECK_SHA"}', command)
        self.assertNotIn("head.repo.full_name", guard["if"])
        self.assertEqual(self.budgets["stages"]["pr-checks"]["jobs"],
                         [jobs[name]["name"] for name in ("light_checks", "flow_data")])
        # The Linux scope job starts at once; counting it would make Light Checks' queue wait execution time.
        self.assertNotIn(jobs["flow_data_scope"]["name"], self.budgets["stages"]["pr-checks"]["jobs"])
        # External pull requests never reach the Mac job.
        self.assertIn("github.event.pull_request.head.repo.full_name == github.repository", jobs["flow_data"]["if"])
        self.assertIn("github.actor == 'iret77'", jobs["flow_data"]["if"])

    def test_internal_image_runs_report_after_every_stage_job(self):
        jobs = self.workflows["release.yml"]["jobs"]
        guard, command = self.guard("release.yml", "ci-time-budget")
        self.assertEqual(guard["if"], "${{ always() && inputs.internal_image_only }}")
        self.assertIn("--stage internal-image", command)
        self.assertIn("--exclude-job ci-time-budget", command)
        stage = self.budgets["stages"]["internal-image"]["jobs"]
        self.assertEqual(set(guard["needs"]), set(stage))

        def ancestors(name):
            needs = jobs[name].get("needs", [])
            needs = [needs] if isinstance(needs, str) else needs
            return set(needs).union(*(ancestors(parent) for parent in needs))
        # The image stage is the candidate seal and every job it waits for.
        self.assertEqual(set(stage), ancestors("candidate-seal") | {"candidate-seal"})

    def test_signed_checks_report_after_every_job_a_signed_kind_can_run(self):
        workflow = self.workflows["diagnostic-acceptance.yml"]
        guard, command = self.guard("diagnostic-acceptance.yml", "ci-time-budget")
        self.assertEqual(guard["if"], "always()")
        self.assertIn('--stage signed-check --variant "$CANDIDATE_KIND"', command)
        self.assertIn("--exclude-job ci-time-budget", command)
        kinds = [kind for kind in workflow[True]["workflow_dispatch"]["inputs"]["candidate_kind"]["options"]
                 if kind.startswith("signed-")]
        reachable = set()
        for name, row in workflow["jobs"].items():
            condition = str(row.get("if", ""))
            if name != "ci-time-budget" and (any("'%s'" % kind in condition for kind in kinds) or "!=" in condition):
                reachable.add(name)
        self.assertEqual(set(guard["needs"]), reachable)
        self.assertEqual(self.budgets["stages"]["signed-check"]["jobs"], [])


if __name__ == "__main__":
    unittest.main()
