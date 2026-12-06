"""Checks for the CI workflow and its helper scripts.

Run from the repository root: python3 -m unittest discover -s .github/tests -v
"""
import os
import re
import stat
import subprocess
import tempfile
import textwrap
import unittest
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parents[2]
WORKFLOW = ROOT / ".github" / "workflows" / "ci.yml"
SCRIPTS = ROOT / ".github" / "scripts"
PARALLEL_JOBS = {"backend", "app", "image", "apk"}


def load():
    doc = yaml.safe_load(WORKFLOW.read_text())
    # PyYAML parses the bare key "on" as boolean True.
    doc["on"] = doc.get("on", doc.get(True))
    return doc


def run_text(job):
    return "\n".join(s.get("run", "") for s in job["steps"])


def uses(job):
    return [s["uses"] for s in job["steps"] if "uses" in s]


class Triggers(unittest.TestCase):
    def test_pr_and_push_to_dev_and_main(self):
        on = load()["on"]
        self.assertEqual(set(on["pull_request"]["branches"]), {"dev", "main"})
        self.assertEqual(set(on["push"]["branches"]), {"dev", "main"})

    def test_no_secrets_and_no_pull_request_target(self):
        text = WORKFLOW.read_text()
        self.assertNotIn("pull_request_target", text)
        self.assertNotIn("secrets.", text)
        self.assertNotIn("keystore", text.lower())

    def test_read_only_token(self):
        self.assertEqual(load()["permissions"], {"contents": "read"})


class Parallelism(unittest.TestCase):
    def test_four_independent_jobs(self):
        jobs = load()["jobs"]
        self.assertEqual(set(jobs), PARALLEL_JOBS)
        for name, job in jobs.items():
            self.assertNotIn("needs", job, name)


class Backend(unittest.TestCase):
    def test_gates(self):
        text = run_text(load()["jobs"]["backend"])
        for needle in ("go test -race ./...", "go vet ./...", "staticcheck", "check-gofmt.sh"):
            self.assertIn(needle, text)

    def test_go_module_cache(self):
        steps = [s for s in load()["jobs"]["backend"]["steps"] if "setup-go" in s.get("uses", "")]
        self.assertEqual(len(steps), 1)
        self.assertNotEqual(steps[0].get("with", {}).get("cache"), False)

    def test_staticcheck_version_pinned(self):
        text = run_text(load()["jobs"]["backend"])
        self.assertRegex(text, r"staticcheck@v\d+\.\d+\.\d+")

    def test_go_test_passes_with_no_test_files(self):
        with tempfile.TemporaryDirectory() as d:
            Path(d, "go.mod").write_text("module example.com/empty\n\ngo 1.22\n")
            Path(d, "main.go").write_text("package main\n\nfunc main() {}\n")
            r = subprocess.run(["go", "test", "-race", "./..."], cwd=d, capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


class App(unittest.TestCase):
    def test_gates(self):
        text = run_text(load()["jobs"]["app"])
        for needle in ("flutter analyze", "dart format --set-exit-if-changed", "flutter test"):
            self.assertIn(needle, text)

    def test_pub_cache(self):
        steps = [s for s in load()["jobs"]["app"]["steps"] if "flutter-action" in s.get("uses", "")]
        self.assertTrue(steps[0]["with"].get("cache"))


class Toolchain(unittest.TestCase):
    def test_flutter_version_pinned_in_flutter_jobs(self):
        for name in ("app", "apk"):
            steps = [s for s in load()["jobs"][name]["steps"] if "flutter-action" in s.get("uses", "")]
            self.assertRegex(str(steps[0]["with"].get("flutter-version")), r"^\d+\.\d+\.\d+$", name)

    def test_java_pinned(self):
        steps = [s for s in load()["jobs"]["apk"]["steps"] if "setup-java" in s.get("uses", "")]
        self.assertRegex(str(steps[0]["with"]["java-version"]), r"^\d+$")


class Image(unittest.TestCase):
    def test_docker_build_and_150mb_gate(self):
        text = run_text(load()["jobs"]["image"])
        self.assertIn("docker build", text)
        self.assertRegex(text, r"check-image-size\.sh\s+\S+\s+150\b")

    def test_frees_disk_space(self):
        self.assertIn("free-disk-space.sh", run_text(load()["jobs"]["image"]))


class Apk(unittest.TestCase):
    def test_build_split_per_abi_and_upload(self):
        job = load()["jobs"]["apk"]
        self.assertIn("flutter build apk", run_text(job))
        self.assertIn("--split-per-abi", run_text(job))
        up = [s for s in job["steps"] if "upload-artifact" in s.get("uses", "")]
        self.assertEqual(len(up), 1)
        self.assertIn("apk", up[0]["with"]["path"])

    def test_release_build_uses_debug_signing_opt_in_not_a_keystore(self):
        job = load()["jobs"]["apk"]
        step = [s for s in job["steps"] if "flutter build apk" in s.get("run", "")][0]
        self.assertIn("--release", step["run"])
        self.assertNotIn("--debug", step["run"])
        self.assertEqual(step["env"]["TEMPO_ALLOW_DEBUG_SIGNING"], "true")
        self.assertNotIn("secrets.", yaml.dump(job))

    def test_gradle_cache_and_disk_space(self):
        job = load()["jobs"]["apk"]
        text = yaml.dump(job)
        self.assertIn(".gradle", text)
        self.assertIn("free-disk-space.sh", run_text(job))


    def test_checks_the_built_release_apks_for_the_notification_icon(self):
        steps = load()["jobs"]["apk"]["steps"]
        names = [s.get("run", "") for s in steps]
        build = next(i for i, r in enumerate(names) if "flutter build apk" in r)
        check = next(i for i, r in enumerate(names) if "check-apk-resources.sh" in r)
        self.assertGreater(check, build)
        self.assertIn("drawable/ic_stat_tempo", names[check])
        self.assertIn("build/app/outputs/flutter-apk/*-release.apk", names[check])


class Pinning(unittest.TestCase):
    def test_every_action_pinned_by_sha_with_version_comment(self):
        pattern = re.compile(r"^\s*(?:-\s*)?uses:\s*(\S+)@(\S+)(.*)$")
        seen = 0
        for line in WORKFLOW.read_text().splitlines():
            m = pattern.match(line)
            if not m:
                continue
            seen += 1
            self.assertRegex(m.group(2), r"^[0-9a-f]{40}$", line)
            self.assertRegex(m.group(3), r"#\s*v\d+(\.\d+)*", line)
        self.assertGreater(seen, 0)


class Style(unittest.TestCase):
    def test_no_em_dash(self):
        for p in [WORKFLOW, *SCRIPTS.iterdir(), Path(__file__)]:
            self.assertNotIn(chr(0x2014), p.read_text(), p.name)


def fake_docker(size):
    d = tempfile.mkdtemp()
    p = Path(d, "docker")
    p.write_text(f"#!/bin/sh\necho {size}\n")
    p.chmod(p.stat().st_mode | stat.S_IEXEC)
    return d


class ImageSizeScript(unittest.TestCase):
    def run_gate(self, size, limit="150"):
        env = dict(os.environ, PATH=fake_docker(size) + os.pathsep + os.environ["PATH"])
        return subprocess.run(
            ["bash", str(SCRIPTS / "check-image-size.sh"), "tempo:ci", limit],
            capture_output=True, text=True, env=env,
        )

    def test_fails_on_old_1_12_gb_image(self):
        r = self.run_gate(1_120_000_000)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("150", r.stdout + r.stderr)

    def test_fails_just_above_limit(self):
        self.assertNotEqual(self.run_gate(150_000_001).returncode, 0)

    def test_passes_at_and_below_limit(self):
        self.assertEqual(self.run_gate(150_000_000).returncode, 0)
        self.assertEqual(self.run_gate(40_000_000).returncode, 0)

    def test_rejects_missing_or_bad_arguments(self):
        env = dict(os.environ)
        r = subprocess.run(["bash", str(SCRIPTS / "check-image-size.sh")], capture_output=True, text=True, env=env)
        self.assertNotEqual(r.returncode, 0)
        self.assertNotEqual(self.run_gate(40_000_000, "abc").returncode, 0)

    def test_fails_when_docker_reports_nothing(self):
        self.assertNotEqual(self.run_gate("").returncode, 0)


AAPT2_DUMP = """Package name=com.example.frontend id=7f
  type drawable id=08 entryCount=2
    resource 0x7f0800df drawable/ic_launcher_foreground
      () (file) res/aB.xml type=XML
    resource 0x7f0800e9 drawable/launch_background
      () (file) res/cD.xml type=XML
"""


def fake_aapt2(dump):
    d = tempfile.mkdtemp()
    Path(d, "dump.txt").write_text(dump)
    p = Path(d, "aapt2")
    p.write_text(f"#!/bin/sh\ncat '{d}/dump.txt'\n")
    p.chmod(p.stat().st_mode | stat.S_IEXEC)
    return d


class ApkResourcesScript(unittest.TestCase):
    def run_gate(self, dump, *resources):
        env = dict(os.environ, PATH=fake_aapt2(dump) + os.pathsep + os.environ["PATH"])
        with tempfile.NamedTemporaryFile(suffix=".apk") as apk:
            return subprocess.run(
                ["bash", str(SCRIPTS / "check-apk-resources.sh"), apk.name, *resources],
                capture_output=True, text=True, env=env,
            )

    def test_fails_and_names_a_shrunk_resource(self):
        r = self.run_gate(AAPT2_DUMP, "drawable/ic_stat_tempo")
        self.assertEqual(r.returncode, 1)
        self.assertIn("drawable/ic_stat_tempo", r.stderr)

    def test_passes_when_the_resource_is_present(self):
        dump = AAPT2_DUMP + "    resource 0x7f0800e8 drawable/ic_stat_tempo\n"
        self.assertEqual(self.run_gate(dump, "drawable/ic_stat_tempo").returncode, 0)

    def test_does_not_match_a_longer_name(self):
        dump = AAPT2_DUMP + "    resource 0x7f0800e8 drawable/ic_stat_tempo_old\n"
        self.assertEqual(self.run_gate(dump, "drawable/ic_stat_tempo").returncode, 1)

    def test_checks_every_resource_given(self):
        dump = AAPT2_DUMP + "    resource 0x7f0800e8 drawable/ic_stat_tempo\n"
        r = self.run_gate(dump, "drawable/ic_stat_tempo", "drawable/other")
        self.assertEqual(r.returncode, 1)
        self.assertIn("drawable/other", r.stderr)

    def test_rejects_bad_arguments(self):
        r = subprocess.run(["bash", str(SCRIPTS / "check-apk-resources.sh")], capture_output=True, text=True)
        self.assertEqual(r.returncode, 2)
        r = subprocess.run(
            ["bash", str(SCRIPTS / "check-apk-resources.sh"), "/no/such.apk", "drawable/x"],
            capture_output=True, text=True,
        )
        self.assertEqual(r.returncode, 2)


class GofmtScript(unittest.TestCase):
    def run_gate(self, source):
        with tempfile.TemporaryDirectory() as d:
            Path(d, "a.go").write_text(source)
            return subprocess.run(["bash", str(SCRIPTS / "check-gofmt.sh"), d], capture_output=True, text=True)

    def test_passes_on_formatted_code(self):
        self.assertEqual(self.run_gate("package a\n").returncode, 0)

    def test_fails_and_names_unformatted_file(self):
        r = self.run_gate("package a\nfunc  f( ) {}\n")
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("a.go", r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
