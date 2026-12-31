import json
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import zipfile

import prepare_settings_pack_artifacts as preparer
from settings_baseline_pack import MANIFEST, baseline_manifest, lower_version


SCHEMA = "musicvideo/3.0.0"


def pack(version, contract, schema=SCHEMA):
    return {"id": "musicvideo", "displayName": "Music Video", "version": version, "projectSchema": schema,
            "minAppVersion": "0.8.0", "migratesFrom": ["musicvideo/2.0.0"], "engineContract": contract}


def entry(version, contract, schema=SCHEMA, minimum="0.8.0"):
    value = {"id": "musicvideo", "version": version, "engineContract": contract, "projectSchema": schema, "minAppVersion": minimum}
    return {key: item for key, item in value.items() if item is not None}


class PublishedPackSelectionTests(unittest.TestCase):
    target = pack("0.7.6", 14)

    def select(self, *published):
        catalog = {"schema": "plugins/v2", "plugins": [{"id": "documentary", "version": "0.7.5"}, *(entry(*row) for row in published)]}
        accepted, refused = preparer.select_published(preparer.older_entries(catalog, self.target["version"]), self.target, 14, (0, 8, 1))
        return accepted and accepted["version"], refused["version"]

    def test_the_newest_accepted_pack_is_the_baseline_and_the_newest_older_contract_is_refused(self):
        self.assertEqual(self.select(("0.7.1", 13), ("0.7.4", 14), ("0.7.10", 14), ("0.7.5", 14), ("0.7.2", 13)), ("0.7.5", "0.7.2"))
        # A later version with an older contract hides no accepted one below it.
        self.assertEqual(self.select(("0.7.5", 13), ("0.7.4", 14)), ("0.7.4", "0.7.5"))

    def test_an_entry_the_app_cannot_use_hides_no_usable_older_one(self):
        self.assertEqual(self.select(("0.7.5", 14, SCHEMA, "0.9.0"), ("0.7.4", 14), ("0.7.2", 13)), ("0.7.4", "0.7.2"))
        self.assertEqual(self.select(("0.7.5", 14, "musicvideo/1.0.0"), ("0.7.4", 14, "musicvideo/2.0.0"), ("0.7.2", 13)), ("0.7.4", "0.7.2"))
        # The refusal case needs a pack that only its contract rules out.
        self.assertEqual(self.select(("0.7.4", 14), ("0.7.3", 13, SCHEMA, "0.9.0"), ("0.7.2", 13)), ("0.7.4", "0.7.2"))

    def test_without_an_accepted_pack_there_is_no_published_baseline(self):
        self.assertEqual(self.select(("0.5.8", None), ("0.6.0", None), ("0.7.6", 14)), (None, "0.6.0"))

    def test_the_refusal_case_cannot_be_skipped(self):
        with self.assertRaises(ValueError):
            self.select(("0.7.5", 14))

    def test_an_ambiguous_or_unsupported_catalog_fails(self):
        for rows in ((("0.7.2", 13), ("0.7.2", 14)), (("0.7.2", 13), ("0.7.5", 15))):
            with self.subTest(rows=rows), self.assertRaises(ValueError):
                self.select(*rows)
        with self.assertRaises(ValueError):
            preparer.older_entries({"schema": "plugins/v3", "plugins": []}, "0.7.6")
        with self.assertRaises(ValueError):
            preparer.release_asset({"tag_name": "other", "assets": [{"name": "catalog.json"}]}, "catalog.json")


class BuiltBaselineTests(unittest.TestCase):
    def test_the_next_lower_version(self):
        for value, expected in (("0.7.4", "0.7.3"), ("0.8.0", "0.7.999"), ("1.0.0", "0.999.999")):
            with self.subTest(value=value):
                self.assertEqual(lower_version(value), expected)
        for value in ("0.0.0", "0.7", "0.7.4-rc1"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                lower_version(value)

    def test_only_the_version_differs_from_the_source_pack(self):
        source = json.loads(MANIFEST.read_text())
        changed = baseline_manifest(source)
        self.assertEqual({key for key in source if source[key] != changed[key]}, {"version"})
        target = pack("0.7.4", 14)
        preparer.require_built(pack("0.7.3", 14), target)
        for other in (pack("0.7.4", 14), pack("0.7.2", 14), pack("0.7.3", 13), pack("0.7.3", 14, "musicvideo/2.0.0")):
            with self.subTest(other=other), self.assertRaises(ValueError):
                preparer.require_built(other, target)


class PreparationTests(unittest.TestCase):
    """The whole selection with synthetic archives instead of ditto and GitHub."""
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.source = json.loads(MANIFEST.read_text())
        self.contract = preparer.engine_contracts()[0]

    def archive(self, path, version, contract):
        info = {"NGVPackID": "musicvideo", "NGVPackDisplayName": "Music Video", "CFBundleShortVersionString": version,
                "NGVProjectSchema": self.source["projectSchema"], "NGVMinAppVersion": self.source["minAppVersion"],
                "NGVMigratesFrom": self.source["migratesFrom"], "NGVEngineContract": contract}
        with zipfile.ZipFile(path, "w") as bundle:
            bundle.writestr("musicvideo.ngvpack/Contents/Info.plist", plistlib.dumps(info))
        return path

    def prepare(self, published, built=None, unlisted=(), listed=None):
        channel = self.root / "channel"
        channel.mkdir()
        rows = []
        for version, contract in published.items():
            path = self.archive(channel / f"musicvideo-{version}.ngvpack.zip", version, contract)
            if version not in unlisted:
                rows.append({**entry(version, contract, self.source["projectSchema"], self.source["minAppVersion"]), "sha256": preparer.digest(path), **(listed or {}).get(version, {})})
        (channel / "catalog.json").write_text(json.dumps({"schema": "plugins/v2", "plugins": rows}))
        assets = [{"id": number, "name": path.name, "digest": "sha256:" + preparer.digest(path)}
                  for number, path in enumerate(sorted(channel.iterdir()), 1)]
        bundles = {}
        for name, version in (("current", self.source["version"]), ("built", built or lower_version(self.source["version"]))):
            (self.root / name).mkdir()
            bundles[str((self.root / name).resolve())] = version

        def command(arguments):
            if arguments[:2] == ["/usr/bin/ditto", "-x"]:
                with zipfile.ZipFile(arguments[3]) as bundle:
                    bundle.extractall(arguments[4])
            elif arguments[0] == "/usr/bin/ditto":
                self.archive(Path(arguments[-1]), bundles[arguments[-2]], self.contract)
            elif arguments[1] == "api":
                return json.dumps({"id": 7, "tag_name": "plugins", "assets": assets})
            else:
                name = arguments[arguments.index("--pattern") + 1]
                (Path(arguments[-1]) / name).write_bytes((channel / name).read_bytes())
            return ""

        outputs = self.root / "github-output"
        arguments = ["prepare", "--current-pack", str(self.root / "current"), "--built-baseline", str(self.root / "built"),
                     "--output", str(self.root / "packs"), "--github-output", str(outputs)]
        with patch.object(preparer, "command", command), patch("sys.argv", arguments), patch("builtins.print"):
            preparer.main()
        paths = dict(line.split("=", 1) for line in outputs.read_text().splitlines())
        started = plistlib.loads((Path(paths.pop("baseline_bundle")) / "Contents/Info.plist").read_bytes())
        self.assertEqual(started["CFBundleShortVersionString"], preparer.pack_metadata(Path(paths["baseline"]))["version"])
        versions = {name: preparer.pack_metadata(Path(path))["version"] for name, path in paths.items()}
        return json.loads((self.root / "packs/pack-pair.json").read_text()), versions

    def test_without_an_accepted_published_pack_the_evidence_names_the_built_baseline(self):
        evidence, versions = self.prepare({"0.5.8": self.contract - 2, "0.7.2": self.contract - 1})
        lower = lower_version(self.source["version"])
        self.assertEqual(versions, {"baseline": lower, "target": self.source["version"], "refused": "0.7.2"})
        self.assertEqual((evidence["baselineOrigin"], evidence["publishedBaseline"]), ("built from source", None))
        self.assertEqual(evidence["publishedRefused"]["assetName"], "musicvideo-0.7.2.ngvpack.zip")

    def test_an_accepted_published_pack_replaces_the_built_one(self):
        evidence, versions = self.prepare({"0.7.2": self.contract - 1, "0.7.3": self.contract}, built="0.0.1")
        self.assertEqual((versions["baseline"], versions["refused"]), ("0.7.3", "0.7.2"))
        self.assertEqual((evidence["baselineOrigin"], evidence["publishedBaseline"]["assetName"]),
                         ("published", "musicvideo-0.7.3.ngvpack.zip"))

    def test_an_uploaded_pack_the_catalog_does_not_name_is_not_published(self):
        evidence, versions = self.prepare({"0.7.2": self.contract - 1, "0.7.3": self.contract}, unlisted=("0.7.3",))
        self.assertEqual((evidence["baselineOrigin"], versions["refused"]), ("built from source", "0.7.2"))

    def test_a_pack_that_differs_from_its_catalog_entry_fails(self):
        for listed in ({"sha256": "0" * 64}, {"engineContract": self.contract - 3}, {"minAppVersion": "0.0.1"}):
            with self.subTest(listed=listed), self.assertRaisesRegex(ValueError, "disagree"):
                self.prepare({"0.7.2": self.contract - 1}, listed={"0.7.2": listed})
            self.root = self.root / "next"
            self.root.mkdir()

    def test_a_built_baseline_of_another_version_fails(self):
        with self.assertRaises(ValueError):
            self.prepare({"0.7.2": self.contract - 1}, built="0.7.1")


if __name__ == "__main__":
    unittest.main()
