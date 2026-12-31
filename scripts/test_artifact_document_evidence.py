import copy
import hashlib
import json
from pathlib import Path
import tempfile
import unittest
from artifact_document_evidence import FINDINGS, MODELS, PREMISE, validate


def fixture(directory, scale=1.5):
    directory.mkdir(parents=True, exist_ok=True)
    files = {
        "treatment.md": ("---\nversion: 1\n---\n## Red circle (0:00–0:06)\n\nThe circle crosses.\n\n## Blue square\n\nThe square stays.\n\n1. Hold the full frame."
                         "\n\n> Keep the final image still.\n\n### Final note (0:12–0:16)\n\nLet the glow fade.\n").encode("utf-8"),
        "brief.yaml": b"frame_image_model: other\nframe_image_model_other: google/nano-banana-3\n",
    }
    digest = lambda data: hashlib.sha256(data).hexdigest()
    review = {"header": {"revision": 1}, "treatmentReference": {"sha256": digest(files["treatment.md"])},
              "changeReview": {"checks": [{"verdict": "concern", "explanation": text} for text in FINDINGS]},
              "beats": [{"id": "beat-blue", "excerpt": "The square stays."}]}
    files["review.json"] = json.dumps(review).encode()
    files["track.wav"] = b"isolated source audio"
    files["analysis.json"] = json.dumps({"song_sha256": digest(files["track.wav"]), "sections": [
        {"label": "Red circle", "start": 0, "end": 6}, {"label": "Blue square", "start": 6, "end": 12},
        {"label": "Final note", "start": 12, "end": 16}]}).encode()
    for name, data in files.items():
        (directory / name).write_bytes(data)
    interactions = [{"kind": "pointer", "id": control} for control in (
        "pipeline.overview.select.treatment", "treatment.full", "pipeline.overview.select.brief",
        "brief.production.open", "brief.notes.open")]
    for control in ["treatment.premise", "treatment.section.0", "treatment.section.1", "treatment.full",
                    "treatment.document.block.8", "treatment.document.block.12", "brief.notes.block.1",
                    "treatment.document.time.4", "treatment.document.time.7",
                    *("brief.row." + label for label in MODELS)]:
        interactions.append({"kind": "visible-group", "ids": [control], "frames": [[270, 100, 300, 30]], "viewport": [0, 0, 960, 640]})
    images = []
    for index in range(7):
        name = f"artifact-document-{index}.png"
        (directory / name).write_bytes(b"\x89PNG\r\n\x1a\n" + b"0" * 1024)
        images.append(name)
    result = {"scale": scale, "viewport": {"width": 960, "height": 640, "textScale": scale}, "shownModels": MODELS.copy(),
              "mission": "Single release", "mode": "Standard", "notesHeadings": 1, "openPointsShown": False,
              "premise": PREMISE, "sections": ["The circle crosses.", "The square stays.", "Let the glow fade."],
              "shownTimes": {"4": "0:00.00 – 0:06.00", "7": "0:06.00 – 0:12.00"},
              "treatmentSHA256": digest(files["treatment.md"]),
              "briefSHA256": digest(files["brief.yaml"]), "reviewSHA256": digest(files["review.json"]),
              "native": {"screenshots": images, "interactions": interactions}}
    (directory / "result.json").write_text(json.dumps(result))
    return result


class ArtifactDocumentEvidenceTests(unittest.TestCase):
    def test_requires_exact_artifacts_native_click_and_readable_brief(self):
        with tempfile.TemporaryDirectory() as home:
            directory = Path(home)
            result = fixture(directory)
            self.assertEqual(validate(directory, 1.5), result)
            for key, value in (("notesHeadings", 2), ("openPointsShown", True), ("premise", "Other premise"),
                               ("sections", ["The circle crosses.", "Other passage", "Let the glow fade."]),
                               ("sections", ["Keep the final image still.", "The square stays.", "Let the glow fade."]),
                               ("sections", ["The circle crosses.", "The square stays.", "The square stays."]),
                               ("mission", "single_release"),
                               ("viewport", {"width": 1380, "height": 950, "textScale": 1.5})):
                changed = copy.deepcopy(result)
                changed[key] = value
                (directory / "result.json").write_text(json.dumps(changed))
                with self.subTest(key=key), self.assertRaises(ValueError):
                    validate(directory, 1.5)
            changed = copy.deepcopy(result)
            changed["native"]["interactions"].pop(1)
            (directory / "result.json").write_text(json.dumps(changed))
            with self.assertRaises(ValueError):
                validate(directory, 1.5)
            (directory / "result.json").write_text(json.dumps(result))
            (directory / "treatment.md").write_text("Changed bytes")
            with self.assertRaises(ValueError):
                validate(directory, 1.5)
