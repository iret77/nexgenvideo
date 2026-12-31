"""Binds recorded Production approvals to the decision bar's own approve clicks."""
import hashlib
import re

SHA256 = re.compile(r"[0-9a-f]{64}")
PREFIX = "native approval "


def native_approvals(interactions):
    """The native approvals in order. Each follows its own click on the decision bar and names its saved document and gate change."""
    approvals, clicked = [], False
    for row in interactions:
        if row.get("kind") == "pointer" and row.get("id") == "agent.gate.approve":
            clicked = True
        elif row.get("kind") == "verified-state" and str(row.get("label", "")).startswith(PREFIX):
            evidence = row.get("evidence")
            if not isinstance(evidence, dict) or evidence.get("phase") != row["label"][len(PREFIX):]:
                raise ValueError("A native approval names another phase than its record")
            hashes = [evidence.get(key) for key in ("artifactSHA256", "gatesBeforeSHA256", "gatesAfterSHA256")]
            if (not clicked or evidence.get("approvedPersisted") is not True or evidence.get("approvalState") != "approved"
                    or not all(isinstance(value, str) and SHA256.fullmatch(value) for value in hashes) or hashes[1] == hashes[2]):
                raise ValueError("The approval of " + evidence["phase"] + " has no own click or no saved gate change")
            approvals.append(evidence)
            clicked = False
    return approvals


def approval_sequence(interactions):
    """(phase, document hash) of every native approval, in the order they were clicked."""
    return [(row["phase"], row["artifactSHA256"]) for row in native_approvals(interactions)]


# The approvals of a film that starts with its Script, in order; the app archives each document as `approved-<phase>`.
FILM_PHASES = ("script", "storyboard", "shot_planning", "bible", "shotlist", "sanity", "frames", "render_review", "render")


def film_approved(interactions, documents):
    """True when the native approvals are exactly the film's phases in order, each for the document in `documents`."""
    return approval_sequence(interactions) == [(phase, hashlib.sha256(documents(phase)).hexdigest()) for phase in FILM_PHASES]
