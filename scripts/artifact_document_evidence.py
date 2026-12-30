"""Bind native document navigation and Brief display to the retained artifact bytes."""
import hashlib
import json
import re
from production_frames_owner_evidence import read, visible_group


MODELS = {"Frame images": "Nano Banana 3", "Reference images": "Nano Banana 3"}
FINDINGS = ["The blue square needs a deliberate arrival.", "The ending needs a visible turn."]
PREMISE = "Two contrasting compositions in light and shadow."
SECTIONS = ["Red circle", "Blue square", "Final note"]


def require(value, reason):
    if not value:
        raise ValueError(reason)


def passage(body, label):
    """The text under the one heading that names `label`, up to the next heading of any level."""
    parts = re.split(r"(?m)^#{1,6} +(.+?)\s*$", body)
    found = [text for title, text in zip(parts[1::2], parts[2::2]) if re.sub(r"\s*\([^)]*\)$", "", title) == label]
    require(len(found) == 1, "The Treatment has no single passage " + label)
    return found[0].replace("*", "")


def validate(directory, expected_scale):
    result = json.loads(read(directory, "result.json"))
    require(result["scale"] == expected_scale and result["viewport"] == {
        "width": 960, "height": 640, "textScale": expected_scale}, "Wrong native document viewport")
    require(result["shownModels"] == MODELS and result["mission"] == "Single release"
            and result["mode"] == "Standard" and result["notesHeadings"] == 1, "Unreadable or duplicated Brief values")
    for filename, key in (("treatment.md", "treatmentSHA256"), ("brief.yaml", "briefSHA256"), ("review.json", "reviewSHA256")):
        require(hashlib.sha256(read(directory, filename)).hexdigest() == result[key], "Artifact bytes changed")
    body = read(directory, "treatment.md").decode()
    brief = read(directory, "brief.yaml").decode()
    review = json.loads(read(directory, "review.json"))
    concerns = [check["explanation"] for check in review["changeReview"]["checks"] if check["verdict"] == "concern"]
    require(concerns == FINDINGS and result["openPointsShown"] is False,
            "Open points must stay in the question card, not in the Treatment document")
    require(review["treatmentReference"]["sha256"] == result["treatmentSHA256"]
            and review["header"]["revision"] == 1, "Review is bound to another Treatment version")
    target = next(beat["excerpt"] for beat in review["beats"] if beat["id"] == "beat-blue")
    require(target in body and "## Blue square" in body
            and "### Final note (0:12–0:16)" in body and "1. Hold the full frame." in body
            and "> Keep the final image still." in body, "Full artifact lost")
    sections = result["sections"]
    require(result["premise"] == PREMISE and len(sections) == 3 and sections[1] == target
            and all(line and line in passage(body, label) for line, label in zip(sections, SECTIONS)),
            "Section beat lines do not come from their own Treatment passages")
    require("frame_image_model: other" in brief and "frame_image_model_other: google/nano-banana-3" in brief,
            "Brief fixture lost its stored choices")
    final_passage = body.split("### Final note (0:12–0:16)", 1)[1]
    require(final_passage.strip() and not any(beat["excerpt"] in final_passage for beat in review["beats"]),
            "The last timed passage must remain readable without a planned beat")
    interactions = result["native"]["interactions"]
    clicks = [row.get("id") for row in interactions if row.get("kind") == "pointer"]
    require(clicks == ["pipeline.overview.select.treatment", "treatment.full",
                       "pipeline.overview.select.brief", "brief.production.open", "brief.notes.open"],
            "Production navigation, full Treatment or Brief disclosure missing")
    visible = {identifier for row in interactions if row.get("kind") == "visible-group" and visible_group(row)
               for identifier in row["ids"]}
    require({"treatment.premise", "treatment.section.0", "treatment.section.1", "treatment.full",
             "treatment.document.block.8", "treatment.document.block.12", "brief.notes.block.1",
             *("brief.row." + label for label in MODELS)} <= visible, "Native content is clipped or missing")
    analysis = json.loads(read(directory, "analysis.json"))
    require(analysis["song_sha256"] == hashlib.sha256(read(directory, "track.wav")).hexdigest(), "Audio section source changed")
    require([(section["label"], section["start"], section["end"]) for section in analysis["sections"]]
            == [("Red circle", 0, 6), ("Blue square", 6, 12), ("Final note", 12, 16)]
            and result["shownTimes"] == {"4": "0:00.00 – 0:06.00", "7": "0:06.00 – 0:12.00"}
            and {"treatment.document.time.4", "treatment.document.time.7"} <= visible,
            "Unproven or missing song-section time chips")
    images = result["native"]["screenshots"]
    require(len(images) == 7 and len(set(images)) == 7, "Document screenshots incomplete")
    for image in images:
        data = read(directory, image)
        require(data.startswith(b"\x89PNG\r\n\x1a\n") and len(data) > 1000, "Invalid native screenshot")
    return result
