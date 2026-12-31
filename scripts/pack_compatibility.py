"""The compatibility rules of this source for published format packs, as PluginGate applies them in the app."""
from pathlib import Path
import plistlib
import re


ROOT = Path(__file__).resolve().parents[1]


def version(value):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", value):
        raise ValueError("Unsupported pack or app version")
    return tuple(map(int, value.split(".")))


def app_version(root=ROOT):
    return version(plistlib.loads((root / "Sources/NexGenVideo/Resources/Info.plist").read_bytes())["CFBundleShortVersionString"])


def engine_contracts(root=ROOT):
    """The lowest and the highest pack contract this engine loads."""
    source = (root / "Engine/Sources/NexGenEngine/Packs/EngineContract.swift").read_text()
    limits = [re.findall(rf"public static let {name} = (\d+)", source) for name in ("minimumCompatible", "current")]
    if any(len(found) != 1 for found in limits):
        raise ValueError("The source has no explicit pack contract range")
    return tuple(int(found[0]) for found in limits)


def runs_on(entry, app):
    return version(entry.get("minAppVersion")) <= app


def contract(entry):
    # A pack published before contracts were recorded has none.
    return entry.get("engineContract", 0)


def compatible(entry, app, contracts):
    return runs_on(entry, app) and contracts[0] <= contract(entry) <= contracts[1]
