import hashlib
import json
import unittest
from pathlib import Path

from bundle_production_knowledge_archive import build

ROOT = Path(__file__).resolve().parents[1]
ARCHIVES = ROOT / "Engine/Sources/NexGenEngine/Resources/ProductionKnowledge/archives"


class ProductionKnowledgeArchiveTests(unittest.TestCase):
    def test_committed_archive_is_the_bundle_of_the_corpus(self):
        name, data, inventory = build("3.6.0")
        self.assertEqual((ARCHIVES / name).read_bytes(), data,
                         "the 3.6.0 archive is stale; rerun bundle_production_knowledge_archive.py --version 3.6.0")
        manifest = json.loads((ARCHIVES / "manifest.json").read_text())
        self.assertEqual(manifest["schemaVersion"], "production-knowledge-archive-manifest.v1")
        self.assertEqual(manifest["archives"], [
            {"sourceVersion": "3.6.0", "path": name, "sha256": hashlib.sha256(data).hexdigest()},
        ])
        self.assertEqual(inventory["section"], 306)
        self.assertEqual(inventory["unit"], 728)

    def test_shared_lint_units_and_medium_selection_come_from_the_corpus(self):
        archive = json.loads((ARCHIVES / "ai-film-production-3.6.0.json").read_text())
        plans = json.loads((ROOT / "docs/production-knowledge/ai-film-production-3.6/retrieval-plans.json").read_text())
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
