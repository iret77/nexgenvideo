import hashlib
import os
from pathlib import Path
import tempfile
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch
import urllib.error

import retained_app_test_products as replay
from test_pinned_download import Response


SHA = "a" * 40
class RetainedProductsTests(unittest.TestCase):
    def test_metadata_get_recovers_from_temporary_service_failure(self):
        response = Mock(status=200)
        response.read.return_value = b'{"id": 42}'
        context = Mock()
        context.__enter__ = Mock(return_value=response)
        context.__exit__ = Mock(return_value=False)
        for code in (502, 503, 504):
            with self.subTest(code=code):
                unavailable = urllib.error.HTTPError("https://api.github.com/fixture", code, "Unavailable", {}, None)
                opener = Mock()
                opener.open.side_effect = [unavailable, context]
                with patch.dict(os.environ, GH_TOKEN="fixture"), \
                        patch.object(replay.urllib.request, "build_opener", return_value=opener), \
                        patch.object(replay.time, "sleep") as sleep:
                    self.assertEqual(replay.api("pulls/899"), {"id": 42})
                self.assertEqual(opener.open.call_count, 2)
                for call in opener.open.call_args_list:
                    self.assertEqual(call.args[0].get_method(), "GET")
                    self.assertEqual(call.args[0].full_url, "https://api.github.com/repos/iret77/nexgenvideo/pulls/899")
                    self.assertEqual(call.kwargs, {"timeout": 40})
                sleep.assert_called_once_with(1)

    def test_metadata_get_stops_after_bounded_service_retries(self):
        failures = [urllib.error.HTTPError("https://api.github.com/fixture", 503, "Unavailable", {}, None)
                    for _ in range(3)]
        opener = Mock()
        opener.open.side_effect = failures
        with patch.dict(os.environ, GH_TOKEN="fixture"), \
                patch.object(replay.urllib.request, "build_opener", return_value=opener), \
                patch.object(replay.time, "sleep") as sleep:
            with self.assertRaises(urllib.error.HTTPError) as raised:
                replay.api("pulls/899")
        self.assertIs(raised.exception, failures[-1])
        self.assertEqual(opener.open.call_count, 3)
        self.assertEqual([call.args[0] for call in sleep.call_args_list], [1, 2])

    def test_metadata_get_does_not_retry_redirects_or_permanent_errors(self):
        for code in (302, 401, 403, 404, 429, 500):
            with self.subTest(code=code):
                failure = urllib.error.HTTPError("https://api.github.com/fixture", code, "Rejected", {}, None)
                opener = Mock()
                opener.open.side_effect = failure
                with patch.dict(os.environ, GH_TOKEN="fixture"), \
                        patch.object(replay.urllib.request, "build_opener", return_value=opener), \
                        patch.object(replay.time, "sleep") as sleep:
                    with self.assertRaises(urllib.error.HTTPError) as raised:
                        replay.api("pulls/899")
                self.assertIs(raised.exception, failure)
                self.assertEqual(opener.open.call_count, 1)
                sleep.assert_not_called()

    def test_artifact_download_does_not_forward_credentials_or_accept_substitute_bytes(self):
        data = b"original archive bytes"
        artifact = {"id": 20, "size_in_bytes": len(data), "digest": "sha256:" + hashlib.sha256(data).hexdigest()}
        for returned, valid in ((data, True), (b"x" * len(data), False), (data + b"extra", False)):
            requests = []

            def open_request(request, timeout):
                requests.append(request)
                if len(requests) == 1:
                    raise urllib.error.HTTPError(request.full_url, 302, "Found",
                        {"Location": "https://artifact.example/bytes?signed=private"}, None)
                return Response(returned)

            with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, GH_TOKEN="private-token"), \
                    patch.object(replay.urllib.request, "build_opener", return_value=SimpleNamespace(open=open_request)):
                target = Path(directory) / "artifact.zip"
                if valid:
                    replay.download(artifact, target)
                    self.assertEqual(target.read_bytes(), data)
                else:
                    with self.assertRaises(ValueError):
                        replay.download(artifact, target)
            self.assertEqual(requests[0].get_header("Authorization"), "Bearer private-token")
            self.assertIsNone(requests[1].get_header("Authorization"))

    def test_a_broken_or_wrong_transfer_costs_time_and_resumes_with_a_fresh_redirect(self):
        data = b"original archive bytes"
        artifact = {"id": 20, "size_in_bytes": len(data), "digest": "sha256:" + hashlib.sha256(data).hexdigest()}
        rest = Response(data[5:], 206, {"Content-Range": f"bytes 5-{len(data) - 1}/{len(data)}", "Content-Length": str(len(data) - 5)})
        for name, blobs, ranges in (("reset", [Response(data[:5], failure=ConnectionResetError()), rest], [None, "bytes=5-"]),
                                    ("substituted", [Response(b"x" * len(data)), Response(data)], [None, None])):
            requests = []
            def open_request(request, timeout):
                requests.append(request)
                if len(requests) % 2:
                    raise urllib.error.HTTPError(request.full_url, 302, "Found",
                        {"Location": f"https://artifact.example/bytes?signed={len(requests)}"}, None)
                return blobs[len(requests) // 2 - 1]
            with self.subTest(name), tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, GH_TOKEN="private-token"), \
                    patch("time.sleep"), patch.object(replay.urllib.request, "build_opener", return_value=SimpleNamespace(open=open_request)):
                replay.download(artifact, Path(directory) / "artifact.zip")
                self.assertEqual((Path(directory) / "artifact.zip").read_bytes(), data)
            self.assertEqual([request.full_url[-1] for request in requests[1::2]], ["1", "3"])
            self.assertEqual([request.get_header("Range") for request in requests[1::2]], ranges)
            self.assertEqual({request.get_header("Authorization") for request in requests[1::2]}, {None})

    def test_artifact_redirects_fail_closed_without_leaking_signed_urls(self):
        artifact = {"id": 20, "size_in_bytes": 1, "digest": "sha256:" + "a" * 64}
        for target, second in (("http://artifact.example/private", None),
                               ("https://user:password@artifact.example/private", None),
                               ("https://artifact.example/private?signed=secret", urllib.error.URLError("signed=secret"))):
            redirect = urllib.error.HTTPError("https://api.github.com/fixture", 302, "Found", {"Location": target}, None)
            opener = SimpleNamespace(open=Mock(side_effect=[redirect, second]))
            with tempfile.TemporaryDirectory() as directory, patch.dict(os.environ, GH_TOKEN="private-token"), \
                    patch.object(replay.urllib.request, "build_opener", return_value=opener):
                with self.assertRaises(ValueError) as error:
                    replay.download(artifact, Path(directory) / "artifact.zip")
                self.assertNotIn("secret", str(error.exception))
                self.assertNotIn("password", str(error.exception))
        self.assertIsNone(replay.NoRedirect().redirect_request(None, None, 302, "Found", {}, "https://example.com"))

    def test_artifact_must_be_created_by_the_exact_successful_producer_attempt(self):
        run = {"id": 10, "head_sha": SHA}
        job = {"started_at": "2026-10-24T01:30:00Z", "completed_at": "2026-10-24T01:40:00Z"}
        artifact = {"id": 20, "name": "products", "digest": "sha256:" + "c" * 64, "expired": False,
                    "workflow_run": {"id": 10, "head_sha": SHA}, "created_at": "2026-10-24T01:35:00Z",
                    "updated_at": "2026-10-24T01:39:00Z", "expires_at": "2999-01-01T00:00:00Z"}
        replay.verify_artifact(artifact, run, job, 20, "c" * 64, "products")
        for key, value in (("id", 21), ("name", "other"), ("digest", "sha256:" + "d" * 64), ("expired", True),
                           ("created_at", "2026-10-24T01:20:00Z"), ("updated_at", "2026-10-24T01:41:00Z"),
                           ("expires_at", "2000-01-01T00:00:00Z"), ("workflow_run", {"id": 11, "head_sha": SHA})):
            with self.subTest(key=key), self.assertRaises(ValueError):
                replay.verify_artifact({**artifact, key: value}, run, job, 20, "c" * 64, "products")

if __name__ == "__main__":
    unittest.main()
