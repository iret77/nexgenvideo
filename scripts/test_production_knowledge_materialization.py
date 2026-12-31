import hashlib
import json
import subprocess
import sys
import unittest
from pathlib import Path

from materialize_production_knowledge import REVISIONS, build, shared_manifest


ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "docs/production-knowledge/ai-film-production-3.6"
SHARED = ROOT / "Engine/Sources/NexGenEngine/Resources/ProductionKnowledge"
RUNTIME = SHARED / "versions/3.6.0"
SOURCE_COMMIT = "46a02f2038df1944ff58ff435fb406010f76b3e8"
SOURCE_382 = ROOT / "docs/production-knowledge/ai-film-production-3.8"
RUNTIME_382 = SHARED / "versions/3.8.2"
SOURCE_COMMIT_382 = "d2b403dd01d8ebe5d51b25cffb836dbc404aa806"
ALL_PHASES = {"init", "analysis", "brief", "production_design", "treatment", "storyboard", "bible", "shotlist",
              "sanity", "frames", "render", "review", "assembly", "finish", "generic"}
# The phases each library reaches and its number of entries, stated here and not read from the materializer.
LIBRARIES = {
    "agent-models": (4, {"generic"}),
    "blueprints": (42, {"brief", "production_design", "storyboard", "sanity", "review", "generic"}),
    "director-recipes": (48, {"brief", "production_design", "storyboard", "sanity", "review", "generic"}),
    "film-craft": (10, {"production_design", "treatment", "storyboard", "shotlist", "sanity", "frames", "render",
                        "review", "assembly", "finish", "generic"}),
    "genre-baselines": (15, {"brief", "production_design", "treatment", "storyboard", "generic"}),
    "glossary": (1, ALL_PHASES),
    "image-model-logic": (10, {"production_design", "bible", "frames", "review", "generic"}),
    "pixar-look": (14, {"production_design", "storyboard", "bible", "frames", "review", "generic"}),
    "platform-ui-workflows": (70, {"frames", "render", "generic"}),
    "platforms-models": (14, {"frames", "render", "generic"}),
    "post-audio-legal": (5, {"analysis", "sanity", "render", "review", "assembly", "finish", "generic"}),
    "production-bible": (6, ALL_PHASES),
    "production-pipeline": (18, {"production_design", "storyboard", "bible", "shotlist", "frames", "render",
                                 "generic"}),
    "renderability": (8, {"storyboard", "shotlist", "sanity", "frames", "render", "review", "generic"}),
    "skill": (11, ALL_PHASES),
    "sources": (1, {"analysis", "production_design", "frames", "render", "review", "generic"}),
    "story-structures": (10, {"brief", "treatment", "storyboard", "generic"}),
    "style-control": (23, {"brief", "production_design", "storyboard", "bible", "shotlist", "sanity", "frames",
                           "render", "review", "generic"}),
    "video-prompting": (18, {"shotlist", "frames", "render", "review", "generic"}),
    "worked-example": (9, {"generic"}),
    "workflows": (11, ALL_PHASES),
}

# The recipe IDs that style records name, in source order, stated here and not read from the corpus.
RECIPE_IDS = [
    "director-wes-anderson-symmetry-deadpan",
    "director-zaz-mel-brooks-parody-deadpan",
    "director-woody-allen-lineage-master-shot-talk-comedy",
    "director-edgar-wright-comedy-in-the-cut",
    "director-david-fincher-surgical-control",
    "director-roger-deakins-lineage-dop-grammar-mendes-class",
    "director-stanley-kubrick-one-point-dread",
    "director-steven-spielberg-invisible-blockbuster-grammar",
    "director-denis-villeneuve-slow-monumental-dread",
    "director-ridley-scott-layered-atmosphere",
    "director-danny-boyle-kinetic-euphoria",
    "director-paul-greengrass-chaos-verit",
    "director-dardenne-arnold-social-realism",
    "director-akira-kurosawa-motion-and-weather",
    "director-sergio-leone-opera-of-faces",
    "director-vince-gilligan-procedural-corrosion",
    "director-wong-kar-wai-romantic-blur",
    "director-c-line-sciamma-the-exchanged-gaze",
    "director-christopher-nolan-engineered-time",
    "director-wachowskis-bill-pope-digital-baroque",
    "director-hayao-miyazaki-ghibli-animated-humanism",
    "director-quentin-tarantino-pulp-tension",
    "director-martin-scorsese-guilty-momentum",
    "director-alfred-hitchcock-pure-suspense-grammar",
    "director-wim-wenders-the-seeing-road",
    "director-andrei-tarkovsky-sculpting-in-time",
    "director-yasujir-ozu-domestic-stillness",
    "director-ingmar-bergman-the-face-as-landscape",
    "director-terrence-malick-whispered-creation",
    "director-david-lynch-dream-logic",
    "director-ugc-found-footage-authorless-camera",
    "dop-emmanuel-lubezki",
    "dop-hoyte-van-hoytema",
    "dop-greig-fraser",
    "dop-vittorio-storaro",
    "dop-gordon-willis",
    "dop-janusz-kami-ski",
    "dop-christopher-doyle",
    "dop-robby-m-ller",
    "dop-sven-nykvist",
    "dop-bradford-young",
    "dop-claire-mathon",
]


class ProductionKnowledgeMaterializationTests(unittest.TestCase):
    def read(self, path):
        return json.loads(path.read_text())

    def libraries(self):
        resources = self.read(RUNTIME / "manifest.json")["resources"]
        return {item["id"].removeprefix("film-production-"): self.read(RUNTIME / item["path"]) for item in resources}

    def test_committed_libraries_are_the_materialized_corpus(self):
        self.assertEqual({path.name for path in (SHARED / "versions").iterdir()}, set(REVISIONS))
        for version in REVISIONS:
            files, runtime = build(version), SHARED / "versions" / version
            committed = {str(path.relative_to(runtime)) for path in runtime.rglob("*") if path.is_file()}
            self.assertEqual(committed, set(files))
            for relative, data in files.items():
                self.assertEqual((runtime / relative).read_bytes(), data,
                                 version + "/" + relative + " is stale; rerun materialize_production_knowledge.py")

    def test_arguments_are_checked_before_any_file_is_written(self):
        script = ROOT / "scripts/materialize_production_knowledge.py"
        manifest = SHARED / "manifest.json"
        for argument, code in (("--help", 0), ("--unknown", 2)):
            before = manifest.stat().st_mtime_ns
            result = subprocess.run([sys.executable, str(script), argument], capture_output=True, text=True)
            self.assertEqual(result.returncode, code, result.stderr)
            self.assertIn("usage:", result.stdout + result.stderr)
            self.assertEqual(manifest.stat().st_mtime_ns, before)

    def test_shared_manifest_names_exactly_the_shared_files(self):
        self.assertEqual((SHARED / "manifest.json").read_bytes(), shared_manifest(),
                         "the shared manifest is stale; rerun materialize_production_knowledge.py")
        listed = {item["path"] for item in self.read(SHARED / "manifest.json")["resources"]}
        present = {str(path.relative_to(SHARED)) for folder in ["libraries", "profiles"]
                   for path in (SHARED / folder).iterdir()}
        self.assertEqual(listed, present)

    def test_every_section_has_an_effective_runtime_disposition(self):
        contracts = {item["id"]: item for item in self.read(SOURCE / "application-contracts.json")}
        index = self.read(SOURCE / "index.json")
        self.assertEqual(len(index), 306)
        self.assertEqual(len(self.read(SOURCE / "units.json")), 728)
        for section in index:
            contract = contracts[section["applicationContract"]]
            for field in ["trigger", "checks", "consumer", "runtimeConsumers"]:
                self.assertTrue(contract[field], contract["id"] + " " + field)

    def test_runtime_libraries_cover_every_section_and_reach_their_phases(self):
        manifest = self.read(RUNTIME / "manifest.json")
        self.assertEqual(manifest["schemaVersion"], "production-knowledge-manifest.v1")
        self.assertEqual({item["id"] for item in manifest["resources"]},
                         {"film-production-" + name for name in LIBRARIES})
        for resource in manifest["resources"]:
            self.assertEqual(resource["kind"], "library")
            self.assertEqual(resource["version"], "3.6.0")
            self.assertEqual(hashlib.sha256((RUNTIME / resource["path"]).read_bytes()).hexdigest(), resource["sha256"])

        section_entries = []
        libraries = self.libraries()
        for name, library in libraries.items():
            entries, phases = LIBRARIES[name]
            self.assertEqual(library["version"], "3.6.0")
            self.assertEqual(library["provenance"]["sourceCommit"], SOURCE_COMMIT)
            self.assertEqual(len(library["entries"]), entries, name)
            self.assertEqual(set(library["applicability"]["phases"]), phases, name)
            if name != "blueprints":
                section_entries += [entry["id"] for entry in library["entries"]]
        self.assertEqual(len(section_entries), 306)
        self.assertEqual(set(section_entries), {item["id"] for item in self.read(SOURCE / "index.json")})
        self.assertEqual([entry["id"] for entry in libraries["blueprints"]["entries"]], RECIPE_IDS)

        workflows = {entry["title"].split(" ", 1)[0]: set(entry["applicability"]["phases"])
                     for entry in libraries["workflows"]["entries"]}
        self.assertEqual(workflows["W5"], {"render", "review", "generic"})
        self.assertEqual(workflows["W9"], ALL_PHASES)

    def test_blueprint_verification_mirrors_the_verify_clauses(self):
        prefix = "Blueprint verification: "
        verify_prefix = "Blueprint dimension Verify: "
        source = {recipe["id"]: recipe for recipe in self.read(SOURCE / "blueprints.json")}
        assembly_only = 0
        for entry in self.libraries()["blueprints"]["entries"]:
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
        resources = {item["id"]: item for item in self.read(RUNTIME_382 / "manifest.json")["resources"]}
        self.assertEqual(set(resources), {"film-production-" + name for name in [*LIBRARIES, "direction-examples"]})
        section_entries = []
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
                section_entries += [entry["id"] for entry in library["entries"]]
        self.assertEqual(len(section_entries), 325)
        self.assertEqual(set(section_entries), {item["id"] for item in self.read(SOURCE_382 / "index.json")})
        self.assertEqual([entry["id"] for entry in libraries["film-production-blueprints"]["entries"]], RECIPE_IDS)
        direction = libraries["film-production-direction-examples"]["entries"]
        self.assertTrue(all(entry["applicability"]["phases"] == ["generic"] for entry in direction))

    def test_authoring_bundle_integrity(self):
        for source in [SOURCE, SOURCE_382]:
            result = subprocess.run(
                ["python3", "-I", str(source / "validate_corpus.py")],
                cwd=ROOT,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()
