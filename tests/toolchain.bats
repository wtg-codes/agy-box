#!/usr/bin/env bats
# Tests for the per-user Antigravity toolchain flow:
#   - scripts/install-agent-toolchain.sh (shipped as /usr/local/bin/agy-install-toolchain)
#   - structured logging into $HOME/.local/state/agy-box/toolchain.log
#   - desktop/IceWM launcher hygiene and --password-store=basic wrapper logic

setup() {
  TEST_DIR="$(mktemp -d)"
  MOCK_BIN="$TEST_DIR/bin"
  mkdir -p "$MOCK_BIN"
  export TEST_LOG="$TEST_DIR/invocations.log"
  touch "$TEST_LOG"

  create_mock() {
    local cmd="$1"
    local code="$2"
    cat <<EOF2 > "$MOCK_BIN/$cmd"
#!/bin/bash
echo "$cmd \$*" >> "$TEST_LOG"
$code
EOF2
    chmod +x "$MOCK_BIN/$cmd"
  }

  export ORIGINAL_PATH="$PATH"
  export ORIGINAL_HOME="$HOME"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  unset AGY_BOX_STATE_DIR
  unset AGY_LOG_DISABLED
  export PATH="$MOCK_BIN:$PATH"
}

# Fails if the pattern matches (a bare `! grep` would not fail a bats test).
refute_grep() {
  if grep "$@"; then
    echo "unexpected match: $*"
    return 1
  fi
}

teardown() {
  export PATH="$ORIGINAL_PATH"
  export HOME="$ORIGINAL_HOME"
  rm -rf "$TEST_DIR"
}

# Mocks for the installer: no network, deterministic identity/arch.
mock_installer_env() {
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  create_mock "id" 'echo 1000'
  create_mock "uname" 'echo x86_64'
  create_mock "python3" 'exit 0'
  create_mock "sha256sum" '[ ! -t 0 ] && cat >/dev/null || true; exit 0'
  create_mock "sha512sum" '[ ! -t 0 ] && cat >/dev/null || true; exit 0'
  # curl: honour -o by creating the output file (executable mock for gwscli, non-empty for NOTICES.txt)
  create_mock "curl" '
    out=""
    url=""
    while [ $# -gt 0 ]; do
      if [ "$1" = "-o" ]; then out="$2"; shift;
      elif [[ "$1" == https://* || "$1" == http://* ]]; then url="$1"; fi
      shift
    done
    if [ -n "$out" ]; then
      case "$url" in
        */workspace-cli/*/gwscli)
          printf "#!/bin/sh\necho \"gwscli version 1.0.6-mock\"\n" > "$out"
          ;;
        */workspace-cli/NOTICES.txt)
          printf "# Open Source Licenses\n" > "$out"
          ;;
        *)
          : > "$out"
          ;;
      esac
    fi
    exit 0'
  # tar: populate the -C target with an "antigravity" executable (and mock uv when extracting uv)
  create_mock "tar" '
    [ ! -t 0 ] && cat >/dev/null || true
    dir=""; prev=""
    for a in "$@"; do
      if [ "$prev" = "-C" ]; then dir="$a"; fi
      prev="$a"
    done
    mkdir -p "$dir"
    : > "$dir/antigravity"
    case "$*" in
      *uv-*)
        cat <<UVEOF > "$dir/uv"
#!/bin/bash
echo "uv \$*" >> "$TEST_LOG"
py=""; p=""
for arg in "\$@"; do
  if [ "\$p" = "--python" ]; then py="\$arg"; fi
  p="\$arg"
done
if [ -n "\$py" ]; then
  vbin="\$(dirname "\$py")"
  mkdir -p "\$vbin"
  printf "#!/bin/sh\n" > "\$vbin/adk"
  chmod +x "\$vbin/adk"
fi
exit 0
UVEOF
        chmod +x "$dir/uv"
        ;;
    esac
    exit 0'
  # pip3: create the console scripts it would install into ~/.local/bin
  create_mock "pip3" '
    case "$*" in
      *google-adk*|*requirements-toolchain.lock*) mkdir -p "$HOME/.local/bin"; printf "#!/bin/sh\n" > "$HOME/.local/bin/adk"; chmod +x "$HOME/.local/bin/adk" ;;
    esac
    exit 0'
}

@test "install-agent-toolchain.sh installs the pinned toolchain into ~/.local, cleans up legacy shortcuts, and writes toolchain.log" {
  mock_installer_env
  mkdir -p "$HOME/.local/bin" "$HOME/.local/share/antigravity-ide" "$HOME/Desktop"
  touch "$HOME/.local/bin/antigravity-ide" \
        "$HOME/Desktop/AntigravityIDE.desktop" \
        "$HOME/Desktop/Antigravity2.desktop" \
        "$HOME/Desktop/google-antigravity.desktop" \
        "$HOME/Desktop/SetupAssistant.desktop"
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  echo "$output"
  [ "$status" -eq 0 ]

  for bin in agy antigravity adk gwscli; do
    [ -x "$HOME/.local/bin/$bin" ]
  done
  [ -s "$HOME/.gwscli/NOTICES.txt" ]
  [ ! -e "$HOME/.local/bin/gwscli.new" ]
  [ -f "$HOME/.local/share/antigravity/antigravity" ]
  [ ! -e "$HOME/.local/bin/antigravity-ide" ]
  [ ! -d "$HOME/.local/share/antigravity-ide" ]
  [ ! -e "$HOME/Desktop/AntigravityIDE.desktop" ]
  [ ! -e "$HOME/Desktop/Antigravity2.desktop" ]
  [ ! -e "$HOME/Desktop/google-antigravity.desktop" ]
  [ ! -e "$HOME/Desktop/SetupAssistant.desktop" ]
  grep -F -- '--password-store=basic' "$HOME/.local/bin/antigravity"
  grep -F -- '--reply-timeout=1500' "$HOME/.local/bin/antigravity"
  [ ! -e "$HOME/.local/bin/agy.new" ]
  [ ! -e "$HOME/.local/share/antigravity.new" ]

  local ide_ver ide_id cli_ver cli_id sdk_ver
  ide_ver=$(sed -n 's/^IDE_VERSION="\([^"]*\)"$/\1/p' ./scripts/install-agent-toolchain.sh)
  ide_id=$(sed -n 's/^IDE_EXEC_ID="\([^"]*\)"$/\1/p' ./scripts/install-agent-toolchain.sh)
  cli_ver=$(sed -n 's/^CLI_VERSION="\([^"]*\)"$/\1/p' ./scripts/install-agent-toolchain.sh)
  cli_id=$(sed -n 's/^CLI_EXEC_ID="\([^"]*\)"$/\1/p' ./scripts/install-agent-toolchain.sh)
  sdk_ver=$(sed -n 's/.*google-antigravity==\([0-9.]*\).*/\1/p' ./scripts/install-agent-toolchain.sh | head -n 1)

  grep -F "https://storage.googleapis.com/antigravity-public/antigravity-hub/${ide_ver}-${ide_id}/linux-x64/Antigravity.tar.gz" "$TEST_LOG"
  grep -F "https://storage.googleapis.com/antigravity-public/antigravity-cli/${cli_ver}-${cli_id}/linux-x64/cli_linux_x64.tar.gz" "$TEST_LOG"
  grep -F "https://dl.google.com/workspace-cli/linux/gwscli" "$TEST_LOG"
  grep -F "https://dl.google.com/workspace-cli/NOTICES.txt" "$TEST_LOG"
  grep -F -- "--proto =https --tlsv1.2" "$TEST_LOG"
  grep -F -- "--max-time 600" "$TEST_LOG"
  grep -F 'tar --no-same-owner --no-same-permissions -xzf' "$TEST_LOG"
  grep -F 'pip3 install --user --break-system-packages --no-cache-dir --retries 10 --require-hashes -r ' "$TEST_LOG"
  refute_grep -F 'gemini-cli' "$TEST_LOG"
  refute_grep -F '/usr/bin/agy' "$TEST_LOG"
  [ -f "$HOME/.config/zed/settings.json" ]
  grep -F '"antigravity": true' "$HOME/.config/zed/settings.json"

  # Verify structured toolchain.log output
  [ -s "$HOME/.local/state/agy-box/toolchain.log" ]
  grep -E '^\[20[0-9]{2}-[0-9]{2}-[0-9]{2}T' "$HOME/.local/state/agy-box/toolchain.log"
  grep -F '[toolchain] [CMD] pip3 install' "$HOME/.local/state/agy-box/toolchain.log"
  grep -F '[toolchain] [EXIT rc=0] agy-install-toolchain completed successfully' "$HOME/.local/state/agy-box/toolchain.log"
}

@test "install-agent-toolchain.sh installs Antigravity VS Code extension when code is available" {
  mock_installer_env
  create_mock "code" 'exit 0'
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  [ "$status" -eq 0 ]

  grep -F 'code --install-extension Google.google-antigravity --force' "$TEST_LOG"
}

@test "install-agent-toolchain.sh --system writes /etc/skel/.vscode/extensions.json without invoking code --install-extension" {
  mock_installer_env
  create_mock "id" 'echo 0'
  create_mock "code" 'exit 0'

  mkdir -p "$TEST_DIR/usr/local/lib/python3.12/dist-packages" "$TEST_DIR/usr/lib/python3/dist-packages" "$TEST_DIR/opt/agy-python/lib/python3.12/site-packages"
  echo "/opt/agy-python/lib/python3.12/site-packages" > "$TEST_DIR/usr/lib/python3/dist-packages/agy-toolchain.pth"

  sed -e "s|/etc/skel|$TEST_DIR/etc/skel|g" \
      -e "s|/usr/local|$TEST_DIR/usr/local|g" \
      -e "s|/usr/lib/python|$TEST_DIR/usr/lib/python|g" \
      -e "s|/usr/share|$TEST_DIR/usr/share|g" \
      -e "s|/opt|$TEST_DIR/opt|g" \
      ./scripts/install-agent-toolchain.sh > "$TEST_DIR/install-agent-toolchain.sh"
  chmod +x "$TEST_DIR/install-agent-toolchain.sh"

  create_mock "python3" '
    for arg in "$@"; do
      if [[ "$arg" == */opt/agy-python ]]; then
        mkdir -p "$arg/lib/python3.12/site-packages" "$arg/bin"
        printf "#!/bin/sh\n" > "$arg/bin/python3"
        chmod +x "$arg/bin/python3"
      fi
    done
    exit 0'

  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-toolchain.sh" --system
  echo "$output"
  [ "$status" -eq 0 ]

  grep -F 'https://github.com/astral-sh/uv/releases/download/0.13.7/uv-x86_64-unknown-linux-musl.tar.gz' "$TEST_LOG"
  grep -F 'uv pip install --python ' "$TEST_LOG"
  grep -F -- '--require-hashes -r ' "$TEST_LOG"
  [ -L "$TEST_DIR/usr/local/bin/agy-python" ]
  [ ! -e "$TEST_DIR/usr/lib/python3/dist-packages/agy-toolchain.pth" ]
  [ ! -e "$TEST_DIR/usr/local/lib/python3.12/dist-packages/agy-toolchain.pth" ]
  [ -f "$TEST_DIR/usr/local/lib/python3.12/dist-packages/_agy_toolchain_lazy.py" ]
  [ -f "$TEST_DIR/usr/local/lib/python3.12/dist-packages/_agy_toolchain_lazy.pth" ]
  grep -Fx 'import _agy_toolchain_lazy' "$TEST_DIR/usr/local/lib/python3.12/dist-packages/_agy_toolchain_lazy.pth"
  [ -f "$TEST_DIR/etc/skel/.vscode/extensions.json" ]
  grep -F '{"recommendations": ["Google.google-antigravity"]}' "$TEST_DIR/etc/skel/.vscode/extensions.json"
  refute_grep -F 'code --install-extension' "$TEST_LOG"
  for bin in agy antigravity adk gwscli; do
    [ -x "$TEST_DIR/usr/local/bin/$bin" ]
  done
  [ -s "$TEST_DIR/usr/local/share/gwscli/NOTICES.txt" ]

  # Preserves existing extensions.json if already present
  echo '{"recommendations": ["custom.ext"]}' > "$TEST_DIR/etc/skel/.vscode/extensions.json"
  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-toolchain.sh" --system
  [ "$status" -eq 0 ]
  grep -F '"custom.ext"' "$TEST_DIR/etc/skel/.vscode/extensions.json"
}

@test "install-agent-toolchain.sh supports aarch64 and downloads arm64 binaries" {
  mock_installer_env
  create_mock "uname" 'echo aarch64'
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  echo "$output"
  [ "$status" -eq 0 ]

  local ide_ver ide_id cli_ver cli_id
  ide_ver=$(sed -n 's/^IDE_VERSION="\([^"]*\)"$/\1/p' ./scripts/install-agent-toolchain.sh)
  ide_id=$(sed -n 's/^IDE_EXEC_ID="\([^"]*\)"$/\1/p' ./scripts/install-agent-toolchain.sh)
  cli_ver=$(sed -n 's/^CLI_VERSION="\([^"]*\)"$/\1/p' ./scripts/install-agent-toolchain.sh)
  cli_id=$(sed -n 's/^CLI_EXEC_ID="\([^"]*\)"$/\1/p' ./scripts/install-agent-toolchain.sh)

  grep -F "https://storage.googleapis.com/antigravity-public/antigravity-cli/${cli_ver}-${cli_id}/linux-arm/cli_linux_arm64.tar.gz" "$TEST_LOG"
  grep -F "https://storage.googleapis.com/antigravity-public/antigravity-hub/${ide_ver}-${ide_id}/linux-arm/Antigravity.tar.gz" "$TEST_LOG"
  grep -F "https://dl.google.com/workspace-cli/linux_arm64/gwscli" "$TEST_LOG"
  [ -x "$HOME/.local/bin/agy" ]
  [ -x "$HOME/.local/bin/gwscli" ]
}

@test "install-agent-toolchain.sh is idempotent and preserves existing user settings" {
  mock_installer_env
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  [ "$status" -eq 0 ]

  echo '{"custom": true}' > "$HOME/.config/Antigravity/User/settings.json"
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  echo "$output"
  [ "$status" -eq 0 ]
  grep -F '"custom": true' "$HOME/.config/Antigravity/User/settings.json"
  [ -x "$HOME/.local/bin/agy" ]
}

@test "install-agent-toolchain.sh fails loudly on checksum mismatch and logs non-zero exit" {
  mock_installer_env
  create_mock "sha256sum" 'exit 1'
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"ERROR: step"* ]]
  [ ! -e "$HOME/.local/bin/agy" ]
  grep -F '[EXIT rc=1] sha256sum -c' "$HOME/.local/state/agy-box/toolchain.log"
}

@test "install-agent-toolchain.sh --system verifies uv SHA-256 per arch before extraction" {
  mock_installer_env
  create_mock "id" 'echo 0'
  create_mock "uname" 'echo aarch64'
  create_mock "sha256sum" '[ ! -t 0 ] && cat >> "$TEST_LOG.sha256" || true; exit 0'

  sed -e "s|/etc/skel|$TEST_DIR/etc/skel|g" \
      -e "s|/usr/local|$TEST_DIR/usr/local|g" \
      -e "s|/usr/share|$TEST_DIR/usr/share|g" \
      -e "s|/opt|$TEST_DIR/opt|g" \
      ./scripts/install-agent-toolchain.sh > "$TEST_DIR/install-agent-toolchain.sh"
  chmod +x "$TEST_DIR/install-agent-toolchain.sh"

  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-toolchain.sh" --system
  [ "$status" -eq 0 ]
  grep -F 'https://github.com/astral-sh/uv/releases/download/0.13.7/uv-aarch64-unknown-linux-musl.tar.gz' "$TEST_LOG"
  grep -F '2d3ec076a0c4c0e8250bb6418c44080828b544f1a3be0b6e46adf9fb6923de45  ' "$TEST_LOG.sha256"
  grep -F 'uv-aarch64-unknown-linux-musl.tar.gz' "$TEST_LOG.sha256"
  refute_grep -F 'tar -xz -C' "$TEST_LOG"

  # Verify x86_64 uv SHA-256 before extraction.
  : > "$TEST_LOG"
  : > "$TEST_LOG.sha256"
  create_mock "uname" 'echo x86_64'
  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-toolchain.sh" --system
  [ "$status" -eq 0 ]
  grep -F 'https://github.com/astral-sh/uv/releases/download/0.13.7/uv-x86_64-unknown-linux-musl.tar.gz' "$TEST_LOG"
  grep -F '287491da03f2a785c70fa75b13e1f849918c2f2b5415fe84876b8214eeb792f9  ' "$TEST_LOG.sha256"
  grep -F 'uv-x86_64-unknown-linux-musl.tar.gz' "$TEST_LOG.sha256"

  # Fail specifically when uv checksum verification fails; verify tar never extracts uv.
  : > "$TEST_LOG"
  create_mock "uname" 'echo x86_64'
  create_mock "sha256sum" '
    input="$(cat)"
    if [[ "$input" == *"uv-"* ]]; then
      exit 1
    fi
    exit 0'
  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-toolchain.sh" --system
  [ "$status" -ne 0 ]
  [[ "$output" == *"ERROR: step"* ]]
  grep -F 'https://github.com/astral-sh/uv/releases/download/0.13.7/uv-x86_64-unknown-linux-musl.tar.gz' "$TEST_LOG"
  refute_grep -F 'uv-x86_64-unknown-linux-musl/uv' "$TEST_LOG"
}

@test "install-agent-toolchain.sh refuses to run as root without --system" {
  mock_installer_env
  create_mock "id" 'echo 0'
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *"do not run as root"* ]]
}

@test "Containerfile bakes toolchain with --system, hardens shell/user/license, and ships the installer" {
  grep -E 'install-agent-toolchain.sh --system' Containerfile
  grep -E '^COPY scripts/install-agent-toolchain.sh /usr/local/bin/agy-install-toolchain$' Containerfile
  grep -F '/usr/local/bin/agy-install-toolchain' Containerfile | grep -v '^COPY'
  grep -F 'LABEL org.opencontainers.image.licenses="MIT"' Containerfile
  grep -F 'passwd -l agyuser' Containerfile
  refute_grep -F 'agyuser:agyuser' Containerfile
  local shell_line run_line
  shell_line="$(grep -n '^SHELL \["/bin/bash", "-o", "pipefail", "-c"\]$' Containerfile | head -n1 | cut -d: -f1)"
  run_line="$(grep -n '^RUN ' Containerfile | head -n1 | cut -d: -f1)"
  [ -n "$shell_line" ] && [ -n "$run_line" ] && [ "$shell_line" -lt "$run_line" ]
}

@test "agy-box-manager: no references to the removed /usr/bin/agy" {
  refute_grep -F '/usr/bin/agy' agy-box-manager
}

@test "agy-box-manager: sourcing does not run the CLI" {
  run bash -c 'source ./agy-box-manager && echo sourced-ok'
  [ "$status" -eq 0 ]
  [ "$output" = "sourced-ok" ]
}

@test "agy-box-manager: detect_runtime honors DBX_CONTAINER_MANAGER allowlist (podman|docker)" {
  create_mock "custom-engine" 'exit 0'
  create_mock "podman" 'exit 0'
  create_mock "docker" 'exit 0'
  run bash -c 'source ./agy-box-manager && DBX_CONTAINER_MANAGER="docker" detect_runtime'
  [ "$status" -eq 0 ]
  [ "$output" = "docker" ]

  run bash -c 'source ./agy-box-manager && DBX_CONTAINER_MANAGER="custom-engine" detect_runtime'
  [ "$status" -ne 0 ]
}

@test "agy-box-manager: detect_runtime falls back to podman when DBX_CONTAINER_MANAGER is unset" {
  mkdir -p "$TEST_DIR/mock-podman"
  cat <<'EOF' > "$TEST_DIR/mock-podman/podman"
#!/bin/sh
exit 0
EOF
  chmod +x "$TEST_DIR/mock-podman/podman"
  local bash_bin
  bash_bin="$(command -v bash)"
  run env -i PATH="$TEST_DIR/mock-podman" "$bash_bin" -c 'source ./agy-box-manager && detect_runtime'
  [ "$status" -eq 0 ]
  [ "$output" = "podman" ]
}

@test "agy-box-manager: detect_runtime falls back to docker when podman not found" {
  mkdir -p "$TEST_DIR/mock-docker"
  cat <<'EOF' > "$TEST_DIR/mock-docker/docker"
#!/bin/sh
exit 0
EOF
  chmod +x "$TEST_DIR/mock-docker/docker"
  local bash_bin
  bash_bin="$(command -v bash)"
  run env -i PATH="$TEST_DIR/mock-docker" "$bash_bin" -c 'source ./agy-box-manager && detect_runtime'
  [ "$status" -eq 0 ]
  [ "$output" = "docker" ]
}

@test "Desktop and IceWM launchers use antigravity icon, deduplicated names, no SetupAssistant, and dynamic SDK version lookup" {
  [ -f rootfs/etc/skel/Desktop/Antigravity.desktop ]
  [ ! -e rootfs/etc/skel/Desktop/Antigravity2.desktop ]
  [ ! -e rootfs/etc/skel/Desktop/SetupAssistant.desktop ]
  grep -F 'Name=Google Antigravity' rootfs/etc/skel/Desktop/Antigravity.desktop
  grep -F 'Icon=/usr/share/pixmaps/antigravity.png' rootfs/etc/skel/Desktop/Antigravity.desktop
  refute_grep -F 'system-run' rootfs/etc/skel/Desktop/Antigravity.desktop
  grep -F 'Name=Python SDK & ADK' rootfs/etc/skel/Desktop/AntigravitySDK.desktop
  grep -F 'quick_exec=1' rootfs/etc/skel/.config/libfm/libfm.conf
  grep -F '"/usr/share/pixmaps/antigravity.png" /usr/local/bin/antigravity' rootfs/etc/X11/icewm/menu
  grep -F '"/usr/share/pixmaps/antigravity.png" /usr/local/bin/antigravity' rootfs/etc/X11/icewm/toolbar
  refute_grep -F '"system-run" antigravity' rootfs/etc/X11/icewm/menu
  refute_grep -F '"system-run" antigravity' rootfs/etc/X11/icewm/toolbar
  refute_grep -F 'agy-setup-helper' rootfs/etc/X11/icewm/menu
  refute_grep -F 'agy-setup-helper' rootfs/etc/X11/icewm/toolbar

  for f in rootfs/etc/skel/Desktop/AntigravitySDK.desktop rootfs/etc/X11/icewm/menu rootfs/etc/X11/icewm/toolbar; do
    grep -F "importlib.metadata.version('google-antigravity')" "$f"
    refute_grep -F 'v0.1.0' "$f"
  done
}

@test "antigravity wrapper passes --password-store=basic when isolated or lacking SecretService, and omits when SecretService exists" {
  mock_installer_env
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  [ "$status" -eq 0 ]

  cat <<EOF2 > "$HOME/.local/share/antigravity/antigravity"
#!/bin/bash
echo "ARGS:\$*"
EOF2
  chmod +x "$HOME/.local/share/antigravity/antigravity"

  # 1. Unset DBUS_SESSION_BUS_ADDRESS -> --password-store=basic
  run env -u DBUS_SESSION_BUS_ADDRESS -u AGY_PASSWORD_STORE -u AGY_KEYRING_MODE "$HOME/.local/bin/antigravity" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"--password-store=basic"* ]]

  # 2. AGY_KEYRING_MODE=isolated even when DBUS_SESSION_BUS_ADDRESS is set -> --password-store=basic
  run env DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake" AGY_KEYRING_MODE="isolated" "$HOME/.local/bin/antigravity" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"--password-store=basic"* ]]

  # 3. Host D-Bus with org.freedesktop.secrets -> no --password-store=basic
  create_mock "dbus-send" 'echo "   string \"org.freedesktop.secrets\""; exit 0'
  run env PATH="$MOCK_BIN:$PATH" DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/fake" AGY_KEYRING_MODE="host" "$HOME/.local/bin/antigravity" --version
  [ "$status" -eq 0 ]
  [[ "$output" != *"--password-store=basic"* ]]
}

@test "agy-doctor validates mcp_config.json 0600 permissions and warns on workspace clientSecret literals" {
  local doctor_bin="$BATS_TEST_DIRNAME/../rootfs/usr/local/bin/agy-doctor"
  for tool in agy antigravity adk gwscli google-chrome-stable code zed git; do
    create_mock "$tool" 'exit 0'
  done
  create_mock "python3" 'echo "backend=fail effective=fail"; exit 3'

  mkdir -p "$HOME/.gemini/config" "$TEST_DIR/proj/.agents"
  echo '{"mcpServers":{}}' > "$HOME/.gemini/config/mcp_config.json"
  chmod 0600 "$HOME/.gemini/config/mcp_config.json"

  run bash -c "cd '$TEST_DIR/proj' && '$doctor_bin'"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"[OK] mcp_config:"* ]]
  [[ "$output" != *"[WARN] mcp_config:"* ]]

  chmod 0644 "$HOME/.gemini/config/mcp_config.json"
  echo '{"mcpServers":{"demo":{"oauth":{"clientSecret":"placeholder"}}}}' > "$TEST_DIR/proj/.agents/mcp_config.json"

  run bash -c "cd '$TEST_DIR/proj' && '$doctor_bin'"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"recommend chmod 0600"* ]]
  [[ "$output" == *"contains literal clientSecret"* ]]
}

@test "IceWM and desktop terminal launchers use xfce4-terminal with dark theme and profile.d exports truecolor" {
  grep -F 'ENV LANG=C.UTF-8' Containerfile

  [ -f rootfs/etc/skel/.config/xfce4/terminal/terminalrc ]
  grep -F 'ColorBackground=#1a1b2e' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'ColorForeground=#e0e0e0' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'ColorCursor=#e0e0e0' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'ColorBoldIsBright=TRUE' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'ColorPalette=#24283b;#f7768e;#9ece6a;#e0af68;#7aa2f7;#bb9af7;#7dcfff;#c0caf5;#7f849c;#ff899d;#b9f27c;#ff9e64;#89b4fa;#d2b7ff;#94e2d5;#f0f4ff' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'Encoding=UTF-8' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'FontName=DejaVu Sans Mono 12' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'FontUseSystem=FALSE' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'ScrollingLines=10000' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'MiscDefaultGeometry=110x36' rootfs/etc/skel/.config/xfce4/terminal/terminalrc
  grep -F 'MiscMenubarDefault=FALSE' rootfs/etc/skel/.config/xfce4/terminal/terminalrc

  for xml in \
    rootfs/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-terminal.xml \
    rootfs/etc/skel/.config/xfce4/xfconf/xfce-perchannel-xml/xfce4-terminal.xml; do
    [ -f "$xml" ]
    grep -F 'name="color-background" type="string" value="#1a1b2e"' "$xml"
    grep -F 'name="color-foreground" type="string" value="#e0e0e0"' "$xml"
    grep -F 'name="color-palette" type="string" value="#24283b;#f7768e;#9ece6a;#e0af68;#7aa2f7;#bb9af7;#7dcfff;#c0caf5;#7f849c;#ff899d;#b9f27c;#ff9e64;#89b4fa;#d2b7ff;#94e2d5;#f0f4ff"' "$xml"
    grep -F 'name="font-name" type="string" value="DejaVu Sans Mono 12"' "$xml"
    grep -F 'name="font-use-system" type="bool" value="false"' "$xml"
    grep -F 'name="encoding" type="string" value="UTF-8"' "$xml"
    grep -F 'name="scrolling-lines" type="uint" value="10000"' "$xml"
    grep -F 'name="misc-menubar-default" type="bool" value="false"' "$xml"
  done

  for f in \
    rootfs/etc/X11/icewm/keys \
    rootfs/etc/X11/icewm/menu \
    rootfs/etc/X11/icewm/toolbar \
    rootfs/usr/share/applications/agy-terminal.desktop \
    rootfs/etc/skel/Desktop/Terminal.desktop \
    rootfs/etc/skel/Desktop/AntigravityCLI.desktop \
    rootfs/etc/skel/Desktop/AntigravitySDK.desktop; do
    grep -F 'xfce4-terminal' "$f"
    grep -F -- '--disable-server' "$f"
    refute_grep -E '(^|[[:space:]=])xterm([[:space:]]|$)' "$f"
  done

  grep -F -- '-x agy' rootfs/etc/X11/icewm/menu
  grep -F -- '--hold -x python3 -c' rootfs/etc/X11/icewm/menu
  grep -F -- '-x sh -c "cd && exec agy"' rootfs/etc/skel/Desktop/AntigravityCLI.desktop
  grep -F -- '--hold -x python3 -c' rootfs/etc/skel/Desktop/AntigravitySDK.desktop

  run env TERM=xterm DISPLAY=:99 COLORTERM='' LANG='' LC_ALL='' LC_CTYPE='' sh -c '. ./rootfs/etc/profile.d/agy-toolchain.sh && printf "%s|%s|%s|%s|%s\n" "$TERM" "$COLORTERM" "$LANG" "$LC_ALL" "$LC_CTYPE"'
  [ "$status" -eq 0 ]
  [ "$output" = "xterm-256color|truecolor|C.UTF-8||" ]

  run env TERM=xterm DISPLAY=:99 COLORTERM='' LANG=POSIX LC_ALL=POSIX LC_CTYPE=C sh -c '. ./rootfs/etc/profile.d/agy-toolchain.sh && printf "%s|%s|%s\n" "$LANG" "$LC_ALL" "$LC_CTYPE"'
  [ "$status" -eq 0 ]
  [ "$output" = "C.UTF-8|C.UTF-8|C.UTF-8" ]

  run env TERM=xterm DISPLAY=:99 COLORTERM='' LANG=en_US.UTF-8 LC_ALL='' LC_CTYPE='' sh -c '. ./rootfs/etc/profile.d/agy-toolchain.sh && printf "%s\n" "$LANG"'
  [ "$status" -eq 0 ]
  [ "$output" = "en_US.UTF-8" ]
}

@test "entrypoint.sh validates PUID/PGID >= 1000, prunes .config/gcloud, locks password, and supports AGY_DISABLE_SUDO" {
  create_mock "id" 'echo 0'

  for bad_val in 0 999 -1 abc; do
    run env PUID="$bad_val" PGID=9000 ./rootfs/usr/local/bin/entrypoint.sh true
    [ "$status" -ne 0 ]
    [[ "$output" == *"PUID"* ]]

    run env PUID=9000 PGID="$bad_val" ./rootfs/usr/local/bin/entrypoint.sh true
    [ "$status" -ne 0 ]
    [[ "$output" == *"PGID"* ]]
  done

  grep -F 'passwd -l agyuser' rootfs/usr/local/bin/entrypoint.sh
  refute_grep -F 'agyuser:agyuser' rootfs/usr/local/bin/entrypoint.sh
  grep -F -- '-prune' rootfs/usr/local/bin/entrypoint.sh
  grep -F 'AGY_DISABLE_SUDO' rootfs/usr/local/bin/entrypoint.sh
  grep -F 'AGY_CHOWN_WORKSPACE' rootfs/usr/local/bin/entrypoint.sh
}

@test "install-agent-toolchain.sh never silently overwrites /usr/local/bin/antigravity via sudo" {
  refute_grep -F 'sudo cp -f "$BIN_DIR/antigravity" /usr/local/bin/antigravity' scripts/install-agent-toolchain.sh
  grep -F 'Refusing to overwrite it via sudo' scripts/install-agent-toolchain.sh
}

@test "devcontainer.json is valid JSON, sets remoteUser to agyuser, and pins image by sha256 digest" {
  python3 -m json.tool .devcontainer/devcontainer.json >/dev/null
  grep -F '"remoteUser": "agyuser"' .devcontainer/devcontainer.json
  grep -E '"image":[[:space:]]*"ghcr\.io/wtg-codes/agy-box@sha256:[0-9a-f]{64}"' .devcontainer/devcontainer.json
  refute_grep -F 'ghcr.io/wtg-codes/agy-box:latest' .devcontainer/devcontainer.json
}

@test "antigravity wrapper gates --no-sandbox, resists --password-store substring bypass, and enforces 0700/0600 permissions" {
  mock_installer_env
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  [ "$status" -eq 0 ]
  bash -n "$HOME/.local/bin/antigravity"

  cat <<EOF2 > "$HOME/.local/share/antigravity/antigravity"
#!/bin/bash
echo "ARGS:\$*"
EOF2
  chmod +x "$HOME/.local/share/antigravity/antigravity"

  mkdir -p "$HOME/.config/Antigravity/User/globalStorage"
  chmod 0755 "$HOME" "$HOME/.config" "$HOME/.config/Antigravity"
  : > "$HOME/.config/Antigravity/Cookies"
  : > "$HOME/.config/Antigravity/User/globalStorage/state.vscdb"
  chmod 0644 "$HOME/.config/Antigravity/Cookies" "$HOME/.config/Antigravity/User/globalStorage/state.vscdb"

  # 1. Userns available (unshare exits 0) -> omits --no-sandbox; URL substring does not bypass --password-store=basic
  create_mock "unshare" 'exit 0'
  run env -u DBUS_SESSION_BUS_ADDRESS -u AGY_NO_SANDBOX -u AGY_PASSWORD_STORE -u AGY_KEYRING_MODE PATH="$MOCK_BIN:$ORIGINAL_PATH" \
    "$HOME/.local/bin/antigravity" "https://example.com/?x=--password-store=gnome"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--password-store=basic"* ]]
  [[ "$output" != *"--no-sandbox"* ]]
  [ "$(stat -c %a "$HOME")" = "700" ]
  [ "$(stat -c %a "$HOME/.config")" = "700" ]
  [ "$(stat -c %a "$HOME/.config/Antigravity")" = "700" ]
  [ "$(stat -c %a "$HOME/.config/Antigravity/Cookies")" = "600" ]
  [ "$(stat -c %a "$HOME/.config/Antigravity/User/globalStorage/state.vscdb")" = "600" ]

  # 2. AGY_NO_SANDBOX=true forces --no-sandbox even when userns succeeds
  run env -u DBUS_SESSION_BUS_ADDRESS PATH="$MOCK_BIN:$ORIGINAL_PATH" AGY_NO_SANDBOX=true \
    "$HOME/.local/bin/antigravity" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"--no-sandbox"* ]]

  # 3. Userns unavailable (unshare exits 1) -> adds --no-sandbox unless AGY_NO_SANDBOX=false
  create_mock "unshare" 'exit 1'
  run env -u AGY_NO_SANDBOX -u DBUS_SESSION_BUS_ADDRESS PATH="$MOCK_BIN:$ORIGINAL_PATH" \
    "$HOME/.local/bin/antigravity" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"--no-sandbox"* ]]

  run env -u DBUS_SESSION_BUS_ADDRESS PATH="$MOCK_BIN:$ORIGINAL_PATH" AGY_NO_SANDBOX=false \
    "$HOME/.local/bin/antigravity" --version
  [ "$status" -eq 0 ]
  [[ "$output" != *"--no-sandbox"* ]]

  # 4. Exact --password-store=gnome argument is respected
  run env -u DBUS_SESSION_BUS_ADDRESS PATH="$MOCK_BIN:$ORIGINAL_PATH" \
    "$HOME/.local/bin/antigravity" --password-store=gnome --version
  [ "$status" -eq 0 ]
  [[ "$output" != *"--password-store=basic"* ]]
}

@test "install-agent-toolchain.sh lazy Python bridge avoids global sys.path shadowing while importing google.antigravity" {
  mock_installer_env
  create_mock "id" 'echo 0'

  mkdir -p "$TEST_DIR/usr/local/lib/python3.12/dist-packages"
  sed -e "s|/etc/skel|$TEST_DIR/etc/skel|g" \
      -e "s|/usr/local|$TEST_DIR/usr/local|g" \
      -e "s|/usr/lib/python|$TEST_DIR/usr/lib/python|g" \
      -e "s|/usr/share|$TEST_DIR/usr/share|g" \
      -e "s|/opt|$TEST_DIR/opt|g" \
      ./scripts/install-agent-toolchain.sh > "$TEST_DIR/install-agent-toolchain.sh"
  chmod +x "$TEST_DIR/install-agent-toolchain.sh"

  create_mock "python3" '
    for arg in "$@"; do
      if [[ "$arg" == */opt/agy-python ]]; then
        mkdir -p "$arg/lib/python3.12/site-packages/google/antigravity" "$arg/lib/python3.12/site-packages/google_antigravity-0.1.24.dist-info" "$arg/bin"
        printf "#!/bin/sh\n" > "$arg/bin/python3"
        chmod +x "$arg/bin/python3"
      fi
    done
    exit 0'

  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-toolchain.sh" --system
  [ "$status" -eq 0 ]

  local site_dir="$TEST_DIR/opt/agy-python/lib/python3.12/site-packages"
  printf 'from typing_extensions import Sentinel\nSENTINEL = Sentinel\n' > "$site_dir/google/antigravity/__init__.py"
  printf 'Sentinel = "venv-typing-ext"\n' > "$site_dir/typing_extensions.py"
  printf 'SHADOWED = True\n' > "$site_dir/shadow_trap_mod.py"
  printf 'Metadata-Version: 2.1\nName: google-antigravity\nVersion: 0.1.24\n' > "$site_dir/google_antigravity-0.1.24.dist-info/METADATA"
  printf 'SYS_ONLY = True\n' > "$TEST_DIR/usr/local/lib/python3.12/dist-packages/typing_extensions.py"

  # Run real system python3 (bypassing MOCK_BIN) with the installed lazy bridge
  run env PATH="$ORIGINAL_PATH" PYTHONPATH="$TEST_DIR/usr/local/lib/python3.12/dist-packages" python3 - "$site_dir" <<'PY'
import importlib.metadata, sys
import _agy_toolchain_lazy

site_dir = sys.argv[1]
# 1. /opt/agy-python is NOT on sys.path at startup
assert site_dir not in sys.path, f"unexpected global sys.path entry: {sys.path}"
# 2. Non-google modules in site_dir are NOT importable (zero shadowing)
try:
    import shadow_trap_mod  # noqa: F401
    raise AssertionError("shadow_trap_mod should not be importable before google.antigravity")
except ModuleNotFoundError:
    pass
# 3. importlib.metadata resolves google-antigravity without mutating sys.path
assert importlib.metadata.version("google-antigravity") == "0.1.24"
assert site_dir not in sys.path
# 4. Importing google.antigravity activates site_dir before dist-packages so its deps (e.g. typing_extensions.Sentinel) resolve
import google.antigravity
assert google.antigravity.SENTINEL == "venv-typing-ext"
print("LAZY_BRIDGE_OK")
PY
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"LAZY_BRIDGE_OK"* ]]
}

@test "install-agent-toolchain.sh falls back cleanly with warning when SDK version is bumped ahead of lockfile" {
  mock_installer_env
  cp ./scripts/install-agent-toolchain.sh "$TEST_DIR/bumped-toolchain.sh"
  sed -i 's/google-antigravity==0\.1\.24/google-antigravity==0.99.0/g' "$TEST_DIR/bumped-toolchain.sh"
  chmod +x "$TEST_DIR/bumped-toolchain.sh"

  TMPDIR="$TEST_DIR" run "$TEST_DIR/bumped-toolchain.sh"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARN: hash lockfile targets"* ]]
  grep -F 'pip3 install --user --break-system-packages --no-cache-dir --retries 10 google-antigravity==0.99.0' "$TEST_LOG"
  grep -F 'pip3 install --user --break-system-packages --no-cache-dir --retries 10 google-adk==2.1.0' "$TEST_LOG"
}

@test "install-agent-toolchain.sh rolls back gwscli on smoke check failure and verifies optional GWSCLI_SHA256" {
  mock_installer_env
  create_mock "curl" '
    out=""
    url=""
    while [ $# -gt 0 ]; do
      if [ "$1" = "-o" ]; then out="$2"; shift;
      elif [[ "$1" == https://* || "$1" == http://* ]]; then url="$1"; fi
      shift
    done
    if [ -n "$out" ]; then
      case "$url" in
        */workspace-cli/*/gwscli)
          printf "#!/bin/sh\nexit 1\n" > "$out"
          ;;
        *)
          : > "$out"
          ;;
      esac
    fi
    exit 0'
  TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  [ "$status" -ne 0 ]
  [[ "$output" == *"failed 'gwscli version' smoke check"* ]]
  [ ! -e "$HOME/.local/bin/gwscli" ]
  [ ! -e "$HOME/.local/bin/gwscli.new" ]

  # Verify optional GWSCLI_SHA256 passes hash into sha256sum -c -
  mock_installer_env
  create_mock "sha256sum" '[ ! -t 0 ] && cat >> "$TEST_LOG.sha256" || true; exit 0'
  local fake_sha="aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  GWSCLI_SHA256="$fake_sha" TMPDIR="$TEST_DIR" run ./scripts/install-agent-toolchain.sh
  [ "$status" -eq 0 ]
  grep -F "${fake_sha}  " "$TEST_LOG.sha256"
  [ -x "$HOME/.local/bin/gwscli" ]
}
