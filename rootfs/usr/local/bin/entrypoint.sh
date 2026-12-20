#!/bin/bash
set -euo pipefail

PUID=${PUID:-9000}
PGID=${PGID:-9000}

validate_uid_gid() {
    local label=$1 val=$2
    if [[ ! "$val" =~ ^[1-9][0-9]{0,9}$ ]] || [ "$val" -lt 1000 ]; then
        echo "entrypoint: ERROR: ${label} must be an integer >= 1000 (got '${val}')" >&2
        exit 1
    fi
}

if [ "$(id -u)" -eq 0 ]; then
    validate_uid_gid "PUID" "$PUID"
    validate_uid_gid "PGID" "$PGID"
    _ep_home="/home/agyuser"
else
    _ep_home="${HOME:-/home/agyuser}"
fi
_ep_state_dir="${AGY_BOX_STATE_DIR:-${_ep_home}/.local/state/agy-box}"

_ep_log() {
    if [ "${AGY_LOG_DISABLED:-0}" = "1" ]; then
        return 0
    fi
    local check_dir="$_ep_home"
    if [ -n "${AGY_BOX_STATE_DIR:-}" ]; then
        check_dir="$(dirname "$AGY_BOX_STATE_DIR")"
    fi
    if [ -d "$check_dir" ] && [ -w "$check_dir" ]; then
        mkdir -p "$_ep_state_dir" 2>/dev/null || return 0
        printf '[%s] [entrypoint] %s\n' "$(date -Iseconds)" "$*" >> "$_ep_state_dir/entrypoint.log" 2>/dev/null || true
    fi
}

if [ "$(id -u)" -eq 0 ]; then
    # Ensure group exists and matches requested PGID
    if getent group agygroup >/dev/null; then
        groupmod -o -g "$PGID" agygroup
    elif ! getent group "$PGID" >/dev/null; then
        groupadd -o -g "$PGID" agygroup
    fi

    # Ensure user exists and matches requested PUID/PGID (password stays locked)
    if id -u agyuser >/dev/null 2>&1; then
        if [ "${AGY_DISABLE_SUDO:-false}" = "true" ]; then
            usermod -o -u "$PUID" -g "$PGID" agyuser
        else
            usermod -o -u "$PUID" -g "$PGID" -aG sudo agyuser
        fi
    else
        if [ "${AGY_DISABLE_SUDO:-false}" = "true" ]; then
            useradd -o -u "$PUID" -g "$PGID" -d /home/agyuser -m -s /bin/bash agyuser
        else
            useradd -o -u "$PUID" -g "$PGID" -G sudo -d /home/agyuser -m -s /bin/bash agyuser
        fi
        passwd -l agyuser >/dev/null
    fi

    # Configure passwordless sudo by default, or revoke it when AGY_DISABLE_SUDO=true
    if [ "${AGY_DISABLE_SUDO:-false}" = "true" ]; then
        rm -f /etc/sudoers.d/agyuser
        gpasswd -d agyuser sudo >/dev/null 2>&1 || true
        _ep_log "[INFO] Disabled sudo access for agyuser (AGY_DISABLE_SUDO=true)"
    else
        mkdir -p /etc/sudoers.d
        printf 'agyuser ALL=(ALL:ALL) NOPASSWD:ALL\n' > /etc/sudoers.d/agyuser
        chmod 0440 /etc/sudoers.d/agyuser
    fi

    # Seed /etc/skel into /home/agyuser when bind-mounted from an empty host directory
    mkdir -p /home/agyuser
    if [ -d /etc/skel ]; then
        cp -rn /etc/skel/. /home/agyuser/ 2>/dev/null || true
    fi
    rm -f /home/agyuser/Desktop/SetupAssistant.desktop /home/agyuser/Desktop/Setup.desktop 2>/dev/null || true

    _ep_log "[INFO] Configured agyuser (uid=${PUID}, gid=${PGID}) and seeded /etc/skel"

    # Fix ownership of home (skipping sensitive/read-only mounts via -prune so .config/gcloud is untouched)
    chown "$PUID:$PGID" /home/agyuser 2>/dev/null || true
    find /home/agyuser -mindepth 1 \
        \( -path '/home/agyuser/.ssh*' -o -path '/home/agyuser/.gitconfig' -o -path '/home/agyuser/.config/gcloud' \) -prune \
        -o -exec chown -h "$PUID:$PGID" {} + 2>/dev/null || true
    if [ -d /home/agyuser ] && [ -w /home/agyuser ]; then
        chmod 0700 /home/agyuser 2>/dev/null || true
    fi
    if [ -d /home/agyuser/.config ] && [ -w /home/agyuser/.config ]; then
        chmod 0700 /home/agyuser/.config 2>/dev/null || true
    fi
    if [ -d /workspace ] && [ "${AGY_CHOWN_WORKSPACE:-false}" = "true" ]; then
        chown -R "$PUID:$PGID" /workspace 2>/dev/null || true
    fi
    if [ -d /config ]; then
        chown -R "$PUID:$PGID" /config 2>/dev/null || true
    fi

    _ep_log "[CMD] exec gosu agyuser $*"
    if [ -d "$_ep_state_dir" ]; then
        chown -R "$PUID:$PGID" "$_ep_state_dir" 2>/dev/null || true
    fi

    # Execute requested command as agyuser
    exec gosu agyuser "$@"
else
    # Container was started directly as an unprivileged user (e.g., --user flag)
    if [ -d /etc/skel ] && [ -w /home/agyuser ]; then
        cp -rn /etc/skel/. /home/agyuser/ 2>/dev/null || true
        rm -f /home/agyuser/Desktop/SetupAssistant.desktop /home/agyuser/Desktop/Setup.desktop 2>/dev/null || true
    fi
    if [ -d /home/agyuser ] && [ -w /home/agyuser ]; then
        chmod 0700 /home/agyuser 2>/dev/null || true
    fi
    if [ -d /home/agyuser/.config ] && [ -w /home/agyuser/.config ]; then
        chmod 0700 /home/agyuser/.config 2>/dev/null || true
    fi
    _ep_log "[INFO] Started directly as unprivileged user (uid=$(id -u))"
    _ep_log "[CMD] exec $*"
    exec "$@"
fi
