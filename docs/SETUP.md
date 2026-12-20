# Setup and Troubleshooting Guide

This guide details the system prerequisites, installation instructions, and resolutions for common issues when setting up and running the `agy-box` workspace environment.

---

## 1. System Requirements & Prerequisites

To run `agy-box`, your host machine requires:
- **Linux OS on x86_64 (amd64) or aarch64 (arm64)** (with systemd and standard user namespaces enabled). The `ghcr.io/wtg-codes/agy-box` image is published natively for both `linux/amd64` and `linux/arm64`, supporting PCs, servers, NVIDIA DGX Spark workstations, Apple Silicon (Asahi Linux), and ChromeOS Crostini.
- **A compatible container engine (required)**:
  - 🍎 **Podman** (Highly Recommended for native rootless user mappings and safety).
  - 🐳 **Docker** (Advisable with rootless configurations or user group mappings).
- **Distrobox** (`1.4.0` or newer, **optional — `--mode workstation` only**): Needed only if you want host-integrated workstation mode (host Wayland/X11, audio, and D-Bus SecretService forwarding). Default standalone `--mode sandbox` runs directly on rootless Podman or Docker without Distrobox.

### Quick Installation Guides

> [!TIP]
> Omit `distrobox` below if you only plan to run the default isolated sandbox mode (`--mode sandbox`).

#### Fedora / Silverblue / Kinoite:
```bash
# Default sandbox mode:
sudo dnf install podman

# Optional: add distrobox for --mode workstation
sudo dnf install distrobox
```

#### Ubuntu / Debian:
```bash
# Default sandbox mode:
sudo apt update && sudo apt install podman

# Optional: add distrobox for --mode workstation
sudo apt install distrobox
```

#### Arch Linux:
```bash
# Default sandbox mode:
sudo pacman -S podman

# Optional: add distrobox for --mode workstation
sudo pacman -S distrobox
```

---

## 2. Common User Obstacles & Troubleshooting (FAQ)

### Q1: "Permission Denied" errors appear when modifying files inside the workspace.
> [!NOTE]
> **Why it happens:** You are using standard system Docker as your container engine instead of Podman. Docker executes as a root-level daemon. When `agy-box` writes code files or configuration assets, Docker saves them to your host's drive with root ownership, locking your local host user out.

- **The Fix (Option A - Highly Recommended):** Install Podman, which resolves user namespace mappings natively. Once installed, `agy-box-manager` will automatically prioritize it over Docker.
- **The Fix (Option B):** Add your host user to the standard system Docker group and configure rootless namespaces. Follow the [Docker Rootless Mode Documentation](https://docs.docker.com/engine/security/rootless/).
- **The Fix (Option C - Automated Fallback for `--mode workstation`):** When using Distrobox (`--mode workstation`) with Docker, `agy-box-manager` automatically injects user/group ID mapping parameters (`--additional-flags "--user $(id -u):$(id -g)"`), though using rootless container storage is still recommended.

---

### Q2: My GUI applications or text editors refuse to open from inside the container.
> [!NOTE]
> **Workstation mode (`--mode workstation`, Distrobox) only.** In default `--mode sandbox`, host display sockets are intentionally isolated; run `agy-box-manager desktop` to use the browser-based noVNC VDI (bound to `127.0.0.1` by default).

> [!WARNING]
> **Why it happens (workstation mode):** Your host's window manager (Wayland or X11) is blocking connection attempts from outside the standard host namespace.

- **The Fix:** Grant local X11 access on your host system terminal, then enter your workstation box:
  ```bash
  # On your host system terminal:
  xhost +local:

  # Enter your workstation environment:
  agy-box-manager enter
  ```

---

### Q3: Commands or CLI tools I exported do not work in my host terminal.
> [!NOTE]
> **Workstation mode (`--mode workstation`, Distrobox) only.** Sandbox mode does not export container binaries to your host terminal.

> [!IMPORTANT]
> **Why it happens (workstation mode):** Your system shell does not know where to look for the custom wrapper binaries exported by Distrobox (or `~/.local/bin/agy-box-manager` after `agy-box-manager install-global`).

- **The Fix:** Ensure that `~/.local/bin` is configured in your system's global `$PATH` environment variable. Add the following line to the end of your `~/.bashrc` or `~/.zshrc`:
  ```bash
  export PATH="$HOME/.local/bin:$PATH"
  ```
  Save the file, and then run `source ~/.bashrc` or restart your terminal.

---

### Q4: How do I force agy-box to use Docker even if I have Podman installed?
> [!NOTE]
> **Why it happens:** Some team environments mandate Docker or have specific proxy and registry rules defined exclusively for Docker.

- **The Fix (`agy-box-manager`):** Set `AGY_CONTAINER_MANAGER="docker"` in `~/.config/agy-box/config.env`, or export `DBX_CONTAINER_MANAGER` before running manager commands (as long as the binary exists on `$PATH`):
  ```bash
  export DBX_CONTAINER_MANAGER="docker"
  agy-box-manager install
  ```

- **The Fix (plain Distrobox — `--mode workstation` / direct Distrobox only):** Create a configuration file at `~/.distroboxrc` on your host and manually define the execution runtime:
  ```bash
  # Force Docker engine globally
  DBX_CONTAINER_MANAGER="docker"
  ```
  Alternatively, you can set this variable in your host environment before calling `distrobox` directly:
  ```bash
  export DBX_CONTAINER_MANAGER="docker"
  distrobox enter agy-box
  ```

> [!TIP]
> If `DBX_CONTAINER_MANAGER` is unset or points to a binary not found on `$PATH`, `agy-box-manager` will automatically fall back to Podman (if installed), followed by Docker.

---

### Q5: How do I configure `agy-box-manager` defaults and options?
> [!NOTE]
> `agy-box-manager` has no separate `wizard` subcommand. On first run, it automatically initializes `~/.config/agy-box/config.env` with safe defaults (auto-detecting `DBX_CONTAINER_MANAGER`, then `podman`, then `docker`):

```bash
AGY_CONTAINER_MANAGER="podman"   # "podman" or "docker"
AGY_CONTAINER_ENGINE="podman"    # Matches AGY_CONTAINER_MANAGER
AGY_DEFAULT_MODE="sandbox"       # "sandbox" (default) or "workstation" (requires Distrobox)
AGY_KEYRING_MODE="isolated"      # Mode-aware default when omitted: "isolated" (sandbox) / "host" (workstation)
AGY_PROFILE_SEEDING="false"      # "true" mounts ~/.gitconfig, ~/.ssh, ~/.config/gcloud read-only
AGY_FORWARD_SSH_AGENT="false"    # Opt-in workstation-only SSH_AUTH_SOCK forwarding (requires AGY_PROFILE_SEEDING="true")
AGY_VDI_BIND="127.0.0.1"         # Loopback-only default; "0.0.0.0" exposes unauthenticated noVNC VDI
```

Edit `~/.config/agy-box/config.env` directly, or override per command using real `agy-box-manager` flags (run `agy-box-manager --help` to see all options):
```bash
# Create a box (defaults to --mode sandbox, loopback VDI 127.0.0.1, SSH agent forwarding off)
agy-box-manager install [-m sandbox|workstation] [-i <img>] [-n <name>] [--expose-vdi] [--forward-ssh-agent] [-y]

# Start or manage the browser noVNC VDI desktop
agy-box-manager desktop [box|stable|dev] [-p <port>] [-b <addr>] [--expose-vdi] [-r <WxH>] [-d|--stop|--status]

# Daily fleet operations
agy-box-manager status
agy-box-manager enter [box|stable|dev]
agy-box-manager doctor [box]
agy-box-manager update [box|stable|dev] [--all|--check]
agy-box-manager logs [box] [-n N] [-f]
agy-box-manager clean [box|--all] [--purge|--keep] [-y]
```
See [settings-reference.md](settings-reference.md) for the complete configuration schema.

---

### Q6: What if I don't want the container to access my host keyring or host dotfiles?
> [!IMPORTANT]
> If you work in sensitive, multi-tenant, or air-gapped environments, you may wish to prevent the container from accessing your host GNOME Keyring / KWallet, SSH keys, or cloud credentials.

This is already the **default for `--mode sandbox`**. To enforce the same isolation for `--mode workstation` as well, set these values in `~/.config/agy-box/config.env`:
```bash
AGY_KEYRING_MODE="isolated"
AGY_PROFILE_SEEDING="false"
AGY_FORWARD_SSH_AGENT="false"
```
When omitted from `config.env`, `AGY_KEYRING_MODE` defaults to `"isolated"` for `sandbox` mode and `"host"` for `workstation` mode, while `AGY_PROFILE_SEEDING` and `AGY_FORWARD_SSH_AGENT` both default to `"false"`.

When isolated mode is active:
* The host D-Bus session bus is not forwarded (unmounted in sandbox mode; `--unsetenv=DBUS_SESSION_BUS_ADDRESS` in isolated workstation mode). `agy-vdi` starts a container-local session `dbus-daemon` when needed.
* Browser and Electron wrappers (`antigravity`, `code`, Chrome/Chromium) fall back to `--password-store=basic` inside the box's isolated home, avoiding host SecretService prompts with no external keyring dependency required.
* Your host `~/.ssh`, `~/.config/gcloud`, and `~/.gitconfig` are not mounted into the container, and `SSH_AUTH_SOCK` is never forwarded (even if `AGY_FORWARD_SSH_AGENT="true"` or `--forward-ssh-agent` is set, it is ignored with a warning unless `AGY_PROFILE_SEEDING="true"` in workstation mode).

