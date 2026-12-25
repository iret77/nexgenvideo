"""Sections of the migrated owner flows and the entries every native selection runs.

A migrated case runs only as its sections: each is its own entry, process, project and result, id
"<case>.<section>-<scale>". Every other case stays one entry "<case>-<scale>". The image gate requires the
entries of its cases at 100 %, read from here, so a new section cannot be left out of it."""
import re

# Native order; each section starts from a project prepared without clicks up to its start. The performance film shares
# the mixed Music Video's path up to its Bible, so it runs only the sections its timing phrase changes.
SECTIONS = {
    'corefilmreview': ('startup', 'storyboard', 'shotplanning', 'references', 'shotlist', 'prerender', 'take', 'film', 'reopen'),
    'filmreview': ('startup', 'storyboard', 'shotplanning', 'audio', 'references', 'shotlist', 'prerender', 'take', 'film',
                   'cover', 'reopen'),
    'performance': ('shotlist', 'prerender', 'take', 'alignment', 'film', 'reopen'),
    'planning': ('legacylocation', 'documents', 'script', 'storyboard', 'board'),
}
# The prepared variant and evidence directory name of each sectioned case.
VARIANTS = {'corefilmreview': 'core', 'filmreview': 'mixed', 'performance': 'performance'}
IMAGE_GATE_CASES = ('planning', 'frames', 'filmreview', 'corefilmreview', 'performance')
ENTRY_ID = re.compile(r'([a-z]+)(?:\.([a-z]+))?-(100|125|150)')


def label(scale):
    return str(round(scale * 100))


def entry_id(case, scale, section=None):
    return f'{case}.{section}-{label(scale)}' if section else f'{case}-{label(scale)}'


def entries(case, scale):
    """The entries of one case at one scale: its sections when it is migrated, else the whole case."""
    if case in SECTIONS:
        return [{'id': entry_id(case, scale, section), 'case': case, 'section': section, 'scale': scale}
                for section in SECTIONS[case]]
    return [{'id': entry_id(case, scale), 'case': case, 'scale': scale}]


def image_gate_sections():
    return tuple(row['id'] for case in IMAGE_GATE_CASES for row in entries(case, 1.0))


def parse(value):
    """(case, section or None, scale percent) of an entry id; None for any other text."""
    match = ENTRY_ID.fullmatch(value)
    if match is None or (match[2] is not None and match[2] not in SECTIONS.get(match[1], ())):
        return None
    return match[1], match[2], match[3]
