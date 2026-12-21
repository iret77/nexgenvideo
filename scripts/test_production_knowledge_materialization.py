import hashlib
import json
import subprocess
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "docs/production-knowledge/ai-film-production-3.1.1"
RUNTIME = ROOT / "Engine/Sources/NexGenEngine/Resources/ProductionKnowledge"
SOURCE_360 = ROOT / "docs/production-knowledge/ai-film-production-3.6"
RUNTIME_360 = RUNTIME / "versions/3.6.0"
SOURCE_COMMIT_360 = "46a02f2038df1944ff58ff435fb406010f76b3e8"
SOURCE_382 = ROOT / "docs/production-knowledge/ai-film-production-3.8"
RUNTIME_382 = RUNTIME / "versions/3.8.2"
SOURCE_COMMIT_382 = "d2b403dd01d8ebe5d51b25cffb836dbc404aa806"


class ProductionKnowledgeMaterializationTests(unittest.TestCase):
    def read(self, path):
        return json.loads(path.read_text())

    def test_every_section_has_an_effective_runtime_disposition(self):
        ledger = self.read(SOURCE / "runtime-ledger.json")["sections"]
        contracts = {item["id"]: item for item in self.read(SOURCE / "application-contracts.json")}

        self.assertEqual(len(ledger), 254)
        self.assertEqual(sum(len(item["units"]) for item in ledger), 631)
        for item in ledger:
            contract = contracts[item["applicationContract"]]
            expected = "provenance-only" if contract["id"] == "packaging" else "runtime-active"
            self.assertEqual(item["consumerStatus"], expected)
            self.assertEqual(item["runtimeConsumers"], contract["runtimeConsumers"])
            self.assertTrue(item["activation"])
            self.assertTrue(item["verification"])
            self.assertTrue(item["disposition"])
            self.assertNotIn("pending", json.dumps(item).lower())

        index = self.read(SOURCE / "index.json")
        self.assertEqual(
            {item["id"]: item["runtimeStatus"] for item in index},
            {item["sectionID"]: item["consumerStatus"] for item in ledger},
        )

    def test_runtime_libraries_are_complete_and_phase_scoped(self):
        manifest = self.read(RUNTIME / "manifest.json")
        resources = {
            item["id"]: item
            for item in manifest["resources"]
            if item["id"].startswith("film-production-")
        }
        self.assertEqual(len(resources), 21)
        self.assertIn("film-production-blueprints", resources)

        total = 0
        libraries = {}
        for resource_id, resource in resources.items():
            path = RUNTIME / resource["path"]
            data = path.read_bytes()
            self.assertEqual(hashlib.sha256(data).hexdigest(), resource["sha256"])
            library = json.loads(data)
            libraries[resource_id] = library
            total += len(library["entries"])
        self.assertEqual(total, 296)
        self.assertEqual(len(libraries["film-production-blueprints"]["entries"]), 42)
        self.assertEqual(len(libraries["film-production-genre-baselines"]["entries"]), 15)

        workflows = {
            item["id"]: item
            for item in libraries["film-production-workflows"]["entries"]
        }
        self.assertNotIn("brief", workflows["workflows-0979effa719d"]["applicability"]["phases"])
        self.assertIn("review", workflows["workflows-0979effa719d"]["applicability"]["phases"])
        self.assertIn("analysis", workflows["workflows-4d964bcaead8"]["applicability"]["phases"])
        self.assertNotIn("render", libraries["film-production-readme"]["applicability"]["phases"])

    def test_360_runtime_libraries_cover_every_section_and_keep_consumer_phases(self):
        manifest = self.read(RUNTIME_360 / "manifest.json")
        self.assertEqual(manifest["schemaVersion"], "production-knowledge-manifest.v1")
        resources = {item["id"]: item for item in manifest["resources"]}
        self.assertEqual(len(resources), 21)
        self.assertIn("film-production-agent-models", resources)
        self.assertNotIn("film-production-readme", resources)
        legacy = {
            item["id"]: self.read(RUNTIME / item["path"])
            for item in self.read(RUNTIME / "manifest.json")["resources"]
            if item["id"].startswith("film-production-")
        }

        section_entries = set()
        libraries = {}
        for resource_id, resource in resources.items():
            self.assertEqual(resource["kind"], "library")
            self.assertEqual(resource["version"], "3.6.0")
            self.assertTrue(resource_id.startswith("film-production-"))
            data = (RUNTIME_360 / resource["path"]).read_bytes()
            self.assertEqual(hashlib.sha256(data).hexdigest(), resource["sha256"])
            library = json.loads(data)
            libraries[resource_id] = library
            self.assertEqual(library["version"], "3.6.0")
            self.assertEqual(library["provenance"]["sourceCommit"], SOURCE_COMMIT_360)
            if resource_id in legacy:
                self.assertLessEqual(
                    set(legacy[resource_id]["applicability"]["phases"]),
                    set(library["applicability"]["phases"]),
                    resource_id,
                )
            if resource_id != "film-production-blueprints":
                section_entries |= {entry["id"] for entry in library["entries"]}

        sections = {item["id"] for item in self.read(SOURCE_360 / "index.json")}
        self.assertEqual(len(sections), 306)
        self.assertEqual(section_entries, sections)
        blueprints = libraries["film-production-blueprints"]["entries"]
        self.assertEqual(
            [entry["id"] for entry in blueprints],
            [entry["id"] for entry in legacy["film-production-blueprints"]["entries"]],
        )

    def test_360_blueprint_verification_mirrors_the_verify_clauses(self):
        manifest = self.read(RUNTIME_360 / "manifest.json")
        path = next(item["path"] for item in manifest["resources"] if item["id"] == "film-production-blueprints")
        prefix = "Blueprint verification: "
        verify_prefix = "Blueprint dimension Verify: "
        source = {recipe["id"]: recipe for recipe in self.read(SOURCE_360 / "blueprints.json")}
        assembly_only = 0
        for entry in self.read(RUNTIME_360 / path)["entries"]:
            criteria = [json.loads(item[len(prefix):]) for item in entry["guidance"] if item.startswith(prefix)]
            verify = [item[len(verify_prefix):] for item in entry["guidance"] if item.startswith(verify_prefix)]
            self.assertEqual(len(verify), 1, entry["id"])
            self.assertNotIn("[edit]", verify[0], entry["id"])
            self.assertEqual(" ".join(item["sourceClause"] for item in criteria), entry["verifyCriteria"][0], entry["id"])
            clauses = [piece.strip() + "?" for piece in verify[0].split("?") if piece.strip()]
            self.assertEqual([item["sourceClause"] for item in criteria], clauses, entry["id"])
            self.assertTrue(all(item["recipeID"] == entry["id"] for item in criteria), entry["id"])
            edited = [criterion["sourceClause"].endswith("[edit]") for criterion in source[entry["id"]]["verifyCriteria"]]
            self.assertEqual([item.get("assemblyOnly", False) for item in criteria], edited, entry["id"])
            assembly_only += sum(edited)
        self.assertEqual(assembly_only, 34)

    def test_382_runtime_libraries_cover_every_section(self):
        manifest = self.read(RUNTIME_382 / "manifest.json")
        resources = {item["id"]: item for item in manifest["resources"]}
        self.assertEqual(len(resources), 22)
        section_entries = set()
        libraries = {}
        for resource_id, resource in resources.items():
            self.assertEqual(resource["version"], "3.8.2")
            data = (RUNTIME_382 / resource["path"]).read_bytes()
            self.assertEqual(hashlib.sha256(data).hexdigest(), resource["sha256"])
            library = json.loads(data)
            libraries[resource_id] = library
            self.assertEqual(library["version"], "3.8.2")
            self.assertEqual(library["provenance"]["sourceCommit"], SOURCE_COMMIT_382)
            if resource_id != "film-production-blueprints":
                section_entries |= {entry["id"] for entry in library["entries"]}
        sections = {item["id"] for item in self.read(SOURCE_382 / "index.json")}
        self.assertEqual(len(sections), 325)
        self.assertEqual(section_entries, sections)
        self.assertIn("film-production-direction-examples", resources)
        self.assertEqual(len(libraries["film-production-blueprints"]["entries"]), 42)
        self.assertEqual(
            [entry["id"] for entry in libraries["film-production-blueprints"]["entries"]],
            [entry["id"] for entry in self.read(SOURCE_360 / "blueprints.json")],
        )
        direction = libraries["film-production-direction-examples"]["entries"]
        self.assertTrue(all(entry["applicability"]["phases"] == ["generic"] for entry in direction))

    def test_authoring_bundle_integrity(self):
        result = subprocess.run(
            ["python3", str(SOURCE / "validate_corpus.py")],
            cwd=ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_360_authoring_bundle_integrity(self):
        result = subprocess.run(
            ["python3", "-I", str(SOURCE_360 / "validate_corpus.py")],
            cwd=ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_382_authoring_bundle_integrity(self):
        result = subprocess.run(
            ["python3", "-I", str(SOURCE_382 / "validate_corpus.py")],
            cwd=ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
