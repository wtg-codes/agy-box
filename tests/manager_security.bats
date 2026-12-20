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
  run bash -c 'grep -q "websockify --web /usr/share/novnc/ \"\${LISTEN_ADDR}\"" ./rootfs/usr/local/bin/agy-vdi'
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
