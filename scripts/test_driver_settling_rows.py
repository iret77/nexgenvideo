import re
from pathlib import Path
import unittest

from driver_settling_rows import DRIVER_SETTLING_LABELS, is_driver_settling, owner_rows
import manual_generation_extended_evidence


ROOT = Path(__file__).resolve().parents[1]


class DriverSettlingRowsTests(unittest.TestCase):
    def test_every_settling_label_is_still_recorded_by_the_native_driver(self):
        swift = "\n".join(path.read_text() for path in (ROOT / "Sources/NexGenVideo/App").glob("*.swift"))
        literals = set(re.findall(r'"((?:[^"\\\n]|\\.)*)"', swift))
        self.assertEqual(sorted(DRIVER_SETTLING_LABELS - literals), [])

    def test_validators_share_one_settling_label_set(self):
        self.assertIs(manual_generation_extended_evidence.owner_rows, owner_rows)
        owners = [path.name for path in (ROOT / "scripts").glob("*.py")
                  if not path.name.startswith("test_") and path.name != "driver_settling_rows.py"
                  and "native scene viewport stable" in path.read_text()]
        self.assertEqual(owners, [])

    def test_only_settling_states_are_dropped(self):
        rows = [{"kind": "verified-state", "label": label} for label in sorted(DRIVER_SETTLING_LABELS)]
        kept = [{"kind": "verified-state", "label": "text field presentation failed"},
                {"kind": "pointer", "id": "text field presentation"}, {"kind": "verified-state", "label": "rendered typography"}]
        self.assertTrue(all(is_driver_settling(row) for row in rows))
        self.assertEqual(owner_rows(rows + kept), kept)


if __name__ == "__main__":
    unittest.main()
