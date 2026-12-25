import unittest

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

    def test_stable_pin_requires_original_bytes(self):
        baseline = {"version": "0.5.8"}
        require_baseline(STABLE_PROFILE, baseline, STABLE_058_SHA256)
        with self.assertRaises(ValueError):
            require_baseline(STABLE_PROFILE, baseline, "0" * 64)


if __name__ == "__main__":
    unittest.main()
