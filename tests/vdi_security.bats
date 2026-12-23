#!/usr/bin/env bats
# Security regression tests for VDI hardening (#91):
#   - Per-session random VNC password via x11vnc -storepasswd -> 0600 file in 0700 mktemp dir -> -rfbauth (no -nopw)
#   - Session secret handoff in 0600 box state file (never /tmp, never logged), cleaned up on EXIT/stop
#   - WebSocket Origin validation plugin blocking CSWSH (missing/null/cross-site/spoofed/wrong-port/downgraded origins)
#   - Default -nosel -nofilexfer with explicit --allow-clipboard / AGY_VDI_ALLOW_CLIPBOARD=1 opt-in
#   - Non-loopback --bind refusal unless TLS (--cert/--key/--ssl-only) or --allow-insecure-remote is configured
#   - agy-box-manager desktop TLS/Origin/clipboard/secret handoff and vdi_ws_ready Origin header

setup() {
  TEST_DIR="$(mktemp -d)"
  export HOME="$TEST_DIR/home"
  export AGY_LOG_DIR="$HOME/.config/agy-box/logs"
  mkdir -p "$HOME/.config/agy-box" "$TEST_DIR/novnc"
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

  create_mock "ss" '
if [[ "$*" == *"-tlnp"* ]]; then
  echo "LISTEN 0 128 127.0.0.1:5900 0.0.0.0:*"
  echo "LISTEN 0 128 127.0.0.1:6080 0.0.0.0:*"
  echo "LISTEN 0 128 127.0.0.1:6081 0.0.0.0:*"
  echo "LISTEN 0 128 127.0.0.1:5901 0.0.0.0:*"
fi
exit 0
'
  create_mock "curl" 'exit 1'

  export ORIGINAL_PATH="$PATH"
  export ORIGINAL_HOME="$HOME"
  export PATH="$MOCK_BIN:$PATH"
}

teardown() {
  export PATH="$ORIGINAL_PATH"
  export HOME="$ORIGINAL_HOME"
  unset AGY_LOG_DIR AGY_VDI_NOVNC_DIR AGY_VDI_ALLOW_CLIPBOARD AGY_VDI_ALLOW_INSECURE_REMOTE AGY_VDI_CERT AGY_VDI_KEY AGY_VDI_ALLOWED_ORIGINS AGY_VDI_BIND
  chmod -R u+w "$TEST_DIR" 2>/dev/null || true
  rm -rf "$TEST_DIR" 2>/dev/null || true
}

_setup_vdi_runtime_mocks() {
  local capture_dir="$1"
  mkdir -p "$capture_dir"

  create_mock "sleep" 'exit 0'
  create_mock "Xvfb" 'sleep 10'
  create_mock "icewm-session" 'sleep 10'
  create_mock "xfce4-terminal" 'exit 0'
  create_mock "xterm" 'exit 0'
  create_mock "dbus-send" 'exit 1'
  create_mock "dbus-daemon" 'exit 1'

  create_mock "x11vnc" '
capture_dir="'"$capture_dir"'"
if [[ "${1:-}" == "-storepasswd" ]]; then
  pw="$2"
  dest="$3"
  printf "%s\n" "$pw" > "$capture_dir/storepasswd_pw.txt"
  printf "%s\n" "$dest" > "$capture_dir/storepasswd_path.txt"
  stat -c "%a" "$dest" > "$capture_dir/storepasswd_mode.txt"
  stat -c "%a" "$(dirname "$dest")" > "$capture_dir/runtime_dir_mode.txt"
  printf "DUMMYRFBAUTH" > "$dest"
  exit 0
fi
printf "%s\n" "$*" > "$capture_dir/x11vnc_args.txt"
sleep 10
'

  create_mock "websockify" '
capture_dir="'"$capture_dir"'"
printf "%s\n" "$*" > "$capture_dir/websockify_args.txt"
printf "%s\n" "${PYTHONPATH:-}" > "$capture_dir/websockify_pythonpath.txt"
py_dir="${PYTHONPATH%%:*}"
if [[ -f "$py_dir/agy_origin_auth.py" ]]; then
  cp -f "$py_dir/agy_origin_auth.py" "$capture_dir/agy_origin_auth.py"
  stat -c "%a" "$py_dir/agy_origin_auth.py" > "$capture_dir/plugin_mode.txt"
fi
secret_file="$HOME/.local/state/agy-box/vdi-session.secret"
if [[ -f "$secret_file" ]]; then
  cp -f "$secret_file" "$capture_dir/captured_secret.txt"
  stat -c "%a" "$secret_file" > "$capture_dir/secret_mode.txt"
  stat -c "%a" "$(dirname "$secret_file")" > "$capture_dir/state_dir_mode.txt"
fi
# Exit quickly so the agy-vdi monitor loop terminates and runs EXIT cleanup
exit 0
'
}

@test "#91: agy-vdi uses per-session random -rfbauth password (0600), disables -nopw, blocks clipboard/filexfer by default, never logs password, and cleans up on EXIT" {
  # -nopw must never appear in agy-vdi
  run grep -nE '(^|[[:space:]])-nopw([[:space:]]|$)' ./rootfs/usr/local/bin/agy-vdi
  [ "$status" -ne 0 ]

  local cap1="$TEST_DIR/cap1"
  _setup_vdi_runtime_mocks "$cap1"

  run env AGY_VDI_NOVNC_DIR="$TEST_DIR/novnc" ./rootfs/usr/local/bin/agy-vdi
  # Mock websockify exits immediately to trigger monitor-loop exit + EXIT trap cleanup
  [ "$status" -eq 1 ]

  # 1. Per-session 8-char alphanumeric password created via x11vnc -storepasswd into 0600 file inside 0700 mktemp dir
  [ -f "$cap1/storepasswd_pw.txt" ]
  local pw1 passwd_path runtime_dir
  pw1=$(cat "$cap1/storepasswd_pw.txt")
  passwd_path=$(cat "$cap1/storepasswd_path.txt")
  runtime_dir=$(dirname "$passwd_path")
  [[ "$pw1" =~ ^[A-Za-z0-9]{8}$ ]]
  [ "$(cat "$cap1/storepasswd_mode.txt")" = "600" ]
  [ "$(cat "$cap1/runtime_dir_mode.txt")" = "700" ]
  [[ "$passwd_path" == *"/agy-vdi."* ]]

  # 2. x11vnc launched with -rfbauth <passwd_path>, -nosel, and NO -nopw / removed -nofilexfer / filexfer opt-ins (#111)
  local x11_args
  x11_args=$(cat "$cap1/x11vnc_args.txt")
  [[ "$x11_args" == *"-rfbauth ${passwd_path}"* ]]
  [[ "$x11_args" == *"-nosel"* ]]
  [[ "$x11_args" != *"-nofilexfer"* ]]
  [[ "$x11_args" != *"-tightfilexfer"* ]]
  [[ "$x11_args" != *"-ultrafilexfer"* ]]
  [[ "$x11_args" != *"-nopw"* ]]

  # 3. Session secret written to 0600 file in 0700 state dir (never /tmp) matching generated password
  [ "$(cat "$cap1/captured_secret.txt")" = "$pw1" ]
  [ "$(cat "$cap1/secret_mode.txt")" = "600" ]
  [ "$(cat "$cap1/state_dir_mode.txt")" = "700" ]

  # 4. Plaintext password NEVER leaked into vdi.log or non-TTY stdout
  [ -f "$HOME/.local/state/agy-box/vdi.log" ]
  run grep -F "$pw1" "$HOME/.local/state/agy-box/vdi.log"
  [ "$status" -ne 0 ]
  [[ "$output" != *"$pw1"* ]]

  # 5. EXIT cleanup removed both runtime dir (passwd + plugin) and vdi-session.secret
  [ ! -e "$runtime_dir" ]
  [ ! -e "$passwd_path" ]
  [ ! -e "$HOME/.local/state/agy-box/vdi-session.secret" ]

  # 6. Second session generates a distinct random password
  local cap2="$TEST_DIR/cap2"
  _setup_vdi_runtime_mocks "$cap2"
  run env AGY_VDI_NOVNC_DIR="$TEST_DIR/novnc" ./rootfs/usr/local/bin/agy-vdi
  local pw2
  pw2=$(cat "$cap2/storepasswd_pw.txt")
  [[ "$pw2" =~ ^[A-Za-z0-9]{8}$ ]]
  [ "$pw1" != "$pw2" ]
}

@test "#91: agy-vdi supports --allow-clipboard and AGY_VDI_ALLOW_CLIPBOARD=1 opt-ins" {
  local cap_cli="$TEST_DIR/cap_clip_cli"
  _setup_vdi_runtime_mocks "$cap_cli"
  run env AGY_VDI_NOVNC_DIR="$TEST_DIR/novnc" ./rootfs/usr/local/bin/agy-vdi --allow-clipboard
  local args_cli
  args_cli=$(cat "$cap_cli/x11vnc_args.txt")
  [[ "$args_cli" == *"-rfbauth "* ]]
  [[ "$args_cli" != *"-nosel"* ]]
  [[ "$args_cli" != *"-nofilexfer"* ]]
  [[ "$args_cli" != *"-tightfilexfer"* ]]
  [[ "$args_cli" != *"-ultrafilexfer"* ]]

  local cap_env="$TEST_DIR/cap_clip_env"
  _setup_vdi_runtime_mocks "$cap_env"
  run env AGY_VDI_NOVNC_DIR="$TEST_DIR/novnc" AGY_VDI_ALLOW_CLIPBOARD=1 ./rootfs/usr/local/bin/agy-vdi
  local args_env
  args_env=$(cat "$cap_env/x11vnc_args.txt")
  [[ "$args_env" == *"-rfbauth "* ]]
  [[ "$args_env" != *"-nosel"* ]]
  [[ "$args_env" != *"-nofilexfer"* ]]
  [[ "$args_env" != *"-tightfilexfer"* ]]
  [[ "$args_env" != *"-ultrafilexfer"* ]]
}

@test "#91: agy-vdi enforces WebSocket Origin validation plugin against CSWSH and supports --allow-origin" {
  local cap="$TEST_DIR/cap_origin"
  _setup_vdi_runtime_mocks "$cap"

  run env AGY_VDI_NOVNC_DIR="$TEST_DIR/novnc" \
    ./rootfs/usr/local/bin/agy-vdi --allow-origin "http://127.0.0.1:6085"

  [ -f "$cap/agy_origin_auth.py" ]
  [ "$(cat "$cap/plugin_mode.txt")" = "600" ]

  local ws_args
  ws_args=$(cat "$cap/websockify_args.txt")
  [[ "$ws_args" == *"--web /usr/share/novnc/ --auth-plugin agy_origin_auth.OriginAuthPlugin --auth-source "* ]]
  [[ "$ws_args" == *"http://127.0.0.1:6080"* ]]
  [[ "$ws_args" == *"http://localhost:6080"* ]]
  [[ "$ws_args" == *"http://[::1]:6080"* ]]
  [[ "$ws_args" == *"http://127.0.0.1:6085"* ]]
  # Positional LISTEN_ADDR must follow flags (websockify disables interspersed args)
  [[ "$ws_args" == *" 127.0.0.1:6080 127.0.0.1:5900" ]]

  # Invalid --allow-origin rejected loudly
  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi --allow-origin "javascript:alert(1)"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Invalid --allow-origin"* ]]

  # Directly unit-test the generated OriginAuthPlugin with Python 3
  run python3 - "$cap" <<'PYTEST'
import importlib.util, sys, os

cap_dir = sys.argv[1]
spec = importlib.util.spec_from_file_location("agy_origin_auth", os.path.join(cap_dir, "agy_origin_auth.py"))
mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(mod)

plugin = mod.OriginAuthPlugin("http://127.0.0.1:6080 http://localhost:6080 http://[::1]:6080 http://127.0.0.1:6085")

# Allowed origins must pass
for good in (
    {"Origin": "http://127.0.0.1:6080"},
    {"origin": "HTTP://LOCALHOST:6080"},
    {"Origin": "http://[::1]:6080"},
    {"Origin": "http://127.0.0.1:6085"},
):
    plugin.authenticate(good, "127.0.0.1", 5900)

# Malicious / CSWSH / malformed origins must be rejected with HTTP 403
for bad in (
    {},
    {"Origin": ""},
    {"Origin": "null"},
    {"Origin": "https://evil.example"},
    {"Origin": "http://127.0.0.1.evil.example:6080"},
    {"Origin": "http://127.0.0.1:3000"},
    {"Origin": "http://127.0.0.1:6080/extra"},
    {"Origin": "http://user@127.0.0.1:6080"},
    {"Origin": "https://127.0.0.1:6080"},
    {"Origin": "file:///etc/passwd"},
):
    try:
        plugin.authenticate(bad, "127.0.0.1", 5900)
        raise AssertionError(f"Expected rejection for {bad!r}")
    except mod.AuthenticationError as exc:
        assert exc.code == 403, f"Expected 403, got {exc.code}"

# TLS plugin rejects plain http:// downgrade
tls_plugin = mod.OriginAuthPlugin("https://127.0.0.1:6080 https://localhost:6080")
tls_plugin.authenticate({"Origin": "https://127.0.0.1:6080"}, "127.0.0.1", 5900)
try:
    tls_plugin.authenticate({"Origin": "http://127.0.0.1:6080"}, "127.0.0.1", 5900)
    raise AssertionError("Expected HTTP downgrade rejection")
except mod.AuthenticationError as exc:
    assert exc.code == 403
PYTEST
  [ "$status" -eq 0 ]
}

@test "#91: agy-vdi refuses non-loopback --bind unless TLS (--cert/--key) or --allow-insecure-remote is set" {
  # Refused without TLS or explicit opt-in
  for addr in "0.0.0.0" "::" "192.0.2.10"; do
    run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi --bind "$addr"
    [ "$status" -ne 0 ]
    [[ "$output" == *"Refusing non-loopback bind"* ]]
  done

  # Incomplete or unreadable TLS files fail loudly
  local cert="$TEST_DIR/vdi.crt" key="$TEST_DIR/vdi.key"
  printf 'CERT\n' > "$cert"
  printf 'KEY\n' > "$key"

  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi --bind 0.0.0.0 --cert "$cert"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Both --cert and --key are required"* ]]

  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi --bind 0.0.0.0 --key "$key"
  [ "$status" -ne 0 ]
  [[ "$output" == *"Both --cert and --key are required"* ]]

  run env AGY_LOG_DISABLED=1 ./rootfs/usr/local/bin/agy-vdi --bind 0.0.0.0 --cert "$TEST_DIR/missing.crt" --key "$key"
  [ "$status" -ne 0 ]
  [[ "$output" == *"does not exist or is not readable"* ]]

  # Non-loopback WITH --cert/--key succeeds, passes --cert/--key/--ssl-only, and uses https://
  local cap_tls="$TEST_DIR/cap_tls"
  _setup_vdi_runtime_mocks "$cap_tls"
  run env AGY_VDI_NOVNC_DIR="$TEST_DIR/novnc" \
    ./rootfs/usr/local/bin/agy-vdi --bind 192.0.2.10 --cert "$cert" --key "$key"
  local tls_ws_args
  tls_ws_args=$(cat "$cap_tls/websockify_args.txt")
  [[ "$tls_ws_args" == *"--cert ${cert} --key ${key} --ssl-only"* ]]
  [[ "$tls_ws_args" == *"https://127.0.0.1:6080"* ]]
  [[ "$tls_ws_args" == *"https://192.0.2.10:6080"* ]]
  [[ "$tls_ws_args" != *"http://127.0.0.1:6080"* ]]
  [[ "$output" == *"https://127.0.0.1:6080/vnc.html"* ]]

  # Non-loopback WITH --allow-insecure-remote succeeds with warning and brackets IPv6 local_ip in Origin/URL
  local cap_insec="$TEST_DIR/cap_insec"
  _setup_vdi_runtime_mocks "$cap_insec"
  create_mock "ip" 'echo "1.1.1.1 via fe80::1 dev eth0 src 2001:db8::42 uid 1000"'
  run env AGY_VDI_NOVNC_DIR="$TEST_DIR/novnc" \
    ./rootfs/usr/local/bin/agy-vdi --bind :: --allow-insecure-remote
  local insec_ws_args
  insec_ws_args=$(cat "$cap_insec/websockify_args.txt")
  [[ "$insec_ws_args" == *" [::]:6080 127.0.0.1:5900" ]]
  [[ "$insec_ws_args" == *"http://[2001:db8::42]:6080"* ]]
  [[ "$output" == *"http://[2001:db8::42]:6080/vnc.html"* ]]
  [[ "$output" == *"without TLS (--allow-insecure-remote)"* ]]
}

@test "#91: agy-box-manager desktop wires TLS/Origin/clipboard/secret handoff cleanly without logging passwords" {
  local mock_log="$TEST_DIR/mgr_vdi.log"
  local box_home="$HOME/.config/agy-box/homes/agy-box-sec"
  mkdir -p "$box_home/.local/state/agy-box"
  printf 'S3cr3tPw\n' > "$box_home/.local/state/agy-box/vdi-session.secret"
  chmod 0600 "$box_home/.local/state/agy-box/vdi-session.secret"

  create_mock "podman" '
echo "podman $*" >> "'"$mock_log"'"
if [ "$1" = "ps" ]; then echo "agy-box-sec"; fi
exit 0
'

  # 1. Sandbox desktop displays session password from 0600 file and NEVER logs it to manager logs
  run ./agy-box-manager desktop agy-box-sec -p 6085 --allow-clipboard --detach
  [ "$status" -eq 0 ]
  [[ "$output" == *"VDI Session Password:"* ]]
  [[ "$output" == *"S3cr3tPw"* ]]
  run grep -rF "S3cr3tPw" "$AGY_LOG_DIR"
  [ "$status" -ne 0 ]
  # Non-6080 sandbox port auto-forwards --allow-origin and --allow-clipboard and --allow-insecure-remote
  run grep -F -- "--allow-clipboard" "$mock_log"
  [ "$status" -eq 0 ]
  run grep -F -- "--allow-insecure-remote" "$mock_log"
  [ "$status" -eq 0 ]
  run grep -F -- "--allow-origin http://127.0.0.1:6085" "$mock_log"
  [ "$status" -eq 0 ]

  # 2. --cert without --key fails loudly in cmd_desktop
  run ./agy-box-manager desktop agy-box-sec --cert /tmp/fake.crt --detach
  [ "$status" -ne 0 ]
  [[ "$output" == *"Both --cert and --key are required"* ]]

  # 3. Workstation non-loopback -b 0.0.0.0 without TLS or --allow-insecure-remote is refused
  local ws_log="$TEST_DIR/ws_vdi.log"
  create_mock "distrobox" 'exit 0'
  create_mock "podman" '
echo "podman $*" >> "'"$ws_log"'"
if [ "$1" = "ps" ]; then echo "agy-box-ws";
elif [ "$1" = "inspect" ] && [[ "$*" == *"manager"* ]]; then echo "distrobox";
elif [ "$1" = "inspect" ] && [[ "$*" == *"State.Running"* ]]; then echo "true";
elif [ "$1" = "exec" ] && [[ "$*" == *"pgrep"* ]]; then [ -f "'"$TEST_DIR"'/ws_up" ] && exit 0 || exit 1;
elif [ "$1" = "exec" ] && [ "$2" = "-d" ]; then touch "'"$TEST_DIR"'/ws_up";
fi
exit 0
'
  run ./agy-box-manager desktop agy-box-ws -b 0.0.0.0 --detach
  [ "$status" -ne 0 ]
  [[ "$output" == *"Refusing non-loopback VDI bind"* ]]

  # 4. Workstation with --cert/--key switches URL to https:// and does not pass --allow-insecure-remote
  : > "$ws_log"
  rm -f "$TEST_DIR/ws_up"
  run ./agy-box-manager desktop agy-box-ws -b 0.0.0.0 --cert /etc/ssl/vdi.crt --key /etc/ssl/vdi.key --detach
  [ "$status" -eq 0 ]
  [[ "$output" == *"https://127.0.0.1:6080/vnc.html"* ]]
  run grep -F -- "--cert /etc/ssl/vdi.crt --key /etc/ssl/vdi.key" "$ws_log"
  [ "$status" -eq 0 ]
  run grep -F -- "--allow-insecure-remote" "$ws_log"
  [ "$status" -ne 0 ]

  # 5. vdi_ws_ready sends matching Origin header (HTTP and HTTPS)
  local curl_log="$TEST_DIR/curl_origin.log"
  create_mock "curl" '
echo "curl $*" >> "'"$curl_log"'"
echo "HTTP/1.1 101 Switching Protocols"
exit 0
'
  run bash -c 'source ./agy-box-manager && vdi_ws_ready 6080 127.0.0.1 http && vdi_ws_ready 6080 127.0.0.1 https'
  [ "$status" -eq 0 ]
  run grep -F -- "-H Origin: http://127.0.0.1:6080" "$curl_log"
  [ "$status" -eq 0 ]
  run grep -F -- "-k --max-time 1 -H Origin: https://127.0.0.1:6080" "$curl_log"
  [ "$status" -eq 0 ]

  # 6. vdi_control_panel prints session password on demand without logging it
  create_mock "podman" 'if [ "$1" = "ps" ]; then echo "agy-box-sec"; fi; exit 0'
  create_mock "gum" '
count_file="'"$TEST_DIR"'/gum_count"
n=$(cat "$count_file" 2>/dev/null || echo 0)
n=$((n + 1))
echo "$n" > "$count_file"
if [ "$n" -eq 1 ]; then echo "🔑 Show VDI Session Password"; else echo "📌 Keep Running in Background & Return to Menu"; fi
'
  run bash -c 'source ./agy-box-manager && vdi_control_panel agy-box-sec 6080 127.0.0.1 https'
  [ "$status" -eq 0 ]
  [[ "$output" == *"https://127.0.0.1:6080/vnc.html"* ]]
  [[ "$output" == *"S3cr3tPw"* ]]
  run grep -rF "S3cr3tPw" "$AGY_LOG_DIR"
  [ "$status" -ne 0 ]

  # 6b. vdi_control_panel non-gum fallback handles non-numeric input safely under set -u
  run bash -c '
    set -euo pipefail
    command() { if [ "${1:-}" = "-v" ] && [ "${2:-}" = "gum" ]; then return 1; fi; builtin command "$@"; }
    source ./agy-box-manager
    printf "q\n" | vdi_control_panel agy-box-sec 6080 127.0.0.1 http
  '
  [ "$status" -eq 0 ]

  # 7. stop_vdi_session removes vdi-session.secret cleanly
  create_mock "podman" 'if [ "$1" = "ps" ]; then echo "agy-box-sec"; elif [ "$1" = "exec" ] && [[ "$*" == *"pgrep"* ]]; then exit 1; fi; exit 0'
  run ./agy-box-manager desktop agy-box-sec --stop
  [ "$status" -eq 0 ]
  [ ! -e "$box_home/.local/state/agy-box/vdi-session.secret" ]
}
