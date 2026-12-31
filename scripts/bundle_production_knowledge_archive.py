"""Bundle a preserved ai-film-production corpus into the version-keyed retrieval archive.

The archive carries every section, knowledge unit, recipe, runbook, table, template, technique C
medium row, NGV format specification and the conserved lint reference as exact bytes with their
source locators, plus the technique and loading-map read plans resolved from the corpus data.
`get_production_knowledge` serves it for projects pinned to that knowledge version. 3.6.0 and 3.8.2
are bundled; 3.4 never shipped as a runtime.
Every conserved script beyond the lint reference is a further `lint-reference` record, so the
existing record kinds and the Swift reader stay as they are.

A section is dated evidence exactly when the corpus ledger `coverage.md` disposes it as evidence, so
the archive and the ledger cannot disagree; worked examples keep their own disposition.

Usage: python3 -I scripts/bundle_production_knowledge_archive.py --version 3.8.2
"""
import argparse
import hashlib
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DESTINATION = ROOT / "Engine/Sources/NexGenEngine/Resources/ProductionKnowledge/archives"
CORPORA = {"3.6.0": ROOT / "docs/production-knowledge/ai-film-production-3.6",
           "3.8.2": ROOT / "docs/production-knowledge/ai-film-production-3.8"}
# The upstream tag commit every file of the supplied archive matches (see the corpus README).
SOURCE_COMMITS = {"3.6.0": "46a02f2038df1944ff58ff435fb406010f76b3e8",
                  "3.8.2": "d2b403dd01d8ebe5d51b25cffb836dbc404aa806"}
ARCHIVE_SCHEMA = "production-knowledge-archive.v1"
MANIFEST_SCHEMA = "production-knowledge-archive-manifest.v1"
COVERAGE_DISPOSITIONS = ("runtime consumer", "pack policy", "evidence", "documentation only")
INVENTORY_KINDS = {"section": "sections", "unit": "knowledgeUnits", "runbook": "runbooks",
                   "table": "tables", "template": "templates"}


def sha(text):
    return hashlib.sha256(text.encode()).hexdigest()


def require(condition, reason):
    if not condition:
        raise SystemExit("bundle_production_knowledge_archive: " + reason)


def folded(text):
    return [token for token in re.split(r"[^0-9a-z]+", text.lower()) if token]


def coverage_dispositions(src):
    """Each entry's disposition class (`evidence`, `runtime consumer`, ...) from `coverage.md`."""
    dispositions = {}
    header = []
    for line in (src / "coverage.md").read_text(encoding="utf-8").splitlines():
        if line.startswith("| Entry |"):
            header = [cell.strip() for cell in line.strip("| ").split("|")][1:]
            continue
        match = re.match(r"^\| `([^`]+)` \|(.*)\|\s*$", line)
        if not match:
            continue
        cells = [cell.strip() for cell in re.split(r"(?<!\\)\|", match.group(2))]
        require("Disposition" in header and len(cells) == len(header) and match.group(1) not in dispositions, "malformed coverage row: " + match.group(1))
        kind = next((d for d in COVERAGE_DISPOSITIONS if cells[header.index("Disposition")].startswith(d + ":")), None)
        require(kind is not None, "coverage row without a disposition: " + match.group(1))
        dispositions[match.group(1)] = kind
    return dispositions


def build(version):
    """The archive file name and its exact bytes for one corpus version; writes nothing."""
    src = CORPORA[version]
    read = lambda name: json.loads((src / name).read_text())
    inventory = read("inventory.json")
    require(inventory["sourceVersion"] == version, "corpus is not " + version)
    archive_sha = inventory["archiveSHA256"]
    contracts = {item["id"]: item for item in read("application-contracts.json")}
    sections = [s for p in sorted((src / "chapters").glob("*.json")) for s in json.loads(p.read_text())]
    byid = {s["id"]: s for s in sections}
    require(len(byid) == len(sections), "duplicate section IDs")
    coverage = coverage_dispositions(src)
    require(set(byid) <= set(coverage), "sections without a coverage row: " + ", ".join(sorted(set(byid) - set(coverage))))
    records = []

    def disposition(section):
        if section["kind"] == "worked-example":
            require(coverage[section["id"]] != "evidence", "worked example disposed as evidence: " + section["id"])
            return "worked-example-not-project-canon"
        if coverage[section["id"]] == "evidence":
            return "dated-evidence-not-executable"
        return "retrievable-guidance-under-current-contract"

    def record(id, section, text, kind, title=None, start=None, end=None):
        contract = contracts[section["applicationContract"]]
        records.append(dict(
            id=id, sectionID=section["id"], title=title or section["title"], kind=kind, text=text,
            sha256=sha(text), source=section["source"], startCharacter=start, endCharacter=end,
            applicationContract=contract["id"], consumers=["get_production_knowledge"],
            intendedConsumers=contract.get("runtimeConsumers", []), disposition=disposition(section)))

    for section in sections:
        require(sha(section["contentMarkdown"]) == section["source"]["sha256"],
                "section differs from its supplied bytes: " + section["id"])
        record(section["id"], section, section["contentMarkdown"], "section")
    units = read("units.json")
    for unit in units:
        section = byid[unit["entryID"]]
        # Python string offsets are Unicode code points, the same unit the Swift reader checks.
        record(unit["id"], section, section["contentMarkdown"][unit["startCharacter"]:unit["endCharacter"]],
               "unit", start=unit["startCharacter"], end=unit["endCharacter"])

    plans = read("retrieval-plans.json")
    require(plans["sourceVersion"] == version, "retrieval plans are not " + version)
    techniques = []
    medium_ids = []
    for technique in plans["techniques"]:
        selection = None
        if "selection" in technique:
            # Technique C reads the chosen medium row instead of the whole medium table, and an
            # example unit only when it fills exactly that row. Everything comes from the data.
            require(len(technique["techniqueEntryIDs"]) == 1, "technique C must name one medium section")
            medium_section = byid[technique["techniqueEntryIDs"][0]]
            section_units = sorted((u for u in units if u["entryID"] == medium_section["id"]),
                                   key=lambda u: u["startCharacter"])
            tables = [u for u in section_units if u["kind"] == "decision-table"]
            require(len(tables) == 1, "the medium section must hold exactly one medium table")
            table = tables[0]
            content = medium_section["contentMarkdown"]
            position = 0
            labels = {}
            for line in content.splitlines(keepends=True):
                inside = table["startCharacter"] <= position and position + len(line) <= table["endCharacter"]
                if inside and line.startswith("| ") and position != table["startCharacter"]:
                    label = line.split("|")[1].strip()
                    if label and not set(label) <= set("-: "):
                        medium_id = "medium-" + sha(label)[:12]
                        record(medium_id, medium_section, line, "medium-row", label,
                               start=position, end=position + len(line))
                        labels[medium_id] = label
                        medium_ids.append(medium_id)
                position += len(line)
            require(len(labels) >= 2, "too few medium rows")
            examples = []
            for unit in section_units:
                text = content[unit["startCharacter"]:unit["endCharacter"]]
                if unit["kind"] == "template" and text.startswith("**Filled example"):
                    first_line = text.split("\n", 1)[0].lower()
                    matched = sorted(m for m, label in labels.items() if label.lower() in first_line)
                    require(len(matched) == 1, "a filled example must name exactly one medium row: " + unit["id"])
                    examples.append(dict(unitID=unit["id"], mediumIDs=matched))
            require(examples, "technique C has no filled example")
            selection = dict(sectionID=medium_section["id"], unitIDs=[u["id"] for u in section_units],
                             tableUnitID=table["id"], examples=examples)
        techniques.append(dict(id=technique["id"], name=technique["name"],
                               techniqueEntryIDs=technique["techniqueEntryIDs"],
                               sharedUnitIDs=technique["sharedUnitIDs"], mediumSelection=selection))
    require([t["id"] for t in techniques] == ["A", "B", "C"], "incomplete technique menu")
    require(all(t["sharedUnitIDs"] == plans["sharedVideoLintUnitIDs"] for t in techniques),
            "techniques disagree on the shared lint units")

    for collection, field, kind in [("blueprints", "completeRecipeMarkdown", "blueprint"),
                                    ("procedures", "completeProcedureMarkdown", "runbook"),
                                    ("tables", "completeTableMarkdown", "table"),
                                    ("templates", "completeTemplateMarkdown", "template")]:
        for item in read(collection + ".json"):
            section = byid[item["entryID"]]
            record(item["id"], section, item[field], kind, item.get("name", item.get("title", section["title"])))

    for path in sorted((src / "formats").glob("*.md")):
        text = path.read_text()
        records.append(dict(
            id="format-" + path.stem.replace(".", "-"), sectionID="", title=path.name, kind="format-spec",
            text=text, sha256=sha(text),
            source=dict(kind="ngv-adaptation", archiveSHA256=archive_sha, path="formats/" + path.name,
                        startLine=1, endLine=len(text.splitlines()), sha256=sha(text),
                        localDocument="formats/" + path.name),
            startCharacter=None, endCharacter=None, applicationContract="format-specification",
            consumers=["get_production_knowledge"], intendedConsumers=[],
            disposition="format-specification-not-runtime-implementation"))

    lint = plans["lintReference"]
    lint_text = (src / lint["conservedAs"]).read_text()
    require(sha(lint_text) == lint["sha256"], "the conserved lint script differs from its reference")
    source_file = next(f for f in inventory["sourceFiles"] if f["path"] == lint["sourcePath"])
    require(source_file["sha256"] == lint["sha256"], "the lint reference differs from the archive file")
    lint_id = "lint-reference-" + Path(lint["sourcePath"]).stem.replace("_", "-")
    records.append(dict(
        id=lint_id, sectionID=lint["governingUnitIDs"][0].rsplit("-u", 1)[0], title=lint["sourcePath"],
        kind="lint-reference", text=lint_text, sha256=sha(lint_text),
        source=dict(kind="user-supplied-archive", archiveSHA256=archive_sha, path=lint["sourcePath"],
                    startLine=1, endLine=len(lint_text.splitlines()), sha256=lint["sha256"],
                    localDocument=lint["conservedAs"]),
        startCharacter=None, endCharacter=None, applicationContract="orchestration",
        consumers=["get_production_knowledge"], intendedConsumers=[],
        disposition="reference-algorithm-never-executed"))

    for source_file in inventory["sourceFiles"]:
        path = source_file["path"]
        if not path.startswith("scripts/") or path == lint["sourcePath"]:
            continue
        script_text = (src / source_file["conservedAs"]).read_text()
        require(sha(script_text) == source_file["sha256"], "the conserved script differs from the archive file: " + path)
        # the governing section is the one that names the script most often
        mentions = [(s["contentMarkdown"].count(path), -i, s) for i, s in enumerate(sections)]
        count, _, governing = max(mentions, key=lambda m: m[:2])
        require(count > 0, "no section names " + path)
        records.append(dict(
            id="lint-reference-" + Path(path).stem.replace("_", "-"), sectionID=governing["id"], title=path,
            kind="lint-reference", text=script_text, sha256=sha(script_text),
            source=dict(kind="user-supplied-archive", archiveSHA256=archive_sha, path=path,
                        startLine=1, endLine=len(script_text.splitlines()), sha256=source_file["sha256"],
                        localDocument=source_file["conservedAs"]),
            startCharacter=None, endCharacter=None, applicationContract="orchestration",
            consumers=["get_production_knowledge"], intendedConsumers=[],
            disposition="reference-algorithm-never-executed"))

    ids = {r["id"] for r in records}
    require(len(ids) == len(records), "duplicate record IDs")

    # The SKILL loading map for a new project, resolved to exact records.
    loading_map = next(s for s in sections if s["title"].startswith("What to load"))
    map_text = loading_map["contentMarkdown"]
    for anchor in ["W1", "23a", "genre-baselines.md", "W7", "renderability §6",
                   "when a genre is named or evident", "when a director, DoP or mood is named",
                   "only when no video model is named"]:
        require(anchor in map_text, "the loading map no longer names " + anchor)
    procedures = {p["id"]: p for p in read("procedures.json")}

    def chapter_section(file_name, prefix):
        found = [s for s in sections if s["source"]["path"].endswith(file_name) and s["title"].startswith(prefix)]
        require(len(found) == 1, "ambiguous or missing section %s in %s" % (prefix, file_name))
        return found[0]["id"]

    genre_sections = [s for s in sections if s["source"]["path"].endswith("genre-baselines.md")]
    genre_entry, genre_usage = genre_sections[0]["id"], chapter_section("genre-baselines.md", "How to use a baseline")
    options = []
    for section in genre_sections:
        if section["id"] in (genre_entry, genre_usage):
            continue
        base = re.sub(r"\(.*?\)", "", section["title"])
        aliases = [" ".join(folded(part)) for part in base.split("/") if folded(part)]
        require(aliases, "genre section without a name: " + section["id"])
        options.append(dict(recordID=section["id"], aliases=aliases))
    read_plans = [dict(
        id="new-project", sourceSectionID=loading_map["id"],
        steps=[
            dict(condition="always", recordIDs=[procedures["W1"]["id"], chapter_section("story-structures.md", "23a.")],
                 options=[]),
            dict(condition="genre-named", recordIDs=[genre_entry, genre_usage], options=options),
            dict(condition="style-named", recordIDs=[procedures["W7"]["id"]], options=[]),
            dict(condition="no-video-model", recordIDs=[chapter_section("renderability.md", "6. ")], options=[]),
        ])]
    for plan in read_plans:
        for step in plan["steps"]:
            for rid in step["recordIDs"] + [o["recordID"] for o in step["options"]]:
                require(rid in ids, "read plan names a missing record " + rid)

    # The SKILL citation convention: `ch. N` is a global chapter (chapters up to 11 also carry the
    # production-pipeline stem), `§N` is local to a named file, runbooks are W1–W10.
    citation_map = next(s for s in sections if s["title"].startswith("Citation convention"))
    require("`ch. N` is a global chapter ID" in citation_map["contentMarkdown"]
            and "`§N` is file-local" in citation_map["contentMarkdown"], "the citation convention changed")
    global_files = {}
    for key, stem in read("locators.json")["globalChapters"].items():
        global_files[stem] = [part for part in key.split(",") if part.isdigit()]
    locators = {}

    def locate(citation, record_id):
        require(locators.get(citation, record_id) == record_id, "ambiguous citation " + citation)
        locators[citation] = record_id

    by_file = {}
    for section in sections:
        by_file.setdefault(Path(section["source"]["path"]).stem, []).append(section)
    for stem, file_sections in by_file.items():
        numbered = {}
        for section in file_sections[1:]:
            match = re.match(r"^(\d+[a-z]?)\.\s", section["title"])
            if match:
                require(match.group(1) not in numbered, "duplicate heading number in " + stem)
                numbered[match.group(1)] = section["id"]
        if stem in global_files:
            for number in global_files[stem]:
                numbered.setdefault(number, file_sections[0]["id"])
            for number, section_id in numbered.items():
                locate("ch. " + number, section_id)
                locate(stem + " ch. " + number, section_id)
        elif numbered:
            if stem == "platform-ui-workflows":
                numbered["0"] = file_sections[0]["id"]
            for number, section_id in numbered.items():
                locate(stem + " §" + number, section_id)
    for number in range(1, 11):
        locate("w%d" % number, procedures["W%d" % number]["id"])
    for anchor in ["ch. 23a", "renderability §6", "ch. 12h", "ch. 14b", "platforms-models ch. 21",
                   "production-pipeline ch. 5", "style-control §6c", "ch. 24i", "platform-ui-workflows §0"]:
        require(anchor in locators, "the citation convention cannot resolve " + anchor)

    counts = {}
    for r in records:
        counts[r["kind"]] = counts.get(r["kind"], 0) + 1
    for kind, key in INVENTORY_KINDS.items():
        require(counts.get(kind) == inventory["counts"][key], "incomplete %s inventory" % kind)
    require(counts.get("blueprint") == inventory["counts"]["directorRecipes"] + inventory["counts"]["dopSignatures"],
            "incomplete blueprint inventory")
    precedence = read("precedence.json")
    archive = dict(
        schemaVersion=ARCHIVE_SCHEMA, sourceVersion=version, sourceCommit=SOURCE_COMMITS[version],
        archiveSHA256=archive_sha, license=(src / "LICENSE.source.txt").read_text(),
        precedence="\n".join(x["id"] + ": " + x["ngvApplication"] for x in precedence["overrides"]),
        inventory=dict(sorted(counts.items())), records=records, techniques=techniques,
        lintReference=dict(recordID=lint_id, sourcePath=lint["sourcePath"], sha256=lint["sha256"],
                           governingUnitIDs=lint["governingUnitIDs"]),
        readPlans=read_plans,
        locators=[dict(citation=c, recordID=locators[c]) for c in sorted(locators)])
    data = (json.dumps(archive, ensure_ascii=False, indent=1) + "\n").encode()
    return "ai-film-production-%s.json" % version, data, archive["inventory"]


def bundle(version):
    name, data, inventory = build(version)
    DESTINATION.mkdir(parents=True, exist_ok=True)
    (DESTINATION / name).write_bytes(data)
    manifest_path = DESTINATION / "manifest.json"
    manifest = json.loads(manifest_path.read_text()) if manifest_path.exists() else dict(
        schemaVersion=MANIFEST_SCHEMA, archives=[])
    require(manifest["schemaVersion"] == MANIFEST_SCHEMA, "unsupported archive manifest")
    entries = [a for a in manifest["archives"] if a["sourceVersion"] != version]
    entries.append(dict(sourceVersion=version, path=name, sha256=hashlib.sha256(data).hexdigest()))
    manifest["archives"] = sorted(entries, key=lambda a: a["sourceVersion"])
    manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
    print("Bundled %s: %d records %s" % (version, sum(inventory.values()), json.dumps(inventory, sort_keys=True)))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__.split("\n", 1)[0])
    parser.add_argument("--version", choices=sorted(CORPORA), required=True)
    bundle(parser.parse_args().version)
