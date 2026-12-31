"""Validate native model decisions against observed rows and the saved preference bytes."""
import json
import math


def delivered_pointer(entry):
    native = entry.get("nativeInput", {})
    if (native.get("status") != "delivered" or native.get("error") is not None
            or any(native.get(key) is not True for key in ("ownedDownPosted", "ownedUpPosted", "buttonDownObserved", "buttonReleased"))
            or native.get("cleanupUpPosted") is not False or entry.get("localMonitorDownObserved") is not True):
        return False
    tag = native.get("tag")
    posted = [event for event in native.get("posted", []) if event.get("type") in (1, 2)]
    if (type(tag) is not int or [event.get("type") for event in posted] != [1, 2]
            or any(event.get("tag") != tag or event.get("cleanup") is not False
                   or type(event.get("postedUptime")) not in (int, float)
                   or not math.isfinite(event["postedUptime"]) for event in posted)
            or posted[0]["postedUptime"] >= posted[1]["postedUptime"]):
        return False
    down = [event for event in native.get("received", []) if event.get("type") == 1]
    return (len(down) == 1 and down[0].get("tag") == tag and down[0].get("buttonDown") is True
            and type(down[0].get("observedUptime")) in (int, float)
            and posted[0]["postedUptime"] <= down[0]["observedUptime"] <= posted[1]["postedUptime"])


def model_choice_evidence(rows, output, scale):
    events = [row for row in rows if row.get("event") == "model-choice-owner"]
    if len(events) != 1:
        return False, []
    recorded = json.loads((output / "model-choice-result.json").read_text())
    observed = {key: value for key, value in events[0].items() if key not in {"event", "os"}}
    if recorded != observed or recorded.get("scale") != scale:
        return False, []
    viewport = recorded.get("viewport", {})
    if viewport.get("width") != 960 or viewport.get("textScale") != scale:
        return False, []
    short, full, search = (recorded.get(key, []) for key in ("shortlistRows", "fullRows", "searchRows"))
    if len(short) != 4 or len(full) != 6 or len(search) != 3:
        return False, []
    if len({row["id"] for row in full}) != 6 or len({row["title"] for row in full}) != 6:
        return False, []
    families = recorded.get("families", [])
    if len(set(families)) < 3:
        return False, []
    recommended = short[0]
    if (recommended["id"] != "fal-ai/nano-banana-2/edit"
            or any(text not in recommended["text"] for text in (
                "Recommended", "It preserves the subject while changing the lighting.", "from 4 credits per image"))):
        return False, []
    # The selected recommendation stays visible above the matches.
    if search[0]["id"] != recommended["id"]:
        return False, []
    search = search[1:]
    if not all(row["title"].startswith("Nano Banana Edit") and "Price unknown" in row["text"] for row in search):
        return False, []
    current = [row for row in full if row["id"] == "fal-ai/gpt-image-2.5/flare/edit"]
    if len(current) != 1 or not current[0]["title"].endswith("(current)"):
        return False, []
    selected = recorded.get("selectedFullListID")
    if (selected not in {row["id"] for row in search} or selected in {row["id"] for row in short}
            or recorded.get("selectedShortlistID") != selected or recorded.get("projectModel") != selected
            or recorded.get("currentTitleAfterSelection") != current[0]["title"]):
        return False, []
    if (recorded.get("oneTimeScope") != "selected" or recorded.get("alwaysScope") != "selected"
            or recorded.get("oneTimeIDs") != [selected]
            or (output / "preferences-before.json").read_bytes() != (output / "preferences-once.json").read_bytes()):
        return False, []
    preference = json.loads((output / "model-preferences.json").read_text())
    if preference.get("schema") != 1 or preference.get("preferred", {}).get("image_edit") != selected:
        return False, []
    interactions = recorded.get("interactions", [])
    progress = json.loads((output / recorded["progress"]).read_text())
    if (progress.get("failure") is not None or progress.get("interactions") != interactions
            or progress.get("screenshots") != recorded.get("screenshots")):
        return False, []
    def clicks(identifier):
        return [(index, entry) for index, entry in enumerate(interactions)
                if entry.get("kind") == "pointer" and entry.get("id") == identifier]
    confirmations = clicks("agent.dialog.confirm")
    selected_clicks = clicks("agent.dialog.choice.model." + selected)
    other = clicks("agent.dialog.choice.model." + recorded.get("otherShortlistID", ""))
    always = clicks("agent.dialog.choice.scope.always")
    search = [(index, entry["field"]) for index, entry in enumerate(interactions)
              if entry.get("kind") == "text" and entry.get("field", {}).get("id") == "agent.model.search"
              and entry["field"].get("expected") == "Nano Banana Edit"
              and entry["field"].get("actual") == "Nano Banana Edit"]
    if (len(confirmations) != 2 or len(selected_clicks) != 2 or len(other) != 1 or len(always) != 1 or len(search) != 1
            or not (search[0][0] < selected_clicks[0][0] < confirmations[0][0] < other[0][0]
                    < selected_clicks[1][0] < always[0][0] < confirmations[1][0])
            or not all(delivered_pointer(entry) for _, entry in confirmations + selected_clicks + other + always)):
        return False, []
    images = recorded.get("screenshots", [])
    brief_image = recorded.get("briefQuestionScreenshot")
    if brief_image != "brief-question-0-image-model-and-director-pattern.png":
        return False, []
    return len(images) == 4, images + [brief_image]
