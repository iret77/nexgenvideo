from copy import deepcopy
import hashlib
import unittest

from production_source_video_owner_evidence import validate_completed_output


class CompletedOutputEvidenceTests(unittest.TestCase):
    def setUp(self):
        video, package = "a" * 64, "b" * 64
        take = hashlib.sha256(("ASSET\n" + video).encode()).hexdigest()
        common = {"transactionId": "T", "model": "runway/aleph2", "provider": "runway", "endpoint": "runway/aleph2"}
        self.events = [{**common, "kind": "reserved"},
                       {**common, "kind": "submitted", "generationPackageID": package, "providerRequestId": "task"},
                       {**common, "kind": "settled", "generationPackageID": package}]
        self.values = {
            "record": {"takeID": take, "generation": {"id": "ASSET"},
                       "output": {"id": take, "path": "pipeline/renders/p/" + take + ".mov", "role": "host.production-video", "sha256": video}},
            "generated": {"assetID": "ASSET", "spendEvents": self.events[:2],
                          "output": {"id": "ASSET", "path": "media/gen.mov", "role": "host.generated-output", "sha256": video}},
            "request": {"takeID": take, "outputSHA256": video, "packageSHA256": package, "providerRequestID": "task",
                        "modelID": "runway/aleph2", "providerID": "runway", "endpoint": "runway/aleph2"},
            "batch": {"authoritySpendEvents": self.events, "journal": {"executions": [
                {"state": "complete", "outputAssetIDs": ["ASSET"], "transactionID": "T", "providerRequestID": "task"}]}}}

    def rejects(self, *path, value):
        values = deepcopy(self.values)
        target = values
        for key in path[:-1]:
            target = target[key]
        target[path[-1]] = value
        with self.subTest(path=path), self.assertRaises(ValueError):
            validate_completed_output(**values)

    def test_copied_take_and_later_settlement_are_accepted(self):
        validate_completed_output(**self.values)

    def test_another_file_take_or_generation_is_rejected(self):
        self.rejects("record", "output", "sha256", value="c" * 64)
        self.rejects("generated", "output", "sha256", value="c" * 64)
        self.rejects("record", "takeID", value="c" * 64)
        self.rejects("record", "output", "id", value="c" * 64)
        self.rejects("record", "generation", "id", value="OTHER")
        self.rejects("generated", "assetID", value="OTHER")
        self.rejects("batch", "journal", "executions", 0, "outputAssetIDs", value=["OTHER"])
        self.rejects("batch", "journal", "executions", 0, "state", value="failed")

    def test_missing_settlement_foreign_transaction_or_invented_cost_is_rejected(self):
        self.rejects("batch", "authoritySpendEvents", value=self.events[:2])
        self.rejects("generated", "spendEvents", value=self.events[:1])
        self.rejects("generated", "spendEvents", 1, "providerRequestId", value="other")
        self.rejects("batch", "authoritySpendEvents", 2, "transactionId", value="other")
        self.rejects("batch", "authoritySpendEvents", 2, "generationPackageID", value="c" * 64)
        self.rejects("batch", "authoritySpendEvents", 2, "money", value={"amount": 1})
        self.rejects("request", "providerRequestID", value="other")


if __name__ == "__main__":
    unittest.main()
