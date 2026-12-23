#!/usr/bin/env bats
# Regression tests for runtime security & config alignment (#61, #62, #73):
#   - #61: loopback-only VDI bind default, --expose-vdi opt-in, validation, agy-vdi --bind / AGY_VDI_BIND
#   - #62: opt-in workstation SSH-agent forwarding; AGY_PROFILE_SEEDING="false" never exposes SSH_AUTH_SOCK
#   - #73: mode-aware AGY_KEYRING_MODE defaults, removal of dead vars, docs-vs-manager drift guard

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export AGY_LOG_DIR="$HOME/.config/agy-box/logs"
  mkdir -p "$HOME/.config/agy-box"
  MOCK_BIN="$TEST_DIR/bin"
  mkdir -p "$MOCK_BIN"

  create_mock() {
    local cmd="$1"
    local code="$2"
    cat <<EOF2 > "$MOCK_BIN/$cmd"
#!/bin/bash
$code
EOF2
    chmod +x "$MOCK_BIN/$cmd"
  }

  create_mock "ss" 'exit 0'
  create_mock "curl" 'exit 1'

  # Create a real Unix domain socket path for SSH_AUTH_SOCK tests
  FAKE_SOCK="$TEST_DIR/ssh-agent.sock"
  python3 -c "import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1)" "$FAKE_SOCK" &
  SOCK_PID=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    [ -S "$FAKE_SOCK" ] && break
    sleep 0.1
  done

  export ORIGINAL_PATH="$PATH"
  export ORIGINAL_HOME="$HOME"
  export PATH="$MOCK_BIN:$PATH"
}

teardown() {
  kill "$SOCK_PID" 2>/dev/null || true
  wait "$SOCK_PID" 2>/dev/null || true
  export PATH="$ORIGINAL_PATH"
  export HOME="$ORIGINAL_HOME"
  unset AGY_LOG_DIR
  chmod -R u+w "$TEST_DIR" 2>/dev/null || true
  rm -rf "$TEST_DIR" 2>/dev/null || true
}

@test "#61: sandbox install binds VDI to 127.0.0.1 by default and supports --expose-vdi and AGY_VDI_BIND" {
  local mock_log="$TEST_DIR/vdi_bind.log"
  create_mock "podman" "echo \"podman \$*\" >> '$mock_log'; exit 0"

  # Default loopback bind
  run ./agy-box-manager install -n agy-box-loop -y --no-enter
  [ "$status" -eq 0 ]
  run grep -F -- "-p 127.0.0.1:6080:6080" "$mock_log"
  [ "$status" -eq 0 ]

  # Explicit --expose-vdi opts into 0.0.0.0 with warning
  : > "$mock_log"
  run ./agy-box-manager install -n agy-box-exp --expose-vdi -y --no-enter
  [ "$status" -eq 0 ]
  [[ "$output" == *"Exposing unauthenticated noVNC VDI on 0.0.0.0:6080"* ]]
  run grep -F -- "-p 0.0.0.0:6080:6080" "$mock_log"
  [ "$status" -eq 0 ]

  # AGY_VDI_BIND in config.env
  : > "$mock_log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_VDI_BIND="0.0.0.0"\n' > "$HOME/.config/agy-box/config.env"
  run ./agy-box-manager install -n agy-box-cfgbind -y --no-enter
  [ "$status" -eq 0 ]
  [[ "$output" == *"Exposing unauthenticated noVNC VDI on 0.0.0.0:6080"* ]]
  run grep -F -- "-p 0.0.0.0:6080:6080" "$mock_log"
  [ "$status" -eq 0 ]

  # IPv6 loopback formatting
  : > "$mock_log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_VDI_BIND="::1"\n' > "$HOME/.config/agy-box/config.env"
  run ./agy-box-manager install -n agy-box-ipv6 -y --no-enter
  [ "$status" -eq 0 ]
  run grep -F -- "-p [::1]:6080:6080" "$mock_log"
  [ "$status" -eq 0 ]

  # Invalid bind address fails loudly without calling podman run
  : > "$mock_log"
  run ./agy-box-manager install -n agy-box-badbind --vdi-bind "999.0.0.1" -y --no-enter
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid VDI bind address"* ]]
  run grep -F "podman run" "$mock_log"
  [ "$status" -ne 0 ]
}

@test "#61: cmd_desktop passes --bind 127.0.0.1 for workstation default, 0.0.0.0 on --expose-vdi, and 0.0.0.0 inside sandbox" {
  local mock_log="$TEST_DIR/desktop_bind.log"
  create_mock "distrobox" 'exit 0'
  create_mock "podman" '
echo "podman $*" >> "'"$mock_log"'"
if [ "$1" = "ps" ]; then echo "agy-box-ws";
elif [ "$1" = "inspect" ] && [[ "$*" == *"manager"* ]]; then echo "distrobox";
elif [ "$1" = "inspect" ] && [[ "$*" == *"State.Running"* ]]; then echo "true";
elif [ "$1" = "exec" ] && [[ "$*" == *"pgrep"* ]]; then [ -f "'"$TEST_DIR"'/ws_up" ] && exit 0 || exit 1;
elif [ "$1" = "exec" ] && [ "$2" = "-d" ]; then touch "'"$TEST_DIR"'/ws_up";
fi
exit 0
'
  # Workstation default loopback
  run ./agy-box-manager desktop agy-box-ws --detach
  [ "$status" -eq 0 ]
  run grep -F -- "--bind 127.0.0.1" "$mock_log"
  [ "$status" -eq 0 ]

  # Workstation --expose-vdi
  : > "$mock_log"
  rm -f "$TEST_DIR/ws_up"
  run ./agy-box-manager desktop agy-box-ws --expose-vdi --detach
  [ "$status" -eq 0 ]
  [[ "$output" == *"Exposing unauthenticated noVNC VDI on 0.0.0.0:6080"* ]]
  run grep -F -- "--bind 0.0.0.0" "$mock_log"
  [ "$status" -eq 0 ]

  # Sandbox passes --bind 0.0.0.0 inside container namespace (host publish is already 127.0.0.1)
  : > "$mock_log"
  create_mock "podman" "echo \"podman \$*\" >> '$mock_log'; if [ \"\$1\" = \"ps\" ]; then echo \"agy-box-sb\"; fi; exit 0"
  run ./agy-box-manager desktop agy-box-sb --detach
  [ "$status" -eq 0 ]
  run grep -F -- "-p 6080 --bind 0.0.0.0" "$mock_log"
  [ "$status" -eq 0 ]
}

@test "#61: agy-vdi defaults to 127.0.0.1, honors --bind and AGY_VDI_BIND, and rejects invalid addresses" {
  ln -sf "$(command -v bash)" "$MOCK_BIN/bash"
  ln -sf "$(command -v date)" "$MOCK_BIN/date"
  ln -sf "$(command -v mkdir)" "$MOCK_BIN/mkdir"
  ln -sf "$(command -v touch)" "$MOCK_BIN/touch"
  ln -sf "$(command -v ln)" "$MOCK_BIN/ln"
  ln -sf "$(command -v rm)" "$MOCK_BIN/rm"

  # Help advertises --bind
  run ./rootfs/usr/local/bin/agy-vdi --help
  [ "$status" -eq 0 ]
  [[ "$output" == *"--bind"* ]]

  # Invalid --bind fails loudly before dependency checks
  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi --bind "not-an-ip"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid bind address"* ]]

  # Invalid AGY_VDI_BIND fails loudly
  run env AGY_LOG_DISABLED=1 AGY_VDI_BIND="0.0.0.0;id" ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid bind address"* ]]

  # Valid loopback default logs bind=127.0.0.1
  PATH="$MOCK_BIN" AGY_VDI_COMPAT_LOG="$TEST_DIR/compat.log" \
    run ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -ne 0 ]
  grep -q "bind=127.0.0.1" "$HOME/.local/state/agy-box/vdi.log"

  # Explicit --bind overrides env var
  : > "$HOME/.local/state/agy-box/vdi.log"
  PATH="$MOCK_BIN" AGY_VDI_BIND="127.0.0.1" AGY_VDI_COMPAT_LOG="$TEST_DIR/compat.log" \
    run ./rootfs/usr/local/bin/agy-vdi --bind 0.0.0.0
  [ "$status" -ne 0 ]
  grep -q "bind=0.0.0.0" "$HOME/.local/state/agy-box/vdi.log"

  # IPv6 bind accepted
  : > "$HOME/.local/state/agy-box/vdi.log"
  PATH="$MOCK_BIN" AGY_VDI_COMPAT_LOG="$TEST_DIR/compat.log" \
    run ./rootfs/usr/local/bin/agy-vdi --bind ::1
  [ "$status" -ne 0 ]
  grep -q "bind=::1" "$HOME/.local/state/agy-box/vdi.log"

  # Non-loopback default helper + websockify listen formatting check
  run bash -c 'grep -q '\''websockify --web /usr/share/novnc/ .*"${LISTEN_ADDR}"'\'' ./rootfs/usr/local/bin/agy-vdi'
  [ "$status" -eq 0 ]
  run bash -c 'grep -q "is_loopback_bind \"\$BIND_ADDR\"" ./rootfs/usr/local/bin/agy-vdi'
  [ "$status" -eq 0 ]
  run bash -c 'grep -q "bound to loopback" ./rootfs/usr/local/bin/agy-vdi'
  [ "$status" -eq 0 ]
}

@test "#62: workstation SSH_AUTH_SOCK is never mounted by default or when AGY_PROFILE_SEEDING=false" {
  local mock_log="$TEST_DIR/ssh_agent.log"
  create_mock "podman" "echo \"podman \$*\" >> '$mock_log'; exit 0"
  create_mock "distrobox" "echo \"distrobox \$*\" >> '$mock_log'; exit 0"

  # 1. Default config (AGY_FORWARD_SSH_AGENT=false, AGY_PROFILE_SEEDING=false)
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager install -n agy-box-ws1 --mode workstation -y --no-enter
  [ "$status" -eq 0 ]
  run grep -F "ssh-agent" "$mock_log"
  [ "$status" -ne 0 ]

  # 2. AGY_FORWARD_SSH_AGENT=true with AGY_PROFILE_SEEDING=false MUST NOT mount
  : > "$mock_log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_PROFILE_SEEDING="false"\nAGY_FORWARD_SSH_AGENT="true"\n' > "$HOME/.config/agy-box/config.env"
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager install -n agy-box-ws2 --mode workstation -y --no-enter
  [ "$status" -eq 0 ]
  [[ "$output" == *"SSH agent forwarding skipped"* ]]
  run grep -F "ssh-agent" "$mock_log"
  [ "$status" -ne 0 ]

  # 3. --forward-ssh-agent CLI flag with AGY_PROFILE_SEEDING=false MUST NOT mount
  : > "$mock_log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_PROFILE_SEEDING="false"\n' > "$HOME/.config/agy-box/config.env"
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager install -n agy-box-ws3 --mode workstation --forward-ssh-agent -y --no-enter
  [ "$status" -eq 0 ]
  [[ "$output" == *"SSH agent forwarding skipped"* ]]
  run grep -F "ssh-agent" "$mock_log"
  [ "$status" -ne 0 ]

  # 4. Opt-in: AGY_PROFILE_SEEDING=true + --forward-ssh-agent mounts socket
  : > "$mock_log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_PROFILE_SEEDING="true"\nAGY_FORWARD_SSH_AGENT="false"\n' > "$HOME/.config/agy-box/config.env"
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager install -n agy-box-ws4 --mode workstation --forward-ssh-agent -y --no-enter
  [ "$status" -eq 0 ]
  run grep -F -- "-v $FAKE_SOCK:/run/ssh-agent -e SSH_AUTH_SOCK=/run/ssh-agent" "$mock_log"
  [ "$status" -eq 0 ]

  # 5. Opt-in: AGY_PROFILE_SEEDING=true + AGY_FORWARD_SSH_AGENT=true mounts socket
  : > "$mock_log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_PROFILE_SEEDING="true"\nAGY_FORWARD_SSH_AGENT="true"\n' > "$HOME/.config/agy-box/config.env"
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager install -n agy-box-ws5 --mode workstation -y --no-enter
  [ "$status" -eq 0 ]
  run grep -F -- "-v $FAKE_SOCK:/run/ssh-agent -e SSH_AUTH_SOCK=/run/ssh-agent" "$mock_log"
  [ "$status" -eq 0 ]
}

@test "#62: cmd_desktop workstation only forwards SSH_AUTH_SOCK when opted in and AGY_PROFILE_SEEDING=true" {
  local ws_log="$TEST_DIR/desktop_ssh.log"
  create_mock "distrobox" 'exit 0'
  create_mock "podman" '
echo "podman $*" >> "'"$ws_log"'"
if [ "$1" = "ps" ]; then echo "agy-box-ws";
elif [ "$1" = "inspect" ] && [[ "$*" == *"manager"* ]]; then echo "distrobox";
elif [ "$1" = "inspect" ] && [[ "$*" == *"State.Running"* ]]; then echo "true";
elif [ "$1" = "exec" ] && [[ "$*" == *"pgrep"* ]]; then [ -f "'"$TEST_DIR"'/ws_ssh_up" ] && exit 0 || exit 1;
elif [ "$1" = "exec" ] && [ "$2" = "-d" ]; then touch "'"$TEST_DIR"'/ws_ssh_up";
fi
exit 0
'
  # Default host keyring without AGY_FORWARD_SSH_AGENT -> no SSH_AUTH_SOCK
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_KEYRING_MODE="host"\nAGY_PROFILE_SEEDING="false"\nAGY_FORWARD_SSH_AGENT="false"\n' > "$HOME/.config/agy-box/config.env"
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager desktop agy-box-ws --detach
  [ "$status" -eq 0 ]
  run grep -F "SSH_AUTH_SOCK" "$ws_log"
  [ "$status" -ne 0 ]

  # Opted in with AGY_PROFILE_SEEDING=false -> still no SSH_AUTH_SOCK
  : > "$ws_log"
  rm -f "$TEST_DIR/ws_ssh_up"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_KEYRING_MODE="host"\nAGY_PROFILE_SEEDING="false"\nAGY_FORWARD_SSH_AGENT="true"\n' > "$HOME/.config/agy-box/config.env"
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager desktop agy-box-ws --detach
  [ "$status" -eq 0 ]
  run grep -F "SSH_AUTH_SOCK" "$ws_log"
  [ "$status" -ne 0 ]

  # Opted in with AGY_PROFILE_SEEDING=true -> forwards SSH_AUTH_SOCK
  : > "$ws_log"
  rm -f "$TEST_DIR/ws_ssh_up"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_KEYRING_MODE="host"\nAGY_PROFILE_SEEDING="true"\nAGY_FORWARD_SSH_AGENT="true"\n' > "$HOME/.config/agy-box/config.env"
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager desktop agy-box-ws --detach
  [ "$status" -eq 0 ]
  run grep -F "SSH_AUTH_SOCK" "$ws_log"
  [ "$status" -eq 0 ]
}

@test "#73: AGY_KEYRING_MODE defaults are mode-aware and respect explicit overrides" {
  # Sandbox default (omitted from config.env) -> isolated
  printf 'AGY_DEFAULT_MODE="sandbox"\n' > "$HOME/.config/agy-box/config.env"
  run bash -c 'source ./agy-box-manager && load_config && echo "$AGY_KEYRING_MODE"'
  [ "$status" -eq 0 ]
  [ "$output" = "isolated" ]

  # Workstation default (omitted from config.env) -> host
  printf 'AGY_DEFAULT_MODE="workstation"\n' > "$HOME/.config/agy-box/config.env"
  run bash -c 'source ./agy-box-manager && load_config && echo "$AGY_KEYRING_MODE"'
  [ "$status" -eq 0 ]
  [ "$output" = "host" ]

  # Explicit override preserved in both modes
  printf 'AGY_DEFAULT_MODE="workstation"\nAGY_KEYRING_MODE="isolated"\n' > "$HOME/.config/agy-box/config.env"
  run bash -c 'source ./agy-box-manager && load_config && echo "$AGY_KEYRING_MODE"'
  [ "$status" -eq 0 ]
  [ "$output" = "isolated" ]

  printf 'AGY_DEFAULT_MODE="sandbox"\nAGY_KEYRING_MODE="host"\n' > "$HOME/.config/agy-box/config.env"
  run bash -c 'source ./agy-box-manager && load_config && echo "$AGY_KEYRING_MODE"'
  [ "$status" -eq 0 ]
  [ "$output" = "host" ]
}

@test "#73: unused config variables are removed and every documented AGY_* config var is used in agy-box-manager" {
  # Dead vars must not appear in manager or settings reference
  run grep -E '\b(AGY_AUTH_METHOD|AGY_DEFAULT_IDE|AGY_TELEMETRY)\b' ./agy-box-manager ./docs/settings-reference.md
  [ "$status" -ne 0 ]

  # Extract every AGY_* variable listed in docs/settings-reference.md §6 schema table
  local vars
  vars=$(awk '/^## 6\./{in_s6=1} /^## 7\./{in_s6=0} in_s6 && /^\| `AGY_[A-Z0-9_]+` \|/{match($0, /AGY_[A-Z0-9_]+/); print substr($0, RSTART, RLENGTH)}' ./docs/settings-reference.md)
  [ -n "$vars" ]

  # Strip write_config_file() and load_config() bodies so only real runtime consumers count
  local mgr_body
  mgr_body=$(awk '
    /^write_config_file\(\)/ { skip=1 }
    /^load_config\(\)/       { skip=1 }
    skip && /^\}$/           { skip=0; next }
    !skip                    { print }
  ' ./agy-box-manager)

  local var
  for var in $vars; do
    if ! printf '%s\n' "$mgr_body" | grep -qE "\b${var}\b"; then
      echo "Documented config variable '$var' is never used outside write_config_file/load_config in agy-box-manager"
      return 1
    fi
  done
}

@test "#89: validate_box_name rejects traversal/slashes/leading dash and purge_box_home enforces containment" {
  local outside="$TEST_DIR/outside-dir"
  mkdir -p "$outside"
  echo "keep" > "$outside/keep.txt"
  create_mock "podman" 'exit 0'

  for bad in "../evil" "a/b" "-dash" ".dot" "a..b" "bad name" "$(printf 'a%.0s' {1..65})"; do
    run bash -c 'source ./agy-box-manager && get_box_home "$1"' _ "$bad"
    [ "$status" -ne 0 ]
  done

  run ./agy-box-manager clean "../evil" --purge -y
  [ "$status" -ne 0 ]
  run ./agy-box-manager logs "../evil"
  [ "$status" -ne 0 ]

  run bash -c 'source ./agy-box-manager && purge_box_home "$1"' _ "$outside"
  [ "$status" -ne 0 ]
  [ -f "$outside/keep.txt" ]

  for bad_home in "$HOME" "/" "/etc" "/etc/sub" "/usr" "/var" "/home" "/tmp" "/root" "/opt"; do
    run ./agy-box-manager install -n agy-box-badhome --home "$bad_home" -y --no-enter
    [ "$status" -ne 0 ]
  done
}

@test "#90: agy-vdi validates WEB_PORT/DISPLAY_PORT, drops compat symlink, and scopes X11 cleanup" {
  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi -p 80
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid web port"* ]]
  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi -p 70000
  [ "$status" -ne 0 ]
  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi -p 5990
  [ "$status" -ne 0 ]
  [[ "$output" == *"out of safe range"* ]]
  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi -p "6080;id"
  [ "$status" -ne 0 ]

  run grep -qF 'VDI_COMPAT_LOG' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -ne 0 ]
  run grep -qF 'mktemp -d "${TMPDIR:-/tmp}/agy-runtime.XXXXXX"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]

  run bash -c 'source ./agy-box-manager && _vdi_cleanup_sh stop 105'
  [ "$status" -eq 0 ]
  [[ "$output" != *".X*-lock"* ]]
  [[ "$output" != *"X*"* ]]
  [[ "$output" == *"/tmp/.X105-lock"* ]]
  [[ "$output" == *"/tmp/.X11-unix/X105"* ]]

  run grep -F 'exec --user 0' ./agy-box-manager
  [[ "$output" != *"/tmp/agy-vdi.log"* ]]
}

@test "#92: injection guards, allowlists, config.env checks, and Wave 2/3 fail-closed fixes" {
  create_mock "podman" 'exit 0'
  create_mock "distrobox" 'exit 0'

  # Branch & engine allowlists
  run ./agy-box-manager install -n agy-box-inj --branch 'main;id' -y --no-enter
  [ "$status" -ne 0 ]
  run ./agy-box-manager install -n agy-box-eng --engine evil -y --no-enter
  [ "$status" -ne 0 ]

  # limits.conf validation
  printf 'CPU_LIMIT="2 --privileged"\n' > "$HOME/.config/agy-box/limits.conf"
  run ./agy-box-manager install -n agy-box-lim -y --no-enter
  [ "$status" -ne 0 ]
  printf 'CPU_LIMIT="2"\nMEMORY_LIMIT="4g;id"\n' > "$HOME/.config/agy-box/limits.conf"
  run ./agy-box-manager install -n agy-box-lim -y --no-enter
  [ "$status" -ne 0 ]
  rm -f "$HOME/.config/agy-box/limits.conf"

  # Symlinked & world-writable config.env rejected
  local target_cfg="$TEST_DIR/real.env"
  printf 'AGY_CONTAINER_MANAGER="podman"\n' > "$target_cfg"
  chmod 0644 "$target_cfg"
  ln -sf "$target_cfg" "$HOME/.config/agy-box/config.env"
  run bash -c 'source ./agy-box-manager && load_config'
  [ "$status" -ne 0 ]
  rm -f "$HOME/.config/agy-box/config.env"
  printf 'AGY_CONTAINER_MANAGER="podman"\n' > "$HOME/.config/agy-box/config.env"
  chmod 0666 "$HOME/.config/agy-box/config.env"
  run bash -c 'source ./agy-box-manager && load_config'
  [ "$status" -ne 0 ]
  chmod 0600 "$HOME/.config/agy-box/config.env"

  # Unknown AGY_KEYRING_MODE fails closed
  printf 'AGY_KEYRING_MODE="weird"\n' > "$HOME/.config/agy-box/config.env"
  run bash -c 'source ./agy-box-manager && load_config'
  [ "$status" -ne 0 ]

  # Missing arg-shift guards
  run ./agy-box-manager install --name
  [ "$status" -ne 0 ]
  run ./agy-box-manager desktop --port
  [ "$status" -ne 0 ]
  run ./agy-box-manager logs --lines
  [ "$status" -ne 0 ]

  # cmd_desktop ignores -b 127.0.0.1 in sandbox mode with warning
  local sb_log="$TEST_DIR/sb_loop.log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_KEYRING_MODE="isolated"\n' > "$HOME/.config/agy-box/config.env"
  create_mock "podman" "echo \"podman \$*\" >> '$sb_log'; if [ \"\$1\" = \"ps\" ]; then echo \"agy-box-sb\"; fi; exit 0"
  run ./agy-box-manager desktop agy-box-sb -b 127.0.0.1 --detach
  [ "$status" -eq 0 ]
  [[ "$output" == *"Ignoring -b 127.0.0.1"* ]]
  run grep -F -- "-p 6080 --bind 0.0.0.0" "$sb_log"
  [ "$status" -eq 0 ]

  # cmd_desktop does NOT fall back to host SSH_AUTH_SOCK when container lacks /run/ssh-agent
  local ws_log="$TEST_DIR/ws_noagent.log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_KEYRING_MODE="host"\nAGY_PROFILE_SEEDING="true"\nAGY_FORWARD_SSH_AGENT="true"\n' > "$HOME/.config/agy-box/config.env"
  create_mock "podman" '
echo "podman $*" >> "'"$ws_log"'"
if [ "$1" = "ps" ]; then echo "agy-box-ws";
elif [ "$1" = "inspect" ] && [[ "$*" == *"manager"* ]]; then echo "distrobox";
elif [ "$1" = "inspect" ] && [[ "$*" == *"State.Running"* ]]; then echo "true";
elif [ "$1" = "exec" ] && [[ "$*" == *"test -e /run/ssh-agent"* ]]; then exit 1;
elif [ "$1" = "exec" ] && [[ "$*" == *"pgrep"* ]]; then [ -f "'"$TEST_DIR"'/ws_na_up" ] && exit 0 || exit 1;
elif [ "$1" = "exec" ] && [ "$2" = "-d" ]; then touch "'"$TEST_DIR"'/ws_na_up";
fi
exit 0
'
  run env SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager desktop agy-box-ws --detach
  [ "$status" -eq 0 ]
  run grep -F "SSH_AUTH_SOCK" "$ws_log"
  [ "$status" -ne 0 ]

  # cmd_enter strips D-Bus/keyring/SSH agent env vars in isolated workstation mode
  local ent_log="$TEST_DIR/ws_enter_env.log"
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_KEYRING_MODE="isolated"\n' > "$HOME/.config/agy-box/config.env"
  create_mock "distrobox" "env > '$ent_log'; exit 0"
  run env DBUS_SESSION_BUS_ADDRESS="unix:path=/tmp/host" GNOME_KEYRING_CONTROL="/tmp/gkr" SSH_AUTH_SOCK="$FAKE_SOCK" ./agy-box-manager enter agy-box-ws -- true
  [ "$status" -eq 0 ]
  run grep -E '^(DBUS_SESSION_BUS_ADDRESS|GNOME_KEYRING_CONTROL|SSH_AUTH_SOCK)=' "$ent_log"
  [ "$status" -ne 0 ]
  run grep -qxF 'AGY_KEYRING_MODE=isolated' "$ent_log"
  [ "$status" -eq 0 ]

  # _vdi_url_host IPv6 formatting
  run bash -c 'source ./agy-box-manager && echo "$(_vdi_url_host ::1)|$(_vdi_url_host ::)|$(_vdi_url_host 0.0.0.0)"'
  [ "$status" -eq 0 ]
  [ "$output" = "[::1]|[::1]|127.0.0.1" ]

  # log_write redacts -e values and logs are 0600
  run bash -c 'source ./agy-box-manager && CURRENT_BOX_NAME="" && log_write "[CMD] podman exec -e SECRET_TOKEN=supersecret --env API_KEY=topsecret box true"'
  [ "$status" -eq 0 ]
  run grep -F "supersecret" "$AGY_LOG_DIR/agy-box-manager.log"
  [ "$status" -ne 0 ]
  run grep -F "topsecret" "$AGY_LOG_DIR/agy-box-manager.log"
  [ "$status" -ne 0 ]
  run grep -F "SECRET_TOKEN=[REDACTED]" "$AGY_LOG_DIR/agy-box-manager.log"
  [ "$status" -eq 0 ]
  [ "$(stat -c '%a' "$AGY_LOG_DIR/agy-box-manager.log")" = "600" ]

  # agy-vdi _load_env_dir: no xargs, blocks dangerous keys, skips host dir when isolated
  local host_home="$TEST_DIR/hosthome"
  mkdir -p "$host_home/.config/environment.d" "$HOME/.config/environment.d"
  printf 'HOST_SECRET=fromhost\nLD_PRELOAD=/evil.so\nPATH=/evil\nBASH_ENV=/evil\nIFS=x\n' > "$host_home/.config/environment.d/10-test.conf"
  printf 'SAFE_VAR="ok"\nLD_LIBRARY_PATH=/evil\n123BAD=nope\n' > "$HOME/.config/environment.d/10-local.conf"
  run bash -c 'sed -n "/^_load_env_dir()/,/^}/p" ./rootfs/usr/local/bin/agy-vdi | grep -v "^[[:space:]]*#" | grep -q "xargs"'
  [ "$status" -ne 0 ]
  run bash -c '
    export AGY_KEYRING_MODE=isolated DISTROBOX_HOST_HOME="'"$host_home"'" HOME="'"$HOME"'"
    source <(sed -n "1,/^DISPLAY_PORT=/p" ./rootfs/usr/local/bin/agy-vdi | grep -v "^set -")
    echo "SAFE=${SAFE_VAR:-}|HOST=${HOST_SECRET:-}|LD=${LD_PRELOAD:-}|LDL=${LD_LIBRARY_PATH:-}|BENV=${BASH_ENV:-}|PATHOK=$([ "$PATH" != "/evil" ] && echo yes)"
  '
  [ "$status" -eq 0 ]
  [ "$output" = "SAFE=ok|HOST=|LD=|LDL=|BENV=|PATHOK=yes" ]

  # Unsafe SSH_AUTH_SOCK (colon/whitespace/metachar) skipped in workstation install
  local sock_log="$TEST_DIR/bad_sock.log"
  local bad_sock="$TEST_DIR/bad:sock.agent"
  python3 -c "import socket, sys; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(1)" "$bad_sock" &
  local bs_pid=$!
  for _ in 1 2 3 4 5 6 7 8 9 10; do [ -S "$bad_sock" ] && break; sleep 0.1; done
  printf 'AGY_CONTAINER_MANAGER="podman"\nAGY_PROFILE_SEEDING="true"\nAGY_FORWARD_SSH_AGENT="true"\n' > "$HOME/.config/agy-box/config.env"
  create_mock "distrobox" "echo \"distrobox \$*\" >> '$sock_log'; exit 0"
  create_mock "podman" 'exit 0'
  run env SSH_AUTH_SOCK="$bad_sock" ./agy-box-manager install -n agy-box-badsock --mode workstation -y --no-enter
  kill "$bs_pid" 2>/dev/null || true
  wait "$bs_pid" 2>/dev/null || true
  [ "$status" -eq 0 ]
  [[ "$output" == *"unsafe characters in SSH_AUTH_SOCK"* ]]
  run grep -F "ssh-agent" "$sock_log"
  [ "$status" -ne 0 ]

  # run_step_live uses SHELL=/bin/sh and grep -qxF uses --
  run grep -qF 'SHELL=/bin/sh script -qefc' ./agy-box-manager
  [ "$status" -eq 0 ]
  run bash -c 'grep -E "grep -qxF " ./agy-box-manager | grep -v -- "grep -qxF -- "'
  [ "$status" -ne 0 ]
}
