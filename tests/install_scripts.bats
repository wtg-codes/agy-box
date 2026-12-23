#!/usr/bin/env bats

setup() {
  export ORIG_PWD="$PWD"
  TEST_DIR="$(mktemp -d)"
  cd "$TEST_DIR"
  MOCK_BIN="$TEST_DIR/bin"

  mkdir -p "$MOCK_BIN"
  mkdir -p "$TEST_DIR/usr/bin"
  mkdir -p "$TEST_DIR/usr/local/bin"
  mkdir -p "$TEST_DIR/usr/local/share"
  mkdir -p "$TEST_DIR/var/lib/apt/lists"
  mkdir -p "$TEST_DIR/etc/apt/sources.list.d"
  mkdir -p "$TEST_DIR/etc/apt/keyrings"
  mkdir -p "$TEST_DIR/etc/xdg/libfm"
  mkdir -p "$TEST_DIR/usr/share/keyrings"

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

  create_mock "curl" '
    out=""
    url=""
    prev=""
    for arg in "$@"; do
      if [ "$prev" = "-o" ]; then
        out="$arg"
      elif [[ "$arg" == https://* || "$arg" == http://* ]]; then
        url="$arg"
      fi
      prev="$arg"
    done
    if [ -n "$out" ]; then
      printf "%s\n" "$url" > "$out"
      exit 0
    fi
    for arg in "$@"; do
      if [[ "$arg" =~ http.*/([^/]+)$ ]]; then
        file="${BASH_REMATCH[1]}"
        if [[ "$file" == "checksums.sha256" ]]; then
          echo "dummyhash  k9s_Linux_amd64.tar.gz" > "$file"
          echo "dummyhash  k9s_Linux_arm64.tar.gz" >> "$file"
        elif [[ "$file" == "kubectl.sha256" ]]; then
          echo "dummyhash" > "$file"
        elif [[ "$file" == "helm-v3.21.0-linux-arm64.tar.gz.sha256" ]]; then
          echo "dummyhash" > "$file"
        else
          touch "$file"
        fi
      fi
    done
    exit 0
  '

  create_mock "sha256sum" '[ ! -t 0 ] && cat >> "$TEST_LOG.sha256" || true; exit 0'
  create_mock "sha512sum" '[ ! -t 0 ] && cat >/dev/null || true; exit 0'

  create_mock "tar" '
    dir="."
    prev=""
    for arg in "$@"; do
      if [ "$prev" = "-C" ]; then
        dir="$arg"
      fi
      prev="$arg"
    done
    if [[ "$*" =~ k9s ]]; then
      mkdir -p "$dir"
      touch "$dir/k9s"
    fi
    if [[ "$*" =~ helm ]]; then
      mkdir -p "$dir/linux-amd64" "$dir/linux-arm64"
      touch "$dir/linux-amd64/helm" "$dir/linux-arm64/helm"
    fi
    if [[ "$*" =~ cli_linux_x64 ]]; then
      mkdir -p /tmp
      touch /tmp/antigravity
    fi
    exit 0
  '

  create_mock "install" 'exit 0'
  create_mock "npm" 'exit 0'
  create_mock "pip3" 'exit 0'
  create_mock "apt-get" 'exit 0'
  create_mock "wget" 'exit 0'
  create_mock "gpg" '
    show_keys=false
    dearmor=false
    out=""
    prev=""
    last_arg=""
    for arg in "$@"; do
      case "$arg" in
        --show-keys) show_keys=true ;;
        --dearmor) dearmor=true ;;
      esac
      if [ "$prev" = "-o" ]; then
        out="$arg"
      fi
      prev="$arg"
      last_arg="$arg"
    done
    if [ "$show_keys" = "true" ] && [ -f "$last_arg" ]; then
      url="$(cat "$last_arg")"
      case "$url" in
        *nodesource*) fpr="6F71F525282841EEDAF851B42F59B5F99B1BE0B4" ;;
        *charm.sh*) fpr="ED927B38BE981E53CA09153D03BBF595D4DFD35C" ;;
        *5301FA4FD93244FBC6F6149982BB6851C64F6880*) fpr="5301FA4FD93244FBC6F6149982BB6851C64F6880" ;;
        *linux_signing_key.pub*) fpr="EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796" ;;
        *microsoft.asc*) fpr="BC528686B50D79E339D3721CEB3E94ADBE1229CF" ;;
        *) fpr="0000000000000000000000000000000000000000" ;;
      esac
      printf "pub:-:4096:1:0000000000000000:0:::-:::scSC::::::23::0:\n"
      printf "fpr:::::::::%s:\n" "$fpr"
      exit 0
    fi
    if [ "$dearmor" = "true" ] && [ -n "$out" ]; then
      : > "$out"
      exit 0
    fi
    [ ! -t 0 ] && cat >/dev/null || true
    exit 0
  '
  create_mock "ln" 'exit 0'
  create_mock "cp" 'exit 0'

  export ORIGINAL_PATH="$PATH"
  export PATH="$MOCK_BIN:$PATH"
}

teardown() {
  export PATH="$ORIGINAL_PATH"
  cd "$ORIG_PWD" || true
  rm -rf "$TEST_DIR"
}

rewrite_deps_script() {
  sed -e "s|/etc/apt|$TEST_DIR/etc/apt|g" \
      -e "s|/etc/xdg|$TEST_DIR/etc/xdg|g" \
      -e "s|/usr/share|$TEST_DIR/usr/share|g" \
      -e "s|/usr/local|$TEST_DIR/usr/local|g" \
      -e "s|/usr/bin|$TEST_DIR/usr/bin|g" \
      -e "s|/var/lib|$TEST_DIR/var/lib|g" \
      "$ORIG_PWD/scripts/install-agent-deps.sh" > "$TEST_DIR/install-agent-deps.sh"
  chmod +x "$TEST_DIR/install-agent-deps.sh"
}

@test "install-tools.sh pins and installs correct versions of kubectl, k9s, and helm" {
  TMPDIR="$TEST_DIR" run "$ORIG_PWD/scripts/install-tools.sh"
  [ "$status" -eq 0 ]

  grep -F -- "--proto =https --tlsv1.2" "$TEST_LOG"
  grep -F 'https://dl.k8s.io/release/v1.36.1/bin/linux/amd64/kubectl' "$TEST_LOG"
  grep -F 'https://github.com/derailed/k9s/releases/download/v0.50.18/k9s_Linux_amd64.tar.gz' "$TEST_LOG"
  ! grep -F 'checksums.sha256' "$TEST_LOG" || return 1
  grep -F '0b697ed4aa80997f7de4deeed6f1fba73df191b28bf691b1f28d2f45fa2a9e9b  ' "$TEST_LOG.sha256"
  grep -F 'https://get.helm.sh/helm-v3.21.0-linux-amd64.tar.gz' "$TEST_LOG"
  grep -F 'sha256sum -c -' "$TEST_LOG"
  grep -F 'tar --no-same-owner --no-same-permissions -xzf' "$TEST_LOG"
}

@test "install-tools.sh aborts before extracting k9s when sha256 verification fails" {
  create_mock "sha256sum" '
    input="$(cat)"
    if [[ "$input" == *"k9s_Linux_"* ]]; then
      exit 1
    fi
    exit 0
  '

  TMPDIR="$TEST_DIR" run "$ORIG_PWD/scripts/install-tools.sh"
  [ "$status" -ne 0 ]
  grep -F 'https://github.com/derailed/k9s/releases/download/v0.50.18/k9s_Linux_amd64.tar.gz' "$TEST_LOG"
  ! grep -F 'tar --no-same-owner --no-same-permissions -xzf' "$TEST_LOG" || return 1
  [ -z "$(find "$TEST_DIR" -maxdepth 1 -name 'agy-tools.*')" ]
}

@test "install-agent-deps.sh installs gum, chrome, vs code, and zed with APT GPG verification and hardened downloads" {
  create_mock "mv" 'exit 0'
  create_mock "chmod" 'exit 0'
  create_mock "mkdir" 'exit 0'

  touch "$TEST_DIR/usr/bin/google-chrome-stable"
  touch "$TEST_DIR/usr/bin/code"
  rewrite_deps_script

  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-deps.sh"
  [ "$status" -eq 0 ]

  grep -F 'dbus-x11' "$TEST_LOG"
  grep -F 'xfce4-terminal' "$TEST_LOG"
  grep -F 'fonts-dejavu-core' "$TEST_LOG"
  ! grep -F 'python3-keyrings.alt' "$TEST_LOG"
  ! grep -E '^wget ' "$TEST_LOG" || return 1
  grep -F -- '--proto =https --tlsv1.2' "$TEST_LOG"
  grep -F -- '--max-time 120' "$TEST_LOG"
  grep -F -- '--max-time 300' "$TEST_LOG"
  grep -F 'gpg --batch --show-keys --with-colons' "$TEST_LOG"
  grep -F 'quick_exec=1' "$TEST_DIR/etc/xdg/libfm/libfm.conf"
  grep -F -- '--password-store=basic' "$TEST_DIR/usr/bin/google-chrome-stable"
  grep -F -- '--reply-timeout=1500' "$TEST_DIR/usr/bin/google-chrome-stable"
  grep -F -- '--password-store=basic' "$TEST_DIR/usr/bin/code"
  grep -F -- '--reply-timeout=1500' "$TEST_DIR/usr/bin/code"
  bash -n "$TEST_DIR/usr/bin/google-chrome-stable"
  bash -n "$TEST_DIR/usr/bin/code"
  grep -F "signed-by=$TEST_DIR/etc/apt/keyrings/googlechrome-linux-keyring.gpg" "$TEST_DIR/etc/apt/sources.list.d/google.list"
  ! grep -F '/usr/share/keyrings/googlechrome-linux-keyring.gpg' "$TEST_DIR/etc/apt/sources.list.d/google.list" || return 1
  grep -F 'apt-get install -y --no-install-recommends gum=0.17.0' "$TEST_LOG"
  grep -F 'apt-get install -y --no-install-recommends google-chrome-stable' "$TEST_LOG"
  grep -F 'apt-get install -y --no-install-recommends code' "$TEST_LOG"
  grep -F 'https://packages.microsoft.com/keys/microsoft.asc' "$TEST_LOG"
  grep -F 'https://packages.microsoft.com/repos/code stable main' "$TEST_DIR/etc/apt/sources.list.d/vscode.list"
  grep -F 'https://github.com/zed-industries/zed/releases/download/v1.33.0/zed-linux-x86_64.tar.gz' "$TEST_LOG"
  ! grep -F 'releases/latest' "$TEST_LOG" || return 1
  grep -F 'sha256sum -c -' "$TEST_LOG"
  grep -F '6faf1458d6b77315b9db8d1e5d2ce8d38bf0b0ed31b70d546abc040760da3eba  ' "$TEST_LOG.sha256"
  grep -F 'zed-linux-x86_64.' "$TEST_LOG.sha256"
  grep -F 'tar --no-same-owner --no-same-permissions -xzf' "$TEST_LOG"
}

@test "install-agent-deps.sh on arm64 installs chromium, code arm64, and zed aarch64" {
  create_mock "mv" 'exit 0'
  create_mock "chmod" 'exit 0'
  create_mock "mkdir" 'exit 0'

  touch "$TEST_DIR/usr/bin/google-chrome-stable"
  touch "$TEST_DIR/usr/bin/code"
  rewrite_deps_script

  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-deps.sh" arm64
  [ "$status" -eq 0 ]

  grep -F 'dbus-x11' "$TEST_LOG"
  grep -F 'xfce4-terminal' "$TEST_LOG"
  grep -F 'fonts-dejavu-core' "$TEST_LOG"
  ! grep -F 'python3-keyrings.alt' "$TEST_LOG"
  grep -F 'quick_exec=1' "$TEST_DIR/etc/xdg/libfm/libfm.conf"
  grep -F -- '--password-store=basic' "$TEST_DIR/usr/bin/google-chrome-stable"
  grep -F -- '--reply-timeout=1500' "$TEST_DIR/usr/bin/google-chrome-stable"
  grep -F -- '--password-store=basic' "$TEST_DIR/usr/bin/code"
  bash -n "$TEST_DIR/usr/bin/google-chrome-stable"
  bash -n "$TEST_DIR/usr/bin/code"
  grep -F 'apt-get install -y --no-install-recommends gum=0.17.0' "$TEST_LOG"
  grep -E 'apt-get install -y --no-install-recommends chromium' "$TEST_LOG"
  grep -F 'https://ppa.launchpadcontent.net/xtradeb/apps/ubuntu' "$TEST_DIR/etc/apt/sources.list.d/xtradeb.list"
  ! grep -F 'http://ppa.launchpad.net' "$TEST_DIR/etc/apt/sources.list.d/xtradeb.list" || return 1
  grep -F 'apt-get install -y --no-install-recommends code' "$TEST_LOG"
  grep -F 'https://github.com/zed-industries/zed/releases/download/v1.33.0/zed-linux-aarch64.tar.gz' "$TEST_LOG"
  ! grep -F 'releases/latest' "$TEST_LOG" || return 1
  grep -F 'sha256sum -c -' "$TEST_LOG"
  grep -F 'c5070589df922cdad12f247d2da66229a79baf648961171fcf6bd4e5b463158f  ' "$TEST_LOG.sha256"
  grep -F 'zed-linux-aarch64.' "$TEST_LOG.sha256"
  grep -F 'tar --no-same-owner --no-same-permissions -xzf' "$TEST_LOG"
}

@test "install-agent-deps.sh aborts when an APT GPG primary key fingerprint mismatches" {
  create_mock "mv" 'exit 0'
  create_mock "chmod" 'exit 0'
  create_mock "mkdir" 'exit 0'
  create_mock "gpg" '
    printf "pub:-:4096:1:DEADBEEFDEADBEEF:0:::-:::scSC::::::23::0:\n"
    printf "fpr:::::::::DEADBEEFDEADBEEFDEADBEEFDEADBEEFDEADBEEF:\n"
    exit 0
  '

  touch "$TEST_DIR/usr/bin/google-chrome-stable"
  touch "$TEST_DIR/usr/bin/code"
  rewrite_deps_script

  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-deps.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"GPG primary fingerprint mismatch"* ]]
  ! grep -F 'apt-get install -y --no-install-recommends nodejs' "$TEST_LOG" || return 1
}

@test "install-agent-deps.sh aborts before extracting zed when sha256 verification fails" {
  create_mock "mv" 'exit 0'
  create_mock "chmod" 'exit 0'
  create_mock "mkdir" 'exit 0'
  create_mock "sha256sum" '[ ! -t 0 ] && cat >/dev/null || true; exit 1'

  touch "$TEST_DIR/usr/bin/google-chrome-stable"
  touch "$TEST_DIR/usr/bin/code"
  rewrite_deps_script

  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-deps.sh"
  [ "$status" -ne 0 ]
  grep -F 'https://github.com/zed-industries/zed/releases/download/v1.33.0/zed-linux-x86_64.tar.gz' "$TEST_LOG"
  ! grep -F 'tar --no-same-owner --no-same-permissions -xzf' "$TEST_LOG" || return 1
  [ -z "$(find "$TEST_DIR" -maxdepth 1 -name 'zed-linux-*.tar.gz')" ]
}

@test "Chrome and VS Code wrappers gate --no-sandbox, prevent --password-store substring bypass, and enforce 0700/0600 permissions" {
  touch "$TEST_DIR/usr/bin/google-chrome-stable"
  touch "$TEST_DIR/usr/bin/code"
  touch "$TEST_DIR/usr/local/bin/zed"
  rewrite_deps_script

  TMPDIR="$TEST_DIR" run "$TEST_DIR/install-agent-deps.sh"
  [ "$status" -eq 0 ]

  cat <<'EOF2' > "$TEST_DIR/usr/bin/google-chrome-stable.orig"
#!/bin/bash
echo "ARGS:$*"
EOF2
  chmod +x "$TEST_DIR/usr/bin/google-chrome-stable.orig"
  cat <<'EOF2' > "$TEST_DIR/usr/bin/code.orig"
#!/bin/bash
echo "ARGS:$*"
EOF2
  chmod +x "$TEST_DIR/usr/bin/code.orig"

  local wrap_home="$TEST_DIR/wrap-home"
  mkdir -p "$wrap_home/.config/google-chrome/Default" "$wrap_home/.config/Code/User/globalStorage"
  chmod 0755 "$wrap_home" "$wrap_home/.config" "$wrap_home/.config/google-chrome" "$wrap_home/.config/Code"
  : > "$wrap_home/.config/google-chrome/Default/Login Data"
  : > "$wrap_home/.config/Code/User/globalStorage/state.vscdb"
  chmod 0644 "$wrap_home/.config/google-chrome/Default/Login Data" "$wrap_home/.config/Code/User/globalStorage/state.vscdb"

  create_mock "id" 'echo 1000'
  create_mock "unshare" 'exit 0'

  # 1. When userns is available (unshare exits 0), --no-sandbox is omitted; URL substring cannot bypass --password-store=basic
  run env -u DBUS_SESSION_BUS_ADDRESS -u AGY_NO_SANDBOX -u AGY_PASSWORD_STORE -u AGY_KEYRING_MODE HOME="$wrap_home" PATH="$MOCK_BIN:$ORIGINAL_PATH" \
    "$TEST_DIR/usr/bin/google-chrome-stable" "https://example.com/?q=--password-store=gnome"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--password-store=basic"* ]]
  [[ "$output" != *"--no-sandbox"* ]]
  [ "$(stat -c %a "$wrap_home")" = "700" ]
  [ "$(stat -c %a "$wrap_home/.config")" = "700" ]
  [ "$(stat -c %a "$wrap_home/.config/google-chrome")" = "700" ]
  [ "$(stat -c %a "$wrap_home/.config/google-chrome/Default/Login Data")" = "600" ]

  # 2. AGY_NO_SANDBOX=true forces --no-sandbox even when userns is available
  run env -u DBUS_SESSION_BUS_ADDRESS HOME="$wrap_home" PATH="$MOCK_BIN:$ORIGINAL_PATH" AGY_NO_SANDBOX=true \
    "$TEST_DIR/usr/bin/code" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"--no-sandbox"* ]]
  [[ "$output" == *"--password-store=basic"* ]]
  [ "$(stat -c %a "$wrap_home/.config/Code")" = "700" ]
  [ "$(stat -c %a "$wrap_home/.config/Code/User/globalStorage/state.vscdb")" = "600" ]

  # 3. When userns probe fails (unshare exits 1), --no-sandbox is automatically enabled unless AGY_NO_SANDBOX=false
  create_mock "unshare" 'exit 1'
  run env -u AGY_NO_SANDBOX -u DBUS_SESSION_BUS_ADDRESS HOME="$wrap_home" PATH="$MOCK_BIN:$ORIGINAL_PATH" \
    "$TEST_DIR/usr/bin/google-chrome-stable" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"--no-sandbox"* ]]

  run env -u DBUS_SESSION_BUS_ADDRESS HOME="$wrap_home" PATH="$MOCK_BIN:$ORIGINAL_PATH" AGY_NO_SANDBOX=false \
    "$TEST_DIR/usr/bin/google-chrome-stable" --version
  [ "$status" -eq 0 ]
  [[ "$output" != *"--no-sandbox"* ]]

  # 4. Exact --password-store=gnome argument is respected (no --password-store=basic added)
  run env -u DBUS_SESSION_BUS_ADDRESS HOME="$wrap_home" PATH="$MOCK_BIN:$ORIGINAL_PATH" \
    "$TEST_DIR/usr/bin/google-chrome-stable" --password-store=gnome --version
  [ "$status" -eq 0 ]
  [[ "$output" != *"--password-store=basic"* ]]

  # 5. Positional argument after -- cannot bypass --password-store=basic
  run env -u DBUS_SESSION_BUS_ADDRESS HOME="$wrap_home" PATH="$MOCK_BIN:$ORIGINAL_PATH" \
    "$TEST_DIR/usr/bin/code" -- --password-store=gnome
  [ "$status" -eq 0 ]
  [[ "$output" == *"--password-store=basic"* ]]
}

@test "install-tools.sh on arm64 fetches and installs arm64 versions" {
  TMPDIR="$TEST_DIR" run "$ORIG_PWD/scripts/install-tools.sh" arm64
  [ "$status" -eq 0 ]

  grep -F -- "--proto =https --tlsv1.2" "$TEST_LOG"
  grep -F 'https://dl.k8s.io/release/v1.36.1/bin/linux/arm64/kubectl' "$TEST_LOG"
  grep -F 'https://github.com/derailed/k9s/releases/download/v0.50.18/k9s_Linux_arm64.tar.gz' "$TEST_LOG"
  ! grep -F 'checksums.sha256' "$TEST_LOG" || return 1
  grep -F 'd3dcc051d6be26ee911c00f583412802ebe203a189e51bc079332cb410c83b38  ' "$TEST_LOG.sha256"
  grep -F 'https://get.helm.sh/helm-v3.21.0-linux-arm64.tar.gz' "$TEST_LOG"
  grep -F 'tar --no-same-owner --no-same-permissions -xzf' "$TEST_LOG"
}

@test "agy-doctor --help and --version work and agy-install-ide is removed" {
  [ ! -e "$ORIG_PWD/rootfs/usr/local/bin/agy-install-ide" ]
  run "$ORIG_PWD/rootfs/usr/local/bin/agy-doctor" --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"Usage: agy-doctor"* ]]

  run "$ORIG_PWD/rootfs/usr/local/bin/agy-doctor" --version
  [ "$status" -eq 0 ]
  [[ "$output" == *"agy-doctor version 0.8.0"* ]]
}
