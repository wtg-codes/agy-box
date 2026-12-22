#!/bin/bash
set -euo pipefail

PUID=${PUID:-9000}
PGID=${PGID:-9000}

validate_uid_gid() {
    local label=$1 val=$2
    if [[ ! "$val" =~ ^[1-9][0-9]{0,9}$ ]] || [ "$val" -lt 1000 ] || [ "$val" -gt 2147483647 ]; then
        echo "entrypoint: ERROR: ${label} must be an integer between 1000 and 2147483647 (got '${val}')" >&2
        return 1
    fi
}

sudo_is_enabled() {
    # Passwordless sudo is disabled by default; require explicit opt-in via AGY_ENABLE_SUDO=true.
    # AGY_DISABLE_SUDO=true always takes precedence to force sudo off.
    if [ "${AGY_DISABLE_SUDO:-false}" = "true" ]; then
        return 1
    fi
    [ "${AGY_ENABLE_SUDO:-false}" = "true" ]
}

configure_sudoers() {
    local sudoers_file=$1
    local sudoers_dir
    sudoers_dir="$(dirname "$sudoers_file")"
    if sudo_is_enabled; then
        mkdir -p "$sudoers_dir"
        printf 'agyuser ALL=(ALL:ALL) NOPASSWD:ALL\n' > "$sudoers_file"
        chmod 0440 "$sudoers_file"
    else
        rm -f "$sudoers_file"
        gpasswd -d agyuser sudo >/dev/null 2>&1 || true
    fi
}

fix_home_ownership() {
    local home_dir=${1%/} puid=$2 pgid=$3
    if [ -z "$home_dir" ] || [ ! -d "$home_dir" ] || [ -L "$home_dir" ]; then
        return 0
    fi
    chown -h "$puid:$pgid" "$home_dir" 2>/dev/null || true
    find "$home_dir" -mindepth 1 \
        \( -path "${home_dir}/.ssh*" -o -path "${home_dir}/.gitconfig" -o -path "${home_dir}/.config/gcloud" \) -prune \
        -o -exec chown -h "$puid:$pgid" {} + 2>/dev/null || true
}

fix_optional_volume_ownership() {
    local enabled=$1 target_dir=${2%/} puid=$3 pgid=$4
    if [ "$enabled" != "true" ]; then
        return 0
    fi
    if [ -z "$target_dir" ] || [ ! -d "$target_dir" ] || [ -L "$target_dir" ] || [ ! -w "$target_dir" ]; then
        return 0
    fi
    chown -hR "$puid:$pgid" "$target_dir" 2>/dev/null || true
}

seed_skel_safe() {
    local skel_dir=${1%/} target_home=${2%/}
    [ -n "$skel_dir" ] && [ -d "$skel_dir" ] || return 0
    [ -n "$target_home" ] && [ -d "$target_home" ] && [ ! -L "$target_home" ] && [ -w "$target_home" ] || return 0

    local rel src dst parent check_path part symlink_found
    local -a parts
    while IFS= read -r -d '' src; do
        rel="${src#"${skel_dir}/"}"
        [ -n "$rel" ] || continue
        dst="${target_home}/${rel}"

        # Refuse to traverse or overwrite any symlink component under target_home
        check_path="$target_home"
        symlink_found=0
        IFS='/' read -r -a parts <<< "$rel"
        for part in "${parts[@]}"; do
            check_path="${check_path}/${part}"
            if [ -L "$check_path" ]; then
                symlink_found=1
                break
            fi
        done
        [ "$symlink_found" -eq 0 ] || continue

        if [ -d "$src" ] && [ ! -L "$src" ]; then
            if [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
                mkdir -p "$dst" 2>/dev/null || true
            fi
        else
            parent="$(dirname "$dst")"
            if [ -d "$parent" ] && [ ! -L "$parent" ] && [ ! -e "$dst" ] && [ ! -L "$dst" ]; then
                cp -pP "$src" "$dst" 2>/dev/null || true
            fi
        fi
    done < <(find "$skel_dir" -mindepth 1 -print0 2>/dev/null)

    if [ -d "${target_home}/Desktop" ] && [ ! -L "${target_home}/Desktop" ]; then
        rm -f "${target_home}/Desktop/SetupAssistant.desktop" \
              "${target_home}/Desktop/Setup.desktop" 2>/dev/null || true
    fi
}

tighten_home_permissions() {
    local target_home=${1%/}
    if [ -n "$target_home" ] && [ -d "$target_home" ] && [ ! -L "$target_home" ] && [ -w "$target_home" ]; then
        chmod 0700 "$target_home" 2>/dev/null || true
    fi
    if [ -n "$target_home" ] && [ -d "${target_home}/.config" ] && [ ! -L "${target_home}/.config" ] && [ -w "${target_home}/.config" ]; then
        chmod 0700 "${target_home}/.config" 2>/dev/null || true
    fi
}

_ep_log() {
    if [ "${AGY_LOG_DISABLED:-0}" = "1" ]; then
        return 0
    fi
    local check_dir="$_ep_home"
    if [ -n "${AGY_BOX_STATE_DIR:-}" ]; then
        check_dir="$(dirname "$AGY_BOX_STATE_DIR")"
    fi
    if [ -d "$check_dir" ] && [ ! -L "$check_dir" ] && [ -w "$check_dir" ]; then
        if [ -L "$_ep_state_dir" ]; then
            return 0
        fi
        mkdir -p "$_ep_state_dir" 2>/dev/null || return 0
        if [ -L "${_ep_state_dir}/entrypoint.log" ]; then
            return 0
        fi
        printf '[%s] [entrypoint] %s\n' "$(date -Iseconds)" "$*" >> "${_ep_state_dir}/entrypoint.log" 2>/dev/null || true
    fi
}

main() {
    if [ "$(id -u)" -eq 0 ]; then
        if [ "${_AGY_ENTRYPOINT_DROPPED:-0}" = "1" ]; then
            echo "entrypoint: ERROR: privilege drop to agyuser did not change UID from 0" >&2
            exit 1
        fi

        validate_uid_gid "PUID" "$PUID" || exit 1
        validate_uid_gid "PGID" "$PGID" || exit 1

        # Ensure group exists and matches requested PGID
        if getent group agygroup >/dev/null; then
            groupmod -o -g "$PGID" agygroup
        elif ! getent group "$PGID" >/dev/null; then
            groupadd -o -g "$PGID" agygroup
        fi

        # Ensure user exists and matches requested PUID/PGID (password stays locked)
        if id -u agyuser >/dev/null 2>&1; then
            if sudo_is_enabled; then
                usermod -o -u "$PUID" -g "$PGID" -aG sudo agyuser
            else
                usermod -o -u "$PUID" -g "$PGID" agyuser
            fi
        else
            if sudo_is_enabled; then
                useradd -o -u "$PUID" -g "$PGID" -G sudo -d /home/agyuser -m -s /bin/bash agyuser
            else
                useradd -o -u "$PUID" -g "$PGID" -d /home/agyuser -m -s /bin/bash agyuser
            fi
            passwd -l agyuser >/dev/null
        fi

        # Configure sudoers: disabled by default, opt-in via AGY_ENABLE_SUDO=true
        configure_sudoers "/etc/sudoers.d/agyuser"

        local sudo_state="disabled"
        if sudo_is_enabled; then
            sudo_state="enabled"
        fi

        # Fix ownership of home (skipping sensitive/read-only mounts via -prune so .config/gcloud is untouched)
        if [ ! -e /home/agyuser ] && [ ! -L /home/agyuser ]; then
            mkdir -p /home/agyuser
        fi
        fix_home_ownership "/home/agyuser" "$PUID" "$PGID"

        # Never mutate bind-mounted /workspace or /config as root unless explicitly opted in
        fix_optional_volume_ownership "${AGY_CHOWN_WORKSPACE:-false}" "/workspace" "$PUID" "$PGID"
        fix_optional_volume_ownership "${AGY_CHOWN_CONFIG:-false}" "/config" "$PUID" "$PGID"

        # Drop privileges to agyuser before seeding /etc/skel, tightening perms, or writing logs
        export HOME="/home/agyuser"
        export _AGY_ENTRYPOINT_DROPPED=1
        export _AGY_ENTRYPOINT_SUDO_STATE="$sudo_state"
        exec gosu agyuser "$0" "$@"
    else
        _ep_home="${HOME:-/home/agyuser}"
        _ep_state_dir="${AGY_BOX_STATE_DIR:-${_ep_home}/.local/state/agy-box}"

        # Seed /etc/skel safely as the unprivileged user (never as root)
        seed_skel_safe "/etc/skel" "$_ep_home"
        tighten_home_permissions "$_ep_home"

        if [ "${_AGY_ENTRYPOINT_DROPPED:-0}" = "1" ]; then
            _ep_log "[INFO] Configured agyuser (uid=$(id -u), gid=$(id -g), sudo=${_AGY_ENTRYPOINT_SUDO_STATE:-disabled}) and seeded /etc/skel"
        else
            _ep_log "[INFO] Started directly as unprivileged user (uid=$(id -u))"
        fi
        _ep_log "[CMD] exec $*"

        unset _AGY_ENTRYPOINT_DROPPED _AGY_ENTRYPOINT_SUDO_STATE
        exec "$@"
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
