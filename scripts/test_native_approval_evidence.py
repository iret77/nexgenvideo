import unittest

from native_approval_evidence import approved_documents, native_approvals


def approval(label, document, **changes):
    evidence = {"phase": label, "approvedPersisted": True, "approvalState": "approved", "artifactSHA256": document * 64,
                "gatesBeforeSHA256": "a" * 64, "gatesAfterSHA256": "b" * 64, **changes}
    return [{"kind": "pointer", "id": "agent.gate.approve"},
            {"kind": "verified-state", "label": "native approval " + label, "evidence": evidence}]


class NativeApprovalEvidenceTests(unittest.TestCase):
    def test_each_phase_keeps_its_documents_in_order(self):
        rows = approval("shotlist", "1") + approval("sanity", "2") + approval("shotlist", "3")
        self.assertEqual(approved_documents(rows, "shotlist"), ["1" * 64, "3" * 64])
        self.assertEqual(approved_documents(rows, "sanity"), ["2" * 64])
        self.assertEqual(approved_documents(rows, "frames"), [])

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
