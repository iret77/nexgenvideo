import hashlib
import unittest

from native_approval_evidence import FILM_PHASES, approval_sequence, film_approved, native_approvals


def approval(label, document, **changes):
    evidence = {"phase": label, "approvedPersisted": True, "approvalState": "approved", "artifactSHA256": document * 64,
                "gatesBeforeSHA256": "a" * 64, "gatesAfterSHA256": "b" * 64, **changes}
    return [{"kind": "pointer", "id": "agent.gate.approve"},
            {"kind": "verified-state", "label": "native approval " + label, "evidence": evidence}]


class NativeApprovalEvidenceTests(unittest.TestCase):
    def test_the_sequence_keeps_phases_and_documents_in_click_order(self):
        rows = approval("shotlist", "1") + approval("sanity", "2") + approval("shotlist", "3")
        self.assertEqual(approval_sequence(rows), [("shotlist", "1" * 64), ("sanity", "2" * 64), ("shotlist", "3" * 64)])

    def test_a_film_is_approved_phase_by_phase_for_its_used_documents(self):
        def rows(phases, changed=None):
            return [row for phase in phases for row in approval(phase, "0",
                artifactSHA256=hashlib.sha256(b"other" if phase == changed else phase.encode()).hexdigest())]
        swapped = list(FILM_PHASES)
        swapped[2:4] = reversed(swapped[2:4])
        self.assertTrue(film_approved(rows(FILM_PHASES), str.encode))
        self.assertFalse(film_approved(rows(swapped), str.encode))
        self.assertFalse(film_approved(rows(FILM_PHASES, changed="bible"), str.encode))
        self.assertFalse(film_approved(rows(FILM_PHASES[:-1]), str.encode))

    def test_one_click_never_covers_two_approvals(self):
        rows = approval("shotlist", "1") + approval("sanity", "2")[1:]
        with self.assertRaisesRegex(ValueError, "sanity"):
            native_approvals(rows)

    def test_the_former_sidebar_control_is_no_approval(self):
        rows = approval("shotlist", "1")
        rows[0]["id"] = "pipeline.overview.approve.shotlist"
        with self.assertRaises(ValueError):
            native_approvals(rows)

    def test_an_unsaved_or_unbound_approval_is_refused(self):
        for changes in ({"approvedPersisted": False}, {"approvalState": "draft"}, {"artifactSHA256": None},
                        {"gatesAfterSHA256": "a" * 64}, {"phase": "frames"}):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                native_approvals(approval("shotlist", "1", **changes))


if __name__ == "__main__":
    unittest.main()
