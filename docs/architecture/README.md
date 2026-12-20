# 🏛️ agy-box System Architecture & Specifications

This directory contains technical specifications and Architectural Decision Records (ADRs) for the **`agy-box`** hardened rootless container workspace.

`agy-box` runs in two modes:
- **Sandbox Mode (Default)** — Standalone rootless container (Podman or Docker) with an isolated persistent home at `~/.config/agy-box/homes/<box>`, isolated keyring (`AGY_KEYRING_MODE=isolated`), and loopback-only VDI port publishing (`127.0.0.1:6080` by default).
- **Workstation Mode (`--mode workstation`, Optional)** — Distrobox-managed host-integrated workspace with shared host display/audio sockets, optional host D-Bus keyring forwarding (`AGY_KEYRING_MODE=host`), and opt-in SSH agent forwarding (`--forward-ssh-agent` / `AGY_FORWARD_SSH_AGENT="true"`).

---

## 📑 Architecture Documents & References

### Core Architecture & User Documentation
- **[System Architecture Guide](system-architecture.md)** — Layered topology, sandbox vs. workstation bridging, D-Bus session keyring pipelines, IPC protocol ports, headless VDI desktop routing, image composition, and GitHub-hosted multi-arch CI/CD pipelines.
- **[Complete User Guide (`../USER_GUIDE.md`)](../USER_GUIDE.md)** — Definitive user guide covering workflows, IDEs, authentication, agentic engineering, and troubleshooting.
- **[Setup & Troubleshooting Guide (`../SETUP.md`)](../SETUP.md)** — System requirements, host prerequisites (Podman/Docker required; Distrobox optional for workstation mode), and solutions to common obstacles.
- **[User Settings Schema Reference (`../settings-reference.md`)](../settings-reference.md)** — Comprehensive mapping of configuration files, directories, and environment variables across `~/.config/agy-box/config.env`, box homes, and the host.

---

## 📑 Architectural Decision Records (ADRs)

Key architectural decisions for `agy-box` are documented under the [adr/](adr/) directory:

- **[ADR 0001: Sandbox-First Container Base (Optional Distrobox Workstation)](adr/0001-distrobox-sandbox-base.md)** — **Superseded (amended)** — Standalone rootless Podman/Docker sandbox as the default architecture, with Distrobox retained as optional `--mode workstation`.
- **[ADR 0002: D-Bus Keyring Forwarding & `--password-store=basic` Fallback](adr/0002-dbus-keyring-decryption.md)** — Mode-aware keyring strategy (`isolated` by default in sandbox, `host` in workstation) using `libsecret-1-0` and automatic `--password-store=basic` wrapper fallback.
- **[ADR 0003: Headless noVNC Display Routing](adr/0003-headless-novnc-display-routing.md)** — Serving IceWM desktop over HTML5 noVNC (loopback-only `127.0.0.1:6080` default) for headless servers, remote VMs, and browser access.
- **[ADR 0004: Setup Assistant Profile Hook](adr/0004-setup-assistant-profile-hook.md)** — **Superseded** — Historical record of the removed `/etc/profile.d/agy-setup-check.sh` and `agy-setup-helper` onboarding hook.
