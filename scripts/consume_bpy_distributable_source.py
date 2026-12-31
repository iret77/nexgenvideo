import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import tempfile
import urllib.parse
import urllib.request
import zipfile

from reuse_bpy_binary_evidence import (REPOSITORY, SOURCE_LIMIT, api, download, instant,
                                      pages, require_source_producer)
from retained_app_test_products import api as retrying_api
from verify_bpy_distributable_source import LOCK_PATH, digest, validate


RECEIPT = 'bpy-source-receipt.json'
SCHEMA = 'nexgenvideo/bpy-source-receipt/1'
SHA = re.compile(r'[0-9a-f]{64}')
COMMIT = re.compile(r'[0-9a-f]{40}')
RELEASE_TAG = re.compile(r'v[0-9]+\.[0-9]+\.[0-9]+(?:-[A-Za-z0-9.-]+)?')
QUALIFIED_HANDOFF = {
    'originalReceiptSHA256': 'e28a77d6f63e7c7a6a5282428c202cd5027ae1684949a60e78d9b90dec840a53',
    'publicSourceAssetSHA256': '8e3f678144da89beccf5fbc6a379c4fec8cef25f40a2c5cbf351f7b5baed37ea',
    'validationSHA256': 'fdbcc4dcc4e978041a799f8ce2d90cfa9475a178d37aa3714c292551438e3730'}


def require(condition, message):
    if not condition:
        raise ValueError(message)


def canonical_sha(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(',', ':'),
        ensure_ascii=True, allow_nan=False).encode()).hexdigest()


def qualified_handoff(receipt, public, source_sha):
    require_receipt(receipt, public, source_sha)
    if (canonical_sha(public) != QUALIFIED_HANDOFF['publicSourceAssetSHA256']
        or canonical_sha(receipt['validation']) != QUALIFIED_HANDOFF['validationSHA256']
        or not (receipt['origin'] == {'kind': 'actions', 'producer': public['producer']}
                or release_origin(receipt['origin']))):
        raise ValueError('Source receipt lacks the exact qualified original validation and producer')
    return receipt


def release_origin(origin):
    return (set(origin) == {'kind', 'tag', 'releaseID'} and origin['kind'] == 'release'
            and isinstance(origin['tag'], str) and bool(RELEASE_TAG.fullmatch(origin['tag']))
            and type(origin['releaseID']) is int and origin['releaseID'] > 0)


def physical_directory(directory, *, create=False):
    path = directory.absolute()
    bases = [Path(os.environ[key]).absolute() for key in ('RUNNER_TEMP', 'GITHUB_WORKSPACE')
        if os.environ.get(key) and path.is_relative_to(Path(os.environ[key]).absolute())
        and path != Path(os.environ[key]).absolute()]
    if not bases:
        raise ValueError('Source reuse directory has no owned CI root')
    base = max(bases, key=lambda item: len(item.parts))
    if not base.is_dir() or base.is_symlink() or '..' in path.relative_to(base).parts:
        raise ValueError('Source reuse root is missing, linked or escaping')
    cursor = base
    for part in path.relative_to(base).parts:
        cursor = cursor / part
        if create and not cursor.exists() and not cursor.is_symlink(): cursor.mkdir()
        if not cursor.is_dir() or cursor.is_symlink():
            raise ValueError('Source reuse directory has a missing or linked ancestor')
    return base, source_directory_identity(path, base)


def persist_raw(path, raw):
    base, anchor = physical_directory(path.parent, create=True)
    descriptor = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(descriptor)
        if (info.st_dev, info.st_ino) != anchor[1:]:
            raise ValueError('Source reuse output parent changed')
        target = os.open(path.name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o644, dir_fd=descriptor)
        with os.fdopen(target, 'wb') as stream:
            stream.write(raw); stream.flush(); os.fsync(stream.fileno())
        os.fsync(descriptor)
    finally: os.close(descriptor)
    source_directory_identity(path.parent, base, anchor)


def persist(path, value):
    persist_raw(path, (json.dumps(value, indent=2, allow_nan=False) + '\n').encode())


def verify_reuse(directory, source_sha, evidence=None):
    public = public_asset(json.loads(LOCK_PATH.read_text()))
    path = directory / 'bpy-source-consumer-reused.json'
    if path.is_symlink() or not path.is_file():
        raise ValueError('Source reuse proof is missing or linked')
    proof = json.loads(path.read_text())
    receipt_path = directory / RECEIPT
    if receipt_path.is_symlink() or not receipt_path.is_file():
        raise ValueError('Source reuse receipt is missing or linked')
    raw = receipt_path.read_bytes()
    receipt = qualified_handoff(json.loads(raw), public, source_sha)
    require_pair(directory, public)
    if (proof.get('schema') != 'qualified-bpy-source-handoff-reuse/v1' or proof.get('state') != 'REUSED'
        or proof.get('consumerSourceSHA') != source_sha or proof.get('qualification') != QUALIFIED_HANDOFF
        or proof.get('validation') != receipt['validation'] or proof.get('publicSourceAsset') != public
        or proof.get('receiptSHA256') != hashlib.sha256(raw).hexdigest()
        or proof.get('semanticSourceValidationPerformed') is not False
        or proof.get('runID') != os.environ.get('GITHUB_RUN_ID')
        or proof.get('attempt') != os.environ.get('GITHUB_RUN_ATTEMPT')
        or proof.get('job') != os.environ.get('GITHUB_JOB')
        or proof.get('sourceDirectory') != str(directory.resolve())
        or proof.get('freshOrigin') != receipt['origin']):
        raise ValueError('Source reuse proof lost its original qualification or current consumer')
    base, _ = physical_directory(directory)
    source_directory_identity(directory, base, tuple(proof.get('directoryAnchor', ())))
    evidence_origin = verify_source_origin(proof.get('originEvidence', {}), public, proof['acquiredAt'])
    if evidence_origin != receipt['origin']:
        raise ValueError('Source reuse evidence belongs to another origin than its receipt')
    if evidence is not None:
        if evidence.exists() or evidence.is_symlink():
            raise ValueError('Source reuse evidence destination is occupied')
        persist(evidence, proof)
    return proof


def public_asset(lock):
    public = lock['distributionClosure']['publicSourceAsset']
    producer = public['producer']
    if (lock.get('distributionStatus') != 'ready'
        or public.get('filename') != 'NexGenVideo-bpy-5.2.2-corresponding-source.tar'
        or public.get('manifestFilename') != 'NexGenVideo-bpy-5.2.2-corresponding-source.manifest.json'
        or not SHA.fullmatch(public.get('sha256', ''))
        or not SHA.fullmatch(public.get('manifestSHA256', ''))
        or type(public.get('size')) is not int or not 0 < public['size'] <= SOURCE_LIMIT
        or producer.get('repository') != REPOSITORY
        or producer.get('workflowPath') not in {'.github/workflows/bpy-source-closure.yml', '.github/workflows/ci-batch.yml'}
        or not COMMIT.fullmatch(producer.get('sourceSHA', ''))
        or producer.get('artifactName') != 'managed-bpy-source-' + producer['sourceSHA']
        or not re.fullmatch(r'sha256:[0-9a-f]{64}', producer.get('artifactDigest', ''))
        or any(type(producer.get(key)) is not int or producer[key] <= 0
               for key in ('runID', 'jobID', 'jobAttempt', 'artifactID', 'artifactSize'))
        or producer['artifactSize'] > SOURCE_LIMIT):
        raise ValueError('Current distributable source pins and complete original producer are required')
    return public


def require_receipt(receipt, public, source_sha):
    if (not COMMIT.fullmatch(source_sha)
        or not isinstance(receipt, dict)
        or set(receipt) != {'schema', 'sourceSHA', 'publicSourceAsset', 'origin', 'validation'}
        or receipt.get('schema') != SCHEMA or receipt.get('sourceSHA') != source_sha
        or receipt.get('publicSourceAsset') != public
        or not isinstance(receipt.get('origin'), dict)
        or receipt['origin'].get('kind') not in {'actions', 'release'}
        or not isinstance(receipt.get('validation'), dict)
        or receipt['validation'].get('archiveSHA256') != public['sha256']
        or receipt['validation'].get('manifestSHA256') != public['manifestSHA256']):
        raise ValueError('Source receipt does not bind this exact consumer commit and current public pins/producer')


def require_pair(directory, public):
    archive, manifest = (directory / public[key] for key in ('filename', 'manifestFilename'))
    if (archive.is_symlink() or manifest.is_symlink() or archive.stat().st_size != public['size']
        or digest(archive) != public['sha256'] or digest(manifest) != public['manifestSHA256']):
        raise ValueError('Original corresponding-source bytes differ from current public pins')
    return archive, manifest


def published_pair(release, public):
    """The pinned source pair of one public app release, or None when that release does not carry it."""
    tag = release.get('tag_name') or ''
    if (release.get('draft') is not False or release.get('prerelease') is not False or not RELEASE_TAG.fullmatch(tag)
        or not release.get('published_at') or type(release.get('id')) is not int):
        return None
    base = f"https://github.com/{REPOSITORY}/releases/download/{urllib.parse.quote(tag, safe='')}/"
    pair = []
    for name, sha in ((public['filename'], public['sha256']), (public['manifestFilename'], public['manifestSHA256'])):
        asset, *others = [item for item in release.get('assets', []) if item.get('name') == name] or [{}]
        size = asset.get('size')
        if (others or asset.get('browser_download_url') != base + urllib.parse.quote(name, safe='')
            or asset.get('digest') != 'sha256:' + sha or type(size) is not int
            or not (size == public['size'] if name == public['filename'] else 0 < size <= 16 * 1024 * 1024)):
            return None
        pair.append(asset)
    return pair


def released(public):
    """The newest public app release that carries the source pair; the descriptor's releaseTag is no address."""
    for page in range(1, 101):
        batch = api(f'/releases?per_page=30&page={page}')
        for release in batch:
            if published_pair(release, public):
                return release
        if len(batch) < 30:
            return None
    raise ValueError('Source release listing exceeds its bound')


def tagged_release(public, tag):
    """The public app release with this tag, which must carry the source pair itself."""
    require(RELEASE_TAG.fullmatch(tag), 'A published app release tag is required')
    release = api('/releases/tags/' + urllib.parse.quote(tag, safe=''))
    require(release.get('tag_name') == tag and published_pair(release, public),
            'The published release does not carry the corresponding source')
    return release


def copy_release(release, public, directory):
    for asset in published_pair(release, public):
        size = 0
        # Public release redirects never receive a repository credential.
        with urllib.request.urlopen(asset['browser_download_url'], timeout=120) as response, \
                (directory / asset['name']).open('xb') as sink:
            for block in iter(lambda: response.read(1024 * 1024), b''):
                size += len(block)
                if size > asset['size']:
                    raise ValueError('Source release asset exceeds its size pin')
                sink.write(block)
        if size != asset['size']:
            raise ValueError('Source release asset is truncated')
    return {'kind': 'release', 'tag': release['tag_name'], 'releaseID': release['id']}


def release_evidence(release, public):
    keys = ('id', 'tag_name', 'draft', 'prerelease', 'published_at')
    return {'release': dict({key: release[key] for key in keys},
        assets=[{key: asset[key] for key in ('name', 'size', 'digest', 'browser_download_url')}
                for asset in published_pair(release, public)])}


def require_original_producer(public, run, artifacts, jobs):
    producer = public['producer']
    artifact, job = require_source_producer(producer['runID'], run, artifacts, jobs)
    actual = {'repository': REPOSITORY, 'workflowPath': run['path'], 'runID': run['id'],
              'sourceSHA': run['head_sha'], 'jobID': job['id'], 'jobAttempt': job['run_attempt'],
              'artifactID': artifact['id'], 'artifactName': artifact['name'],
              'artifactDigest': artifact['digest'], 'artifactSize': artifact['size_in_bytes']}
    if actual != producer or job.get('conclusion') != 'success':
        raise ValueError('Source artifact is not the exact pinned successful original producer')
    return artifact


def extract_original(archive, directory, public):
    wanted = {public['filename'], public['manifestFilename']}
    metadata = {'assembly-progress.json', 'validation.json', 'distribution-validation.json', 'evidence.json',
                'reused-binary-evidence.json', 'binary-evidence-reuse.json', 'source-reuse.json'}
    with zipfile.ZipFile(archive) as bundle:
        names = set()
        for member in bundle.infolist():
            if (member.filename in names or member.filename not in wanted | metadata or member.is_dir()
                or stat.S_IFMT(member.external_attr >> 16) not in {0, stat.S_IFREG}
                or member.file_size > (public['size'] if member.filename == public['filename'] else 16 * 1024 * 1024)):
                raise ValueError('Original source artifact contains unexpected, duplicate or unsafe files')
            names.add(member.filename)
            if member.filename in wanted:
                with bundle.open(member) as source, (directory / member.filename).open('xb') as sink:
                    shutil.copyfileobj(source, sink, 1024 * 1024)
        if not wanted <= names:
            raise ValueError('Original source artifact lacks the complete source pair')


def copy_actions(public, directory):
    producer = public['producer']
    run_id = producer['runID']
    run = api(f'/actions/runs/{run_id}')
    artifacts = pages(f'/actions/runs/{run_id}/artifacts', 'artifacts')
    if not any(item.get('id') == producer['artifactID'] and item.get('expired') is False for item in artifacts):
        if canonical_sha(public) != QUALIFIED_HANDOFF['publicSourceAssetSHA256']:
            raise ValueError('Original source artifact expired or is unavailable before publication; run an explicit source qualification rebuild and review new pins')
        base, anchor = physical_directory(directory)
        with tempfile.TemporaryDirectory(prefix='qualified-bpy-source-') as temporary:
            stage = Path(temporary)
            acquire_source_pair(public, stage)
            commit_source_pair(stage, directory, public, base, anchor)
        return {'kind': 'actions', 'producer': producer}
    jobs = pages(f'/actions/runs/{run_id}/jobs?filter=all', 'jobs')
    artifact = require_original_producer(public, run, artifacts, jobs)
    with tempfile.TemporaryDirectory(prefix='bpy-source-download-') as temporary:
        archive = Path(temporary) / 'source.zip'
        download(artifact, archive)
        extract_original(archive, directory, public)
    return {'kind': 'actions', 'producer': producer}


def source_directory_identity(directory, root, expected=None):
    path, base = directory.absolute(), root.absolute()
    require(path.is_relative_to(base) and path != base and path.is_dir()
        and not path.is_symlink() and path.resolve().is_relative_to(base.resolve()), 'Source directory escaped its owned root')
    for parent in path.parents:
        if parent == base:
            break
        require(not parent.is_symlink(), 'Source directory has a linked ancestor')
    info = path.lstat()
    actual = (str(path.resolve()), info.st_dev, info.st_ino)
    require(expected is None or actual == expected, 'Source directory was replaced during acquisition')
    return actual


SOURCE_PAIR_CARRIER = {
    'runID': 46900605800, 'jobID': 143529180840, 'artifactID': 15615817642,
    'sourceSHA': '5fbcfe03584048214fcddbc0b4a1d210fe9eec16',
    'artifactName': 'managed-bpy-source-5fbcfe03584048214fcddbc0b4a1d210fe9eec16', 'bytes': 1941295629,
    'sha256': 'd338a0b7cd7599930f35c765161350bbf960f63f1e1917b8e9243e95e744e894',
}


def verify_source_pair_carrier(carrier, public, acquired_at):
    selected = SOURCE_PAIR_CARRIER
    require(type(carrier) is dict and set(carrier) == {'run', 'job', 'artifact'}
        and canonical_sha(public) == QUALIFIED_HANDOFF['publicSourceAssetSHA256'],
        'Corresponding-source carrier does not bind the qualified public pins')
    run, job, artifact = (carrier[name] for name in ('run', 'job', 'artifact'))
    require((run.get('id'), run.get('head_sha'), run.get('workflow_id'), run.get('run_attempt'))
        == (selected['runID'], selected['sourceSHA'], 374856589, 1)
        and run.get('path') == '.github/workflows/ci-batch.yml'
        and run.get('actor', {}).get('login') == 'iret77' and run.get('status') == 'completed'
        and run.get('repository', {}).get('full_name') == REPOSITORY
        and run.get('head_repository', {}).get('full_name') == REPOSITORY
        and run.get('event') == 'workflow_dispatch'
        and (job.get('id'), job.get('run_id'), job.get('head_sha'), job.get('run_attempt'))
        == (selected['jobID'], selected['runID'], selected['sourceSHA'], 1)
        and job.get('name') == 'bpy-qualification / source' and job.get('labels') == ['ubuntu-24.04']
        and job.get('status') == 'completed' and job.get('conclusion') == 'success',
        'Corresponding-source carrier producer differs')
    require((artifact.get('id'), artifact.get('name'), artifact.get('digest'), artifact.get('size_in_bytes'),
            artifact.get('expired'))
        == (selected['artifactID'], selected['artifactName'], 'sha256:' + selected['sha256'], selected['bytes'], False)
        and artifact.get('workflow_run', {}).get('id') == selected['runID']
        and artifact.get('workflow_run', {}).get('head_sha') == selected['sourceSHA'],
        'Corresponding-source carrier archive differs')
    require(instant(job['started_at']) <= instant(artifact['created_at']) <= instant(artifact['updated_at'])
        <= instant(job['completed_at']) <= instant(acquired_at) < instant(artifact['expires_at']),
        'Corresponding-source carrier acquisition chronology differs')


def source_pair_carrier_metadata(public):
    selected = SOURCE_PAIR_CARRIER
    carrier = {'run': retrying_api(f"actions/runs/{selected['runID']}"),
        'job': retrying_api(f"actions/jobs/{selected['jobID']}"),
        'artifact': retrying_api(f"actions/artifacts/{selected['artifactID']}")}
    verify_source_pair_carrier(carrier, public, datetime.datetime.now(datetime.timezone.utc).isoformat())
    return carrier


def require_carrier_archive(path, selected):
    require(digest(path) == selected['sha256'], 'Qualified source carrier bytes changed')
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
    require(entries and sum(item.file_size for item in entries) <= selected['bytes']
        and len({item.filename.casefold() for item in entries}) == len(entries),
        'Source carrier archive inventory or bounds differ')


def acquire_source_pair_carrier(public, stage):
    selected = SOURCE_PAIR_CARRIER
    carrier = source_pair_carrier_metadata(public)
    anchor = source_directory_identity(stage, stage.parent)
    transport = stage / 'qualified-bpy-source-carrier.zip'
    download(carrier['artifact'], transport)
    source_directory_identity(stage, stage.parent, anchor)
    require_carrier_archive(transport, selected)
    extract_original(transport, stage, public)
    verify_source_pair(stage, public)
    require(datetime.datetime.now(datetime.timezone.utc) < instant(carrier['artifact']['expires_at']),
        'Corresponding-source carrier expired during verification')
    return carrier


def acquire_source_pair(public, stage):
    producer = public['producer']
    anchor = source_directory_identity(stage, stage.parent)
    run = api(f"/actions/runs/{producer['runID']}")
    artifacts = pages(f"/actions/runs/{producer['runID']}/artifacts", 'artifacts')
    jobs = pages(f"/actions/runs/{producer['runID']}/jobs?filter=all", 'jobs')
    if not any(item.get('id') == producer['artifactID'] and item.get('expired') is False for item in artifacts):
        job, = [item for item in jobs if item.get('id') == producer['jobID']]
        origin = {'run': run, 'job': job, 'sourceCarrier': acquire_source_pair_carrier(public, stage)}
        verify_source_origin(origin, public, datetime.datetime.now(datetime.timezone.utc).isoformat())
        return origin
    artifact = require_original_producer(public, run, artifacts, jobs)
    source_directory_identity(stage, stage.parent, anchor)
    download(artifact, stage / 'original-bpy-zip')
    source_directory_identity(stage, stage.parent, anchor)
    extract_original(stage / 'original-bpy-zip', stage, public)
    verify_source_pair(stage, public)
    return {'run': run, 'job': next(job for job in jobs if job['id'] == producer['jobID']), 'artifact': artifact}


def commit_source_pair(stage, directory, public, root, anchor):
    source_directory_identity(directory, root, anchor)
    descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(descriptor)
        require((info.st_dev, info.st_ino) == anchor[1:], 'Source directory descriptor changed')
        for name in (public['filename'], public['manifestFilename']):
            flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
            target = os.open(name, flags, 0o644, dir_fd=descriptor)
            with os.fdopen(target, 'wb') as sink, (stage / name).open('rb') as stream:
                shutil.copyfileobj(stream, sink, 1024 * 1024)
                sink.flush(); os.fsync(sink.fileno())
        os.fsync(descriptor)
    finally:
        os.close(descriptor)
    source_directory_identity(directory, root, anchor)
    verify_source_pair(directory, public)


def verify_source_origin(evidence, public, acquired_at):
    if 'release' in evidence:
        release = evidence['release']
        require(set(evidence) == {'release'} and published_pair(release, public)
            and instant(release['published_at']) <= instant(acquired_at), 'Published source release evidence differs')
        return {'kind': 'release', 'tag': release['tag_name'], 'releaseID': release['id']}
    producer = public['producer']
    origin = {'kind': 'actions', 'producer': producer}
    origin_run, job, artifact = (evidence.get(name, {}) for name in ('run', 'job', 'artifact'))
    require(origin_run.get('id') == producer['runID'] and origin_run.get('head_sha') == producer['sourceSHA']
        and origin_run.get('repository', {}).get('full_name') == REPOSITORY
        and origin_run.get('head_repository', {}).get('full_name') == REPOSITORY
        and origin_run.get('run_attempt') == producer['jobAttempt'] == 1
        and origin_run.get('status') == 'completed' and origin_run.get('event') == 'workflow_dispatch'
        and origin_run.get('path') == producer['workflowPath']
        and job.get('name') == ('source' if producer['workflowPath'].endswith('/bpy-source-closure.yml') else 'bpy-qualification / source')
        and job.get('id') == producer['jobID']
        and job.get('run_id') == producer['runID'] and job.get('head_sha') == producer['sourceSHA']
        and job.get('run_attempt') == 1 and job.get('status') == 'completed' and job.get('conclusion') == 'success'
        and 'ubuntu-24.04' in job.get('labels', []), 'Original source producer differs')
    if 'sourceCarrier' in evidence:
        require(set(evidence) == {'run', 'job', 'sourceCarrier'}, 'Ambiguous corresponding-source acquisition')
        verify_source_pair_carrier(evidence['sourceCarrier'], public, acquired_at)
        return origin
    require(artifact.get('id') == producer['artifactID']
        and artifact.get('name') == producer['artifactName'] and artifact.get('digest') == producer['artifactDigest']
        and artifact.get('size_in_bytes') == producer['artifactSize'] and artifact.get('expired') is False
        and artifact.get('workflow_run', {}).get('id') == producer['runID']
        and artifact.get('workflow_run', {}).get('head_sha') == producer['sourceSHA'], 'Original source archive differs')
    require(instant(job['started_at']) <= instant(artifact['created_at']) <= instant(artifact['updated_at'])
        <= instant(job['completed_at']) <= instant(acquired_at) < instant(artifact['expires_at']),
        'Original source acquisition chronology differs')
    return origin


def verify_source_pair(directory, public):
    archive, manifest = (directory / public[name] for name in ('filename', 'manifestFilename'))
    require(directory.is_dir() and not directory.is_symlink()
        and archive.is_file() and not archive.is_symlink() and manifest.is_file() and not manifest.is_symlink()
        and archive.stat().st_size == public['size'] and digest(archive) == public['sha256']
        and digest(manifest) == public['manifestSHA256'], 'Materialized qualified source pair changed')


def consume(directory, source_sha, receipt_path=None, published_tag=None):
    if not COMMIT.fullmatch(source_sha):
        raise ValueError('An exact consumer source commit is required')
    public = public_asset(json.loads(LOCK_PATH.read_text()))
    handoff = None
    if receipt_path is not None:
        if receipt_path.is_symlink() or not receipt_path.is_file():
            raise ValueError('Source handoff receipt is missing or linked')
        handoff_raw = receipt_path.read_bytes()
        handoff = qualified_handoff(json.loads(handoff_raw), public, source_sha)
    if handoff is not None:
        base, anchor = physical_directory(directory, create=True)
        output_receipt = directory / RECEIPT
        if output_receipt.is_symlink() or (output_receipt.exists()
                and output_receipt.absolute() != receipt_path.absolute()):
            raise ValueError('Source handoff output receipt is occupied or linked')
    else:
        directory.mkdir(parents=True, exist_ok=True)
    if any((directory / public[key]).exists() for key in ('filename', 'manifestFilename')):
        raise ValueError('Source output already exists; refusing to replace or trust partial bytes')
    release = released(public) if published_tag is None else tagged_release(public, published_tag)
    if handoff is None:
        origin = copy_release(release, public, directory) if release else copy_actions(public, directory)
    else:
        with tempfile.TemporaryDirectory(prefix='qualified-bpy-handoff-') as temporary:
            stage = Path(temporary)
            if release:
                origin = copy_release(release, public, stage)
                origin_evidence = release_evidence(release, public)
            else:
                origin = {'kind': 'actions', 'producer': public['producer']}
                origin_evidence = acquire_source_pair(public, stage)
            commit_source_pair(stage, directory, public, base, anchor)
        source_directory_identity(directory, base, anchor)
    archive, manifest = require_pair(directory, public)
    if handoff is not None and receipt_path.read_bytes() != handoff_raw:
        raise ValueError('Source handoff receipt changed during acquisition')
    validation = handoff['validation'] if handoff is not None else validate(archive, manifest)
    receipt = {'schema': SCHEMA, 'sourceSHA': source_sha, 'publicSourceAsset': public,
               'origin': origin, 'validation': validation}
    encoded = (json.dumps(receipt, indent=2, sort_keys=True) + '\n').encode()
    if handoff is None:
        (directory / RECEIPT).write_bytes(encoded)
    else:
        source_directory_identity(directory, base, anchor)
        replacement = directory / 'bpy-source-handoff-current.json'
        persist_raw(replacement, encoded)
        if output_receipt.is_symlink():
            raise ValueError('Source handoff output receipt became linked')
        replacement.replace(output_receipt)
        descriptor = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try: os.fsync(descriptor)
        finally: os.close(descriptor)
    if handoff is not None:
        persist(directory / 'bpy-source-consumer-reused.json', {
            'schema': 'qualified-bpy-source-handoff-reuse/v1', 'state': 'REUSED',
            'consumerSourceSHA': source_sha, 'qualification': QUALIFIED_HANDOFF,
            'inputReceiptSHA256': hashlib.sha256(handoff_raw).hexdigest(),
            'receiptSHA256': digest(directory / RECEIPT), 'publicSourceAsset': public,
            'validation': validation, 'freshOrigin': origin, 'semanticSourceValidationPerformed': False,
            'originEvidence': origin_evidence, 'directoryAnchor': anchor,
            'runID': os.environ.get('GITHUB_RUN_ID'), 'attempt': os.environ.get('GITHUB_RUN_ATTEMPT'),
            'job': os.environ.get('GITHUB_JOB'), 'sourceDirectory': str(directory.resolve()),
            'acquiredAt': datetime.datetime.now(datetime.timezone.utc).isoformat()})
    return receipt


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output-directory', required=True, type=Path)
    parser.add_argument('--source-sha', required=True)
    parser.add_argument('--receipt', type=Path)
    parser.add_argument('--verify-reuse', action='store_true')
    parser.add_argument('--reuse-evidence', type=Path)
    parser.add_argument('--published-tag')
    args = parser.parse_args()
    if args.verify_reuse:
        verify_reuse(args.output_directory, args.source_sha, args.reuse_evidence)
    else:
        consume(args.output_directory, args.source_sha, args.receipt, args.published_tag)


if __name__ == '__main__':
    try:
        main()
    except (AttributeError, KeyError, TypeError, ValueError, OSError, zipfile.BadZipFile) as error:
        raise SystemExit(f'Cannot consume qualified bpy source: {error}')
