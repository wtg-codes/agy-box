# ADR-0001: Distrobox Sandbox Base (Amended: Sandbox-First, Workstation Optional)

## Status
Superseded in part — amended to **Sandbox-First (Default) with Optional Distrobox Workstation Mode**

> Originally accepted when `agy-box` launched solely through Distrobox. The container runtime architecture has since evolved to make a standalone rootless container sandbox the default, keeping Distrobox as an optional host-integrated workstation mode (`--mode workstation`).

## Context
Developers across Linux distributions (including immutable/atomic hosts) need a consistent developer workspace that ships the Google Antigravity developer suite, Chrome/Chromium, IDEs (VS Code, Zed), Python/Node runtimes, and CNCF tools.

Early versions relied exclusively on Distrobox to integrate with the host desktop and home directory. While convenient for native GUI rendering and hardware access, always-on host integration introduced drawbacks:
- Sharing the host home directory, D-Bus session bus, and SSH agent socket widens the blast radius of untrusted code or agent actions.
- Requiring Distrobox as a mandatory host dependency adds setup friction on headless servers, Cloud VMs, macOS/Windows container setups, and minimal Linux environments.
- Host dotfiles and shell profiles can bleed into the container and break reproducibility.

A dual-mode design is needed that defaults to stronger filesystem and session isolation while preserving Distrobox host integration as an explicit opt-in.

## Decision
We build a single multi-arch OCI image (`quay.io/toolbx/ubuntu-toolbox:24.04` base, `linux/amd64` and `linux/arm64`) managed by `agy-box-manager` in **two explicit modes**:

1. **Sandbox Mode (Default — Standalone Rootless Podman/Docker)**
   - Runs directly on rootless **Podman** or **Docker** without requiring Distrobox.
   - Uses an isolated persistent home directory at `~/.config/agy-box/homes/<box>` (mounted into `/home/agyuser` via `entrypoint.sh` under `tini`).
   - Defaults to `AGY_KEYRING_MODE="isolated"` (no host D-Bus keyring forwarding) and `AGY_FORWARD_SSH_AGENT="false"`.
   - Publishes the noVNC VDI web port on loopback only by default (`-p 127.0.0.1:${vdi_port}:6080`); exposing beyond loopback requires explicit opt-in (`--expose-vdi` or `AGY_VDI_BIND`).
2. **Workstation Mode (`--mode workstation`, Optional — Distrobox Bridge)**
   - Uses **Distrobox** on top of rootless Podman/Docker when developers explicitly want tight host desktop integration.
   - Supports host X11/Wayland socket forwarding, GPU (`/dev/dri`), PipeWire/PulseAudio, and USB device access alongside an isolated box home (`~/.config/agy-box/homes/<box>`).
   - Defaults to `AGY_KEYRING_MODE="host"` for host D-Bus keyring integration.
   - Keeps SSH agent forwarding (`SSH_AUTH_SOCK`) **off by default** (`AGY_FORWARD_SSH_AGENT="false"`); requires explicit opt-in (`--forward-ssh-agent`, plus `AGY_PROFILE_SEEDING="true"`).
   - Shares the host network namespace, so `agy-box-manager desktop` binds `websockify` to `127.0.0.1` by default (opt-in `--expose-vdi` / `AGY_VDI_BIND=0.0.0.0`).

## Consequences
### Trade-offs
- **What becomes easier**:
  - Stronger default isolation: no host home bind-mount, no host D-Bus keyring, no host SSH agent socket, and loopback-only VDI port publishing out of the box.
  - Fewer mandatory host dependencies: only Podman or Docker is required; Distrobox is optional.
  - Predictable reproducibility: sandbox environments are insulated from host dotfiles and desktop quirks.
  - Preserved opt-in ergonomics: workstation mode still offers native Wayland/X11 GUI rendering, audio, and device access when needed.
- **What becomes harder**:
  - Maintaining and testing two runtime launch paths (`sandbox` and `workstation`) inside `agy-box-manager`.
  - Developers who want native Wayland/X11 windows or host keyring sharing must explicitly select `--mode workstation` and install Distrobox.
