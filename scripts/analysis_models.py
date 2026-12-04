"""Install the app's pinned on-device analysis models into a CI test home before a native case starts.

The Music Video reanalysis in the film review and performance cases runs the real stem, beat, chord and
speech providers. Each downloads its model on first use (HFModelStore.ensure), so in an empty test home the
case's bounded reanalysis wait also timed about 2 GB of downloads. This step places the same pinned,
checksum-verified files where the app's model store looks; the app's own size and checksum check accepts them.
"""
import hashlib
import json
import os
from pathlib import Path
import sys
import time
import urllib.request
import uuid

from pinned_download import download_file


# Mirrors the pins in the provider sources; test_analysis_models.py fails when either side changes alone.
# Exact sizes come from the hosts (Hugging Face file listing, HTTP Content-Length) for these exact revisions.
MODELS = (
    {'provider': 'Sources/NexGenVideo/Audio/DemucsStemSeparator.swift', 'subdir': 'demucs',
     'file': 'htdemucs_ft_vocals.onnx', 'repo': 'StemSplitio/htdemucs-ft-vocals-onnx',
     'revision': '2ef0d757d3e226d0da85fb8c71514f464fcabdd0',
     'sha256': '8c5d5e2da1f27050240bb80236673307ee3b40d4b064066d9350f4d64bfd544d', 'bytes': 316_446_953},
    {'provider': 'Sources/NexGenVideo/Audio/BeatThisDetector.swift', 'subdir': 'beatthis', 'file': 'beat_this.onnx',
     'url': 'https://raw.githubusercontent.com/mosynthkey/beat_this_cpp/07ab790a9ec2eda8093d52d249e3ec4f0510ee72/onnx/beat_this.onnx',
     'sha256': 'c5c1466e08abdb03fdeb50668a06f244b787d564c212490482231a9cfbe9ccbd', 'bytes': 83_077_778},
    {'provider': 'Sources/NexGenVideo/Audio/ChordRecognizer.swift', 'subdir': 'chord', 'file': 'btc_chord.onnx',
     'url': 'https://github.com/iret77/nexgenvideo/releases/download/chord-model-v1/btc_chord.onnx',
     'sha256': '4d1446b3db22f31c9f4cf309fe4572a4443fbfceea4ebf661598d9f2796a4b12', 'bytes': 50_716_775},
    {'provider': 'Sources/NexGenVideo/Audio/ChordRecognizer.swift', 'subdir': 'chord', 'file': 'btc_chord_meta.json',
     'url': 'https://github.com/iret77/nexgenvideo/releases/download/chord-model-v1/btc_chord_meta.json',
     'sha256': '7cfcd3c6fb86c16ebc47f055fe979862c43eed98aff1f6b005a1da4ec22cbd6b', 'bytes': 556},
    {'provider': 'Sources/NexGenVideo/Audio/WhisperModelStore.swift', 'subdir': 'whisper',
     'file': 'ggml-large-v3-turbo.bin', 'repo': 'ggerganov/whisper.cpp',
     'revision': '5359861c739e955e79d9a303bcbc70fb988958b1',
     'sha256': '1fc70f774d38eb169993ac391eea357ef47c88757ef72ee5943879b7e8e2bc69', 'bytes': 1_624_555_275},
)
SIZE_LIMIT = 2 * 1024 ** 3


def source_url(model):
    if 'url' in model:
        return model['url']
    return f"https://huggingface.co/{model['repo']}/resolve/{model['revision']}/{model['file']}?download=true"


def store_path(home, model):
    # HFModelStore.modelsDir: the user's Application Support/NexGenVideo/models/<subdir>.
    return Path(home) / 'Library/Application Support/NexGenVideo/models' / model['subdir'] / model['file']


def digest(path):
    value = hashlib.sha256()
    with path.open('rb') as stream:
        for block in iter(lambda: stream.read(4 * 1024 * 1024), b''):
            value.update(block)
    return value.hexdigest()


def open_source(url, offset, timeout):
    # Redirects keep the Range header, so an interrupted transfer resumes at the model host's CDN.
    headers = {'Accept-Encoding': 'identity', 'User-Agent': 'nexgenvideo-ci-analysis-models'}
    if offset:
        headers['Range'] = f'bytes={offset}-'
    return urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=timeout)


def install(home, model, opener=open_source):
    target = store_path(home, model)
    if target.is_file() and target.stat().st_size == model['bytes'] and digest(target) == model['sha256']:
        return {'file': model['file'], 'subdir': model['subdir'], 'bytes': model['bytes'], 'reused': True}
    target.parent.mkdir(parents=True, exist_ok=True)
    staging = target.parent / f".{model['file']}.download-{uuid.uuid4()}"
    url, started = source_url(model), time.monotonic()
    try:
        download_file(lambda offset, timeout: opener(url, offset, timeout), staging, model['bytes'],
                      'sha256:' + model['sha256'], SIZE_LIMIT)
        os.replace(staging, target)
    except ValueError as error:
        raise RuntimeError(f"Couldn't install {model['subdir']}/{model['file']}: {error}") from None
    finally:
        staging.unlink(missing_ok=True)
    return {'file': model['file'], 'subdir': model['subdir'], 'bytes': model['bytes'], 'reused': False,
            'seconds': round(time.monotonic() - started, 1)}


def provide(home, models=MODELS, opener=open_source):
    home = Path(home)
    if not home.is_absolute() or not home.is_dir():
        raise ValueError('The test home must be an existing absolute directory')
    return [install(home, model, opener) for model in models]


def main(argv):
    if len(argv) != 3 or argv[1] != 'provide':
        raise SystemExit('usage: analysis_models.py provide <test-home>')
    for receipt in provide(argv[2]):
        print(json.dumps(receipt, sort_keys=True), flush=True)


if __name__ == '__main__':
    main(sys.argv)
