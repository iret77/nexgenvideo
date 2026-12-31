"""Compare a workflow run's job and step times with its stage budget and recorded baseline.

`check` reports a defect when the stage's wall time (queue wait included) exceeds its budget, or
when its execution time is more than the tolerated share slower than the recorded baseline run,
and names the jobs and steps that grew. With --check-run-sha the verdict is published as its own
check run, so a slow stage shows red without changing the conclusion of the run it measures (the
verified PR source proof and the reuse of an exact-tree test run read those conclusions). Without it
the command exits 1 on a defect. A stage without a recorded baseline, or a run without any stage
job, is a defect too. `record` prints a baseline entry for a finished run; the
baselines file changes only in a reviewed PR that says why.
"""

import argparse
from datetime import datetime
import http.client
import json
import os
from pathlib import Path
import sys
import time
import urllib.error
import urllib.request


REPOSITORY = "iret77/nexgenvideo"
BUDGETS = Path(__file__).resolve().parents[1] / ".github" / "ci-time-budgets.json"
MAXIMUM_RESPONSE = 8_000_000
MAXIMUM_SUMMARY = 60_000
# The measuring job's names; a baseline never contains it.
GUARD_JOBS = {"ci-time-budget", "CI time budget"}


class BudgetError(ValueError):
    pass


def require(condition, message):
    if not condition:
        raise BudgetError(message)


def timestamp(value):
    require(type(value) is str, "Invalid GitHub timestamp")
    try:
        moment = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        raise BudgetError("Invalid GitHub timestamp") from None
    require(moment.utcoffset() is not None, "Invalid GitHub timestamp")
    return moment


def seconds(start, end):
    return round((timestamp(end) - timestamp(start)).total_seconds())


def minutes(value):
    if value < 60:
        return "%d s" % value
    return "%.1f min" % (value / 60)


class HTTPSRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        require(newurl.startswith("https://"), "GitHub API redirect must use HTTPS")
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def github(path, body=None):
    request = urllib.request.Request("https://api.github.com" + path,
        data=None if body is None else json.dumps(body).encode(), method="GET" if body is None else "POST",
        headers={"Accept": "application/vnd.github+json", "X-GitHub-Api-Version": "2022-11-28"})
    request.add_unredirected_header("Authorization", "Bearer " + os.environ["GH_TOKEN"])
    try:
        with urllib.request.build_opener(HTTPSRedirect()).open(request, timeout=45) as response:
            data = response.read(MAXIMUM_RESPONSE + 1)
    except (OSError, urllib.error.URLError, http.client.HTTPException):
        raise BudgetError("GitHub API request failed: " + path.split("?", 1)[0]) from None
    require(len(data) <= MAXIMUM_RESPONSE, "GitHub API response exceeds its size bound")
    return json.loads(data)


def read_jobs(repository, run_id, attempt):
    jobs = []
    page = 1
    while True:
        body = github("/repos/%s/actions/runs/%s/attempts/%s/jobs?per_page=100&page=%d"
                      % (repository, run_id, attempt, page))
        jobs.extend(body["jobs"])
        if len(jobs) >= body["total_count"] or not body["jobs"]:
            return jobs
        page += 1


def publish_check_run(repository, sha, name, failed, title, summary, attempts=3, pause=10):
    body = {"name": name, "head_sha": sha, "status": "completed", "conclusion": "failure" if failed else "success",
            "output": {"title": title, "summary": summary[:MAXIMUM_SUMMARY]}}
    for attempt in range(attempts):
        try:
            github("/repos/%s/check-runs" % repository, body)
            return True
        except (BudgetError, json.JSONDecodeError):
            if attempt + 1 < attempts:
                time.sleep(pause)
    return False


def load_budgets(path):
    return validate_budgets(json.loads(Path(path).read_text()))


def validate_budgets(budgets):
    require(budgets.get("schema") == 1, "Unsupported CI time budget schema")
    tolerance = budgets.get("slowerTolerance")
    require(type(tolerance) in (int, float) and 0 < tolerance < 1, "Invalid slower tolerance")
    growth = budgets.get("minimumGrowthSeconds")
    require(type(growth) is int and growth >= 0, "Invalid minimum growth")
    for name, stage in budgets["stages"].items():
        require(type(stage.get("budgetMinutes")) in (int, float) and stage["budgetMinutes"] > 0,
                "Stage %s needs a positive budget" % name)
        require(type(stage.get("jobs")) is list, "Stage %s needs a job list" % name)
        for variant, baseline in stage.get("baselines", {}).items():
            require(type(baseline.get("runId")) is int and baseline.get("reason"),
                    "Baseline %s/%s needs a run and a reason" % (name, variant))
            require(type(baseline.get("executionSeconds")) is int and type(baseline.get("jobs")) is dict,
                    "Baseline %s/%s needs execution and job times" % (name, variant))
    return budgets


def step_times(job):
    """Seconds per step, keyed by name; repeated names get a #n suffix in run order."""
    times = {}
    for step in job.get("steps") or []:
        if step.get("conclusion") == "skipped" or not step.get("started_at") or not step.get("completed_at"):
            continue
        key = step["name"]
        index = 2
        while key in times:
            key = "%s #%d" % (step["name"], index)
            index += 1
        times[key] = seconds(step["started_at"], step["completed_at"])
    return times


def stage_jobs(jobs, names, exclude):
    """Jobs that ran in the stage. Listed names also match their reusable-workflow children
    ("name / child"); an empty list selects every job except the excluded guard."""
    selected = []
    for job in jobs:
        if job["name"] in exclude:
            continue
        if names and not any(job["name"] == name or job["name"].startswith(name + " / ") for name in names):
            continue
        if job.get("conclusion") == "skipped" or not job.get("started_at"):
            continue
        require(job.get("status") == "completed" and job.get("completed_at"),
                "Stage job %s has not finished" % job["name"])
        selected.append(job)
    return selected


def measure(jobs):
    created = min(timestamp(job["created_at"]) for job in jobs)
    started = min(timestamp(job["started_at"]) for job in jobs)
    completed = max(timestamp(job["completed_at"]) for job in jobs)
    result = {
        "wallSeconds": round((completed - created).total_seconds()),
        "executionSeconds": round((completed - started).total_seconds()),
        "jobs": {},
    }
    for job in jobs:
        result["jobs"][job["name"]] = {
            "runner": (job.get("labels") or [""])[0],
            "queueSeconds": seconds(job["created_at"], job["started_at"]),
            "runSeconds": seconds(job["started_at"], job["completed_at"]),
            "steps": step_times(job),
        }
    return result


def grown(current, baseline, tolerance, minimum):
    return current - baseline >= minimum and current > baseline * (1 + tolerance)


def evaluate(budgets, stage_name, variant, jobs, exclude=()):
    stage = budgets["stages"][stage_name]
    selected = stage_jobs(jobs, stage["jobs"], set(exclude))
    if not selected:
        return {"failed": True, "lines": ["No %s job with timings was found in this run." % stage_name],
                "findings": ["no stage job to measure; the job inventory or the stage's job list is wrong"],
                "growth": []}
    measured = measure(selected)
    tolerance = budgets["slowerTolerance"]
    minimum = budgets["minimumGrowthSeconds"]
    budget = round(stage["budgetMinutes"] * 60)
    baseline = stage.get("baselines", {}).get(variant or "default")
    findings = []
    lines = ["Stage %s%s: wall %s (budget %s), execution %s." % (
        stage_name, " (" + variant + ")" if variant else "", minutes(measured["wallSeconds"]), minutes(budget),
        minutes(measured["executionSeconds"]))]
    over_budget = measured["wallSeconds"] > budget
    if over_budget:
        findings.append("over budget by %s" % minutes(measured["wallSeconds"] - budget))
    slower = False
    if baseline is None:
        slower = True
        findings.append("no baseline recorded for %s%s; record this run's baseline in a PR that says why" % (
            stage_name, "/" + variant if variant else ""))
    else:
        lines.append("Baseline run %d: execution %s." % (baseline["runId"], minutes(baseline["executionSeconds"])))
        slower = grown(measured["executionSeconds"], baseline["executionSeconds"], tolerance, minimum)
        if slower:
            findings.append("execution %s is more than %d %% slower than baseline run %d (%s)" % (
                minutes(measured["executionSeconds"]), round(tolerance * 100), baseline["runId"],
                minutes(baseline["executionSeconds"])))
    growth = []
    smaller = []
    for name, job in sorted(measured["jobs"].items()):
        reference = (baseline or {}).get("jobs", {}).get(name)
        if grown(job["queueSeconds"], (reference or {}).get("queueSeconds", 0), tolerance, minimum):
            growth.append("%s waited %s for a runner" % (name, minutes(job["queueSeconds"])))
        if reference is None:
            if baseline is not None:
                growth.append("%s is new since the baseline (%s)" % (name, minutes(job["runSeconds"])))
            continue
        if grown(job["runSeconds"], reference["runSeconds"], tolerance, minimum):
            growth.append("%s ran %s instead of %s" % (name, minutes(job["runSeconds"]), minutes(reference["runSeconds"])))
        elif job["runSeconds"] > reference["runSeconds"]:
            smaller.append((job["runSeconds"] - reference["runSeconds"], "%s ran %ds instead of %ds" % (
                name, job["runSeconds"], reference["runSeconds"])))
        if reference.get("runner") and job["runner"] != reference["runner"]:
            lines.append("%s ran on %s, the baseline on %s; its steps are not compared." % (
                name, job["runner"] or "an unlabeled runner", reference["runner"]))
            continue
        for step, duration in job["steps"].items():
            before = reference["steps"].get(step)
            if before is None:
                if duration >= minimum:
                    growth.append("%s / %s is new (%ds)" % (name, step, duration))
            elif grown(duration, before, tolerance, minimum):
                growth.append("%s / %s grew from %ds to %ds" % (name, step, before, duration))
            elif duration > before:
                smaller.append((duration - before, "%s / %s grew from %ds to %ds" % (name, step, before, duration)))
    failed = over_budget or slower
    if failed and not growth:
        growth = [text + " (within the tolerance)" for _, text in sorted(smaller, reverse=True)[:3]]
    return {"failed": failed, "lines": lines, "findings": findings, "growth": growth, "compared": baseline is not None}


def render(result):
    text = list(result["lines"])
    if result["findings"]:
        text.append("Defect: " + "; ".join(result["findings"]) + ".")
    text.extend("- " + item for item in result["growth"])
    if result["failed"] and not result["growth"] and result.get("compared"):
        text.append("- No job or step grew against the baseline.")
    return text


def annotate(message):
    print("::error title=CI time budget::" + message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A"))


def command_check(arguments):
    budgets = load_budgets(arguments.budgets)
    require(arguments.stage in budgets["stages"], "Unknown stage " + arguments.stage)
    if arguments.jobs_json:
        jobs = json.loads(Path(arguments.jobs_json).read_text())["jobs"]
    else:
        jobs = read_jobs(arguments.repository, arguments.run_id, arguments.attempt)
    result = evaluate(budgets, arguments.stage, arguments.variant, jobs, arguments.exclude_job)
    text = render(result)
    print("\n".join(text))
    if result["failed"]:
        annotate("; ".join(result["findings"] + result["growth"]))
    summary = "\n".join(line if line.startswith("- ") else line + "\n" for line in text) + "\n"
    path = arguments.summary or os.environ.get("GITHUB_STEP_SUMMARY")
    if path:
        with open(path, "a") as handle:
            handle.write("## CI time budget\n\n" + summary)
    if arguments.check_run_sha:
        title = ("%s: " % arguments.stage) + ("; ".join(result["findings"]) if result["failed"] else "within budget")
        if not publish_check_run(arguments.repository, arguments.check_run_sha,
                                 "CI time budget (%s)" % arguments.stage, result["failed"], title[:200], summary):
            # Failing this job would fail the measured run and void its source proof and test reuse.
            annotate("the verdict could not be published as a check run: " + title)
        return 0
    return 1 if result["failed"] else 0


def command_record(arguments):
    budgets = load_budgets(arguments.budgets)
    stage = budgets["stages"][arguments.stage]
    if arguments.jobs_json:
        jobs = json.loads(Path(arguments.jobs_json).read_text())["jobs"]
    else:
        jobs = read_jobs(arguments.repository, arguments.run_id, arguments.attempt)
    selected = stage_jobs(jobs, stage["jobs"], set(arguments.exclude_job) | GUARD_JOBS)
    require(selected, "No stage job ran in run %s" % arguments.run_id)
    entry = {"runId": int(arguments.run_id), "reason": arguments.reason,
             "recordedFrom": min(job["created_at"] for job in selected)}
    entry.update(measure(selected))
    print(json.dumps({arguments.variant or "default": entry}, indent=2))
    return 0


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("check", "record"):
        command = commands.add_parser(name)
        command.add_argument("--stage", required=True)
        command.add_argument("--variant", default="")
        command.add_argument("--run-id", required=True)
        command.add_argument("--attempt", default="1")
        command.add_argument("--repository", default=REPOSITORY)
        command.add_argument("--budgets", default=str(BUDGETS))
        command.add_argument("--jobs-json", help="Read job timings from a file instead of the GitHub API")
        command.add_argument("--exclude-job", action="append", default=[])
        if name == "check":
            command.add_argument("--summary")
            command.add_argument("--check-run-sha", help="Publish the verdict as a check run on this commit")
        else:
            command.add_argument("--reason", required=True)
    arguments = parser.parse_args(argv)
    try:
        return (command_check if arguments.command == "check" else command_record)(arguments)
    except (BudgetError, KeyError, TypeError, json.JSONDecodeError) as error:
        message = "cannot evaluate run timings: %s" % error
        annotate(message)
        if arguments.command == "check" and arguments.check_run_sha:
            if not publish_check_run(arguments.repository, arguments.check_run_sha,
                                     "CI time budget (%s)" % arguments.stage, True, message[:200], message):
                annotate("the verdict could not be published as a check run")
            return 0
        return 2


if __name__ == "__main__":
    sys.exit(main())
