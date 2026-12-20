# ADR-0002: Credentials Storage via Mode-Aware D-Bus Keyring Forwarding and `--password-store=basic` Fallback

## Status
Accepted (Updated — removed nonexistent `python3-keyrings.alt` / `KEYRING_CRYPT_PASSWORD` / `agy-setup-helper` design)

## Context
Google Chrome/Chromium, Visual Studio Code, and Electron-based tools store session tokens and saved passwords using a desktop keyring service (GNOME Keyring or KWallet via the `org.freedesktop.secrets` D-Bus interface) when available.

Inside `agy-box`, runtime connectivity to a host D-Bus secret service depends on the selected mode:
- **Sandbox mode (default)**: Runs as a standalone rootless container with `AGY_KEYRING_MODE="isolated"`. No host D-Bus session bus is forwarded into the container.
- **Workstation mode (`--mode workstation`, optional)**: Runs via Distrobox with `AGY_KEYRING_MODE="host"` by default and forwards the host D-Bus session socket (`$DBUS_SESSION_BUS_ADDRESS`). Even in workstation mode, headless sessions or minimal desktops may lack a reachable `org.freedesktop.secrets` provider.

Without a graceful fallback, Chrome/Chromium and VS Code stall on keyring prompts or fail silently when D-Bus or a secret service is unavailable.

## Decision
We implement a **mode-aware two-tier credential storage strategy**:

1. **Client Libraries in Base Image**:
   - Install `libsecret-1-0` and `python3-keyring` inside the container image via `scripts/install-agent-deps.sh`.
   - In **workstation mode** (`AGY_KEYRING_MODE="host"` default), forward the host D-Bus session bus (`XDG_RUNTIME_DIR`, `DBUS_SESSION_BUS_ADDRESS`, `GNOME_KEYRING_CONTROL`) so applications can query the host Secret Service daemon directly.
   - In **sandbox mode** (`AGY_KEYRING_MODE="isolated"` default), omit host D-Bus forwarding entirely to preserve session isolation.
2. **Automatic `--password-store=basic` Wrapper Fallback**:
   - The container wraps `/usr/bin/google-chrome-stable` (and Chromium on `arm64`) and `/usr/bin/code` (VS Code) in `scripts/install-agent-deps.sh`.
   - Unless the caller already passed an explicit `--password-store=...` flag, each wrapper checks:
     1. Whether `AGY_PASSWORD_STORE="basic"` is set, or
     2. Whether `AGY_KEYRING_MODE="isolated"` is set, or
     3. Whether `DBUS_SESSION_BUS_ADDRESS` is empty, or
     4. Whether `dbus-send` cannot find `org.freedesktop.secrets` in `org.freedesktop.DBus.ListNames` or `org.freedesktop.DBus.ListActivatableNames`.
   - If any condition matches, the wrapper automatically appends `--password-store=basic` so the browser/editor stores credentials locally in the container's isolated home directory (`~/.config/agy-box/homes/<box>`) without hanging on D-Bus.

> **Note:** Earlier drafts of this ADR described installing `python3-keyrings.alt` and prompting via a removed `agy-setup-helper` to export `KEYRING_CRYPT_PASSWORD` into `~/.config/environment.d/agy-box.conf`. That mechanism was never shipped and has been replaced by the automatic `--password-store=basic` wrapper fallback above.

## Consequences
### Trade-offs
- **What becomes easier**:
  - Seamless host keyring integration in workstation mode when a host Secret Service daemon is running.
  - Zero-prompt, zero-hang startup in sandbox mode and headless/SSH environments without requiring master password prompts or plaintext password environment files.
  - Minimal image footprint (no extra `python3-keyrings.alt` dependency).
- **What becomes harder**:
  - In isolated/`--password-store=basic` mode, stored browser/editor credentials are not encrypted by a host OS keyring; security relies on host user home directory permissions and rootless container isolation.
  - Users running sandbox mode cannot share host Chrome/VS Code sign-in sessions automatically and authenticate inside the isolated box home instead.
