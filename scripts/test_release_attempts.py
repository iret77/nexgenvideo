import copy
import unittest

from release_attempts import GUARD_STEP, job_history, release_job, require_continuable


SOURCE = 'a' * 40


def job(name, identifier, attempt, conclusion='success', runner=1, start='10:00', steps=()):
    return {'id': identifier, 'name': name, 'run_attempt': attempt, 'head_sha': SOURCE, 'conclusion': conclusion,
            'runner_id': runner, 'runner_name': f'mac-{runner}', 'started_at': start, 'completed_at': start + ':59',
            'steps': [{'name': step, 'conclusion': 'failure'} for step in steps]}


def history(*attempts):
    def fetch(path):
        jobs = copy.deepcopy(attempts[int(path.split('/')[4]) - 1])
        return {'total_count': len(jobs), 'jobs': jobs}
    return job_history(fetch, {'id': 7, 'run_attempt': len(attempts)})


class ReleaseAttemptsTests(unittest.TestCase):
    first = [job('release-tests', 1, 1), job('release', 2, 1, 'failure', runner=2)]

    def test_a_repeated_listing_is_the_job_that_ran_and_a_repeated_job_is_not(self):
        listed = history(self.first, [job('release-tests', 11, 2), job('release', 12, 2, runner=2, start='12:00')],
                         [job('release-tests', 21, 3), job('release', 22, 3, runner=2, start='12:00')])
        self.assertEqual([[item['id'] for item in jobs] for jobs in listed], [[1, 2], [1, 12], [1, 12]])

    def test_a_job_of_another_attempt_that_never_ran_before_is_refused(self):
        for changed in (job('release-tests', 11, 1, start='11:00'), job('release-tests', 11, 1, runner=5)):
            with self.subTest(changed), self.assertRaisesRegex(ValueError, 'another attempt'):
                history(self.first, [changed])

    def test_the_release_job_is_the_last_one_that_did_more_than_refuse(self):
        refused = job('release', 12, 2, 'failure', runner=2, start='12:00', steps=(GUARD_STEP,))
        self.assertEqual(release_job(history(self.first, [refused]))['id'], 2)
        self.assertEqual(release_job(history(self.first, [job('release', 12, 2, 'skipped', start='12:00')]))['id'], 2)
        self.assertEqual(release_job(history(self.first, [job('release', 12, 2, 'failure', start='12:00')]))['id'], 12)

    def test_a_rerun_continues_only_an_internal_image_without_a_recorded_signed_build(self):
        proof, state = f'release-signed-input-{SOURCE}-proof', f'release-notary-state-{SOURCE}'
        image = {'internal_image_only': True}
        def check(name, attempt, inputs, names=()):
            require_continuable(name, attempt, inputs, set(names), SOURCE, 7)
        check('release', 1, {}, (proof,))
        check('release', 2, image)
        check('release-tests', 2, image, (proof,))
        for name, inputs, names, reason in (
                ('release-tests', {}, (), 'Only an internal image'), ('release', {}, (), 'Only an internal image'),
                ('release', dict(image, signed_build_run_id='5'), (), 'same continuation input'),
                ('release', dict(image, notary_progress_run_id='5'), (), 'same continuation input'),
                ('release', image, (proof,), 'signed_build_run_id=7'),
                ('release', image, (proof, state), 'notary_progress_run_id=7')):
            with self.subTest(reason=reason, name=name), self.assertRaisesRegex(ValueError, reason):
                check(name, 2, inputs, names)


if __name__ == '__main__':
    unittest.main()
