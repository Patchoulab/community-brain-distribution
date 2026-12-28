"""download-corpus.sh against a fake `gh` and `docker`: what it installs, keeps,
refuses and restarts.
"""
from __future__ import annotations

import hashlib
import io
import json
import os
import pathlib
import subprocess
import tarfile
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parent.parent / "download-corpus.sh"

FAKE_GH = """#!/usr/bin/env bash
echo "$1 $2" >> "$FAKE_GH/calls"
case "$1 $2" in
    "release view") cat "$FAKE_GH/latest" ;;
    "release download") cp "$FAKE_GH/releases/$3/"* . ;;
    *) exit 64 ;;
esac
"""

# Without $RUNNING, as when Docker is stopped.
FAKE_DOCKER = """#!/usr/bin/env bash
echo "$*" >> "$FAKE_GH/docker-calls"
[[ -n "${RUNNING:-}" ]] || exit 1
case "$1 $2" in
    "compose ps") printf '%s\\n' $RUNNING ;;
    "compose restart") exit "${RESTART_STATUS:-0}" ;;
    *) exit 64 ;;
esac
"""


class DownloadCorpus(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = pathlib.Path(temp.name)
        self.gh, self.home, tools = root / "gh", root / "home", root / "bin"
        for directory in (self.gh / "releases", self.home, tools):
            directory.mkdir(parents=True)
        for name, script in (("gh", FAKE_GH), ("docker", FAKE_DOCKER)):
            (tools / name).write_text(script)
            (tools / name).chmod(0o755)
        self.env = {
            "PATH": f"{tools}:{os.environ['PATH']}",
            "HOME": str(self.home),
            "FAKE_GH": str(self.gh),
        }

    def publish(self, version: str) -> str:
        """Make `version` the latest release; returns its tarball's SHA-256."""
        release = self.gh / "releases" / version
        release.mkdir()
        name = f"corpus-{version}.tar.gz"
        with tarfile.open(release / name, "w:gz") as tar:
            data = version.encode()
            info = tarfile.TarInfo("lancedb/data")
            info.size = len(data)
            tar.addfile(info, io.BytesIO(data))
        digest = hashlib.sha256((release / name).read_bytes()).hexdigest()
        (release / "sha256sum.txt").write_text(f"{digest}  {name}\n")
        (release / "corpus-manifest.json").write_text(json.dumps({"corpus_version": version}))
        (self.gh / "latest").write_text(version + "\n")
        return digest

    def run_script(self, **env: str) -> int:
        (self.gh / "calls").write_text("")
        (self.gh / "docker-calls").write_text("")
        result = subprocess.run(
            ["bash", str(SCRIPT)],
            cwd=self.home, env=self.env | env, capture_output=True, text=True, timeout=30,
        )
        self.log = result.stderr
        return result.returncode

    def installed(self, directory: str = "corpus") -> str | None:
        """The version in `directory`; its data and its manifest must agree."""
        path = self.home / directory
        if not path.exists():
            return None
        version = json.loads((path / "corpus-manifest.json").read_text())["corpus_version"]
        self.assertEqual((path / "lancedb/data").read_text(), version)
        return version

    def downloaded(self) -> bool:
        return "release download" in (self.gh / "calls").read_text()

    def restarts(self) -> list[str]:
        calls = (self.gh / "docker-calls").read_text().splitlines()
        return [call for call in calls if not call.startswith("compose ps ")]

    def assert_refused(self, message: str, **env: str):
        """The run fails with `message`, and neither installed corpus changes."""
        before = self.installed(), self.installed("corpus.previous")
        self.assertNotEqual(self.run_script(**env), 0)
        self.assertIn(message, self.log)
        self.assertEqual((self.installed(), self.installed("corpus.previous")), before)

    def install_two_versions(self):
        for version in ("v1", "v2"):
            self.publish(version)
            self.assertEqual(self.run_script(), 0, self.log)

    def test_first_install_takes_the_latest_release(self):
        self.publish("v1")
        self.assertEqual(self.run_script(), 0, self.log)
        self.assertEqual(self.installed(), "v1")
        self.assertIsNone(self.installed("corpus.previous"))

    def test_same_version_is_not_downloaded_again(self):
        self.publish("v1")
        self.run_script()
        self.assertEqual(self.run_script(), 0, self.log)
        self.assertFalse(self.downloaded())

    def test_update_keeps_exactly_one_previous_version(self):
        self.install_two_versions()
        self.assertEqual((self.installed(), self.installed("corpus.previous")), ("v2", "v1"))
        self.publish("v3")
        self.assertEqual(self.run_script(), 0, self.log)
        self.assertEqual((self.installed(), self.installed("corpus.previous")), ("v3", "v2"))

    def test_corpus_version_pins_a_release(self):
        self.publish("v1")
        self.publish("v2")
        self.assertEqual(self.run_script(CORPUS_VERSION="v1"), 0, self.log)
        self.assertEqual(self.installed(), "v1")

    def test_new_corpus_restarts_only_the_running_retrieval_server(self):
        self.install_two_versions()
        self.publish("v3")
        self.assertEqual(self.run_script(RUNNING="open-webui retrieval-server"), 0, self.log)
        self.assertEqual(self.restarts(), ["compose restart retrieval-server"])

    def test_nothing_restarts_without_a_new_corpus(self):
        self.install_two_versions()
        self.assertEqual(self.run_script(RUNNING="open-webui retrieval-server"), 0, self.log)
        self.assertEqual(self.restarts(), [])

    def test_nothing_restarts_if_the_server_is_not_running(self):
        for version, running in (("v1", ""), ("v2", ""), ("v3", "open-webui")):
            self.publish(version)
            self.assertEqual(self.run_script(RUNNING=running), 0, self.log)
            self.assertEqual(self.installed(), version)
            self.assertEqual(self.restarts(), [])

    def test_failed_restart_keeps_the_corpus_and_prints_the_command(self):
        self.install_two_versions()
        self.publish("v3")
        status = self.run_script(RUNNING="retrieval-server", RESTART_STATUS="1")
        self.assertEqual((status, self.installed()), (0, "v3"))
        self.assertIn("  docker compose restart retrieval-server", self.log)

    def test_corrupt_tarball_changes_nothing(self):
        self.install_two_versions()
        self.publish("v3")
        with (self.gh / "releases/v3/corpus-v3.tar.gz").open("ab") as tarball:
            tarball.write(b"x")
        self.assert_refused("does not match the release's sha256sum.txt")

    def test_unlisted_tarball_changes_nothing(self):
        self.install_two_versions()
        self.publish("v3")
        (self.gh / "releases/v3/sha256sum.txt").write_text("")
        self.assert_refused("listed: <missing>")

    def test_wrong_pinned_hash_changes_nothing(self):
        self.install_two_versions()
        self.assert_refused("mismatch with the pinned", EXPECTED_SHA256="0" * 64)

    def test_pinned_hash_is_checked_even_when_up_to_date(self):
        digest = self.publish("v1")
        self.run_script()
        self.assertEqual(self.run_script(EXPECTED_SHA256=digest), 0, self.log)
        self.assertTrue(self.downloaded())

    def test_missing_release_changes_nothing(self):
        self.install_two_versions()
        self.assert_refused("fetching corpus v9", CORPUS_VERSION="v9")


if __name__ == "__main__":
    unittest.main()
