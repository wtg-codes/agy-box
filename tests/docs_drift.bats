#!/usr/bin/env bats
# Regression tests guarding docs/index.html against documentation drift (#74).
# Uses pure Bash/grep/sed so it runs identically in Alpine Bats containers.

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  INDEX_HTML="$REPO_ROOT/docs/index.html"
  TOOLCHAIN_SH="$REPO_ROOT/scripts/install-agent-toolchain.sh"
  DEPS_SH="$REPO_ROOT/scripts/install-agent-deps.sh"
  TOOLS_SH="$REPO_ROOT/scripts/install-tools.sh"
  MANAGER_SH="$REPO_ROOT/agy-box-manager"
}

@test "docs/index.html exists and contains no removed commands or stale branding" {
  [ -f "$INDEX_HTML" ]

  local forbidden
  for forbidden in \
    'agy-setup-helper' \
    'agy-setup-check.sh' \
    'agy-install-ide' \
    'agy-box-manager wizard' \
    'agy-box-manager backup' \
    'agy-box-manager restore' \
    'just agy-wizard' \
    'just agy-backup' \
    'just agy-restore' \
    'setup-assistant' \
    'Cloud-Native Laboratory' \
    'python3-keyrings.alt' \
    'EncryptedKeyring' \
    'Google.antigravity"' \
    'Google.antigravity<' \
    'declarative Distrobox' \
    'wtgOS'
  do
    if grep -Fq "$forbidden" "$INDEX_HTML"; then
      echo "Found stale/removed string in docs/index.html: $forbidden" >&2
      return 1
    fi
  done
}

@test "docs/index.html version matches agy-box-manager and drops stale v0.6.0" {
  local mgr_version
  mgr_version="$(sed -n 's/^VERSION="\([^"]*\)"/\1/p' "$MANAGER_SH" | head -n 1)"
  [ -n "$mgr_version" ]

  if grep -Fq 'v0.6.0' "$INDEX_HTML"; then
    echo "docs/index.html still references stale v0.6.0" >&2
    return 1
  fi

  grep -Fq "v${mgr_version}" "$INDEX_HTML"
}

@test "docs/index.html pinned toolchain versions match install scripts" {
  local ide_ver cli_ver uv_ver zed_ver kubectl_ver helm_ver k9s_ver
  ide_ver="$(sed -n 's/^[[:space:]]*IDE_VERSION="\([^"]*\)"/\1/p' "$TOOLCHAIN_SH" | head -n 1)"
  cli_ver="$(sed -n 's/^[[:space:]]*CLI_VERSION="\([^"]*\)"/\1/p' "$TOOLCHAIN_SH" | head -n 1)"
  uv_ver="$(sed -n 's/^[[:space:]]*UV_VERSION="\([^"]*\)"/\1/p' "$TOOLCHAIN_SH" | head -n 1)"
  zed_ver="$(sed -n 's/^[[:space:]]*ZED_VERSION="\([^"]*\)"/\1/p' "$DEPS_SH" | head -n 1)"
  kubectl_ver="$(sed -n 's/^[[:space:]]*KUBECTL_VERSION="\([^"]*\)"/\1/p' "$TOOLS_SH" | head -n 1)"
  helm_ver="$(sed -n 's/^[[:space:]]*HELM_VERSION="\([^"]*\)"/\1/p' "$TOOLS_SH" | head -n 1)"
  k9s_ver="$(sed -n 's/^[[:space:]]*K9S_VERSION="\([^"]*\)"/\1/p' "$TOOLS_SH" | head -n 1)"

  for v in "$ide_ver" "$cli_ver" "$uv_ver" "$zed_ver" "$kubectl_ver" "$helm_ver" "$k9s_ver"; do
    [ -n "$v" ]
  done

  grep -Fq "v${ide_ver}" "$INDEX_HTML"
  grep -Fq "v${cli_ver}" "$INDEX_HTML"
  grep -Fq "uv ${uv_ver}" "$INDEX_HTML"
  grep -Fq "${zed_ver}" "$INDEX_HTML"
  grep -Fq "kubectl ${kubectl_ver}" "$INDEX_HTML"
  grep -Fq "helm ${helm_ver}" "$INDEX_HTML"
  grep -Fq "k9s ${k9s_ver}" "$INDEX_HTML"
}

@test "docs/index.html references only existing rendered diagram assets" {
  local refs found=0 ref key
  refs="$(grep -Eo 'diagrams/rendered/[A-Za-z0-9._-]+\.(svg|png)' "$INDEX_HTML" | sort -u || true)"
  [ -n "$refs" ]

  while IFS= read -r ref; do
    [ -n "$ref" ] || continue
    found=$((found + 1))
    if [ ! -f "$REPO_ROOT/docs/$ref" ]; then
      echo "Missing rendered diagram referenced by docs/index.html: docs/$ref" >&2
      return 1
    fi
  done <<< "$refs"

  [ "$found" -ge 1 ]

  # Also verify every switchArchDiagram('...') key maps to an existing .svg
  local keys
  keys="$(grep -Eo "switchArchDiagram\('[A-Za-z0-9._-]+'\)" "$INDEX_HTML" | sed -E "s/switchArchDiagram\('([^']+)'\)/\1/" | sort -u || true)"
  [ -n "$keys" ]
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    if [ ! -f "$REPO_ROOT/docs/diagrams/rendered/${key}.svg" ]; then
      echo "Missing SVG for diagram tab '${key}': docs/diagrams/rendered/${key}.svg" >&2
      return 1
    fi
  done <<< "$keys"
}
