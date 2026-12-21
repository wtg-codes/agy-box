#!/usr/bin/env python3
"""Sync Antigravity toolchain pins from wtg-codes/agy-easy-install versions.json."""

from __future__ import annotations

import argparse
import json
import re
import sys
import urllib.error
import urllib.request
from pathlib import Path
from typing import Any

DEFAULT_SOURCE = (
    "https://raw.githubusercontent.com/wtg-codes/agy-easy-install/main/versions.json"
)
DEFAULT_SCRIPT = "scripts/install-agent-toolchain.sh"

HUB_URL_RE = re.compile(
    r"^https://storage\.googleapis\.com/antigravity-public/antigravity-hub/"
    r"([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)/(linux-x64|linux-arm)/Antigravity\.tar\.gz$"
)
CLI_URL_RE = re.compile(
    r"^https://storage\.googleapis\.com/antigravity-public/antigravity-cli/"
    r"([0-9]+\.[0-9]+\.[0-9]+)-([0-9]+)/(linux-x64/cli_linux_x64|linux-arm/cli_linux_arm64)\.tar\.gz$"
)
SEMVER_RE = re.compile(r"^[0-9]+\.[0-9]+\.[0-9]+$")
SHA256_RE = re.compile(r"^[0-9a-f]{64}$")
SHA512_RE = re.compile(r"^[0-9a-f]{128}$")


def _semver_key(version: str) -> tuple[int, ...]:
    if not SEMVER_RE.match(version):
        raise ValueError(f"Invalid semver string: {version!r}")
    return tuple(int(part) for part in version.split("."))


def _format_fingerprint(
    hub_version: str,
    hub_exec_id: str,
    cli_version: str,
    cli_exec_id: str,
    sdk_version: str,
) -> str:
    return (
        f"hub={hub_version}-{hub_exec_id},"
        f"cli={cli_version}-{cli_exec_id},"
        f"sdk={sdk_version}"
    )


def _load_versions(source: str) -> dict[str, Any]:
    if source.startswith(("http://", "https://")):
        if not source.startswith("https://"):
            raise ValueError(f"Refusing non-HTTPS source URL: {source}")
        req = urllib.request.Request(
            source, headers={"User-Agent": "agy-box-toolchain-sync/1.0"}
        )
        try:
            with urllib.request.urlopen(req, timeout=30) as resp:
                raw = resp.read().decode("utf-8")
        except urllib.error.URLError as exc:
            raise RuntimeError(f"Failed to fetch {source}: {exc}") from exc
    else:
        raw = Path(source).read_text(encoding="utf-8")
    data = json.loads(raw)
    if not isinstance(data, dict):
        raise ValueError("Expected top-level JSON object in versions.json")
    return data


def _extract_upstream(data: dict[str, Any]) -> dict[str, str]:
    hub_map = data.get("antigravity")
    if not isinstance(hub_map, dict) or not hub_map:
        raise ValueError("Missing or empty 'antigravity' map in versions.json")
    hub_versions = [v for v in hub_map if isinstance(v, str) and SEMVER_RE.match(v)]
    if not hub_versions:
        raise ValueError("No valid semver versions found under 'antigravity'")
    hub_latest_key = max(hub_versions, key=_semver_key)
    hub_entry = hub_map[hub_latest_key]
    if not isinstance(hub_entry, dict):
        raise ValueError(f"Invalid entry for antigravity {hub_latest_key}")

    hub_x64 = hub_entry.get("LINUX_X64")
    hub_arm64 = hub_entry.get("LINUX_ARM64")
    if not isinstance(hub_x64, dict) or not isinstance(hub_arm64, dict):
        raise ValueError("Missing LINUX_X64 or LINUX_ARM64 under antigravity entry")

    hx_match = HUB_URL_RE.match(str(hub_x64.get("url", "")))
    ha_match = HUB_URL_RE.match(str(hub_arm64.get("url", "")))
    if not hx_match or hx_match.group(3) != "linux-x64":
        raise ValueError(f"Invalid antigravity LINUX_X64 URL: {hub_x64.get('url')!r}")
    if not ha_match or ha_match.group(3) != "linux-arm":
        raise ValueError(
            f"Invalid antigravity LINUX_ARM64 URL: {hub_arm64.get('url')!r}"
        )
    if (hx_match.group(1), hx_match.group(2)) != (ha_match.group(1), ha_match.group(2)):
        raise ValueError("Mismatched Hub version/exec_id across linux-x64 and linux-arm")

    hub_sha_x64 = str(hub_x64.get("sha256", "")).lower()
    hub_sha_arm64 = str(hub_arm64.get("sha256", "")).lower()
    if not SHA256_RE.match(hub_sha_x64):
        raise ValueError(f"Invalid Hub LINUX_X64 sha256: {hub_sha_x64!r}")
    if not SHA256_RE.match(hub_sha_arm64):
        raise ValueError(f"Invalid Hub LINUX_ARM64 sha256: {hub_sha_arm64!r}")

    cli_map = data.get("cli")
    if not isinstance(cli_map, dict) or not cli_map:
        raise ValueError("Missing or empty 'cli' map in versions.json")
    cli_versions = [v for v in cli_map if isinstance(v, str) and SEMVER_RE.match(v)]
    if not cli_versions:
        raise ValueError("No valid semver versions found under 'cli'")
    cli_latest_key = max(cli_versions, key=_semver_key)
    cli_entry = cli_map[cli_latest_key]
    if not isinstance(cli_entry, dict):
        raise ValueError(f"Invalid entry for cli {cli_latest_key}")

    cli_x64 = cli_entry.get("linux_amd64")
    cli_arm64 = cli_entry.get("linux_arm64")
    if not isinstance(cli_x64, dict) or not isinstance(cli_arm64, dict):
        raise ValueError("Missing linux_amd64 or linux_arm64 under cli entry")

    cx_match = CLI_URL_RE.match(str(cli_x64.get("url", "")))
    ca_match = CLI_URL_RE.match(str(cli_arm64.get("url", "")))
    if not cx_match or cx_match.group(3) != "linux-x64/cli_linux_x64":
        raise ValueError(f"Invalid cli linux_amd64 URL: {cli_x64.get('url')!r}")
    if not ca_match or ca_match.group(3) != "linux-arm/cli_linux_arm64":
        raise ValueError(f"Invalid cli linux_arm64 URL: {cli_arm64.get('url')!r}")
    if (cx_match.group(1), cx_match.group(2)) != (ca_match.group(1), ca_match.group(2)):
        raise ValueError("Mismatched CLI version/exec_id across linux_amd64 and linux_arm64")

    cli_sha_x64 = str(cli_x64.get("sha512", "")).lower()
    cli_sha_arm64 = str(cli_arm64.get("sha512", "")).lower()
    if not SHA512_RE.match(cli_sha_x64):
        raise ValueError(f"Invalid CLI linux_amd64 sha512: {cli_sha_x64!r}")
    if not SHA512_RE.match(cli_sha_arm64):
        raise ValueError(f"Invalid CLI linux_arm64 sha512: {cli_sha_arm64!r}")

    sdk_section = data.get("sdk")
    if not isinstance(sdk_section, dict):
        raise ValueError("Missing 'sdk' section in versions.json")
    sdk_version = str(sdk_section.get("latest", ""))
    if not SEMVER_RE.match(sdk_version):
        raise ValueError(f"Invalid sdk.latest version: {sdk_version!r}")

    return {
        "hub_version": hx_match.group(1),
        "hub_exec_id": hx_match.group(2),
        "hub_sha256_x64": hub_sha_x64,
        "hub_sha256_arm64": hub_sha_arm64,
        "cli_version": cx_match.group(1),
        "cli_exec_id": cx_match.group(2),
        "cli_sha512_x64": cli_sha_x64,
        "cli_sha512_arm64": cli_sha_arm64,
        "sdk_version": sdk_version,
    }


def _match_one(pattern: str, text: str, label: str, flags: int = 0) -> str:
    matches = re.findall(pattern, text, flags=flags)
    if len(matches) != 1:
        raise ValueError(f"Expected exactly 1 match for {label}, found {len(matches)}")
    return str(matches[0])


def _parse_current(script_text: str) -> dict[str, str]:
    hub_version = _match_one(
        r'^IDE_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"$',
        script_text,
        "IDE_VERSION",
        re.MULTILINE,
    )
    hub_exec_id = _match_one(
        r'^IDE_EXEC_ID="([0-9]+)"$', script_text, "IDE_EXEC_ID", re.MULTILINE
    )
    cli_version = _match_one(
        r'^CLI_VERSION="([0-9]+\.[0-9]+\.[0-9]+)"$',
        script_text,
        "CLI_VERSION",
        re.MULTILINE,
    )
    cli_exec_id = _match_one(
        r'^CLI_EXEC_ID="([0-9]+)"$', script_text, "CLI_EXEC_ID", re.MULTILINE
    )
    sdk_matches = re.findall(r"google-antigravity==([0-9]+\.[0-9]+\.[0-9]+)", script_text)
    if not sdk_matches:
        raise ValueError("No google-antigravity==<version> pins found in script")
    if len(set(sdk_matches)) != 1:
        raise ValueError(f"Inconsistent google-antigravity pins found: {sdk_matches}")
    sdk_version = sdk_matches[0]
    return {
        "hub_version": hub_version,
        "hub_exec_id": hub_exec_id,
        "cli_version": cli_version,
        "cli_exec_id": cli_exec_id,
        "sdk_version": sdk_version,
    }


def _replace_exact(
    text: str, pattern: str, replacement: str, expected_count: int, label: str, flags: int = 0
) -> str:
    updated, count = re.subn(pattern, replacement, text, flags=flags)
    if count != expected_count:
        raise ValueError(
            f"Expected {expected_count} replacement(s) for {label}, got {count}"
        )
    return updated


def _update_script(script_text: str, upstream: dict[str, str]) -> str:
    updated = script_text

    # x86_64 block
    x86_pattern = (
        r"(    x86_64\)\n"
        r"        CLI_ARCH=\"linux-x64\"\n"
        r"        CLI_TARBALL=\"cli_linux_x64\.tar\.gz\"\n"
        r"        CLI_SHA512=\")[0-9a-f]{128}(\"\n"
        r"        HUB_ARCH=\"linux-x64\"\n"
        r"        HUB_SHA256=\")[0-9a-f]{64}(\")"
    )
    updated = _replace_exact(
        updated,
        x86_pattern,
        rf"\g<1>{upstream['cli_sha512_x64']}\g<2>{upstream['hub_sha256_x64']}\g<3>",
        1,
        "x86_64 checksum block",
    )

    # aarch64|arm64 block
    arm_pattern = (
        r"(    aarch64\|arm64\)\n"
        r"        CLI_ARCH=\"linux-arm\"\n"
        r"        CLI_TARBALL=\"cli_linux_arm64\.tar\.gz\"\n"
        r"        CLI_SHA512=\")[0-9a-f]{128}(\"\n"
        r"        HUB_ARCH=\"linux-arm\"\n"
        r"        HUB_SHA256=\")[0-9a-f]{64}(\")"
    )
    updated = _replace_exact(
        updated,
        arm_pattern,
        rf"\g<1>{upstream['cli_sha512_arm64']}\g<2>{upstream['hub_sha256_arm64']}\g<3>",
        1,
        "aarch64 checksum block",
    )

    # Hub section comment + vars
    hub_header_prefix = f"# --- 1. Google Antigravity (Agent UI) ({upstream['hub_version']} Tarball) "
    hub_header_line = f"{hub_header_prefix}{'-' * max(1, 78 - len(hub_header_prefix))}"
    updated = _replace_exact(
        updated,
        r"^# --- 1\. Google Antigravity \(Agent UI\) \([0-9]+\.[0-9]+\.[0-9]+ Tarball\) -+$",
        lambda _: hub_header_line,
        1,
        "Hub section comment",
        re.MULTILINE,
    )
    updated = _replace_exact(
        updated,
        r'^IDE_VERSION="[0-9]+\.[0-9]+\.[0-9]+"$',
        f'IDE_VERSION="{upstream["hub_version"]}"',
        1,
        "IDE_VERSION",
        re.MULTILINE,
    )
    updated = _replace_exact(
        updated,
        r'^IDE_EXEC_ID="[0-9]+"$',
        f'IDE_EXEC_ID="{upstream["hub_exec_id"]}"',
        1,
        "IDE_EXEC_ID",
        re.MULTILINE,
    )

    # CLI section comment + vars
    cli_header_prefix = f"# --- 3. Antigravity CLI ({upstream['cli_version']} Tarball) "
    cli_header_line = f"{cli_header_prefix}{'-' * max(1, 78 - len(cli_header_prefix))}"
    updated = _replace_exact(
        updated,
        r"^# --- 3\. Antigravity CLI \([0-9]+\.[0-9]+\.[0-9]+ Tarball\) -+$",
        lambda _: cli_header_line,
        1,
        "CLI section comment",
        re.MULTILINE,
    )
    updated = _replace_exact(
        updated,
        r'^CLI_VERSION="[0-9]+\.[0-9]+\.[0-9]+"$',
        f'CLI_VERSION="{upstream["cli_version"]}"',
        1,
        "CLI_VERSION",
        re.MULTILINE,
    )
    updated = _replace_exact(
        updated,
        r'^CLI_EXEC_ID="[0-9]+"$',
        f'CLI_EXEC_ID="{upstream["cli_exec_id"]}"',
        1,
        "CLI_EXEC_ID",
        re.MULTILINE,
    )

    # SDK pip/uv pins (header comment + system uv install + user pip3 install)
    updated = _replace_exact(
        updated,
        r"(google-antigravity==)[0-9]+\.[0-9]+\.[0-9]+",
        rf"\g<1>{upstream['sdk_version']}",
        3,
        "google-antigravity pip/uv pins",
    )

    return updated


def _write_github_output(path: str, values: dict[str, str]) -> None:
    with Path(path).open("a", encoding="utf-8") as fh:
        for key, value in values.items():
            fh.write(f"{key}={value}\n")


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description="Sync Antigravity toolchain versions from agy-easy-install versions.json."
    )
    parser.add_argument(
        "--source",
        default=DEFAULT_SOURCE,
        help="HTTPS URL or local path to agy-easy-install versions.json",
    )
    parser.add_argument(
        "--script",
        default=DEFAULT_SCRIPT,
        help="Path to install-agent-toolchain.sh",
    )
    parser.add_argument(
        "--print-current",
        action="store_true",
        help="Print current fingerprint from --script and exit",
    )
    parser.add_argument(
        "--check",
        action="store_true",
        help="Check whether upstream versions differ (exit 0 unchanged, 2 changed, 1 error)",
    )
    parser.add_argument(
        "--compare-published",
        default=None,
        help="With --check, compare upstream fingerprint against this published OCI label value",
    )
    parser.add_argument(
        "--github-output",
        default=None,
        help="Append key=value outputs to the given GitHub Actions output file",
    )
    args = parser.parse_args(argv)

    script_path = Path(args.script)
    script_text = script_path.read_text(encoding="utf-8")
    current = _parse_current(script_text)
    current_fp = _format_fingerprint(
        current["hub_version"],
        current["hub_exec_id"],
        current["cli_version"],
        current["cli_exec_id"],
        current["sdk_version"],
    )

    if args.print_current:
        print(current_fp)
        return 0

    data = _load_versions(args.source)
    upstream = _extract_upstream(data)
    upstream_fp = _format_fingerprint(
        upstream["hub_version"],
        upstream["hub_exec_id"],
        upstream["cli_version"],
        upstream["cli_exec_id"],
        upstream["sdk_version"],
    )

    baseline_fp = (
        args.compare_published if args.compare_published is not None else current_fp
    )
    changed = upstream_fp != baseline_fp

    if args.github_output:
        _write_github_output(
            args.github_output,
            {
                "upstream_fp": upstream_fp,
                "current_fp": baseline_fp,
                "hub_version": upstream["hub_version"],
                "cli_version": upstream["cli_version"],
                "sdk_version": upstream["sdk_version"],
                "changed": "true" if changed else "false",
            },
        )

    if args.check:
        print(f"upstream={upstream_fp}")
        print(f"current={baseline_fp}")
        print(f"changed={'true' if changed else 'false'}")
        return 2 if changed else 0

    updated_text = _update_script(script_text, upstream)
    if updated_text != script_text:
        script_path.write_text(updated_text, encoding="utf-8")
        print(
            f"Updated {script_path}: {current_fp} -> {upstream_fp}"
        )
    else:
        print(f"Already up to date: {current_fp}")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        print(f"sync-toolchain-versions: ERROR: {exc}", file=sys.stderr)
        sys.exit(1)
