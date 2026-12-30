"""The jobs of a release run across its attempts, and the attempts a re-run may add."""
import json
import os
from pathlib import Path

from retained_app_test_products import api, require


GUARD_STEP = 'Refuse a re-run that cannot continue'
# GitHub lists a job that a re-run did not repeat again, with a new ID and attempt but with this execution.
EXECUTION = ('runner_id', 'runner_name', 'started_at', 'completed_at', 'conclusion', 'head_sha')


def job_history(fetch, run):
    """The jobs of every attempt, oldest first; a repeated listing is replaced by the job that ran."""
    run_id, attempts = run.get('id'), run.get('run_attempt')
    require(type(attempts) is int and 1 <= attempts <= 20, 'Release run has no valid attempt')
    history, ran = [], {}
    for attempt in range(1, attempts + 1):
        listed = fetch(f'actions/runs/{run_id}/attempts/{attempt}/jobs?per_page=100')
        require(listed.get('total_count') == len(listed.get('jobs', [])), 'Incomplete release job inventory')
        current = []
        for job in listed['jobs']:
            earlier = next((old for old in ran.get(job.get('name'), []) if old.get('runner_id') is not None
                            and old.get('started_at') and all(job.get(key) == old.get(key) for key in EXECUTION)), None)
            require(earlier is not None or job.get('run_attempt') == attempt, 'Release job belongs to another attempt')
            current.append(earlier or job)
        for job in current:
            if not any(job is old for old in ran.setdefault(job.get('name'), [])):
                ran[job.get('name')].append(job)
        history.append(current)
    return history


def release_job(history):
    """The last release job that did more than refuse its re-run."""
    jobs = []
    for job in (job for attempt in history for job in attempt if job.get('name') == 'release'):
        refused = any(step.get('name') == GUARD_STEP and step.get('conclusion') == 'failure' for step in job.get('steps', []))
        if job.get('conclusion') != 'skipped' and not refused and not any(job is old for old in jobs):
            jobs.append(job)
    require(jobs, 'Release run has no release job')
    return jobs[-1]


def require_continuable(job, attempt, inputs, names, source, run_id):
    if attempt == 1:
        return
    require(inputs.get('internal_image_only') in (True, 'true'),
            'Only an internal image can be re-run; start a new release run')
    if job != 'release':
        return
    require(not inputs.get('signed_build_run_id') and not inputs.get('notary_progress_run_id'),
            'A continued build cannot be re-run; start a new run with the same continuation input')
    if 'release-signed-input-' + source + '-proof' in names:
        submitted = any(name.startswith('release-') and '-notary-' in name and name.endswith(source) for name in names)
        selector = 'notary_progress_run_id' if submitted else 'signed_build_run_id'
        raise ValueError(f'This run already recorded its signed build; start a new run with {selector}={run_id} instead')


def main():
    run_id, attempt = int(os.environ['GITHUB_RUN_ID']), int(os.environ['GITHUB_RUN_ATTEMPT'])
    names = set()
    if attempt > 1:
        listed = api(f'actions/runs/{run_id}/artifacts?per_page=100')
        require(listed['total_count'] == len(listed['artifacts']), 'Incomplete artifact inventory')
        names = {item['name'] for item in listed['artifacts']}
    inputs = json.loads(Path(os.environ['GITHUB_EVENT_PATH']).read_bytes())['inputs']
    require_continuable(os.environ['GITHUB_JOB'], attempt, inputs, names, os.environ['GITHUB_SHA'], run_id)


if __name__ == '__main__':
    try:
        main()
    except ValueError as error:
        raise SystemExit('::error::' + str(error))
