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


def asset(version):
    return {"id": 12, "name": f"musicvideo-{version}.ngvpack.zip"}


class PublishedPackSelectionTests(unittest.TestCase):
    target = pack("0.7.6", 14)

    def select(self, published):
        """`published` maps each version to its engine contract."""
        release = {"tag_name": "plugins", "assets": [asset(version) for version in published] + [{"name": "catalog.json"}]}
        accepted, refused = preparer.select_published(
            preparer.older_assets(release, self.target["version"]), self.target, 14,
            lambda item: pack(item["name"].split("-")[1].removesuffix(".ngvpack.zip"), published[
                item["name"].split("-")[1].removesuffix(".ngvpack.zip")]))
        return accepted and accepted[1]["version"], refused[1]["version"]

    def test_the_newest_accepted_pack_is_the_baseline_and_the_newest_older_contract_is_refused(self):
        self.assertEqual(self.select({"0.7.1": 13, "0.7.4": 14, "0.7.10": 14, "0.7.5": 14, "0.7.2": 13}), ("0.7.5", "0.7.2"))

    def test_without_an_accepted_pack_there_is_no_published_baseline(self):
        self.assertEqual(self.select({"0.5.8": 9, "0.7.2": 13, "0.7.6": 14}), (None, "0.7.2"))

    def test_the_refusal_case_cannot_be_skipped(self):
        with self.assertRaises(ValueError):
            self.select({"0.7.5": 14})

    def test_a_foreign_release_or_mislabelled_pack_fails(self):
        with self.assertRaises(ValueError):
            preparer.older_assets({"tag_name": "other", "assets": []}, "0.7.6")
        with self.assertRaises(ValueError):
            preparer.select_published([asset("0.7.5")], self.target, 14, lambda _: pack("0.7.4", 13))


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
        self.contract = int(preparer.re.search(r"minimumCompatible = (\d+)", (
            preparer.ROOT / "Engine/Sources/NexGenEngine/Packs/EngineContract.swift").read_text()).group(1))

    def archive(self, path, version, contract):
        info = {"NGVPackID": "musicvideo", "NGVPackDisplayName": "Music Video", "CFBundleShortVersionString": version,
                "NGVProjectSchema": self.source["projectSchema"], "NGVMinAppVersion": self.source["minAppVersion"],
                "NGVMigratesFrom": self.source["migratesFrom"], "NGVEngineContract": contract}
        with zipfile.ZipFile(path, "w") as bundle:
            bundle.writestr("musicvideo.ngvpack/Contents/Info.plist", plistlib.dumps(info))
        return path

    def prepare(self, published, built=None):
        channel = self.root / "channel"
        channel.mkdir()
        assets = []
        for number, (version, contract) in enumerate(published.items(), 1):
            path = self.archive(channel / asset(version)["name"], version, contract)
            assets.append({"id": number, "name": path.name, "digest": "sha256:" + preparer.digest(path)})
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

    def test_a_built_baseline_of_another_version_fails(self):
        with self.assertRaises(ValueError):
            self.prepare({"0.7.2": self.contract - 1}, built="0.7.1")


if __name__ == "__main__":
    unittest.main()
