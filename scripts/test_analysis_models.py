import hashlib
import io
from pathlib import Path
import re
import tempfile
import unittest
from unittest.mock import patch

import analysis_models
import pinned_download


ROOT = Path(__file__).resolve().parents[1]


def fake(file, content, subdir='models-a'):
    return {'provider': 'test', 'subdir': subdir, 'file': file, 'url': 'https://example.invalid/' + file,
            'sha256': hashlib.sha256(content).hexdigest(), 'bytes': len(content)}


class Response(io.BytesIO):
    def __init__(self, data, status=200, headers=None, failure=None):
        super().__init__(data)
        self.status, self.headers, self.failure = status, headers or {}, failure

    def read(self, size=-1):
        if self.tell() == len(self.getvalue()) and self.failure is not None:
            raise self.failure
        return super().read(size)


class AnalysisModelPinTests(unittest.TestCase):
    def test_every_model_the_app_downloads_is_installed_with_the_app_pins(self):
        downloaders = {str(path.relative_to(ROOT)) for path in (ROOT / 'Sources').rglob('*.swift')
                       if 'HFModelStore.ensure(' in path.read_text()}
        self.assertEqual(downloaders, {model['provider'] for model in analysis_models.MODELS})
        for provider in downloaders:
            text = (ROOT / provider).read_text()
            models = [model for model in analysis_models.MODELS if model['provider'] == provider]
            with self.subTest(provider=provider):
                self.assertEqual(text.count('HFModelStore.ensure('), len(models))
                for model in models:
                    self.assertIn('"%s"' % model['sha256'], text)
                    self.assertIn('"%s"' % model['file'], text)
                    self.assertIn('subdir: "%s"' % model['subdir'], text)
                    for key in ('url', 'repo', 'revision'):
                        if key in model:
                            self.assertIn('"%s"' % model[key], text)

    def test_exact_sizes_match_the_documented_model_integrity_pins(self):
        rows = {match.group(1).rsplit('/', 1)[-1]: (int(match.group(2).replace(',', '')), match.group(3))
                for match in re.finditer(r'\| `([^`]+)` \| ([0-9,]+) \| `([0-9a-f]{64})` \|',
                                         (ROOT / 'docs/MODEL_INTEGRITY.md').read_text())}
        documented = [model for model in analysis_models.MODELS if model['subdir'] != 'chord']
        self.assertEqual(len(documented), 3)
        for model in documented:
            with self.subTest(model=model['file']):
                self.assertEqual(rows[model['file']], (model['bytes'], model['sha256']))

    def test_urls_sizes_and_store_layout_satisfy_the_app_model_store(self):
        store = (ROOT / 'Sources/NexGenVideo/Audio/HFModelStore.swift').read_text()
        self.assertIn('"https://huggingface.co/\\(repo)/resolve/\\(revision)/\\(file)?download=true"', store)
        self.assertIn('for: .applicationSupportDirectory, in: .userDomainMask', store)
        self.assertIn('"NexGenVideo/models/\\(subdir)"', store)
        self.assertIn('minBytes: Int = 1_000_000', store)
        chord = (ROOT / 'Sources/NexGenVideo/Audio/ChordRecognizer.swift').read_text()
        self.assertEqual(chord.count('minBytes:'), 1)
        self.assertRegex(chord, r'file: "btc_chord_meta.json",\s+subdir: "chord",\s+minBytes: 1,')
        whisper = (ROOT / 'Sources/NexGenVideo/Audio/WhisperModelStore.swift').read_text()
        self.assertIn('?? "large-v3-turbo"', whisper)
        self.assertIn('minBytes: spec.size', whisper)
        spec = re.search(r'"large-v3-turbo": ModelSpec\((.*?)\)', whisper, re.DOTALL).group(1)
        for model in analysis_models.MODELS:
            with self.subTest(model=model['file']):
                if model['subdir'] == 'whisper':
                    self.assertIn('filename: "%s"' % model['file'], spec)
                    self.assertIn('sha256: "%s"' % model['sha256'], spec)
                    self.assertEqual(int(re.search(r'size: ([0-9_]+)', spec).group(1).replace('_', '')), model['bytes'])
                else:
                    self.assertGreaterEqual(model['bytes'], 1 if model['file'] == 'btc_chord_meta.json' else 1_000_000)
                self.assertLessEqual(model['bytes'], analysis_models.SIZE_LIMIT)
        demucs = next(model for model in analysis_models.MODELS if model['subdir'] == 'demucs')
        self.assertEqual(analysis_models.source_url(demucs),
                         'https://huggingface.co/StemSplitio/htdemucs-ft-vocals-onnx/resolve/'
                         '2ef0d757d3e226d0da85fb8c71514f464fcabdd0/htdemucs_ft_vocals.onnx?download=true')


class AnalysisModelInstallTests(unittest.TestCase):
    def setUp(self):
        sleep = patch.object(pinned_download.time, 'sleep')
        sleep.start()
        self.addCleanup(sleep.stop)

    def test_install_places_verified_files_where_the_app_looks_and_reuses_them(self):
        content = {'a.onnx': b'model-a', 'b.json': b'meta-b'}
        models = (fake('a.onnx', content['a.onnx']), fake('b.json', content['b.json'], subdir='models-b'))
        calls = []
        def opener(url, offset, timeout):
            calls.append((url, offset))
            return Response(content[url.rsplit('/', 1)[1]])
        with tempfile.TemporaryDirectory() as home:
            first = analysis_models.provide(home, models, opener)
            target = Path(home) / 'Library/Application Support/NexGenVideo/models/models-a/a.onnx'
            self.assertEqual(target.read_bytes(), b'model-a')
            self.assertEqual((target.parent.parent / 'models-b/b.json').read_bytes(), b'meta-b')
            self.assertEqual([item['reused'] for item in first], [False, False])
            second = analysis_models.provide(home, models, opener)
            self.assertEqual(calls, [('https://example.invalid/a.onnx', 0), ('https://example.invalid/b.json', 0)])
            self.assertEqual([item['reused'] for item in second], [True, True])

    def test_a_corrupt_cache_is_replaced_and_an_interrupted_transfer_resumes(self):
        data = b'model-bytes-that-resume'
        model = fake('a.onnx', data)
        offsets = []
        def opener(url, offset, timeout):
            offsets.append(offset)
            if offset == 0:
                return Response(data[:5], failure=ConnectionResetError())
            return Response(data[offset:], status=206, headers={
                'Content-Range': f'bytes {offset}-{len(data) - 1}/{len(data)}', 'Content-Length': str(len(data) - offset)})
        with tempfile.TemporaryDirectory() as home:
            target = analysis_models.store_path(home, model)
            target.parent.mkdir(parents=True)
            target.write_bytes(b'stale')
            analysis_models.provide(home, (model,), opener)
            self.assertEqual(target.read_bytes(), data)
            self.assertEqual(offsets, [0, 5])
            self.assertEqual(sorted(path.name for path in target.parent.iterdir()), ['a.onnx'])

    def test_a_download_that_does_not_match_its_pin_installs_nothing(self):
        model = fake('a.onnx', b'model-a')
        with tempfile.TemporaryDirectory() as home:
            with self.assertRaisesRegex(RuntimeError, "Couldn't install models-a/a.onnx"):
                analysis_models.provide(home, (model,), lambda url, offset, timeout: Response(b'model-b'))
            self.assertEqual(list(analysis_models.store_path(home, model).parent.iterdir()), [])
        with self.assertRaisesRegex(ValueError, 'absolute directory'):
            analysis_models.provide('relative-home', (model,))

    def test_a_resumed_request_asks_for_the_remaining_identity_bytes(self):
        with patch.object(analysis_models.urllib.request, 'urlopen') as urlopen:
            analysis_models.open_source('https://example.invalid/a.onnx', 5, 30)
            analysis_models.open_source('https://example.invalid/a.onnx', 0, 30)
        (first, first_options), (second, _) = [(call.args[0], call.kwargs) for call in urlopen.call_args_list]
        self.assertEqual((first.get_header('Range'), first.get_header('Accept-encoding')), ('bytes=5-', 'identity'))
        self.assertEqual(first_options, {'timeout': 30})
        self.assertIsNone(second.get_header('Range'))


class AnalysisModelWorkflowTests(unittest.TestCase):
    def test_cases_with_the_real_reanalysis_install_the_models_before_launch(self):
        def files(marker):
            return {str(path.relative_to(ROOT)) for path in (ROOT / 'Sources').rglob('*.swift') if marker in path.read_text()}
        # The only bounded real-provider reanalysis starts the musicvideo owner flow; the remeasurement owner
        # acceptance reruns analysis with its own controlled decoder registry.
        self.assertEqual(files('reconfirmRangeAfterReanalysis: true'), {'Sources/NexGenVideo/App/ProductionV2OwnerAcceptance.swift'})
        self.assertEqual(files('.runAnalysisOnNextNativeTurn()') | files('    runAnalysisOnNextNativeTurn()'),
                         {'Sources/NexGenVideo/App/MusicvideoHostFlowAcceptance.swift',
                          'Sources/NexGenVideo/App/AnalysisRemeasurementOwnerAcceptance.swift'})
        cases = set(re.findall(r'case "(\w+)": await captureProductionOwner\(kind: \.musicvideo\b',
                               (ROOT / 'Sources/NexGenVideo/App/WorkspaceUIAcceptance.swift').read_text()))
        self.assertEqual(cases, {'filmreview', 'performance'})
        workspace = (ROOT / '.github/workflows/workspace-ui-acceptance.yml').read_text()
        job = workspace.split('\n  acceptance:\n', 1)[1].split('\n  batch-review:\n', 1)[0]
        steps = re.split(r'(?m)^      - ', job)
        names = [re.match(r'name: (.*)', step).group(1) if step.startswith('name: ') else None for step in steps]
        install = names.index('Install the pinned on-device analysis models')
        self.assertEqual(names[install - 1], 'Prepare the job-local temporary test home')
        self.assertEqual(names[install + 1], 'Exercise one native case and interface scale')
        step = steps[install]
        listed = set(re.search(r"if: contains\(fromJSON\('(\[.*\])'\), matrix\.case\)", step).group(1)
                     .strip('[]').replace('"', '').split(','))
        self.assertEqual(listed, cases)
        self.assertIn('run: python3 scripts/analysis_models.py provide "$RUNNER_TEMP/nexgenvideo-test-home"', step)
        self.assertRegex(step, r'(?m)^        timeout-minutes: \d+$')
        self.assertIn('HOME: ${{ runner.temp }}/nexgenvideo-test-home', steps[install + 1])


if __name__ == '__main__':
    unittest.main()
