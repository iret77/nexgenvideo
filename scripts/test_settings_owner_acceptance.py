import copy
import unittest

from settings_owner_acceptance import catalog_publication_evidence


class CatalogPublicationEvidenceTests(unittest.TestCase):
    passing = {"catalogPublication": {
        "syntheticEntries": 1600, "publications": 4, "publishedVideoModels": [1600, 1600, 1600, 1600],
        "heartbeatIntervalSeconds": 0.05, "heartbeatSamples": 120, "maximumMainThreadGapSeconds": 0.31,
        "maximumAllowedGapSeconds": 1.0,
    }}

    def changed(self, **fields):
        result = copy.deepcopy(self.passing)
        result["catalogPublication"].update(fields)
        return result

    def test_a_measured_realistic_catalog_without_stall_passes(self):
        self.assertEqual(catalog_publication_evidence(self.passing),
                         {"entries": 1600, "publications": 4, "maximumMainThreadGapSeconds": 0.31})

    def test_a_stall_of_one_second_or_more_fails(self):
        for gap in (1.0, 34.2):
            with self.assertRaises(AssertionError):
                catalog_publication_evidence(self.changed(maximumMainThreadGapSeconds=gap))

    def test_a_missing_or_unmeasured_case_fails(self):
        for result in ({}, self.changed(heartbeatSamples=0), self.changed(maximumMainThreadGapSeconds=None),
                       self.changed(maximumAllowedGapSeconds=5.0)):
            with self.assertRaises(AssertionError):
                catalog_publication_evidence(result)

    def test_a_small_or_single_publication_fails(self):
        for result in (self.changed(syntheticEntries=200), self.changed(publishedVideoModels=[1600, 1600, 900, 1600]),
                       self.changed(publications=2, publishedVideoModels=[1600, 1600]),
                       self.changed(publications=4, publishedVideoModels=[1600, 1600, 1600])):
            with self.assertRaises(AssertionError):
                catalog_publication_evidence(result)


if __name__ == "__main__":
    unittest.main()
