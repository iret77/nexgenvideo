"""The planning case as independent sections: each runs in its own process and project and is judged alone."""
from pathlib import Path

from workspace_native_evidence import valid_image
from workspace_ui_sections import SECTIONS as REGISTERED, label

SECTIONS = REGISTERED['planning']
APPROVED_BEFORE_SHOT_PLANNING = ['project_init', 'brief', 'production_design', 'treatment', 'script', 'storyboard']


def images_present(output, names):
    return all(valid_image(output, name) for name in names)


def sha256_string(value):
    return isinstance(value, str) and len(value) == 64 and all(c in '0123456789abcdef' for c in value)


def rect(value):
    values = [value.get(key) for key in ('x', 'y', 'width', 'height')] if isinstance(value, dict) else []
    return values if len(values) == 4 and all(type(v) in (int, float) for v in values) and values[2] > 0 and values[3] > 0 else None


def documents(row, output, scale):
    from artifact_document_evidence import validate
    directory = f'scale-{label(scale)}-artifact-document'
    try:
        document = validate(output / directory, expected_scale=scale)
    except (KeyError, TypeError, ValueError, OSError):
        return False, []
    if row.get('artifactDirectory') != directory or row.get('artifactDocument') != document:
        return False, []
    return True, [str(Path(directory) / name) for name in document['native']['screenshots']]


def script(row, output, scale):
    images = [f'scale-{label(scale)}-planning-script.png']
    valid = (row.get('nativeScriptEdit') is True and row.get('scriptRevision') == 2
             and row.get('titleFocusedBeforeClick') is False
             and row.get('phaseBeforeApproval') == 'script' and row.get('phaseAfterApproval') == 'storyboard'
             and row.get('approvedPhases') == APPROVED_BEFORE_SHOT_PLANNING[:5]
             and row.get('screenshots') == images and images_present(output, images))
    return valid, images


def storyboard(row, output, scale):
    images = [f'scale-{label(scale)}-planning-{name}.png' for name in ('missing-sketch', 'sketches', 'animatic')]
    valid = (all(row.get(key) is True for key in ('approvableWithoutSketch', 'laterPostponed', 'nativeSketchAssignment',
                                                  'animaticPlayedAndPaused', 'boardShown', 'reapprovableAfterSketches'))
             and all(type(row.get(key)) is int for key in ('startTick', 'playedTick', 'pausedTick', 'endTick'))
             and 0 <= row['startTick'] < row['playedTick'] <= row['pausedTick'] < row['endTick'] and row['playedTick'] > 0
             and sha256_string(row.get('assignedSketchSHA256')) and row.get('shownSketchSHA256') == row['assignedSketchSHA256']
             and isinstance(row.get('storyboardFingerprint'), str) and row['storyboardFingerprint']
             and row.get('viewBeforeBoard') == 'animatic' and row.get('generatedSketchesTested') is False
             and row.get('screenshots') == images and images_present(output, images))
    return valid, images


def board(row, output, scale):
    images = [f'scale-{label(scale)}-planning-{name}.png' for name in ('approval-with-activity', 'shot-planning')]
    approval, activity = rect(row.get('approvalFrame')), rect(row.get('activityFrame'))
    valid = (all(row.get(key) is True for key in ('actualToolWriters', 'activityDoesNotCoverApproval',
                                                  'nativeApprovalAdvancedPhase', 'shotIDsPreserved'))
             and isinstance(row.get('storyboardFingerprint'), str) and row['storyboardFingerprint']
             and approval is not None and activity is not None
             and not (approval[0] < activity[0] + activity[2] and activity[0] < approval[0] + approval[2]
                      and approval[1] < activity[1] + activity[3] and activity[1] < approval[1] + approval[3])
             and row.get('phaseBeforeApproval') == 'storyboard' and row.get('phaseAfterApproval') == 'shot_planning'
             and row.get('approvedPhases') == APPROVED_BEFORE_SHOT_PLANNING and row.get('editingShownBefore') is False
             and row.get('scriptRevision') == 2
             and row.get('screenshots') == images and images_present(output, images))
    return valid, images


def validate(section, rows, output, scale):
    """(valid, screenshots) of one planning section run."""
    from workspace_ui_acceptance import SCALES
    output = Path(output)
    if section not in SECTIONS or scale not in SCALES:
        return False, []
    completions = [row for row in rows if row.get('event') == 'completed']
    if (len(completions) != 1 or completions[0].get('case') != 'planning' or completions[0].get('scale') != scale
            or any(row.get('event') == 'failed' for row in rows)):
        return False, []
    sections = [row for row in rows if row.get('event') == 'planning-section']
    if len(sections) != 1:
        return False, []
    row = sections[0]
    if row.get('section') != section or row.get('scale') != scale or row.get('workflow') != 'core.production.v2':
        return False, []
    return {'documents': documents, 'script': script, 'storyboard': storyboard, 'board': board}[section](row, output, scale)
