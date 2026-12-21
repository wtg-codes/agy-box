#!/usr/bin/env bats
# Tests for scripts/sync-toolchain-versions.py (offline temp fixtures, no network)

setup() {
  TEST_DIR="$(mktemp -d)"
  SYNC_SCRIPT="./scripts/sync-toolchain-versions.py"
  SCRIPT_COPY="$TEST_DIR/install-agent-toolchain.sh"
  cp ./scripts/install-agent-toolchain.sh "$SCRIPT_COPY"
}

teardown() {
  rm -rf "$TEST_DIR"
}

write_fixture() {
  local dest="$1" hub_ver="$2" hub_id="$3" cli_ver="$4" cli_id="$5" sdk_ver="$6" url_prefix="${7:-https://storage.googleapis.com/antigravity-public}" sha_char="${8:-a}"
  local sha256 sha512
  sha256="$(printf '%064d' 0 | tr '0' "$sha_char")"
  sha512="$(printf '%0128d' 0 | tr '0' "$sha_char")"
  cat > "$dest" <<EOF
{
  "antigravity": {
    "${hub_ver}": {
      "LINUX_X64": {
        "url": "${url_prefix}/antigravity-hub/${hub_ver}-${hub_id}/linux-x64/Antigravity.tar.gz",
        "sha256": "${sha256}"
      },
      "LINUX_ARM64": {
        "url": "${url_prefix}/antigravity-hub/${hub_ver}-${hub_id}/linux-arm/Antigravity.tar.gz",
        "sha256": "${sha256}"
      }
    }
  },
  "cli": {
    "${cli_ver}": {
      "linux_amd64": {
        "url": "${url_prefix}/antigravity-cli/${cli_ver}-${cli_id}/linux-x64/cli_linux_x64.tar.gz",
        "sha512": "${sha512}"
      },
      "linux_arm64": {
        "url": "${url_prefix}/antigravity-cli/${cli_ver}-${cli_id}/linux-arm/cli_linux_arm64.tar.gz",
        "sha512": "${sha512}"
      }
    }
  },
  "sdk": {
    "latest": "${sdk_ver}"
  }
}
EOF
}

@test "sync-toolchain-versions.py --print-current returns hub, cli, and sdk fingerprint" {
  run python3 "$SYNC_SCRIPT" --script "$SCRIPT_COPY" --print-current
  [ "$status" -eq 0 ]
  [[ "$output" =~ ^hub=[0-9]+\.[0-9]+\.[0-9]+-[0-9]+,cli=[0-9]+\.[0-9]+\.[0-9]+-[0-9]+,sdk=[0-9]+\.[0-9]+\.[0-9]+$ ]]
}

@test "sync-toolchain-versions.py --check detects unchanged (exit 0) and changed (exit 2)" {
  local current hub_part hub_ver hub_id cli_part cli_ver cli_id sdk_ver
  current="$(python3 "$SYNC_SCRIPT" --script "$SCRIPT_COPY" --print-current)"
  hub_part="${current#hub=}"; hub_part="${hub_part%%,*}"
  hub_ver="${hub_part%%-*}"; hub_id="${hub_part#*-}"
  cli_part="${current#*,cli=}"; cli_part="${cli_part%%,*}"
  cli_ver="${cli_part%%-*}"; cli_id="${cli_part#*-}"
  sdk_ver="${current##*,sdk=}"

  write_fixture "$TEST_DIR/same.json" "$hub_ver" "$hub_id" "$cli_ver" "$cli_id" "$sdk_ver"
  run python3 "$SYNC_SCRIPT" --source "$TEST_DIR/same.json" --script "$SCRIPT_COPY" --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"changed=false"* ]]

  write_fixture "$TEST_DIR/new.json" "2.99.0" "9999999999999999" "1.99.0" "8888888888888888" "0.99.0"
  run python3 "$SYNC_SCRIPT" --source "$TEST_DIR/new.json" --script "$SCRIPT_COPY" --check --github-output "$TEST_DIR/gh_out.txt"
  [ "$status" -eq 2 ]
  [[ "$output" == *"changed=true"* ]]
  grep -F 'hub_version=2.99.0' "$TEST_DIR/gh_out.txt"
  grep -F 'cli_version=1.99.0' "$TEST_DIR/gh_out.txt"
  grep -F 'sdk_version=0.99.0' "$TEST_DIR/gh_out.txt"
  grep -F 'changed=true' "$TEST_DIR/gh_out.txt"
}

@test "sync-toolchain-versions.py updates both arches, versions, exec IDs, and SDK pins cleanly" {
  local fixture="$TEST_DIR/bump.json"
  local sha256 sha512
  sha256="$(printf '%064d' 0 | tr '0' 'b')"
  sha512="$(printf '%0128d' 0 | tr '0' 'c')"
  cat > "$fixture" <<EOF
{
  "antigravity": {
    "2.99.0": {
      "LINUX_X64": {
        "url": "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.99.0-1111111111111111/linux-x64/Antigravity.tar.gz",
        "sha256": "${sha256}"
      },
      "LINUX_ARM64": {
        "url": "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.99.0-1111111111111111/linux-arm/Antigravity.tar.gz",
        "sha256": "${sha256}"
      }
    }
  },
  "cli": {
    "1.99.0": {
      "linux_amd64": {
        "url": "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.99.0-2222222222222222/linux-x64/cli_linux_x64.tar.gz",
        "sha512": "${sha512}"
      },
      "linux_arm64": {
        "url": "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.99.0-2222222222222222/linux-arm/cli_linux_arm64.tar.gz",
        "sha512": "${sha512}"
      }
    }
  },
  "sdk": {
    "latest": "0.99.0"
  }
}
EOF

  run python3 "$SYNC_SCRIPT" --source "$fixture" --script "$SCRIPT_COPY"
  [ "$status" -eq 0 ]

  grep -F 'IDE_VERSION="2.99.0"' "$SCRIPT_COPY"
  grep -F 'IDE_EXEC_ID="1111111111111111"' "$SCRIPT_COPY"
  grep -F 'CLI_VERSION="1.99.0"' "$SCRIPT_COPY"
  grep -F 'CLI_EXEC_ID="2222222222222222"' "$SCRIPT_COPY"
  [ "$(grep -c 'google-antigravity==0.99.0' "$SCRIPT_COPY")" -eq 3 ]
  [ "$(grep -c "HUB_SHA256=\"${sha256}\"" "$SCRIPT_COPY")" -eq 2 ]
  [ "$(grep -c "CLI_SHA512=\"${sha512}\"" "$SCRIPT_COPY")" -eq 2 ]

  run python3 "$SYNC_SCRIPT" --source "$fixture" --script "$SCRIPT_COPY" --check
  [ "$status" -eq 0 ]
}

@test "sync-toolchain-versions.py rejects non-GCS URLs and invalid checksums without modifying script" {
  local before after
  before="$(sha256sum "$SCRIPT_COPY")"

  write_fixture "$TEST_DIR/bad_url.json" "2.99.0" "1111" "1.99.0" "2222" "0.99.0" "https://evil.example.com/antigravity"
  run python3 "$SYNC_SCRIPT" --source "$TEST_DIR/bad_url.json" --script "$SCRIPT_COPY"
  [ "$status" -eq 1 ]

  cat > "$TEST_DIR/bad_sha.json" <<'EOF'
{
  "antigravity": {
    "2.99.0": {
      "LINUX_X64": {
        "url": "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.99.0-1111/linux-x64/Antigravity.tar.gz",
        "sha256": "deadbeef"
      },
      "LINUX_ARM64": {
        "url": "https://storage.googleapis.com/antigravity-public/antigravity-hub/2.99.0-1111/linux-arm/Antigravity.tar.gz",
        "sha256": "deadbeef"
      }
    }
  },
  "cli": {
    "1.99.0": {
      "linux_amd64": {
        "url": "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.99.0-2222/linux-x64/cli_linux_x64.tar.gz",
        "sha512": "deadbeef"
      },
      "linux_arm64": {
        "url": "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.99.0-2222/linux-arm/cli_linux_arm64.tar.gz",
        "sha512": "deadbeef"
      }
    }
  },
  "sdk": { "latest": "0.99.0" }
}
EOF
  run python3 "$SYNC_SCRIPT" --source "$TEST_DIR/bad_sha.json" --script "$SCRIPT_COPY"
  [ "$status" -eq 1 ]

  after="$(sha256sum "$SCRIPT_COPY")"
  [ "$before" = "$after" ]
}
