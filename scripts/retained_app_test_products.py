"""Read retained GitHub artifacts with their exact producer identity."""
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request


def require(condition, message):
    if not condition:
        raise ValueError(message)


def on_mac_runner(job):
    """macrunner, or the GitHub-hosted macOS 27 image that stands in while macrunner is down."""
    return job.get("labels") in (["macrunner"], ["xcode-27"])


def checksum(path):
    result = hashlib.sha256()
    with Path(path).open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            result.update(block)
    return result.hexdigest()


def write(path, value):
    Path(path).write_text(json.dumps(value, indent=2) + "\n")


def command(args, timeout=40):
    return subprocess.check_output(args, stdin=subprocess.DEVNULL, timeout=timeout, text=True).strip()


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, request, response, code, message, headers, target):
        return None


def github_request(path):
    return urllib.request.Request("https://api.github.com/repos/iret77/nexgenvideo/" + path,
        headers={"Authorization": "Bearer " + os.environ["GH_TOKEN"], "Accept": "application/vnd.github+json",
                 "X-GitHub-Api-Version": "2022-11-28", "User-Agent": "nexgenvideo-retained-diagnostic"})


def api(path):
    for attempt in range(3):
        try:
            with urllib.request.build_opener(NoRedirect()).open(github_request(path), timeout=40) as response:
                require(response.status == 200, "GitHub metadata request did not succeed")
                data = response.read(16 * 1024 * 1024 + 1)
                require(len(data) <= 16 * 1024 * 1024, "GitHub metadata exceeds its bound")
                return json.loads(data)
        except urllib.error.HTTPError as error:
            if error.code not in {502, 503, 504} or attempt == 2:
                raise
            error.close()
            print(f"GitHub metadata GET retry {attempt + 1}/2 after HTTP {error.code}", file=sys.stderr)
            time.sleep(attempt + 1)


def archive_bytes(archive, name, limit=8 * 1024 * 1024):
    entries = [entry for entry in archive.infolist() if entry.filename == name]
    require(len(entries) == 1 and entries[0].file_size <= limit, "Missing, duplicate or oversized archive record")
    return archive.read(entries[0])


def verify_artifact(artifact, producer, job, artifact_id, digest, name):
    require(artifact.get("id") == artifact_id and artifact.get("name") == name
            and artifact.get("digest") == "sha256:" + digest and artifact.get("expired") is False
            and artifact.get("workflow_run", {}).get("id") == producer["id"]
            and artifact.get("workflow_run", {}).get("head_sha") == producer["head_sha"],
            "Retained artifact identity differs")
    instant = lambda value: datetime.fromisoformat(value.replace("Z", "+00:00"))
    require(instant(job["started_at"]) <= instant(artifact["created_at"])
            <= instant(artifact["updated_at"]) <= instant(job["completed_at"])
            and instant(artifact["expires_at"]) > datetime.now(timezone.utc), "Retained artifact attempt or expiry differs")


def download(artifact, destination):
    opener = urllib.request.build_opener(NoRedirect())
    try:
        response = opener.open(github_request(f"actions/artifacts/{artifact['id']}/zip"), timeout=40)
    except urllib.error.HTTPError as response:
        with response:
            require(response.code == 302, "GitHub artifact redirect did not succeed")
            location = response.headers.get("Location", "")
    else:
        response.close()
        raise ValueError("GitHub artifact response is not the required redirect")
    target = urllib.parse.urlsplit(location)
    require(target.scheme == "https" and target.hostname and not target.username and not target.password,
            "GitHub artifact redirect is not a secure download")
    try:
        with opener.open(urllib.request.Request(location), timeout=180) as response, destination.open("xb") as output:
            require(response.status == 200, "Artifact download did not succeed")
            received = 0
            for block in iter(lambda: response.read(1024 * 1024), b""):
                received += len(block)
                require(received <= artifact["size_in_bytes"], "Artifact download exceeds its bound")
                output.write(block)
    except (urllib.error.URLError, OSError):
        raise ValueError("Artifact download failed; signed URL is withheld") from None
    require(destination.stat().st_size == artifact["size_in_bytes"]
            and checksum(destination) == artifact["digest"].removeprefix("sha256:"), "Downloaded artifact bytes differ")
