"""Check the service protocol version and the macOS product release version."""

from __future__ import annotations

import plistlib
import re
import tomllib
from pathlib import Path

import pytest

import freefall

ROOT = Path(__file__).resolve().parents[1]
VERSION = tomllib.loads((ROOT / "pyproject.toml").read_text(encoding="utf-8"))["project"]["version"]


def test_the_version_is_a_release_version():
    assert re.fullmatch(r"\d+\.\d+\.\d+", VERSION), VERSION


def test_the_package_reports_it():
    assert freefall.__version__ == VERSION


def test_the_mac_app_carries_it():
    plist = ROOT / "app" / "Resources" / "Monsee-Info.plist"
    if not plist.exists():
        pytest.skip("no Mac app in this tree")
    app_version = plistlib.loads(plist.read_bytes())["CFBundleShortVersionString"]
    assert re.fullmatch(r"\d+\.\d+\.\d+", app_version)


def test_the_mac_app_shows_it_in_settings():
    swift = ROOT / "app" / "Sources" / "FreefallCore" / "Protocol.swift"
    if not swift.exists():
        pytest.skip("no Mac app in this tree")
    text = swift.read_text(encoding="utf-8")
    assert re.findall(r'public static let version = "([^"]+)"', text) == [VERSION]
    # The hello's client name carries MAJOR.MINOR only.
    major_minor = ".".join(VERSION.split(".")[:2])
    assert re.findall(r'public static let clientName = "Freefall\.app/([^"]+)"', text) == [major_minor]


def test_the_release_workflow_refuses_a_tag_for_another_version():
    text = (ROOT / ".github" / "workflows" / "release.yml").read_text(encoding="utf-8")
    job = re.search(r"(?ms)^  version:\n(.*?)(?=^  [\w-]+:\n)", text)
    assert job, "no version job in release.yml"
    assert "Monsee-Info.plist" in job.group(1) and "CFBundleShortVersionString" in job.group(1)
    assert "GITHUB_REF_NAME" in job.group(1)
    for build in ("dmg",):
        m = re.search(rf"(?ms)^  {build}:\n(.*?)(?=^  [\w-]+:\n)", text)
        assert m and re.search(r"^    needs: \[?version\]?$", m.group(1), re.M), f"{build} must need version"
