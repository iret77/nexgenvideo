"""Adapt the preserved ai-film-production corpus to the production-library schema.

Writes the libraries and the manifest of every `versions/<version>`, and refreshes the identities and
hashes in the manifest of the NGV libraries and profiles every version shares.

Usage: python3 scripts/materialize_production_knowledge.py
"""
import argparse
import hashlib
import json
from pathlib import Path
from production_style_verification import bindings, verify_without_edit_markers


ROOT = Path(__file__).resolve().parents[1]
SHARED = ROOT / "Engine/Sources/NexGenEngine/Resources/ProductionKnowledge"
# Every file of a supplied archive (SHA256 in the corpus inventory) has the same Git blob ID as in
# the upstream tag of the public source repository, which points at the commit named here.
REVISIONS = {
    "3.6.0": {"source": ROOT / "docs/production-knowledge/ai-film-production-3.6",
              "commit": "46a02f2038df1944ff58ff435fb406010f76b3e8"},
    "3.8.2": {"source": ROOT / "docs/production-knowledge/ai-film-production-3.8",
              "commit": "d2b403dd01d8ebe5d51b25cffb836dbc404aa806"},
}
PHASES = ["init", "analysis", "brief", "production_design", "treatment", "storyboard",
          "bible", "shotlist", "sanity", "frames", "render", "review", "assembly", "finish", "generic"]

CONTRACT_PHASES = {
    "orchestration": PHASES,
    "blueprints": ["brief", "production_design", "storyboard", "sanity", "review", "generic"],
    "craft": ["production_design", "treatment", "storyboard", "shotlist", "sanity", "frames", "render", "review", "assembly", "finish", "generic"],
    "genres": ["brief", "production_design", "treatment", "storyboard", "generic"],
    "story": ["brief", "treatment", "storyboard", "generic"],
    "assets": ["production_design", "storyboard", "bible", "shotlist", "frames", "render", "generic"],
    "canon": PHASES,
    "video": ["shotlist", "frames", "render", "review", "generic"],
    "image": ["production_design", "bible", "frames", "review", "generic"],
    "style": ["brief", "production_design", "storyboard", "bible", "shotlist", "sanity", "frames", "render", "review", "generic"],
    "animation": ["production_design", "storyboard", "bible", "frames", "review", "generic"],
    "feasibility": ["storyboard", "shotlist", "sanity", "frames", "render", "review", "generic"],
    "runbooks": PHASES,
    "post": ["analysis", "sanity", "render", "review", "assembly", "finish", "generic"],
    "dialects": ["frames", "render", "generic"],
    "routes": ["frames", "render", "generic"],
    "evidence": ["analysis", "production_design", "frames", "render", "review", "generic"],
    "glossary": PHASES,
    "examples": ["generic"],
    "packaging": ["generic"],
    # agent-models.md is dated evaluation evidence: retrievable, never phase-injected.
    "agent-evaluation": ["generic"],
}

RUNBOOK_PHASES_BY_NUMBER = {
    "W1": PHASES,
    "W2": ["production_design", "bible", "frames", "generic"],
    "W3": ["frames", "render", "review", "generic"],
    "W4": ["storyboard", "shotlist", "render", "review", "assembly", "generic"],
    "W5": ["render", "review", "generic"],
    "W6": ["storyboard", "shotlist", "render", "review", "generic"],
    "W7": ["brief", "production_design", "sanity", "review", "generic"],
    "W8": ["frames", "render", "review", "generic"],
    "W9": PHASES,
    "W10": ["storyboard", "shotlist", "frames", "render", "review", "assembly", "generic"],
}
SELECTION_SECTIONS = ["director-recipes-81e938d026df", "director-recipes-fa864b103760",
                      "director-recipes-8a360cf04e4a"]
HARMONY_SECTION = "director-recipes-20d7579eed5a"
VERIFICATION_BINDING = ("Scope each clause to frame/shot/sequence/project in blueprint-bindings.md before "
                        "gating; [edit] clauses are assembly-only and never trigger a generation reroll; a failing "
                        "clause is flagged and the director decides whether the take stays as a logged deviation.")


def encoded(value):
    return (json.dumps(value, ensure_ascii=False, indent=2) + "\n").encode()


def ordered_unique(values):
    return list(dict.fromkeys(values))


def section_phases(section, contract_id):
    if section["applicationContract"] == "runbooks" and len(section["ancestry"]) == 2:
        number = section["title"].split(" ", 1)[0]
        if number in RUNBOOK_PHASES_BY_NUMBER:
            return RUNBOOK_PHASES_BY_NUMBER[number]
    return CONTRACT_PHASES[contract_id]


def build(version):
    """Every file of the version directory with its exact bytes; writes nothing."""
    source, upstream_commit = REVISIONS[version]["source"], REVISIONS[version]["commit"]
    inventory = json.loads((source / "inventory.json").read_text())
    if inventory["sourceVersion"] != version:
        raise ValueError("Unexpected corpus version: " + inventory["sourceVersion"])
    contracts = {item["id"]: item for item in json.loads((source / "application-contracts.json").read_text())}
    precedence = json.loads((source / "precedence.json").read_text())
    adaptation = "\n".join(item["id"] + ": " + item["ngvApplication"] for item in precedence["overrides"])
    chapters = {Path(item["output"]).stem: json.loads((source / item["output"]).read_text())
                for item in inventory["files"]}
    entry_locations = {section["id"]: "film-production-" + chapter + "/" + section["id"]
                       for chapter, sections in chapters.items() for section in sections}
    provenance_base = {"sourceURL": "https://github.com/iret77/ai-film-production",
                       "sourceCommit": upstream_commit}
    license_value = {"spdxIdentifier": "MIT", "copyrightNotice": "Copyright (c) 2026 iret77",
                     "sourceURL": "https://github.com/iret77/ai-film-production/blob/" + upstream_commit + "/LICENSE"}
    files = {}
    resources = []
    for source_file in inventory["files"]:
        chapter = Path(source_file["output"]).stem
        library_id = "film-production-" + chapter
        entries = []
        for section in chapters[chapter]:
            contract = contracts[section["applicationContract"]]
            phases = section_phases(section, contract["id"])
            ancestors = [candidate for candidate in chapters[chapter]
                         if len(candidate["ancestry"]) < len(section["ancestry"])
                         and section["ancestry"][:len(candidate["ancestry"])] == candidate["ancestry"]]
            links = sorted({entry_locations[reference] for link in section.get("localReferences", [])
                            for reference in link["entryIDs"]})
            entries.append({
                "id": section["id"], "title": section["title"],
                "applicability": {"packIDs": [], "phases": phases, "intentTags": ordered_unique([chapter, contract["id"]]), "activeProfileIDs": []},
                "inputs": [], "outputIntent": "Source knowledge for " + contract["consumer"],
                "guidance": [section["contentMarkdown"]]
                            + ["Required ancestor context: " + ancestor["contentMarkdown"] for ancestor in ancestors]
                            + (["Read applicable linked procedures and exceptions by exact entryID: " + ", ".join(links)] if links else []),
                "verifyCriteria": contract["checks"],
                "incompatibilities": ["Source examples are not project canon. Provider and platform claims retain their source date and require current route evidence."],
            })
        contract_ids = sorted({section["applicationContract"] for section in chapters[chapter]})
        library = {
            "schemaVersion": "creative-library.v1", "id": library_id, "version": version,
            "applicability": {"packIDs": [], "phases": sorted({phase for entry in entries for phase in entry["applicability"]["phases"]}), "intentTags": ordered_unique([chapter] + contract_ids), "activeProfileIDs": []},
            "entries": entries,
            "provenance": dict(provenance_base, sourceSections=[source_file["sourcePath"]],
                               adaptation="Complete source sections. Apply these NGV adaptations before source imperatives:\n" + adaptation),
            "license": license_value,
        }
        resources.append(add_library(files, library))
    recipes = json.loads((source / "blueprints.json").read_text())
    director_sections = {section["id"]: section for section in chapters["director-recipes"]}
    selection_procedure = "".join(director_sections[item]["contentMarkdown"] for item in SELECTION_SECTIONS).rstrip()
    harmony = director_sections[HARMONY_SECTION]["contentMarkdown"].rstrip()
    blueprint_entries = []
    for recipe in recipes:
        dimensions = dict(recipe["dimensions"])
        dimensions["Verify"] = verify_without_edit_markers(dimensions["Verify"])
        blueprint_entries.append({
            "id": recipe["id"], "title": recipe["name"],
            "applicability": {"packIDs": [], "phases": CONTRACT_PHASES["blueprints"], "intentTags": ordered_unique(["style", "blueprints", recipe["kind"]]), "activeProfileIDs": []},
            "inputs": [], "outputIntent": "Offer the selected style dimensions as a proposal with explicit overrides and scoped observation criteria.",
            "guidance": [recipe["completeRecipeMarkdown"],
                         "Selection and synthesis procedure:\n" + selection_procedure,
                         "Pairing procedure:\n" + harmony]
                        + ["Blueprint dimension " + key + ": " + value for key, value in dimensions.items()]
                        + ["Blueprint verification: " + json.dumps(binding, ensure_ascii=False, sort_keys=True) for binding in bindings(recipe)],
            "verifyCriteria": [dimensions["Verify"], VERIFICATION_BINDING],
            "incompatibilities": ["Do not claim sequence criteria from a still or replace the Musicvideo master song with the recipe's score suggestions."],
        })
    blueprint_library = {
        "schemaVersion": "creative-library.v1", "id": "film-production-blueprints", "version": version,
        "applicability": {"packIDs": [], "phases": CONTRACT_PHASES["blueprints"], "intentTags": ["style", "director", "cinematography", "blueprints"], "activeProfileIDs": []},
        "entries": blueprint_entries,
        "provenance": dict(provenance_base,
                           sourceSections=[recipe["id"] + ":" + recipe["source"]["path"] + ":" + str(recipe["source"]["startLine"]) for recipe in recipes],
                           adaptation="Complete named recipes with separately retrieved governing selection and synthesis rules.\n" + adaptation),
        "license": license_value,
    }
    resources.append(add_library(files, blueprint_library))
    manifest = {"schemaVersion": "production-knowledge-manifest.v1",
                "resources": sorted(resources, key=lambda item: item["id"])}
    files["manifest.json"] = encoded(manifest)
    return files


def add_library(files, library):
    relative = "libraries/" + library["id"] + ".json"
    data = encoded(library)
    files[relative] = data
    return {"kind": "library", "id": library["id"], "version": library["version"],
            "path": relative, "sha256": hashlib.sha256(data).hexdigest()}


def shared_manifest():
    """The manifest of the shared libraries and profiles with their current identities and hashes."""
    manifest = json.loads((SHARED / "manifest.json").read_text())
    for resource in manifest["resources"]:
        data = (SHARED / resource["path"]).read_bytes()
        identity = json.loads(data)
        if identity["id"] != resource["id"]:
            raise ValueError("Manifest identity mismatch: " + resource["path"])
        resource["version"] = identity["version"]
        resource["sha256"] = hashlib.sha256(data).hexdigest()
    return encoded(manifest)


def materialize():
    for version in REVISIONS:
        for relative, data in build(version).items():
            path = SHARED / "versions" / version / relative
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
    (SHARED / "manifest.json").write_bytes(shared_manifest())


if __name__ == "__main__":
    argparse.ArgumentParser(description="Write the runtime production knowledge libraries from the authored corpora.").parse_args()
    materialize()
