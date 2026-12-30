import hashlib
import json
import unittest
from pathlib import Path

from bundle_production_knowledge_archive import build

ROOT = Path(__file__).resolve().parents[1]
ARCHIVES = ROOT / "Engine/Sources/NexGenEngine/Resources/ProductionKnowledge/archives"


CORPORA = {"3.6.0": "ai-film-production-3.6", "3.8.2": "ai-film-production-3.8"}
COUNTS = {"3.6.0": (306, 728, 1), "3.8.2": (325, 893, 3)}


class ProductionKnowledgeArchiveTests(unittest.TestCase):
    def test_committed_archives_are_the_bundles_of_the_corpora(self):
        expected = []
        for version, (sections, units, scripts) in COUNTS.items():
            name, data, inventory = build(version)
            self.assertEqual((ARCHIVES / name).read_bytes(), data,
                             "the %s archive is stale; rerun bundle_production_knowledge_archive.py --version %s" % (version, version))
            expected.append({"sourceVersion": version, "path": name, "sha256": hashlib.sha256(data).hexdigest()})
            self.assertEqual(inventory["section"], sections)
            self.assertEqual(inventory["unit"], units)
            self.assertEqual(inventory["lint-reference"], scripts)
        manifest = json.loads((ARCHIVES / "manifest.json").read_text())
        self.assertEqual(manifest["schemaVersion"], "production-knowledge-archive-manifest.v1")
        self.assertEqual(manifest["archives"], expected)

    def test_382_archive_carries_every_conserved_script(self):
        archive = json.loads((ARCHIVES / "ai-film-production-3.8.2.json").read_text())
        inventory = json.loads((ROOT / "docs/production-knowledge/ai-film-production-3.8/inventory.json").read_text())
        scripts = {item["path"]: item["sha256"] for item in inventory["sourceFiles"] if item["path"].startswith("scripts/")}
        self.assertEqual(sorted(scripts), ["scripts/check_review.py", "scripts/check_revision.py", "scripts/lint_prompt.py"])
        records = {item["source"]["path"]: item for item in archive["records"] if item["kind"] == "lint-reference"}
        self.assertEqual({path: item["sha256"] for path, item in records.items()}, scripts)
        self.assertEqual(archive["lintReference"]["sourcePath"], "scripts/lint_prompt.py")
        sections = {item["id"] for item in archive["records"] if item["kind"] == "section"}
        self.assertTrue(all(item["sectionID"] in sections for item in records.values()))
        self.assertEqual(archive["sourceCommit"], "d2b403dd01d8ebe5d51b25cffb836dbc404aa806")

    def test_direction_examples_are_not_dated_evidence(self):
        archive = json.loads((ARCHIVES / "ai-film-production-3.8.2.json").read_text())
        dispositions = {item["disposition"] for item in archive["records"]
                        if item["source"]["path"] == "references/direction-examples.md"}
        self.assertEqual(dispositions, {"worked-example-not-project-canon"})

    def test_shared_lint_units_and_medium_selection_come_from_the_corpus(self):
        for version, folder in CORPORA.items():
            archive = json.loads((ARCHIVES / ("ai-film-production-%s.json" % version)).read_text())
            plans = json.loads((ROOT / "docs/production-knowledge" / folder / "retrieval-plans.json").read_text())
            techniques = {item["id"]: item for item in archive["techniques"]}
            for technique in plans["techniques"]:
                self.assertEqual(techniques[technique["id"]]["sharedUnitIDs"], plans["sharedVideoLintUnitIDs"])
                self.assertEqual(techniques[technique["id"]]["techniqueEntryIDs"], technique["techniqueEntryIDs"])
            records = {item["id"]: item for item in archive["records"]}
            selection = techniques["C"]["mediumSelection"]
            self.assertEqual(records[selection["tableUnitID"]]["text"].splitlines()[0].split("|")[1].strip(), "Medium / era")
            rows = [item for item in archive["records"] if item["kind"] == "medium-row"]
            self.assertEqual(len(rows), 30)
            for row in rows:
                self.assertIn(row["text"], records[selection["tableUnitID"]]["text"])
            for example in selection["examples"]:
                self.assertIn(records[example["mediumIDs"][0]]["title"], records[example["unitID"]]["text"])


if __name__ == "__main__":
    unittest.main()
