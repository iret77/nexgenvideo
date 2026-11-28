"""Driver rows that only settle a window, sheet, timeline, field or pointer; they carry no owner observation."""

DRIVER_SETTLING_LABELS = frozenset({
    "native window presentation stable", "native scene viewport stable", "visible native timeline settled",
    "text field presentation", "button hover", "local button readiness", "native wheel pointer",
    "native timeline pointer", "native timeline pointer target revealed", "timeline-wheel",
})


def is_driver_settling(row):
    return isinstance(row, dict) and row.get("kind") == "verified-state" and row.get("label") in DRIVER_SETTLING_LABELS


def owner_rows(rows):
    return [row for row in rows if not is_driver_settling(row)]
