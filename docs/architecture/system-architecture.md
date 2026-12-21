# agy-box System Architecture & Design Guide

This document provides a deep dive into the inner workings of the `agy-box` developer container workspace, detailing its sandbox-first default runtime, optional Distrobox workstation mode, graphical rendering, credential handling, image composition, and multi-arch CI/CD pipeline.

> 🖼️ **Diagrams:** all figures below are rendered from the Mermaid sources in [`docs/diagrams/*.mmd`](../diagrams/) into [`docs/diagrams/rendered/`](../diagrams/rendered/) (SVG and PNG) automatically after merge to `main`.

---

## 1. System Topology & Runtime Modes

`agy-box` uses a single multi-arch OCI image (`ghcr.io/wtg-codes/agy-box`, `linux/amd64` and `linux/arm64`) managed by `agy-box-manager` in two explicit modes (see [ADR-0001](adr/0001-distrobox-sandbox-base.md)):

- **Sandbox Mode (Default)** — Standalone rootless container (**Podman** or **Docker**; Distrobox not required). Each box gets an isolated persistent home at `~/.config/agy-box/homes/<box>` mounted as `/home/agyuser`, defaults to `AGY_KEYRING_MODE="isolated"`, does not forward the host D-Bus session bus or SSH agent socket, and publishes the noVNC VDI port on loopback only (`127.0.0.1:6080` by default; opt-in `--expose-vdi` / `AGY_VDI_BIND`).
- **Workstation Mode (`--mode workstation`, Optional)** — Distrobox-managed host-integrated workspace. Shares host X11/Wayland sockets, GPU (`/dev/dri`), audio (PipeWire/PulseAudio), and USB devices alongside an isolated box home (`~/.config/agy-box/homes/<box>`). Defaults to `AGY_KEYRING_MODE="host"` for host D-Bus keyring access, keeps SSH agent forwarding **off by default** (`AGY_FORWARD_SSH_AGENT="false"`, opt-in via `--forward-ssh-agent` plus `AGY_PROFILE_SEEDING="true"`), and binds `websockify` to `127.0.0.1:6080` by default (opt-in `--expose-vdi` / `AGY_VDI_BIND=0.0.0.0`).

![agy-box System Topology](../diagrams/rendered/system-topology.svg)

---

## 2. First-Run Initialization & On-Demand Diagnostics

Earlier revisions ran an interactive login-shell setup assistant (`/etc/profile.d/agy-setup-check.sh` and `/usr/local/bin/agy-setup-helper`). Both have been removed (see [ADR-0004](adr/0004-setup-assistant-profile-hook.md)).

Initialization and diagnostics are now non-blocking and explicit:
- **`agy-box-manager`** initializes `~/.config/agy-box/config.env` with safe defaults (`AGY_VDI_BIND="127.0.0.1"`, `AGY_FORWARD_SSH_AGENT="false"`, mode-aware `AGY_KEYRING_MODE`) and creates per-box persistent homes under `~/.config/agy-box/homes/<box>`.
- **`/usr/local/bin/entrypoint.sh`** (under `tini` in standalone sandbox containers) configures `agyuser` (`PUID`/`PGID`, default `9000`), seeds `/etc/skel` into `/home/agyuser`, fixes ownership on mounted volumes, and runs the container command (default `sleep infinity`).
- **`/etc/profile.d/agy-toolchain.sh`** ensures toolchain paths are available in login shells without prompting or blocking automation.
- **`/usr/local/bin/agy-doctor`** (also invoked via `agy-box-manager doctor`) runs on-demand health diagnostics for toolchain binaries, keyring/D-Bus status, browser wrappers, and VDI readiness.

---

## 3. D-Bus Session Keyring Pipelines & Basic Fallback

Google Chrome/Chromium and Visual Studio Code can store credentials in the host OS Secret Service daemon (GNOME Keyring or KWallet via `org.freedesktop.secrets`) when available (see [ADR-0002](adr/0002-dbus-keyring-decryption.md)):

- **Workstation mode (`AGY_KEYRING_MODE="host"` default):** Distrobox forwards the host D-Bus session socket (`$DBUS_SESSION_BUS_ADDRESS`), and client libraries (`libsecret-1-0`, `python3-keyring`) inside the container communicate with the host keyring.
- **Sandbox mode (`AGY_KEYRING_MODE="isolated"` default) or missing secret service:** Host D-Bus is not forwarded. Container wrapper scripts for `/usr/bin/google-chrome-stable` (Chromium on `arm64`) and `/usr/bin/code` automatically pass `--password-store=basic` whenever `AGY_PASSWORD_STORE="basic"`, `AGY_KEYRING_MODE="isolated"`, `DBUS_SESSION_BUS_ADDRESS` is empty, or `org.freedesktop.secrets` is unreachable via `dbus-send`.

![D-Bus session keyring pipeline](../diagrams/rendered/dbus-keyring.svg)

---

## 4. Port Mappings & IPC Loops

The components of the Antigravity developer suite communicate over a series of ports and sockets inside the container loop:

![Antigravity Product Communication](../diagrams/rendered/product-communication.svg)

| Port | Protocol | Source | Target | Description |
| :--- | :--- | :--- | :--- | :--- |
| **8080** | HTTP | Python SDK (`google-antigravity`) | Google Antigravity (Agent UI) | Localhost developer API server mapping workspace canvases. |
| **9222** | WebSocket / CDP | Google Antigravity (Agent UI) | `google-chrome-stable` | Chrome DevTools Protocol port to execute browser commands (unauthenticated; keep local). |
| **5900** | RFB | `websockify` / VNC Clients | `x11vnc` | Internal virtual display VNC server stream (bound to `127.0.0.1`). |
| **6080** | HTTP / WS | Web Browsers | `websockify` / noVNC | noVNC HTML5 client portal for headless/VDI desktop access. Loopback-only (`127.0.0.1:6080`) by default; opt-in `--expose-vdi` / `AGY_VDI_BIND=0.0.0.0` exposes unauthenticated VDI. |
| **dynamic** | WebSocket | Antigravity CLI (`agy`) | Google Antigravity (Agent UI) | Local WebSocket IPC coordinating CLI and UI sessions. |

---

## 5. VDI Web Desktop (Headless Display Routing)

To support remote development, headless environments, and browser-only workflows, the workspace provides a built-in virtual desktop environment utilizing **noVNC** and **Xvfb**, started on demand by `agy-vdi` (`agy-box-manager desktop`). See [ADR-0003](adr/0003-headless-novnc-display-routing.md) for the design.

- Running `agy-vdi` directly binds `websockify` to `127.0.0.1:6080` by default (configurable with `AGY_VDI_BIND` or `--bind`).
- In **sandbox mode**, `agy-box-manager` publishes `-p 127.0.0.1:${vdi_port}:6080` on the host by default (recreate with `--expose-vdi` or set `AGY_VDI_BIND` to change) and passes `--bind 0.0.0.0` inside the isolated container network namespace so port forwarding reaches `websockify`.
- In **workstation mode** (shared host network), `agy-box-manager desktop` passes `--bind 127.0.0.1` by default (opt-in `--expose-vdi` / `AGY_VDI_BIND=0.0.0.0`).

![VDI Web Desktop Headless Display Routing](../diagrams/rendered/vdi-desktop.svg)

## 6. Cloud & Alternative Deployment Architectures

Because `agy-box` is built as a self-contained, standard OCI image (`ghcr.io/wtg-codes/agy-box`, `linux/amd64` and `linux/arm64`), it can run without Distrobox or host display sockets.

When run standalone, `/usr/local/bin/entrypoint.sh` (under `tini`) configures an unprivileged `agyuser` (UID/GID from `PUID`/`PGID`, default `9000`) with passwordless `sudo` (`/etc/sudoers.d/agyuser`), seeds `/etc/skel` into `/home/agyuser`, fixes ownership of `/home/agyuser`, `/workspace`, and `/config` volumes, and executes the container command (default `sleep infinity`) as that user. No desktop, VNC, or SSH service is started automatically.

### A. Standalone Headless Deployment (Cloud VMs)
When running on standard Cloud VMs:
1. **Graphics Routing:** Launch the container with loopback port publishing (for example `-p 127.0.0.1:6080:6080`), then start `agy-vdi` explicitly inside the container (`docker exec -it <name> agy-vdi --bind 0.0.0.0`) so **Xvfb** starts at display `:99` and container port publishing can reach `websockify`.
2. **Display Streaming:** **x11vnc** attaches to the virtual framebuffer and streams the **IceWM** desktop (with PCManFM desktop icons) via RFB on `127.0.0.1:5900`.
3. **Web Proxying:** **websockify** translates RFB to WebSocket and serves the **noVNC** HTML5 client on port `6080`. Because noVNC has no password authentication, keep the host bind on `127.0.0.1` and access remotely over an SSH tunnel or authenticated reverse proxy.

### B. Devcontainer Integration (GitHub Codespaces / Coder)
When used as a devcontainer via this repository's [`.devcontainer/devcontainer.json`](../../.devcontainer/devcontainer.json):
1. **Workspace Mounting:** Binds `${localWorkspaceFolder}` to `/workspace` (`workspaceFolder: "/workspace"`) using `ghcr.io/wtg-codes/agy-box:latest` and configures Bash plus standard VS Code extensions (`timonwong.shellcheck`, `ms-python.python`, `ms-python.vscode-pylance`, `ms-azuretools.vscode-docker`, `oderwat.indent-rainbow`).
2. **Port Forwarding:** The checked-in [`.devcontainer/devcontainer.json`](../../.devcontainer/devcontainer.json) intentionally omits default `forwardPorts` because `entrypoint.sh` starts `sleep infinity` (no desktop or CDP listener is started automatically) and both noVNC (`6080`) and CDP (`9222`) are unauthenticated. If you start `agy-vdi` manually inside a devcontainer, forward port `6080` privately via your platform's authenticated proxy or SSH tunnel and keep access loopback/private (never public).
3. **Toolchain:** The image provides the system-level toolchain (Chrome/Chromium, CNCF tools, VDI stack) plus the pre-baked Antigravity toolchain; per-user updates go into `~/.local` with `agy-install-toolchain`.

### C. Headless Agent Execution Parity
When executed by a headless autonomous agent or CI runtime:
1. The orchestrator spins up the image inside a sandboxed VM.
2. It bypasses GUI/Desktop services entirely, running task executors and bash verification gates directly inside the container.
3. Using the exact same image ensures that test assertions executed in CI or on the agent's VM match the developer's local environment.

---

## 7. Image Composition

The image is built on a multi-arch Ubuntu base with a batteries-included developer toolchain baked system-wide for complete SBOM attestation and fast startup:

| Layer | Installed by | Contents |
| :--- | :--- | :--- |
| Base | `quay.io/toolbx/ubuntu-toolbox:24.04` (pinned by digest) | Ubuntu 24.04 LTS toolbox userland (native `linux/amd64` and `linux/arm64`). |
| System deps & editors | `scripts/install-agent-deps.sh` | `sudo`, `git`, `curl`, `wget`, `jq`, `gnupg`, Python 3 (`python3-pip`, `python3-keyring`), Node.js 22 LTS (NodeSource), `libsecret-1-0`, `tini`, `gosu`, Gum `0.17.0`, Google Chrome (`amd64`) / Chromium (`arm64` via xtradeb) with `--password-store=basic` wrapper, Visual Studio Code with wrapper, Zed `v1.33.0` (checksum-verified), Xvfb, x11vnc, IceWM, PCManFM, noVNC, websockify, xterm. |
| CNCF tools | `scripts/install-tools.sh` | `kubectl` `v1.36.1`, `helm` `v3.21.0`, `k9s` `v0.50.18` (pinned versions, checksum-verified for both `amd64` and `arm64`). |
| Pre-baked toolchain | `scripts/install-agent-toolchain.sh --system` | Google Antigravity (Agent UI `2.42.0`) and Antigravity CLI (`agy` `1.6.1`) in `/opt` and `/usr/local/bin`; Antigravity SDK (`google-antigravity==0.1.24`) and Google ADK (`google-adk==2.1.0`) in `/opt/agy-python` (installed with pinned, checksum-verified `uv` `0.13.7`); plus VS Code (`Google.google-antigravity`) and Zed extension config. |
| rootfs overlay | `rootfs/` | `usr/local/bin/` (`agy-doctor`, `agy-vdi`, `entrypoint.sh`), `etc/profile.d/agy-toolchain.sh`, `etc/X11/icewm/` config, `etc/skel/` defaults & desktop launchers, `usr/share/agy-box/wallpaper.png`, `usr/share/applications/` launchers. |
| Runtime toolchain utility | `scripts/install-agent-toolchain.sh` | Shipped to `/usr/local/bin/agy-install-toolchain` for runtime per-user updates. |

---

## 8. CI/CD Pipeline

The [`CI/CD` workflow](../../.github/workflows/ci.yml) builds and validates native images in parallel on **GitHub-hosted runners** across `linux/amd64` (`ubuntu-24.04`) and `linux/arm64` (`ubuntu-24.04-arm`), using GitHub Actions BuildKit caching (`type=gha`). Pull requests run every check without pushing; pushes to `main` and `v*` tags additionally publish multi-arch images.

```mermaid
flowchart LR
    trigger["PR / push to main / v* tag"] --> lint["Lint Codebase<br/>ubuntu-24.04: yamllint, actionlint, ShellCheck, hadolint"]
    trigger --> bats["Run Script Tests<br/>ubuntu-24.04: Bats"]
    trigger --> build_amd64["Build Image (amd64)<br/>GitHub-hosted ubuntu-24.04"]
    trigger --> build_arm64["Build Image (arm64)<br/>GitHub-hosted ubuntu-24.04-arm"]
    build_amd64 --> itest_amd64["Integration tests (amd64)<br/>scripts/test-box.sh"]
    build_arm64 --> itest_arm64["Integration tests (arm64)<br/>scripts/test-box.sh"]
    build_amd64 --> sbom_amd64["Syft SBOM (amd64)"]
    build_arm64 --> sbom_arm64["Syft SBOM (arm64)"]
    sbom_amd64 --> grype_amd64["Grype scan (amd64)"]
    sbom_arm64 --> grype_arm64["Grype scan (arm64)"]
    itest_amd64 --> push_amd64{"main or tag?"}
    itest_arm64 --> push_arm64{"main or tag?"}
    push_amd64 -- "yes" --> digest_amd64["Push amd64 digest"]
    push_arm64 -- "yes" --> digest_arm64["Push arm64 digest"]
    lint --> publish["Publish & Release"]
    bats --> publish
    digest_amd64 --> publish
    digest_arm64 --> publish
    publish --> manifest["Create multi-arch manifest<br/>docker buildx imagetools create"]
    manifest --> tags["Tag multi-arch index<br/>latest + nightly + main, or X.Y.Z + X.Y"]
    tags --> prov["Build provenance attestation"]
    prov --> release{"v* tag?"}
    release -- "yes" --> gh["GitHub Release<br/>+ sbom.spdx.json"]
```

Notes:
- Native multi-arch builds (`amd64` and `arm64`) run in parallel on GitHub-hosted runners (`ubuntu-24.04` and `ubuntu-24.04-arm`) without QEMU emulation.
- Per-arch SBOMs (`sbom-amd64.spdx.json`, `sbom-arm64.spdx.json`) are generated by Syft, scanned by Grype (`--only-fixed`, informational), uploaded as workflow artifacts, and attached to tagged GitHub Releases.
- [`pages.yml`](../../.github/workflows/pages.yml) deploys `docs/` to [GitHub Pages](https://wtg-codes.github.io/agy-box/) on every push to `main`; [`compile-diagrams.yml`](../../.github/workflows/compile-diagrams.yml) re-renders `docs/diagrams/*.mmd` to `docs/diagrams/rendered/` when sources change on `main`. [Dependabot](../../.github/dependabot.yml) keeps GitHub Actions and the base image digest current.

---

## 9. Architectural Decision Records (ADRs)

The following architectural decision records document the technical reasoning and trade-offs for core system designs:

- [ADR-0001: Distrobox Sandbox Base (Amended: Sandbox-First, Workstation Optional)](adr/0001-distrobox-sandbox-base.md)
- [ADR-0002: Credentials Storage via Mode-Aware D-Bus Keyring Forwarding and `--password-store=basic` Fallback](adr/0002-dbus-keyring-decryption.md)
- [ADR-0003: Virtual Desktop Display Routing](adr/0003-headless-novnc-display-routing.md)
- [ADR-0004: Interactive Setup Assistant Hook (Superseded)](adr/0004-setup-assistant-profile-hook.md)
