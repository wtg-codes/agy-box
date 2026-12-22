#!/bin/bash
set -euo pipefail

TARGETARCH="${1:-amd64}"
if [[ "$TARGETARCH" =~ arm ]]; then
    TARGETARCH="arm64"
else
    TARGETARCH="amd64"
fi

export DEBIAN_FRONTEND=noninteractive

CURL_FLAGS=(-fsSL --proto '=https' --tlsv1.2 --connect-timeout 5 --max-time 120 --retry 5 --retry-delay 2)
CURL_DOWNLOAD_FLAGS=(-fsSL --proto '=https' --tlsv1.2 --http1.1 --connect-timeout 5 --max-time 300 --retry 5 --retry-delay 2)

TEMP_CLEANUP_PATHS=()
cleanup_temps() {
    local p
    for p in "${TEMP_CLEANUP_PATHS[@]}"; do
        rm -rf "$p"
    done
}
trap cleanup_temps EXIT

# install_apt_key <url> <dest_keyring> <expected_primary_fpr>
# Downloads an ASCII-armored APT signing key over HTTPS, verifies its exact
# primary GPG key fingerprint in an isolated GNUPGHOME, and writes the
# dearmored keyring to <dest_keyring>.
install_apt_key() {
    local url=$1 dest=$2 expected_fpr=$3
    local gnupg_home key_file actual_fpr
    mkdir -p "$(dirname "$dest")"
    gnupg_home="$(mktemp -d "${TMPDIR:-/tmp}/agy-apt-gpg.XXXXXX")"
    TEMP_CLEANUP_PATHS+=("$gnupg_home")
    chmod 0700 "$gnupg_home"
    key_file="${gnupg_home}/key.asc"

    curl "${CURL_FLAGS[@]}" "$url" -o "$key_file"
    actual_fpr="$(GNUPGHOME="$gnupg_home" gpg --batch --show-keys --with-colons "$key_file" | awk -F: '$1 == "pub" { want=1; next } $1 == "fpr" && want { print toupper($10); want=0 } $1 == "sub" { want=0 }')"
    if [ "$actual_fpr" != "$expected_fpr" ]; then
        echo "ERROR: GPG primary fingerprint mismatch for ${url}" >&2
        echo "  expected: ${expected_fpr}" >&2
        echo "  actual:   ${actual_fpr:-<none>}" >&2
        return 1
    fi
    GNUPGHOME="$gnupg_home" gpg --batch --yes --dearmor -o "$dest" "$key_file"
    chmod 0644 "$dest"
    rm -rf "$gnupg_home"
}

# write_chromium_wrapper <wrapper_path> <target_bin> <config_subdirs_csv> [base_flags...]
# Installs a hardened wrapper that:
#   - Inspects arguments exactly (immune to URL/filename substring spoofing)
#   - Falls back to --password-store=basic when SecretService is unavailable
#   - Enforces 0700 on $HOME/~/.config/app config dirs and 0600 on credential files
#   - Gates --no-sandbox behind AGY_NO_SANDBOX or a runtime userns capability probe
write_chromium_wrapper() {
    local wrapper_path=$1
    local target_bin=$2
    local config_subdirs_csv=$3
    shift 3
    local base_flags_decl=""
    local config_subdirs_decl=""
    local f d
    for f in "$@"; do
        base_flags_decl+=" $(printf '%q' "$f")"
    done
    local IFS=','
    local subdirs=()
    read -r -a subdirs <<< "$config_subdirs_csv"
    for d in "${subdirs[@]}"; do
        config_subdirs_decl+=" $(printf '%q' "$d")"
    done

    {
        cat <<EOF
#!/bin/bash
TARGET_BIN=$(printf '%q' "$target_bin")
BASE_FLAGS=(${base_flags_decl} )
CONFIG_SUBDIRS=(${config_subdirs_decl} )
EOF
        cat <<'WRAPPER_EOF'
extra_flags=()
has_password_store=false
using_basic_store=false
has_no_sandbox=false
prev_arg=""
for arg in "$@"; do
    if [ "$prev_arg" = "--password-store" ]; then
        if [ "$arg" = "basic" ]; then
            using_basic_store=true
        fi
        prev_arg=""
        continue
    fi
    case "$arg" in
        --)
            break
            ;;
        --password-store)
            has_password_store=true
            prev_arg="--password-store"
            ;;
        --password-store=*)
            has_password_store=true
            if [ "$arg" = "--password-store=basic" ]; then
                using_basic_store=true
            fi
            ;;
        --no-sandbox)
            has_no_sandbox=true
            ;;
    esac
done

if [ "$has_password_store" = "false" ]; then
    use_basic=false
    if [ "${AGY_PASSWORD_STORE:-}" = "basic" ] || [ "${AGY_KEYRING_MODE:-}" = "isolated" ] || [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ]; then
        use_basic=true
    elif command -v dbus-send >/dev/null 2>&1; then
        if ! dbus-send --session --reply-timeout=1500 --dest=org.freedesktop.DBus --type=method_call --print-reply /org/freedesktop/DBus org.freedesktop.DBus.ListNames 2>/dev/null | grep -q 'org\.freedesktop\.secrets' && \
           ! dbus-send --session --reply-timeout=1500 --dest=org.freedesktop.DBus --type=method_call --print-reply /org/freedesktop/DBus org.freedesktop.DBus.ListActivatableNames 2>/dev/null | grep -q 'org\.freedesktop\.secrets'; then
            use_basic=true
        fi
    fi
    if [ "$use_basic" = "true" ]; then
        extra_flags+=("--password-store=basic")
        using_basic_store=true
    fi
fi

if [ "$using_basic_store" = "true" ] && [ -n "${HOME:-}" ] && [ -d "$HOME" ]; then
    chmod 0700 "$HOME" 2>/dev/null || true
    mkdir -p "$HOME/.config" 2>/dev/null || true
    chmod 0700 "$HOME/.config" 2>/dev/null || true
    for subdir in "${CONFIG_SUBDIRS[@]}"; do
        cfg_dir="$HOME/.config/$subdir"
        if [ -d "$cfg_dir" ]; then
            chmod 0700 "$cfg_dir" 2>/dev/null || true
            find "$cfg_dir" -maxdepth 4 -type f \( \
                -name 'Local State' -o \
                -name 'Cookies' -o -name 'Cookies-journal' -o \
                -name 'Login Data' -o -name 'Login Data-journal' -o \
                -name 'Login Data For Account' -o -name 'Login Data For Account-journal' -o \
                -name 'Web Data' -o -name 'Web Data-journal' -o \
                -name 'state.vscdb' -o -name 'state.vscdb.backup' \
            \) -exec chmod 0600 {} + 2>/dev/null || true
        fi
    done
fi

if [ "$has_no_sandbox" = "false" ]; then
    need_no_sandbox=false
    case "${AGY_NO_SANDBOX:-auto}" in
        1|true|TRUE|yes|YES)
            need_no_sandbox=true
            ;;
        0|false|FALSE|no|NO)
            need_no_sandbox=false
            ;;
        *)
            if [ "$(id -u)" -eq 0 ]; then
                need_no_sandbox=true
            elif [ -r /proc/sys/kernel/unprivileged_userns_clone ] && [ "$(cat /proc/sys/kernel/unprivileged_userns_clone 2>/dev/null || echo 1)" = "0" ]; then
                need_no_sandbox=true
            elif [ -r /proc/sys/user/max_user_namespaces ] && [ "$(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo 1)" = "0" ]; then
                need_no_sandbox=true
            elif ! command -v unshare >/dev/null 2>&1 || ! unshare --user --map-root-user --net true >/dev/null 2>&1; then
                need_no_sandbox=true
            fi
            ;;
    esac
    if [ "$need_no_sandbox" = "true" ]; then
        extra_flags+=("--no-sandbox")
    fi
fi

exec "$TARGET_BIN" "${BASE_FLAGS[@]}" "${extra_flags[@]}" "$@"
WRAPPER_EOF
    } > "$wrapper_path"
    chmod +x "$wrapper_path"
}

# 1. Install system dependencies
echo "Installing agent dependencies..."
apt-get update && apt-get upgrade -y --no-install-recommends && apt-get install -y --no-install-recommends \
    sudo \
    git \
    curl \
    wget \
    jq \
    gnupg \
    python3-pip \
    python3-keyring \
    apt-transport-https \
    ca-certificates \
    libsecret-1-0 \
    tini \
    gosu \
    xvfb \
    x11vnc \
    icewm \
    novnc \
    websockify \
    xterm \
    xfce4-terminal \
    fonts-dejavu-core \
    pcmanfm \
    dbus-x11 \
    shared-mime-info \
    desktop-file-utils \
    hicolor-icon-theme \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

# Configure PCManFM (libfm) to launch trusted desktop shortcuts without "Execute File" prompt
if [ -f /etc/xdg/libfm/libfm.conf ]; then
    if grep -q '^[#[:space:]]*quick_exec=' /etc/xdg/libfm/libfm.conf; then
        sed -i 's/^[#[:space:]]*quick_exec=.*/quick_exec=1/' /etc/xdg/libfm/libfm.conf
    elif grep -q '^\[config\]' /etc/xdg/libfm/libfm.conf; then
        sed -i '/^\[config\]/a quick_exec=1' /etc/xdg/libfm/libfm.conf
    else
        printf '\n[config]\nquick_exec=1\n' >> /etc/xdg/libfm/libfm.conf
    fi
else
    mkdir -p /etc/xdg/libfm 2>/dev/null || true
    if [ -d /etc/xdg/libfm ]; then
        printf '[config]\nquick_exec=1\n' > /etc/xdg/libfm/libfm.conf
    fi
fi

# 2. Install Node.js (v22 LTS) via NodeSource (for Gemini CLI and modern tooling)
echo "Installing Node.js 22 LTS via NodeSource..."
install_apt_key \
    "https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key" \
    "/etc/apt/keyrings/nodesource.gpg" \
    "6F71F525282841EEDAF851B42F59B5F99B1BE0B4"
echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_22.x nodistro main" > /etc/apt/sources.list.d/nodesource.list
apt-get update && apt-get install -y --no-install-recommends nodejs && rm -rf /var/lib/apt/lists/*

# 3. Install Charm Gum
echo "Installing Charm Gum..."
install_apt_key \
    "https://repo.charm.sh/apt/gpg.key" \
    "/etc/apt/keyrings/charm.gpg" \
    "ED927B38BE981E53CA09153D03BBF595D4DFD35C"
echo "deb [signed-by=/etc/apt/keyrings/charm.gpg] https://repo.charm.sh/apt/ * *" > /etc/apt/sources.list.d/charm.list
apt-get update && apt-get install -y --no-install-recommends gum=0.17.0 && rm -rf /var/lib/apt/lists/*

# 4. Install Google Chrome (amd64) or Chromium (arm64) for agent-based browsing
if [[ "$TARGETARCH" = "arm64" ]]; then
    echo "Installing Chromium for arm64 via xtradeb PPA..."
    install_apt_key \
        "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x5301FA4FD93244FBC6F6149982BB6851C64F6880" \
        "/etc/apt/keyrings/xtradeb.gpg" \
        "5301FA4FD93244FBC6F6149982BB6851C64F6880"
    echo "deb [arch=arm64 signed-by=/etc/apt/keyrings/xtradeb.gpg] https://ppa.launchpadcontent.net/xtradeb/apps/ubuntu noble main" > /etc/apt/sources.list.d/xtradeb.list
    apt-get update && apt-get install -y --no-install-recommends chromium && rm -rf /var/lib/apt/lists/*

    # Locate chromium binary
    if command -v chromium &>/dev/null; then
        CHROMIUM_BIN=$(command -v chromium)
    elif command -v chromium-browser &>/dev/null; then
        CHROMIUM_BIN=$(command -v chromium-browser)
    else
        CHROMIUM_BIN="/usr/bin/chromium"
    fi
    write_chromium_wrapper \
        "/usr/bin/google-chrome-stable" \
        "$CHROMIUM_BIN" \
        "chromium,google-chrome" \
        --disable-dev-shm-usage --disable-gpu --disable-crash-reporter
else
    echo "Installing Google Chrome for amd64..."
    install_apt_key \
        "https://dl.google.com/linux/linux_signing_key.pub" \
        "/etc/apt/keyrings/googlechrome-linux-keyring.gpg" \
        "EB4C1BFD4F042F6DDDCCEC917721F63BD38B4796"
    echo 'deb [arch=amd64 signed-by=/etc/apt/keyrings/googlechrome-linux-keyring.gpg] https://dl.google.com/linux/chrome/deb/ stable main' > /etc/apt/sources.list.d/google.list
    apt-get update && apt-get install -y --no-install-recommends google-chrome-stable && rm -rf /var/lib/apt/lists/*

    # Apply wrappers for Electron/Chrome stability and container keyring fallback
    mv /usr/bin/google-chrome-stable /usr/bin/google-chrome-stable.orig
    write_chromium_wrapper \
        "/usr/bin/google-chrome-stable" \
        "/usr/bin/google-chrome-stable.orig" \
        "google-chrome,chromium" \
        --disable-dev-shm-usage --disable-gpu --disable-crash-reporter
fi

mkdir -p /usr/share/pixmaps 2>/dev/null || true
if [ ! -e /usr/share/pixmaps/google-chrome.png ]; then
    for candidate_icon in \
        /opt/google/chrome/product_logo_128.png \
        /usr/share/icons/hicolor/128x128/apps/google-chrome.png \
        /usr/share/icons/hicolor/128x128/apps/chromium.png \
        /usr/share/pixmaps/chromium.png; do
        if [ -f "$candidate_icon" ]; then
            ln -sf "$candidate_icon" /usr/share/pixmaps/google-chrome.png
            break
        fi
    done
fi

# 5. Install Visual Studio Code
echo "Installing Visual Studio Code..."
install_apt_key \
    "https://packages.microsoft.com/keys/microsoft.asc" \
    "/etc/apt/keyrings/packages.microsoft.gpg" \
    "BC528686B50D79E339D3721CEB3E94ADBE1229CF"
echo "deb [arch=${TARGETARCH} signed-by=/etc/apt/keyrings/packages.microsoft.gpg] https://packages.microsoft.com/repos/code stable main" > /etc/apt/sources.list.d/vscode.list
apt-get update && apt-get install -y --no-install-recommends code && rm -rf /var/lib/apt/lists/*

# Apply container wrapper for Visual Studio Code
if [ -f /usr/bin/code ]; then
    mv /usr/bin/code /usr/bin/code.orig
    write_chromium_wrapper \
        "/usr/bin/code" \
        "/usr/bin/code.orig" \
        "Code" \
        --disable-dev-shm-usage
fi
if [ -f /usr/share/pixmaps/com.visualstudio.code.png ] && [ ! -e /usr/share/pixmaps/vscode.png ]; then
    ln -sf /usr/share/pixmaps/com.visualstudio.code.png /usr/share/pixmaps/vscode.png
fi

# 6. Install Zed Editor
echo "Installing Zed Editor..."
ZED_VERSION="v1.33.0"
if [[ "$TARGETARCH" = "arm64" ]]; then
    ZED_ARCH="aarch64"
    ZED_SHA256="c5070589df922cdad12f247d2da66229a79baf648961171fcf6bd4e5b463158f"
else
    ZED_ARCH="x86_64"
    ZED_SHA256="6faf1458d6b77315b9db8d1e5d2ce8d38bf0b0ed31b70d546abc040760da3eba"
fi
ZED_URL="https://github.com/zed-industries/zed/releases/download/${ZED_VERSION}/zed-linux-${ZED_ARCH}.tar.gz"
ZED_TARBALL="$(mktemp "${TMPDIR:-/tmp}/zed-linux-${ZED_ARCH}.XXXXXX.tar.gz")"
TEMP_CLEANUP_PATHS+=("$ZED_TARBALL")
curl "${CURL_DOWNLOAD_FLAGS[@]}" "$ZED_URL" -o "$ZED_TARBALL"
echo "${ZED_SHA256}  ${ZED_TARBALL}" | sha256sum -c -
mkdir -p /usr/local/share/zed
tar --no-same-owner --no-same-permissions -xzf "$ZED_TARBALL" -C /usr/local/share/zed --strip-components=1
rm -f "$ZED_TARBALL"
ln -sf /usr/local/share/zed/bin/zed /usr/local/bin/zed
chmod -R ugo+rX /usr/local/share/zed
chmod +x /usr/local/bin/zed

# Integrate desktop assets and icons
if [ -d /usr/local/share/zed/share/icons ]; then
    mkdir -p /usr/share/icons/hicolor
    cp -R /usr/local/share/zed/share/icons/* /usr/share/icons/ 2>/dev/null || true
    if [ -f /usr/local/share/zed/share/icons/hicolor/512x512/apps/zed.png ]; then
        mkdir -p /usr/share/pixmaps
        cp /usr/local/share/zed/share/icons/hicolor/512x512/apps/zed.png /usr/share/pixmaps/zed.png 2>/dev/null || true
    fi
fi
if [ -d /usr/local/share/zed/share/applications ]; then
    mkdir -p /usr/share/applications
    cp /usr/local/share/zed/share/applications/*.desktop /usr/share/applications/ 2>/dev/null || true
fi
if command -v gtk-update-icon-cache >/dev/null 2>&1 && [ -d /usr/share/icons/hicolor ]; then
    gtk-update-icon-cache -f -t /usr/share/icons/hicolor 2>/dev/null || true
fi
