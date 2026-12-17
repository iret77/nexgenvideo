import copy
import unittest

from pack_recovery_owner_acceptance import require_pack_pair
from prepare_settings_pack_artifacts import (
    STABLE_PROFILE, STABLE_058_SHA256, baseline_assets, require_baseline,
)


class PublishedPackProfileTests(unittest.TestCase):
    def asset(self, version):
        return {"id": 12, "name": "musicvideo-" + version + ".ngvpack.zip", "created_at": "2026-10-18T12:00:00Z"}

    def test_default_keeps_newest_compatible_selection_and_explicit_stable_pin_does_not_fallback(self):
        release = {"tag_name": "plugins", "assets": [self.asset("0.5.0"), self.asset("0.5.8"), self.asset("0.5.9")]}
        self.assertEqual([a["name"] for a in baseline_assets(release, "0.6.0")],
                         ["musicvideo-0.5.9.ngvpack.zip", "musicvideo-0.5.8.ngvpack.zip", "musicvideo-0.5.0.ngvpack.zip"])
        self.assertEqual(baseline_assets(release, "0.6.0", requested_version="0.5.8"), [release["assets"][1]])
        with self.assertRaises(ValueError):
            baseline_assets({**release, "tag_name": "other"}, "0.6.0", requested_version="0.5.8")
        with self.assertRaises(ValueError):
            baseline_assets({**release, "assets": release["assets"] + [self.asset("0.5.8")]},
                            "0.6.0", requested_version="0.5.8")
        release["assets"].pop(1)
        with self.assertRaises(ValueError):
            baseline_assets(release, "0.6.0", requested_version="0.5.8")

    def pair(self):
        baseline = {"id": "musicvideo", "version": "0.5.8", "projectSchema": "musicvideo/2.0.0",
                    "minAppVersion": "1.5.8", "engineContract": 9, "infoSHA256": "1" * 64,
                    "zipPath": "/synthetic/original-stable.zip"}
        target = {"id": "musicvideo", "version": "0.6.0", "projectSchema": "musicvideo/3.0.0",
                  "engineContract": 12, "zipPath": "/synthetic/current.zip"}
        pair = {"schema": "actual-settings-pack-pair/v1", "baselineProfile": STABLE_PROFILE,
                "baseline": baseline, "target": target, "rewrittenBundleMetadata": False,
                "publishedBaselineSHA256": "sha256:" + STABLE_058_SHA256, "targetArchiveSHA256": "2" * 64,
                "publishedBaseline": {"repository": "iret77/nexgenvideo", "releaseTag": "plugins",
                    "releaseID": 11, "assetID": 12, "assetName": "musicvideo-0.5.8.ngvpack.zip",
                    "digest": "sha256:" + STABLE_058_SHA256, "sourceCommit": None}}
        return pair, baseline, target

    def test_stable_pin_requires_original_bytes(self):
        _, baseline, _ = self.pair()
        require_baseline(STABLE_PROFILE, baseline, STABLE_058_SHA256)
        with self.assertRaises(ValueError):
            require_baseline(STABLE_PROFILE, baseline, "0" * 64)

    def test_recovery_receipt_binds_actual_zips_profile_release_and_source(self):
        pair, baseline, target = self.pair()
        require_pack_pair(pair, baseline, target, STABLE_058_SHA256, "2" * 64, STABLE_PROFILE)
        changes = [("baselineProfile", "unknown"), ("targetArchiveSHA256", "3" * 64),
                   ("rewrittenBundleMetadata", True), ("publishedBaselineSHA256", "sha256:" + "0" * 64)]
        for field, value in changes:
            changed = {**pair, field: value}
            with self.subTest(field=field), self.assertRaises(ValueError):
                require_pack_pair(changed, baseline, target, STABLE_058_SHA256, "2" * 64, STABLE_PROFILE)
        for field, value in (("releaseTag", "other"), ("sourceCommit", "0" * 40),
                             ("assetName", "musicvideo-0.5.0.ngvpack.zip"), ("repository", "foreign/repo"),
                             ("assetID", 0), ("releaseID", True), ("digest", "sha256:" + "0" * 64)):
            changed = copy.deepcopy(pair); changed["publishedBaseline"][field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                require_pack_pair(changed, baseline, target, STABLE_058_SHA256, "2" * 64, STABLE_PROFILE)
        for actual_baseline, actual_target in (({**baseline, "infoSHA256": "9" * 64}, target),
                                               (baseline, {**target, "version": "0.6.1"})):
            with self.assertRaises(ValueError):
                require_pack_pair(pair, actual_baseline, actual_target, STABLE_058_SHA256, "2" * 64, STABLE_PROFILE)


if __name__ == "__main__":
    unittest.main()
