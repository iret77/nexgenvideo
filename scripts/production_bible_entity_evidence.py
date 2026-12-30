import base64
import hashlib
import json
from pathlib import Path
import re

import yaml


class EvidenceYAMLLoader(yaml.SafeLoader):
    pass


EvidenceYAMLLoader.add_implicit_resolver(
    "tag:yaml.org,2002:float",
    re.compile(r"^[-+]?(?:[0-9][0-9_]*(?:\.[0-9_]*)?|\.[0-9_]+)[eE][-+]?[0-9]+$"),
    list("-+0123456789."),
)


def require(value, message):
    if not value:
        raise ValueError(message)


def parsed_yaml(data):
    try:
        return yaml.load(data, Loader=EvidenceYAMLLoader)
    except yaml.YAMLError as error:
        raise ValueError("invalid retained Bible YAML") from error


def viewer_returns(interactions, control, sha=None):
    """The records of one picture opened in the image viewer, fitted to its viewport and left with Back to the same scroll."""
    found = []
    for row in interactions:
        value = row.get("evidence")
        if (row.get("kind") != "verified-state" or row.get("label") != "image viewer real click and return"
                or not isinstance(value, dict) or value.get("control") != control):
            continue
        fit = value.get("fit")
        keys = ("imageWidthPt", "imageHeightPt", "viewportWidthPt", "viewportHeightPt", "sourcePixelWidth", "sourcePixelHeight")
        require(value.get("scrollRestored") is True and isinstance(value.get("sourceSHA256"), str)
                and (sha is None or value["sourceSHA256"] == sha) and isinstance(fit, dict) and fit.get("oneToOne") is False
                and all(type(fit.get(key)) in (int, float) and fit[key] > 0 for key in keys), "actual image viewer return")
        factor = min(fit["viewportWidthPt"] / fit["sourcePixelWidth"], fit["viewportHeightPt"] / fit["sourcePixelHeight"])
        require(abs(fit["imageWidthPt"] - fit["sourcePixelWidth"] * factor) <= 1
                and abs(fit["imageHeightPt"] - fit["sourcePixelHeight"] * factor) <= 1, "actual fitted image size")
        found.append(value)
    return found


def picture_walk(interactions, journal):
    """Tab, then Shift-Tab, stopped at the batch's first four pictures in request order; each stop names the picture it opened."""
    pictures = [value["outputAssetIDs"][0] for value in journal["executions"][:4]]
    walked = [row.get("evidence") for row in interactions if row.get("kind") == "verified-state" and row.get("label") == "batch pictures by Tab"]
    require(len(pictures) == 4 and walked == [dict(batchID=journal["batchID"], forward=pictures, backward=pictures[-2::-1])],
            "Tab and Shift-Tab reach the batch pictures in request order")


def validate(native, directory):
    directory = Path(directory)

    def read(name):
        return json.loads((directory / name).read_bytes())

    evidence = read("bible-typed-evidence.json")
    require(evidence.get("schema") == "nexgenvideo/bible-typed-native-evidence/1"
            and evidence.get("status") == "source-only-pending"
            and evidence.get("humanIdentityQualityClaim") is False, "explicit evidence scope")
    before_raw = (directory / "bible-typed-before.yaml").read_bytes()
    require(hashlib.sha256(before_raw).hexdigest() == evidence["beforeSHA256"], "actual before Bible bytes")
    before = parsed_yaml(before_raw)
    raw = (directory / "bible-typed-source.yaml").read_bytes()
    bible = parsed_yaml(raw)
    reopened = read("bible-typed-reopened.json")
    pre_save = read("bible-typed-pre-save.json")
    saved_raw = (directory / "bible-typed-pre-save.yaml").read_bytes()
    saved = parsed_yaml(saved_raw)
    require(hashlib.sha256(raw).hexdigest() == evidence["bibleSHA256"]
            and hashlib.sha256(saved_raw).hexdigest() == pre_save["bibleSHA256"] == reopened["bibleSHA256"]
            and saved_raw == (directory / "bible-typed-reopened.yaml").read_bytes()
            and reopened["projectKey"] == pre_save["projectKey"] == evidence["projectKey"], "actual saved/reopened canonical bytes")
    for field in ("characters", "ensembles", "props", "locations", "look", "notes"):
        require(saved.get(field) == bible.get(field), "typed Bible state changed before Save")
    require(bible["look"] == before["look"] == evidence["look"], "Look changed during typed navigation")
    for field, identifier in (("characters", "owner_performer"), ("ensembles", "owner_ensemble"), ("props", "owner_prop")):
        prior = before.get(field, [])
        current = bible.get(field, [])
        require(isinstance(prior, list) and isinstance(current, list)
                and all(isinstance(value, dict) and value.get("id") != identifier for value in prior)
                and len(current) == len(prior) + 1 and current[:-1] == prior
                and isinstance(current[-1], dict) and current[-1].get("id") == identifier,
                "typed assignment must append one new entity and preserve existing entities")
    image_question = evidence.get("imageQuestionBatch") is True
    if image_question:
        prior = before.get("locations", [])
        current = bible.get("locations", [])
        require(current[:len(prior)] == prior and len(current) == len(prior) + 3,
                "generated location assignment must preserve existing locations")
        expected_locations = [("Western main street", 4), ("Sheriff's office interior", 2), ("Desert cliff at dusk", 1)]
        require([(row.get("name"), len(row.get("sheets", {}))) for row in current[len(prior):]] == expected_locations,
                "seven confirmed sheets must be assigned as four, two and one")
    else:
        require(bible.get("locations") == before.get("locations"), "existing Bible locations and notes changed")
    require(bible.get("notes") == before.get("notes"), "existing Bible locations and notes changed")
    image = (directory / "bible-typed-reference.png").read_bytes()
    require(image.startswith(b"\x89PNG\r\n\x1a\n"), "actual reference PNG")
    image_sha = hashlib.sha256(image).hexdigest()
    receipt = read("bible-typed-generation-receipt.json")
    package_bytes = (directory / "bible-typed-generation-package.json").read_bytes()
    package = json.loads(package_bytes)
    batch = read("bible-typed-generation-batch.json")
    journal = read("bible-typed-generation-journal.json")
    require(receipt["schema"] == "generation-output-receipt/v1" and receipt["modality"] == "image"
            and receipt["projectKey"] == evidence["projectKey"] == batch["payload"]["projectKey"]
            and receipt["output"]["sha256"] == image_sha, "actual generated image receipt")
    require(receipt["package"]["sha256"] == hashlib.sha256(package_bytes).hexdigest()
            and receipt["package"]["id"] == package["id"], "exact generation package")
    count = 7 if image_question else 1
    require(batch["schema"] == "generation-batch/v1" and batch["payload"]["phase"] == "bible"
            and len(batch["payload"]["items"]) == count and journal["batchID"] == batch["id"]
            and len(journal["executions"]) == count, "actual Bible phase batch")
    require(len({value["id"] for value in batch["payload"]["items"]}) == count
            and len({identifier for value in journal["executions"] for identifier in value["outputAssetIDs"]}) == count,
            "distinct batch item and completed output identities")
    item, execution = batch["payload"]["items"][0], journal["executions"][0]
    require(item["package"] == package and execution["itemID"] == item["id"]
            and execution["state"] == "complete" and execution["outputAssetIDs"] == [receipt["assetID"]]
            and len(journal.get("pricingOverrideItemIDs", [])) == count
            and set(journal.get("pricingOverrideItemIDs", [])) == {value["id"] for value in batch["payload"]["items"]}, "native approved exact output")
    for identifier in (evidence["projectKey"], reopened["projectKey"], pre_save["projectKey"], receipt["projectKey"],
                       batch["payload"]["projectKey"], receipt["assetID"], receipt["package"]["id"], package["id"],
                       item["id"], batch["id"], journal["batchID"], execution["itemID"], execution["transactionID"]):
        require(isinstance(identifier, str) and bool(identifier.strip()), "nonempty native identity")
    events = receipt["spendEvents"]
    require(events and events[0]["kind"] == "reserved" and any(event["kind"] == "submitted" for event in events)
            and all(event["kind"] != "released" and isinstance(event["transactionId"], str) and event["transactionId"].strip()
                    and event["transactionId"] == execution["transactionID"] for event in events), "actual submission transaction")
    requests = read("bible-typed-http.json")
    posts = [request for request in requests if request["method"] == "POST"]
    require(len(posts) == count and all(post["url"] == "https://queue.fal.run/fal-ai/flux/schnell" for post in posts), "actual isolated image endpoint")
    if image_question:
        expected = [("Western main street", "wide"), ("Western main street", "reverse"),
                    ("Western main street", "porch"), ("Western main street", "entrance"),
                    ("Sheriff's office interior", "wide"), ("Sheriff's office interior", "desk"),
                    ("Desert cliff at dusk", "wide")]
        items = batch["payload"]["items"]
        require([(value.get("sheetSubject", {}).get("name"), value.get("sheetSubject", {}).get("view")) for value in items] == expected
                and all(value.get("sheetSubject", {}).get("kind") == "location" for value in items), "typed generation subjects")
        require([value["itemID"] for value in journal["executions"]] == [value["id"] for value in items]
                and all(value["state"] == "complete" and len(value["outputAssetIDs"]) == 1 for value in journal["executions"]),
                "all seven approved image executions completed")
        require(sorted(json.loads(base64.b64decode(value["bodyBase64"], validate=True))["prompt"] for value in posts)
                == sorted(value["package"]["payload"]["prompt"] for value in items), "every submitted prompt matches its own reviewed package")
    body = json.loads(base64.b64decode(posts[0]["bodyBase64"], validate=True))
    require(body["prompt"] == package["payload"]["prompt"] == receipt["input"]["prompt"]
            and receipt["input"]["model"] == "fal-ai/flux/schnell", "actual compiler/package/provider prompt")
    interactions = native["interactions"]
    pointers = {row.get("id") for row in interactions if row.get("kind") == "pointer"}
    require("generation-batch.approve" in pointers and "bible.look.select" in pointers, "actual native approval/Look pointers")
    states = [row.get("evidence") for row in interactions if row.get("kind") == "verified-state"
              and row.get("label") == "native typed Bible entities and source traversal"]
    require(states == [evidence], "actual native result joins retained evidence")
    entities = evidence["entities"]
    expected = [("character", "characters", "owner_performer", "front"),
                ("ensemble", "ensembles", "owner_ensemble", "group_wide"),
                ("prop", "props", "owner_prop", "front")]
    require(len(entities) == len(expected) and len({row["path"] for row in entities}) == len(expected), "typed entity count and distinct canonical source paths")
    for row, (kind, field, identifier, view) in zip(entities, expected):
        values = [value for value in bible[field] if value["id"] == identifier]
        require(len(values) == 1 and row["kind"] == kind and row["id"] == identifier and row["view"] == view,
                "actual typed canonical entity")
        entity = values[0]
        source_path = Path(row["path"])
        require(not source_path.is_absolute() and ".." not in source_path.parts
                and row["path"].startswith("bible/"), "project-local Bible reference")
        retained_image = row.get("retainedImage")
        require(isinstance(retained_image, str) and Path(retained_image).name == retained_image
                and not (directory / retained_image).is_symlink()
                and (directory / retained_image).read_bytes() == image, "actual per-entity canonical sheet bytes")
        require(entity["sheets"] == {view: row["path"]} and entity["reference_images"] == [row["path"]]
                and entity["sheets"][view] == row["path"] and row["path"] in entity["reference_images"]
                and row["sha256"] == image_sha, "canonical typed image/source binding")
        require(row.get("inspectorVisibleBefore") is False and row.get("inspectorVisibleAfter") is True,
                "typed selection must open a hidden inspector")
        if kind == "ensemble":
            require(type(entity["member_count"]) is int and entity["member_count"] == 2, "actual ensemble cardinality")
        require("bible.entity.select." + kind + "." + identifier in pointers
                and "bible.sheet." + kind + "." + identifier + "." + view in pointers, "actual typed selection/source pointers")
        require(len(viewer_returns(interactions, "bible.sheet." + kind + "." + identifier + "." + view, image_sha)) == 1,
                "typed sheet opened in the image viewer")
        screenshots = [name for name in native["screenshots"] if name.endswith("-typed-bible-" + kind + ".png")]
        require(len(screenshots) == 1, "actual typed screenshot")
        require(Path(screenshots[0]).name == screenshots[0], "native screenshot path")
        data = (directory / screenshots[0]).read_bytes()
        require(len(data) > 1000 and data.startswith(b"\x89PNG\r\n\x1a\n"), "retained native image")
    if image_question:
        picture_walk(interactions, journal)
        narrow = [row.get("evidence") for row in interactions if row.get("kind") == "verified-state"
                  and row.get("label") == "image viewer 960pt at 150 percent"]
        require(narrow == [dict(widthPt=960, interfaceScale=1.5, fourAssignedSheets=True, bothSideColumns=True)],
                "image viewer at the narrow window with both side columns")
    require(evidence.get("lookInspectorVisibleBefore") is False and evidence.get("lookInspectorVisibleAfter") is True,
            "Look must open a hidden inspector")
    for suffix in ("-typed-bible-look.png", "-typed-bible-generation-approval.png"):
        images = [name for name in native["screenshots"] if name.endswith(suffix)]
        require(len(images) == 1 and Path(images[0]).name == images[0], "native Look / budget screenshot")
        data = (directory / images[0]).read_bytes()
        require(len(data) > 1000 and data.startswith(b"\x89PNG\r\n\x1a\n"), "retained Look / approval image")
    return evidence
