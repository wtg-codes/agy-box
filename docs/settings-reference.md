# Antigravity Settings & Configuration Reference

This document provides a comprehensive reference for user settings schemas, configuration file locations, and customization mechanisms for the **Google Antigravity (Agent UI)** app, **VS Code / Zed**, the **Antigravity CLI (`agy`)**, and the **Gemini Agent Engine** in `agy-box`.

---

## 1. Directory & File Locations Overview

In Linux environments (and inside the `agy-box` container), configurations are divided between editor/IDE GUI settings (`~/.config/`) and agent CLI/engine settings (`~/.gemini/`):

| Scope | Location | Purpose |
| :--- | :--- | :--- |
| **IDE User Settings** | `~/.config/Antigravity/User/settings.json` (or `~/.config/antigravity/`) | Editor preferences, telemetry, Python/Git options, browser paths. |
| **IDE Keybindings** | `~/.config/Antigravity/User/keybindings.json` | Custom keyboard shortcuts for the IDE. |
| **Workspace Settings** | `<project-root>/.vscode/settings.json` | Repository-specific overrides for editor settings. |
| **CLI Settings** | `~/.gemini/antigravity-cli/settings.json` | Global CLI agent settings (model, tool permissions, trusted workspaces). |
| **Global MCP Servers** | `~/.gemini/config/mcp_config.json` (workspace: `<project-root>/.agents/mcp_config.json`) | Model Context Protocol (MCP) server definitions (stdio and Streamable HTTP/SSE). |
| **Global Customizations** | `~/.gemini/config/` | Machine-wide skills (`skills/`), rules, plugins, and hooks (`hooks.json`). |
| **Project Customizations** | `<project-root>/.agents/` (or `.agent/`, `GEMINI.md`, `AGENTS.md`) | Repository-level agent instructions, custom skills, and rules. |
| **Skel Seed Configuration** | `/etc/skel/.gemini/antigravity-cli/settings.json` | Default template seeded to new user home directories inside `agy-box`. |

> [!NOTE]
> When running `agy-box` via `agy-box-manager`, each managed box uses an isolated home directory at `~/.config/agy-box/homes/<box-name>` on the host. Paths shown as `~/` within this document map directly to that per-box home directory inside the container.

---

## 2. Antigravity CLI Settings (`~/.gemini/antigravity-cli/settings.json`)

The Antigravity CLI (`agy`) reads its primary configuration from `~/.gemini/antigravity-cli/settings.json`.

### Example Configuration

```json
{
  "model": "Gemini 3.8 Flash (High)",
  "toolPermission": "always-proceed",
  "artifactReviewPolicy": "agent-decides",
  "allowNonWorkspaceAccess": true,
  "verbosity": "low",
  "trustedWorkspaces": [
    "/workspace",
    "/home/user/Repos"
  ],
  "permissions": {
    "allow": [
      "command(git status)",
      "command(git diff)",
      "command(./agy-box-manager)",
      "command(just agy-status)",
      "command(npx bats tests/)"
    ],
    "deny": []
  }
}
```

### Schema & Property Reference

| Property | Type | Description |
| :--- | :--- | :--- |
| `model` | `string` | The foundation model to use for agent interactions (e.g., `"Gemini 3.8 Flash (High)"`, `"Gemini 2.5 Pro"`). |
| `toolPermission` | `string` | Permission policy for executing tools. Common options include `"always-proceed"` (auto-run approved tools) and `"ask-first"` (prompt user before running commands). |
| `artifactReviewPolicy` | `string` | Policy for reviewing generated markdown artifacts. Values: `"agent-decides"`, `"always-review"`, `"never"`. |
| `allowNonWorkspaceAccess` | `boolean` | When set to `true`, permits read/write tool calls to paths outside configured workspaces. |
| `trustedWorkspaces` | `string[]` | List of absolute directory paths the agent is permitted to treat as active workspaces. Inside `agy-box`, `/workspace` is trusted by default. |
| `verbosity` | `string` | Output verbosity level for terminal logs (`"low"`, `"medium"`, `"high"`). |
| `permissions` | `object` | Granular allow/deny lists for tool and shell execution. |
| `permissions.allow` | `string[]` | Tool and command invocations pre-approved to run without explicit interactive confirmation (e.g. `"command(git status)"`). |
| `permissions.deny` | `string[]` | Tool and command patterns explicitly blocked from execution. |

---

## 3. Global MCP Configuration (`~/.gemini/config/mcp_config.json`)

Model Context Protocol (MCP) servers allow the agent to connect to local tools and remote services. Global MCP servers are configured in `~/.gemini/config/mcp_config.json` (and per-workspace servers in `<project-root>/.agents/mcp_config.json`).

> [!IMPORTANT]
> - **Never commit OAuth `clientSecret` values into `<project-root>/.agents/mcp_config.json`:** `agy` does not expand shell environment variables inside `mcp_config.json`; keep credentialed entries strictly in user-scoped `~/.gemini/config/mcp_config.json` (`chmod 0600`).
> - **Google Workspace Remote MCP (`/mcp/v1`) Requirements (as of Nov 11, 2026):** All 10 official Google Workspace Remote MCP endpoints require the `/mcp/v1` suffix, an OAuth Web Client with **"Use this client for an AI-powered agent"** enabled (`access_type=offline`), and Model Armor floor settings where enforced by org policy. (Only Google Developer Knowledge uses `/mcp` without `/v1`.)
> - **Nested Container Sandbox Note:** Inside rootless Podman/Docker or Distrobox containers without unprivileged user namespaces, nested `agy --sandbox` disables automatically because the outer `agy-box` / `OpenShell` container provides workspace isolation.

### Schema & Examples

#### Stdio Transport (Local Processes)

```json
{
  "mcpServers": {
    "memory": {
      "command": "npx",
      "args": ["-y", "@modelcontextprotocol/server-memory"]
    },
    "custom-python-mcp": {
      "command": "python3",
      "args": ["-m", "my_mcp_package"],
      "env": {
        "DEBUG": "1"
      }
    }
  }
}
```

#### Remote Streamable HTTP / SSE Transport

```json
{
  "mcpServers": {
    "gws-drive": {
      "serverUrl": "https://drivemcp.googleapis.com/mcp/v1",
      "oauth": {
        "clientId": "<CLIENT_ID>",
        "clientSecret": "<CLIENT_SECRET>"
      }
    },
    "gws-workspace-search": {
      "serverUrl": "https://workspacemcp.googleapis.com/mcp/v1"
    },
    "google-developer-knowledge": {
      "serverUrl": "https://developerknowledge.googleapis.com/mcp"
    }
  }
}
```

### Google Workspace CLI (`gwscli`) Container OAuth Flow

`agy-box` ships Google's official `gwscli` binary (`/usr/local/bin/gwscli`), which fronts the 9 GA Google Workspace MCP services (`calendarmcp`, `chatmcp`, `docsmcp`, `drivemcp`, `gmailmcp`, `sheetsmcp`, `slidesmcp`, `tasksmcp` `.googleapis.com`, plus `people.googleapis.com`).

> [!NOTE]
> **Container / Headless OAuth Redirect (`127.0.0.1:<port>`):** `gwscli auth login` binds a temporary loopback listener on a dynamic `127.0.0.1:<port>` address to receive the OAuth 2.0 callback. Inside containerized or headless `agy-box` sessions where your browser runs on the host, authenticate via one of three options:
> 1. **Port forward the dynamic listener:** Forward the loopback port printed by `gwscli auth login` into the container (for example via SSH local port forwarding or container port mapping) and open the consent URL in the host browser.
> 2. **Deliver the full unwrapped callback URL:** Complete consent in the host browser and deliver the full, unwrapped `http://127.0.0.1:<port>/...` redirect URL directly to the listening container process (for example with `curl` inside the container).
> 3. **Self-managed OAuth token:** Skip interactive login and pass a pre-minted access token via the `GWSCLI_OAUTH_TOKEN` environment variable (or `--oauth_token`).
>
> Never bundle or pre-seed OAuth tokens or client secrets into container images or tracked workspace files.

---

## 4. Google Antigravity App & VS Code Settings (`~/.config/Antigravity/User/settings.json`)

The Google Antigravity App (`antigravity`) and Visual Studio Code (`code`) follow the standard VS Code settings format, extended with Antigravity-specific configuration namespaces.

### Example Configuration

```json
{
  "antigravity.account.enableTelemetry": false,
  "antigravity.browser.chromeBinaryPath": "/usr/bin/google-chrome-stable",
  "window.titleBarStyle": "native",
  "python.languageServer": "Default",
  "git.autofetch": true,
  "git.confirmSync": false,
  "remote.autoForwardPortsSource": "hybrid",
  "workbench.colorTheme": "Default Dark+"
}
```

### Key Properties

| Property | Type | Description | Default / Recommended in `agy-box` |
| :--- | :--- | :--- | :--- |
| `antigravity.account.enableTelemetry` | `boolean` | Enables or disables telemetry metrics collection. | `false` |
| `antigravity.browser.chromeBinaryPath` | `string` | Path to the Chrome or Chromium binary used for agent browser automation and DevTools auditing. | `"/usr/bin/google-chrome-stable"` (x86_64) or `"/usr/bin/chromium"` (arm64) |
| `window.titleBarStyle` | `string` | Window decoration mode. In containerized VDI desktop environments (IceWM), `"native"` ensures correct window borders and decorations. | `"native"` |
| `python.languageServer` | `string` | Language server engine for Python editing. | `"Default"` |
| `git.autofetch` | `boolean` | Whether git repositories automatically fetch updates from remotes. | `true` |
| `git.confirmSync` | `boolean` | Prompt confirmation before synchronizing git branches. | `false` |
| `remote.autoForwardPortsSource` | `string` | Mechanism for detecting ports forwarded from containers or remote sessions. | `"hybrid"` |

---

## 5. Customizations Discovery & Precedence

Antigravity loads customizations (rules, skills, plugins, hooks) in a tiered hierarchy to balance project specificity with global user preferences.

### Loading Priority (Highest to Lowest)

1. **Workspace Project**: Defined in `<project-root>/.agents/` or `<project-root>/GEMINI.md` / `AGENTS.md`.
2. **Declared Project Configurations**: Customizations explicitly listed in `<project-root>/skills.json` or `plugins.json`.
3. **Global User Discovery**: Files placed under `~/.gemini/config/skills/`, `~/.gemini/config/plugins/`, etc.
4. **Built-in System Customizations**: Bundled platform skills mounted directly by the agent runtime.
5. **Global Declared Configurations**: Explicit entries in global JSON configs.

### Directory Rules (`GEMINI.md` / `AGENTS.md`)
Rules files can be placed at the root of a repository or in subdirectories. As the agent navigates files, it walks up the directory hierarchy to the repository root, injecting all applicable rules into the conversation context with automatic deduplication.

---

## 6. Host Environment Configuration (`~/.config/agy-box/config.env`)

`agy-box-manager` reads user-level host settings from `~/.config/agy-box/config.env`.

If this file does not exist when `agy-box-manager` is invoked, it is automatically initialized with secure, deterministic default values. You can inspect active host, runtime, and keyring readiness at any time via:
```bash
./agy-box-manager doctor
```

### Example `~/.config/agy-box/config.env`

```bash
# Default box isolation mode ("sandbox" standalone Podman/Docker, or "workstation" Distrobox)
AGY_DEFAULT_MODE="sandbox"

# Container runtime engine ("podman" or "docker")
AGY_CONTAINER_MANAGER="podman"

# Keyring credential security mode ("isolated" default for sandbox, "host" for workstation)
#   isolated: Unmaps host session bus and uses container-local D-Bus / --password-store=basic
#   host:     Shares host D-Bus Secret Service in workstation mode for single sign-on
AGY_KEYRING_MODE="isolated"

# Host profile seeding ("true" to mount ~/.gitconfig, ~/.ssh, ~/.config/gcloud; "false" for pristine isolation)
AGY_PROFILE_SEEDING="false"

# Forward host SSH agent socket in workstation mode ("true" or "false")
# Requires AGY_PROFILE_SEEDING="true"; when AGY_PROFILE_SEEDING="false", SSH_AUTH_SOCK is never mounted or exposed
AGY_FORWARD_SSH_AGENT="false"

# Host bind address for noVNC VDI ("127.0.0.1" loopback-only default; "0.0.0.0" exposes unauthenticated VDI)
AGY_VDI_BIND="127.0.0.1"
```

### Schema & Property Reference

| Variable | Type | Allowed Values | Default | Description |
| :--- | :--- | :--- | :--- | :--- |
| `AGY_DEFAULT_MODE` | `string` | `"sandbox"`, `"workstation"` | `"sandbox"` | Default isolation mode for `install` and `dev`. `"sandbox"` runs standalone via rootless Podman or Docker without requiring `distrobox`; `"workstation"` integrates with host Wayland/X11 and D-Bus via Distrobox. |
| `AGY_CONTAINER_MANAGER` | `string` | `"podman"`, `"docker"` | Auto-detected (`"podman"` if available, else `"docker"`) | The container runtime engine used to manage `agy-box` containers. Honored whenever `$DBX_CONTAINER_MANAGER` is not explicitly set in the host environment. |
| `AGY_KEYRING_MODE` | `string` | `"host"`, `"isolated"` | `"isolated"` (`sandbox`) / `"host"` (`workstation`) | Keyring credential storage mode. In `"isolated"` mode (default for `sandbox`), the host session bus is unmapped and browser/Electron wrappers fall back to container-local `--password-store=basic` for air-gapped credential isolation. In `"host"` mode (default for `workstation`), the container shares the host's D-Bus Secret Service (GNOME Keyring / KWallet). |
| `AGY_PROFILE_SEEDING` | `string` | `"true"`, `"false"` | `"false"` | When set to `"true"`, mounts host `~/.gitconfig`, `~/.ssh`, and `~/.config/gcloud` into the container as read-only volumes. When set to `"false"`, launches pristine, empty profile directories for maximum privacy and blocks host SSH-agent forwarding. |
| `AGY_FORWARD_SSH_AGENT` | `string` | `"true"`, `"false"` | `"false"` | Workstation-only opt-in to mount host `SSH_AUTH_SOCK` into `/run/ssh-agent` (also configurable via `--forward-ssh-agent`). Disabled by default, and ignored with a warning when `AGY_PROFILE_SEEDING="false"` so the host SSH agent socket is never exposed. |
| `AGY_VDI_BIND` | `string` | IPv4 address (e.g. `"127.0.0.1"`, `"0.0.0.0"`), `"::1"`, `"::"` | `"127.0.0.1"` | Host bind address for unauthenticated noVNC VDI port publishing (sandbox mode) and `agy-vdi` websockify binding (workstation mode). Defaults to loopback (`127.0.0.1`). Pass `--expose-vdi` to opt in to `0.0.0.0` (prints a security warning). |

---

## 7. Resource Limits Configuration (`~/.config/agy-box/limits.conf`)

Optionally, you can cap the CPU cores and RAM allocated to the `agy-box` container by creating `~/.config/agy-box/limits.conf`:

```bash
# Maximum CPU cores allocated to the container (e.g. 4, 8)
CPU_LIMIT="8"

# Maximum RAM allocated to the container (e.g. 16g, 32g)
MEMORY_LIMIT="16g"
```

When present, `agy-box-manager install` and `dev` automatically inject `--cpus` and `-m` flags into the container engine.

---

## 8. Container TLS Egress Allowlist & MCP Gateway Reference

When deploying `agy-box` in locked-down enterprise or egress-filtered container networks (`OpenShell`, rootless Podman network policies, or egress proxies), allow outbound TCP `:443` (HTTPS) to the following **16 runtime domains**:

| Category | Required HTTPS (`:443`) Domains |
| :--- | :--- |
| **Antigravity & Gemini Model / Agent APIs (7)** | `businessaicode.googleapis.com`, `aiplatform.googleapis.com`, `aicode.googleapis.com`, `cloudaicompanion.googleapis.com`, `cloudcode-pa.googleapis.com`, `daily-cloudcode-pa.googleapis.com`, `generativelanguage.googleapis.com` |
| **Google OAuth & Identity Endpoints (5)** | `accounts.google.com`, `oauth2.googleapis.com`, `www.googleapis.com`, `openidconnect.googleapis.com`, `securetoken.googleapis.com` |
| **Toolchain & Package Registry Updates (4)** | `dl.google.com`, `storage.googleapis.com`, `pypi.org`, `registry.npmjs.org` |

- **Optional Google Workspace & Remote MCP Endpoints (`:443`):** Add `*.googleapis.com:443` (or explicitly allow the endpoints below) when using `gwscli`, Google Workspace Remote MCP (`/mcp/v1`), or Developer Knowledge MCP (`/mcp`):
  - **9 GA Google Workspace MCP Endpoints (`gwscli` & `/mcp/v1`):** `calendarmcp.googleapis.com`, `chatmcp.googleapis.com`, `docsmcp.googleapis.com`, `drivemcp.googleapis.com`, `gmailmcp.googleapis.com`, `sheetsmcp.googleapis.com`, `slidesmcp.googleapis.com`, `tasksmcp.googleapis.com`, `people.googleapis.com`
  - **Additional Official Google Remote MCP Endpoints:** `workspacemcp.googleapis.com` (Workspace Search `/mcp/v1`) and `developerknowledge.googleapis.com` (`/mcp`), plus underlying `*.googleapis.com` product APIs where needed.
- **Container OAuth Redirect Note (`gwscli auth login`):** `gwscli auth login` binds a dynamic `127.0.0.1:<port>` callback listener; in headless or container sandboxes, forward that port, deliver the full unwrapped callback URL to the container listener, or supply `GWSCLI_OAUTH_TOKEN` (see Section 3 above).
- **Optional Interactive GitHub Release Downloads:** Add `github.com` and `objects.githubusercontent.com` on `:443` if running interactive GitHub release installers inside egress-restricted sandboxes.
- **Containerized Local MCP Routing:** For running multiple containerized stdio/SSE MCP servers behind a single audited endpoint, prefer the official MIT-licensed [`docker/mcp-gateway`](https://github.com/docker/mcp-gateway).
- **Credential Hygiene Verification:** Run `agy-doctor` inside the container to verify `~/.gemini/config/mcp_config.json` is restricted to mode `0600` and that project-scoped `.agents/mcp_config.json` files do not contain literal `"clientSecret"` values.

