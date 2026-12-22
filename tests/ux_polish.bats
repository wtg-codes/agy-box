#!/usr/bin/env bats
# Regression tests for Wave 3 UX & CLI polish (#75) and Wave 2 bind validation order (#19):
#   - #75.1: run_step_live PTY/script live progress bars, ANSI/\r log scrubbing, exit code propagation
#   - #75.2: post_install_ready separate gum style line args; cmd_status $HOME -> ~ abbreviation
#   - #75.3: anchored VDI pgrep/kill patterns safe under --pid=host; cmd_desktop suppresses exec hash
#   - #19: invalid --vdi-bind rejected before write_box_meta creates .agy-box-meta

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

  export ORIGINAL_PATH="$PATH"
  export ORIGINAL_HOME="$HOME"
  export PATH="$MOCK_BIN:$PATH"
}

teardown() {
  export PATH="$ORIGINAL_PATH"
  export HOME="$ORIGINAL_HOME"
  unset AGY_LOG_DIR
  chmod -R u+w "$TEST_DIR" 2>/dev/null || true
  rm -rf "$TEST_DIR" 2>/dev/null || true
}

@test "#75.3: agy-vdi and agy-box-manager use anchored VDI process patterns that ignore bash -c wrappers" {
  # Neither file should use unanchored pkill -f on VDI process names
  run grep -nE 'pkill .* -f ' ./rootfs/usr/local/bin/agy-vdi ./agy-box-manager
  [ "$status" -ne 0 ]
  run grep -nE 'pkill -f ' ./rootfs/usr/local/bin/agy-vdi ./agy-box-manager
  [ "$status" -ne 0 ]

  # Verify agy-vdi helper skips $$, $PPID, and shell comms
  run grep -q '"$pid" = "\$\$" || "$pid" = "\$PPID"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -q 'sh|bash|dash|zsh|ash|ksh|fish' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]

  # Verify anchored patterns extracted from agy-vdi against real vs wrapper cmdlines
  local xvfb_pat='^(/usr/bin/)?Xvfb :99( |$)'
  local vnc_pat='^(/usr/bin/)?x11vnc (.* )?-rfbport 5900( |$)'
  local ws_pat='^(/usr/bin/python3(\.[0-9]+)? )?(/usr/bin/)?websockify --web /usr/share/novnc/ (.* )?([^ ]*:)?6080( |$)'
  local vdi_pat='^((/usr/bin/|/bin/)?bash )?/usr/local/bin/agy-vdi( |$)'

  # Confirm exact patterns are present in source
  run grep -qF '^(/usr/bin/)?Xvfb :${DISPLAY_PORT}( |$)' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF '^(/usr/bin/)?x11vnc (.* )?-rfbport ${VNC_PORT}( |$)' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF '^(/usr/bin/python3(\.[0-9]+)? )?(/usr/bin/)?websockify --web /usr/share/novnc/ (.* )?([^ ]*:)?${WEB_PORT}( |$)' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF '^((/usr/bin/|/bin/)?bash )?/usr/local/bin/agy-vdi( |$)' ./agy-box-manager
  [ "$status" -eq 0 ]

  # Must NOT match host shell wrappers or curl/one-liner invocations
  for bad in \
    'bash -c "$(curl -fsSL https://example.com/install)" # websockify 6080 Xvfb :99' \
    'bash -c websockify --web /usr/share/novnc/ 127.0.0.1:6080 127.0.0.1:5900' \
    '/bin/sh -c pkill -TERM -f websockify 6080 x11vnc -rfbport 5900' \
    'bash -c /usr/local/bin/agy-vdi -p 6080' \
    'Xvfb :991 -screen 0 1920x1080x24' \
    'x11vnc -display :99 -listen 127.0.0.1 -rfbport 59001 -nopw' \
    'websockify --web /usr/share/novnc/ 127.0.0.1:60800 127.0.0.1:5900'; do
    ! printf '%s\n' "$bad" | grep -Eq "$xvfb_pat"
    ! printf '%s\n' "$bad" | grep -Eq "$vnc_pat"
    ! printf '%s\n' "$bad" | grep -Eq "$ws_pat"
    ! printf '%s\n' "$bad" | grep -Eq "$vdi_pat"
  done

  # MUST match real VDI process commandlines
  printf '%s\n' 'Xvfb :99 -screen 0 1920x1080x24' | grep -Eq "$xvfb_pat"
  printf '%s\n' '/usr/bin/Xvfb :99 -screen 0 1920x1080x24' | grep -Eq "$xvfb_pat"
  printf '%s\n' 'x11vnc -display :99 -listen 127.0.0.1 -rfbport 5900 -nopw -forever' | grep -Eq "$vnc_pat"
  printf '%s\n' '/usr/bin/x11vnc -rfbport 5900' | grep -Eq "$vnc_pat"
  printf '%s\n' 'websockify --web /usr/share/novnc/ 127.0.0.1:6080 127.0.0.1:5900' | grep -Eq "$ws_pat"
  printf '%s\n' '/usr/bin/python3 /usr/bin/websockify --web /usr/share/novnc/ [::1]:6080 127.0.0.1:5900' | grep -Eq "$ws_pat"
  printf '%s\n' '/usr/bin/python3.12 /usr/bin/websockify --web /usr/share/novnc/ 6080 127.0.0.1:5900' | grep -Eq "$ws_pat"
  printf '%s\n' '/usr/local/bin/agy-vdi -p 6080 --bind 127.0.0.1' | grep -Eq "$vdi_pat"
  printf '%s\n' '/bin/bash /usr/local/bin/agy-vdi -p 6080 --bind 127.0.0.1' | grep -Eq "$vdi_pat"
}

@test "#75.2: cmd_status abbreviates HOME prefix to tilde without corrupting sibling paths" {
  local box_home="$HOME/.config/agy-box/homes/agy-box-demo"
  local orphan_home="$HOME/.config/agy-box/homes/agy-box-old"
  mkdir -p "$box_home" "$orphan_home"
  printf 'NAME=agy-box-demo\nCHANNEL=stable\nMODE=sandbox\n' > "$box_home/.agy-box-meta"
  echo "data" > "$orphan_home/file.txt"

  create_mock "podman" '
if [ "$1" = "ps" ] && [ "$2" = "-a" ]; then echo "agy-box-demo";
elif [ "$1" = "ps" ]; then echo "agy-box-demo";
elif [ "$1" = "inspect" ]; then echo "sandbox";
fi
exit 0
'
  create_mock "gum" 'printf "%s\n" "${@: -1}"'

  run ./agy-box-manager status
  [ "$status" -eq 0 ]
  [[ "$output" == *"~/.config/agy-box/homes/agy-box-demo"* ]]
  [[ "$output" == *"~/.config/agy-box/homes/agy-box-old"* ]]
  [[ "$output" != *"$HOME/.config/agy-box/homes/"* ]]
}

@test "#75.2: post_install_ready passes separate line arguments (no literal \\n) to gum style" {
  local gum_log="$TEST_DIR/gum_args.log"
  create_mock "gum" '
if [ "$1" = "style" ]; then
  for arg in "$@"; do
    printf "ARG:<%s>\n" "$arg" >> "'"$gum_log"'"
  done
fi
exit 0
'
  create_mock "podman" 'exit 0'

  # Run install so post_install_ready executes with our mock gum
  run ./agy-box-manager install -n agy-box-ui -y --no-enter
  [ "$status" -eq 0 ]
  [ -f "$gum_log" ]
  # Must contain separate positional lines and ZERO literal \n escapes
  run grep -F '\n' "$gum_log"
  [ "$status" -ne 0 ]
  run grep -F "ARG:<Next Steps:>" "$gum_log"
  [ "$status" -eq 0 ]
  run grep -F "ARG:<  • Enter Shell:  agy-box-manager enter agy-box-ui>" "$gum_log"
  [ "$status" -eq 0 ]
}

@test "#75.3: cmd_desktop suppresses raw 64-char exec hash from stdout and shows stderr on failure" {
  local fake_hash="0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  create_mock "podman" '
if [ "$1" = "ps" ]; then echo "agy-box-quiet";
elif [ "$1" = "exec" ] && [ "$2" = "-d" ]; then
  if [ "${FAIL_EXEC:-0}" = "1" ]; then
    echo "Error: mock exec failure" >&2
    exit 125
  fi
  echo "'"$fake_hash"'"
fi
exit 0
'

  # Success path: hash must NOT appear on stdout, IS captured in log
  run ./agy-box-manager desktop agy-box-quiet --detach
  [ "$status" -eq 0 ]
  [[ "$output" != *"$fake_hash"* ]]
  run grep -rF "$fake_hash" "$AGY_LOG_DIR"
  [ "$status" -eq 0 ]

  # Failure path: stderr error message IS surfaced
  run env FAIL_EXEC=1 ./agy-box-manager desktop agy-box-quiet --detach
  [ "$status" -ne 0 ]
  [[ "$output" == *"mock exec failure"* ]]
}

@test "#19: invalid --vdi-bind is rejected before write_box_meta creates .agy-box-meta" {
  create_mock "podman" 'exit 0'
  local meta_file="$HOME/.config/agy-box/homes/agy-box-badmeta/.agy-box-meta"

  run ./agy-box-manager install -n agy-box-badmeta --vdi-bind "999.0.0.1" -y --no-enter
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid VDI bind address"* ]]
  [ ! -e "$meta_file" ]
}

@test "#75.1: run_step_live uses script PTY capture when stdout is a TTY, scrubs logs, and preserves exit codes" {
  local script_log="$TEST_DIR/script_calls.log"
  local fake_pull="$TEST_DIR/fake-pull"
  cat <<'EOF2' > "$fake_pull"
#!/bin/bash
printf '\x1b[32mCopying blob 10%%\rCopying blob 100%%\r\x1b[0m\n'
exit "${PULL_RC:-0}"
EOF2
  chmod +x "$fake_pull"

  create_mock "script" '
echo "script $*" >> "'"$script_log"'"
if [ "$1" = "-qefc" ]; then
  cmd="$2"
  out="$3"
  bash -c "$cmd" > "$out" 2>&1
  rc=$?
  cat "$out"
  exit "$rc"
fi
exit 2
'

  # Run run_step_live inside a real PTY via python3 so [ -t 1 ] is true
  run python3 -c '
import os, pty, select, subprocess, sys
script_path, log_dir, pull_bin, rc_val = sys.argv[1:5]
cmd = f"source {script_path}; export AGY_LOG_DIR={log_dir}; mkdir -p {log_dir}; LOG_TARGETS=({log_dir}/test.log); run_step_live \"Pull test\" {pull_bin}"
env = os.environ.copy()
env["PULL_RC"] = rc_val
master, slave = pty.openpty()
proc = subprocess.Popen(["bash", "-c", cmd], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
os.close(slave)
chunks = []
while True:
    r, _, _ = select.select([master], [], [], 0.2)
    if master in r:
        try:
            data = os.read(master, 4096)
        except OSError:
            break
        if not data:
            break
        chunks.append(data)
    elif proc.poll() is not None:
        break
os.close(master)
rc = proc.wait()
sys.exit(rc)
' "./agy-box-manager" "$AGY_LOG_DIR" "$fake_pull" "0"
  [ "$status" -eq 0 ]
  [ -f "$script_log" ]
  run grep -F "script -qefc" "$script_log"
  [ "$status" -eq 0 ]
  # Log file should have scrubbed ANSI and carriage-return overwrite
  local log_file
  log_file=$(find "$AGY_LOG_DIR" -name "*.log" | head -n 1)
  [ -n "$log_file" ]
  run grep -F "Copying blob 100%" "$log_file"
  [ "$status" -eq 0 ]
  run grep -F "Copying blob 10%" "$log_file"
  [ "$status" -ne 0 ]

  # Non-zero exit code is strictly propagated
  run python3 -c '
import os, pty, subprocess, sys
script_path, log_dir, pull_bin, rc_val = sys.argv[1:5]
cmd = f"source {script_path}; export AGY_LOG_DIR={log_dir}; mkdir -p {log_dir}; run_step_live \"Pull fail\" {pull_bin}"
env = os.environ.copy()
env["PULL_RC"] = rc_val
master, slave = pty.openpty()
proc = subprocess.Popen(["bash", "-c", cmd], stdin=slave, stdout=slave, stderr=slave, env=env, close_fds=True)
os.close(slave)
while proc.poll() is None:
    try:
        if not os.read(master, 4096):
            break
    except OSError:
        break
os.close(master)
sys.exit(proc.wait())
' "./agy-box-manager" "$AGY_LOG_DIR" "$fake_pull" "42"
  [ "$status" -eq 42 ]

  # Non-TTY fallback does NOT call script and still propagates exit code
  : > "$script_log"
  run env PULL_RC=7 bash -c 'source ./agy-box-manager; run_step_live "Non-TTY" "'"$fake_pull"'"'
  [ "$status" -eq 7 ]
  [ ! -s "$script_log" ]
}

@test "#88: agy-vdi exports UTF-8 locale, TERM=xterm-256color, COLORTERM=truecolor, configures xfconfd, upgrades xterm launchers, and prefers xfce4-terminal over xterm" {
  run grep -qF 'export GDK_BACKEND="x11"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'export XDG_SESSION_TYPE="x11"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'export QT_QPA_PLATFORM="xcb"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'export TERM="xterm-256color"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'export COLORTERM="truecolor"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'export LANG="C.UTF-8"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'export LC_ALL="C.UTF-8"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'export LC_CTYPE="C.UTF-8"' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF '_dbus_has_xfconf' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF '_find_xfconfd' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'LOCAL_XFCONFD_PID' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF 'xfce4-terminal.xml' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF '^Exec=xterm([[:space:]]|$)' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF "xterm -u8 -fa 'DejaVu Sans Mono'" ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  run grep -qF "xfce4-terminal --disable-server --title='agy-box Terminal' --geometry=110x36+50+50" ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -eq 0 ]
  local xfce_line xterm_line
  xfce_line=$(grep -n 'command -v xfce4-terminal' ./rootfs/usr/local/bin/agy-vdi | cut -d: -f1)
  xterm_line=$(grep -n 'command -v xterm' ./rootfs/usr/local/bin/agy-vdi | cut -d: -f1)
  [ -n "$xfce_line" ] && [ -n "$xterm_line" ] && [ "$xfce_line" -lt "$xterm_line" ]
}
