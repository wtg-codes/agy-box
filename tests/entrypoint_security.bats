#!/usr/bin/env bats
# Security regression tests for Containerfile, rootfs/usr/local/bin/entrypoint.sh,
# and scripts/assert-box.sh (#93).

setup() {
  REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
  ENTRYPOINT="$REPO_ROOT/rootfs/usr/local/bin/entrypoint.sh"
  CONTAINERFILE="$REPO_ROOT/Containerfile"
  ASSERT_BOX="$REPO_ROOT/scripts/assert-box.sh"

  TEST_DIR="$(mktemp -d)"
  MOCK_BIN="$TEST_DIR/bin"
  mkdir -p "$MOCK_BIN"

  export ORIGINAL_PATH="$PATH"
  export ORIGINAL_HOME="$HOME"
  export HOME="$TEST_DIR/home"
  mkdir -p "$HOME"
  unset AGY_ENABLE_SUDO AGY_DISABLE_SUDO AGY_CHOWN_WORKSPACE AGY_CHOWN_CONFIG
  unset AGY_BOX_STATE_DIR AGY_LOG_DISABLED _AGY_ENTRYPOINT_DROPPED _AGY_ENTRYPOINT_SUDO_STATE
  export PATH="$MOCK_BIN:$PATH"
}

teardown() {
  export PATH="$ORIGINAL_PATH"
  export HOME="$ORIGINAL_HOME"
  chmod -R u+w "$TEST_DIR" 2>/dev/null || true
  rm -rf "$TEST_DIR" 2>/dev/null || true
}

@test "#93: Containerfile locks agyuser password and does not bake NOPASSWD:ALL sudo into image" {
  grep -Fq 'passwd -l agyuser' "$CONTAINERFILE"
  ! grep -Fq 'chpasswd' "$CONTAINERFILE"
  ! grep -Fq 'agyuser:agyuser' "$CONTAINERFILE"
  ! grep -Fq 'NOPASSWD:ALL' "$CONTAINERFILE"
  ! grep -Eq 'useradd.*-G[[:space:]]+sudo' "$CONTAINERFILE"
}

@test "#93: validate_uid_gid rejects 0, <1000, non-integers, leading zeros, and overflow; accepts >=1000" {
  local bad
  for bad in "0" "1" "999" "-1" "01000" "abc" "1000;id" "2147483648" ""; do
    run bash -c 'source "$1" && validate_uid_gid PUID "$2"' _ "$ENTRYPOINT" "$bad"
    [ "$status" -ne 0 ]
    [[ "$output" == *"must be an integer between 1000 and 2147483647"* ]]
  done

  local good
  for good in "1000" "9000" "65534" "2147483647"; do
    run bash -c 'source "$1" && validate_uid_gid PUID "$2"' _ "$ENTRYPOINT" "$good"
    [ "$status" -eq 0 ]
  done
}

@test "#93: entrypoint rejects PUID=0 or PGID=0 in root mode before touching usermod/groupmod/gosu" {
  local call_log="$TEST_DIR/root_calls.log"
  cat <<'EOF' > "$MOCK_BIN/id"
#!/bin/bash
if [ "${1:-}" = "-u" ] && [ -z "${2:-}" ]; then
  echo "0"
  exit 0
fi
exec /usr/bin/id "$@"
EOF
  chmod +x "$MOCK_BIN/id"

  local cmd
  for cmd in groupmod groupadd usermod useradd gosu; do
    cat <<EOF > "$MOCK_BIN/$cmd"
#!/bin/bash
echo "$cmd \$*" >> "$call_log"
exit 0
EOF
    chmod +x "$MOCK_BIN/$cmd"
  done

  run env PUID=0 PGID=9000 "$ENTRYPOINT" true
  [ "$status" -ne 0 ]
  [[ "$output" == *"PUID must be an integer"* ]]
  [ ! -e "$call_log" ]

  run env PUID=9000 PGID=0 "$ENTRYPOINT" true
  [ "$status" -ne 0 ]
  [[ "$output" == *"PGID must be an integer"* ]]
  [ ! -e "$call_log" ]
}

@test "#93: sudo is disabled by default, opt-in via AGY_ENABLE_SUDO=true, and AGY_DISABLE_SUDO=true always wins" {
  local sudoers_file="$TEST_DIR/sudoers.d/agyuser"
  local gpasswd_log="$TEST_DIR/gpasswd.log"

  cat <<EOF > "$MOCK_BIN/gpasswd"
#!/bin/bash
echo "gpasswd \$*" >> "$gpasswd_log"
exit 0
EOF
  chmod +x "$MOCK_BIN/gpasswd"

  # Pre-create stale sudoers file to prove default cleans it up
  mkdir -p "$(dirname "$sudoers_file")"
  printf 'agyuser ALL=(ALL:ALL) NOPASSWD:ALL\n' > "$sudoers_file"

  # 1. Default: disabled
  run bash -c 'source "$1" && configure_sudoers "$2"' _ "$ENTRYPOINT" "$sudoers_file"
  [ "$status" -eq 0 ]
  [ ! -e "$sudoers_file" ]
  grep -Fq 'gpasswd -d agyuser sudo' "$gpasswd_log"

  # 2. Explicit opt-in: AGY_ENABLE_SUDO=true
  : > "$gpasswd_log"
  run env AGY_ENABLE_SUDO=true bash -c 'source "$1" && configure_sudoers "$2"' _ "$ENTRYPOINT" "$sudoers_file"
  [ "$status" -eq 0 ]
  [ -f "$sudoers_file" ]
  [ "$(stat -c '%a' "$sudoers_file")" = "440" ]
  grep -Fq 'agyuser ALL=(ALL:ALL) NOPASSWD:ALL' "$sudoers_file"

  # 3. AGY_DISABLE_SUDO=true revokes even when AGY_ENABLE_SUDO=true is also set
  run env AGY_ENABLE_SUDO=true AGY_DISABLE_SUDO=true bash -c 'source "$1" && configure_sudoers "$2"' _ "$ENTRYPOINT" "$sudoers_file"
  [ "$status" -eq 0 ]
  [ ! -e "$sudoers_file" ]
  grep -Fq 'gpasswd -d agyuser sudo' "$gpasswd_log"
}

@test "#93: fix_home_ownership uses chown -h and prunes .config/gcloud, .ssh*, and .gitconfig" {
  local fake_home="$TEST_DIR/fake_home"
  local outside="$TEST_DIR/outside_secret"
  local chown_log="$TEST_DIR/chown.log"

  mkdir -p "$fake_home/.ssh" "$fake_home/.config/gcloud/nested" "$fake_home/.config/app"
  touch "$fake_home/.ssh/id_ed25519" \
        "$fake_home/.gitconfig" \
        "$fake_home/.config/gcloud/credentials.db" \
        "$fake_home/.config/gcloud/nested/token.json" \
        "$fake_home/.config/app/settings.json" \
        "$fake_home/readme.txt" \
        "$outside"
  ln -s "$outside" "$fake_home/link_out"

  cat <<EOF > "$MOCK_BIN/chown"
#!/bin/bash
echo "chown \$*" >> "$chown_log"
exit 0
EOF
  chmod +x "$MOCK_BIN/chown"

  run bash -c 'source "$1" && fix_home_ownership "$2" 9000 9000' _ "$ENTRYPOINT" "$fake_home"
  [ "$status" -eq 0 ]
  [ -s "$chown_log" ]

  # Every chown invocation must use -h (no symlink dereference)
  while IFS= read -r line; do
    [[ "$line" == "chown -h "* ]]
  done < "$chown_log"

  # Normal paths and non-gcloud config paths are chowned
  grep -Fq "$fake_home/readme.txt" "$chown_log"
  grep -Fq "$fake_home/.config/app/settings.json" "$chown_log"

  # Protected paths must NEVER appear in chown invocations
  ! grep -Fq ".config/gcloud" "$chown_log"
  ! grep -Fq ".ssh" "$chown_log"
  ! grep -Fq ".gitconfig" "$chown_log"
  ! grep -Fq "$outside" "$chown_log"

  # Symlinked home directory itself must be skipped entirely
  : > "$chown_log"
  local sym_home="$TEST_DIR/sym_home"
  ln -s "$fake_home" "$sym_home"
  run bash -c 'source "$1" && fix_home_ownership "$2" 9000 9000' _ "$ENTRYPOINT" "$sym_home"
  [ "$status" -eq 0 ]
  [ ! -s "$chown_log" ]
}

@test "#93: fix_optional_volume_ownership gates /workspace and /config, skips symlinks and read-only dirs" {
  local vol_dir="$TEST_DIR/vol_config"
  local sym_dir="$TEST_DIR/sym_config"
  local ro_dir="$TEST_DIR/ro_config"
  local chown_log="$TEST_DIR/vol_chown.log"

  mkdir -p "$vol_dir" "$ro_dir"
  ln -s "$vol_dir" "$sym_dir"
  chmod 500 "$ro_dir"

  cat <<EOF > "$MOCK_BIN/chown"
#!/bin/bash
echo "chown \$*" >> "$chown_log"
exit 0
EOF
  chmod +x "$MOCK_BIN/chown"

  # Disabled by default -> never touches directory
  run bash -c 'source "$1" && fix_optional_volume_ownership "false" "$2" 9000 9000' _ "$ENTRYPOINT" "$vol_dir"
  [ "$status" -eq 0 ]
  [ ! -e "$chown_log" ]

  # Enabled on symlink -> skipped
  run bash -c 'source "$1" && fix_optional_volume_ownership "true" "$2" 9000 9000' _ "$ENTRYPOINT" "$sym_dir"
  [ "$status" -eq 0 ]
  [ ! -e "$chown_log" ]

  # Enabled on non-writable directory -> skipped (note: root bypasses mode 500 via CAP_DAC_OVERRIDE)
  if [ ! -w "$ro_dir" ]; then
    run bash -c 'source "$1" && fix_optional_volume_ownership "true" "$2" 9000 9000' _ "$ENTRYPOINT" "$ro_dir"
    [ "$status" -eq 0 ]
    [ ! -e "$chown_log" ]
  fi
  chmod 700 "$ro_dir"

  # Enabled on real writable directory -> uses chown -hR
  run bash -c 'source "$1" && fix_optional_volume_ownership "true" "$2" 9000 9000' _ "$ENTRYPOINT" "$vol_dir"
  [ "$status" -eq 0 ]
  grep -Fq "chown -hR 9000:9000 $vol_dir" "$chown_log"

  # Verify entrypoint.sh gates both /workspace and /config with no unconditional chown on /config
  grep -Fq 'AGY_CHOWN_WORKSPACE' "$ENTRYPOINT"
  grep -Fq 'AGY_CHOWN_CONFIG' "$ENTRYPOINT"
  ! grep -Eq 'chown[[:space:]]+-R.*"/config"|chown[[:space:]]+-R.*/config' "$ENTRYPOINT"
}

@test "#93: seed_skel_safe copies skel preserving mode/existing files and refuses to traverse symlinks" {
  local skel="$TEST_DIR/skel"
  local target="$TEST_DIR/target_home"
  local outside_desktop="$TEST_DIR/outside_desktop"
  local outside_cfg="$TEST_DIR/outside_cfg"
  local outside_file="$TEST_DIR/dangling_target"

  mkdir -p "$skel/Desktop" "$skel/.config/app"
  printf '# default bashrc\n' > "$skel/.bashrc"
  printf 'existing=default\n' > "$skel/.profile"
  printf '[Desktop Entry]\nName=App\n' > "$skel/Desktop/App.desktop"
  chmod 755 "$skel/Desktop/App.desktop"
  printf 'theme=dark\n' > "$skel/.config/app/config.ini"

  # 1. Clean home seeding + legacy cleanup + no-clobber
  mkdir -p "$target/Desktop"
  printf 'custom=keep\n' > "$target/.profile"
  touch "$target/Desktop/SetupAssistant.desktop" "$target/Desktop/Setup.desktop"

  run bash -c 'source "$1" && seed_skel_safe "$2" "$3"' _ "$ENTRYPOINT" "$skel" "$target"
  [ "$status" -eq 0 ]
  [ -f "$target/.bashrc" ]
  [ -x "$target/Desktop/App.desktop" ]
  [ -f "$target/.config/app/config.ini" ]
  grep -Fq 'custom=keep' "$target/.profile"
  [ ! -e "$target/Desktop/SetupAssistant.desktop" ]
  [ ! -e "$target/Desktop/Setup.desktop" ]

  # 2. Symlink attack: Desktop -> outside_desktop, .config -> outside_cfg, .bashrc -> dangling outside_file
  local hostile="$TEST_DIR/hostile_home"
  mkdir -p "$hostile" "$outside_desktop" "$outside_cfg"
  chmod 755 "$outside_cfg"
  touch "$outside_desktop/SetupAssistant.desktop"
  ln -s "$outside_desktop" "$hostile/Desktop"
  ln -s "$outside_cfg" "$hostile/.config"
  ln -s "$outside_file" "$hostile/.bashrc"

  run bash -c 'source "$1" && seed_skel_safe "$2" "$3" && tighten_home_permissions "$3"' _ "$ENTRYPOINT" "$skel" "$hostile"
  [ "$status" -eq 0 ]
  # Must not write through symlinked Desktop or delete files inside outside_desktop
  [ ! -e "$outside_desktop/App.desktop" ]
  [ -f "$outside_desktop/SetupAssistant.desktop" ]
  # Must not write through symlinked .config or chmod outside_cfg
  [ ! -e "$outside_cfg/app" ]
  [ "$(stat -c '%a' "$outside_cfg")" = "755" ]
  # Must not create target of dangling .bashrc symlink
  [ ! -e "$outside_file" ]
  # Non-symlinked file (.profile) still seeds cleanly
  [ -f "$hostile/.profile" ]
}

@test "#93: entrypoint drops privileges via gosu before skel seeding/logging and guards against re-exec loop" {
  # Verify root branch delegates seeding/logging via exec gosu agyuser "$0" "$@"
  # and never calls seed_skel_safe, tighten_home_permissions, or _ep_log before dropping privileges
  grep -Fq 'exec gosu agyuser "$0" "$@"' "$ENTRYPOINT"
  local root_block
  root_block="$(sed -n '/^main()/,/exec gosu agyuser/p' "$ENTRYPOINT")"
  [ -n "$root_block" ]
  ! grep -Fq 'seed_skel_safe' <<< "$root_block"
  ! grep -Fq 'tighten_home_permissions' <<< "$root_block"
  ! grep -Fq '_ep_log' <<< "$root_block"
  ! grep -Fq 'cp ' <<< "$root_block"

  # Guard: if _AGY_ENTRYPOINT_DROPPED=1 while still UID 0, abort instead of looping
  cat <<'EOF' > "$MOCK_BIN/id"
#!/bin/bash
if [ "${1:-}" = "-u" ] && [ -z "${2:-}" ]; then
  echo "0"
  exit 0
fi
exec /usr/bin/id "$@"
EOF
  chmod +x "$MOCK_BIN/id"

  run env _AGY_ENTRYPOINT_DROPPED=1 "$ENTRYPOINT" true
  [ "$status" -ne 0 ]
  [[ "$output" == *"did not change UID from 0"* ]]

  # Unprivileged phase unsets internal markers and refuses symlinked entrypoint.log
  cat <<'EOF' > "$MOCK_BIN/id"
#!/bin/bash
case "${1:-}" in
  -u|-g) echo "9000" ;;
  *) exec /usr/bin/id "$@" ;;
esac
EOF
  chmod +x "$MOCK_BIN/id"
  local outside_log="$TEST_DIR/outside.log"
  mkdir -p "$HOME/.local/state/agy-box"
  ln -s "$outside_log" "$HOME/.local/state/agy-box/entrypoint.log"

  run env _AGY_ENTRYPOINT_DROPPED=1 _AGY_ENTRYPOINT_SUDO_STATE=disabled "$ENTRYPOINT" \
    bash -c 'test -z "${_AGY_ENTRYPOINT_DROPPED:-}" && test -z "${_AGY_ENTRYPOINT_SUDO_STATE:-}"'
  [ "$status" -eq 0 ]
  [ ! -e "$outside_log" ]
}

@test "#93: scripts/assert-box.sh aligns with opt-in sudo and new entrypoint hardenings" {
  grep -Fq 'AGY_ENABLE_SUDO' "$ASSERT_BOX"
  grep -Fq '! sudo -n true' "$ASSERT_BOX"
  grep -Fq 'AGY_CHOWN_CONFIG' "$ASSERT_BOX"
  grep -Fq 'seed_skel_safe' "$ASSERT_BOX"
}
