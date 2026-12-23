# Third-Party Notices

The `agy-box` repository source code is licensed under the [MIT License](LICENSE).

Published container images bundle third-party open-source and proprietary components installed during the image build (`Containerfile`, `scripts/install-agent-deps.sh`, `scripts/install-tools.sh`, and `scripts/install-agent-toolchain.sh`). This file catalogs those components and their license tiers for transparency and redistribution awareness.

> **Important:** Proprietary binaries listed below remain governed by their respective vendors' terms of service and end-user license agreements. Anyone redistributing derived images should review those terms before publishing.

---

## Proprietary / Vendor-Licensed Components

| Component | Architecture | Source / Pin | License Tier |
| :--- | :--- | :--- | :--- |
| **Google Chrome** (`google-chrome-stable`) | `amd64` | `dl.google.com/linux/chrome/deb/` | Proprietary — Google Chrome Terms of Service |
| **Microsoft Visual Studio Code** (`code`) | `amd64`, `arm64` | `packages.microsoft.com/repos/code` | Proprietary binary distribution — Microsoft Software License Terms (upstream OSS code under MIT) |
| **Google Antigravity (Agent UI)** | `amd64`, `arm64` | `storage.googleapis.com/antigravity-public/antigravity-hub` (`2.42.0`) | Proprietary — Google Antigravity Terms of Service |
| **Google Antigravity CLI (`agy`)** | `amd64`, `arm64` | `storage.googleapis.com/antigravity-public/antigravity-cli` (`1.6.1`) | Proprietary — Google Antigravity Terms of Service |
| **Google Workspace CLI (`gwscli`)** | `amd64`, `arm64` | `dl.google.com/workspace-cli/` (rolling official binary; bundled OSS notices at `/usr/local/share/gwscli/NOTICES.txt`) | Proprietary — Google Terms of Service (with bundled OSS notices) |
| **Google Antigravity Python SDK (`google-antigravity`)** | `amd64`, `arm64` | PyPI (`0.1.24`) | Proprietary / Vendor — see upstream package metadata and Google terms |

---

## Open-Source Components

### Permissive (MIT / Apache-2.0 / BSD)

| Component | Version / Pin | Upstream | License |
| :--- | :--- | :--- | :--- |
| **Kubernetes `kubectl`** | `v1.36.1` | `dl.k8s.io` | Apache-2.0 |
| **Helm** | `v3.21.0` | `get.helm.sh` | Apache-2.0 |
| **k9s** | `v0.50.18` | `github.com/derailed/k9s` | Apache-2.0 |
| **Google ADK (`google-adk`)** | `2.1.0` | PyPI | Apache-2.0 |
| **gosu** | Ubuntu 24.04 package | Ubuntu archive | Apache-2.0 |
| **uv** | `0.13.7` | `github.com/astral-sh/uv` | Apache-2.0 OR MIT |
| **Node.js** | `22.x` LTS | NodeSource | MIT |
| **Charm Gum** | `0.17.0` | `repo.charm.sh` | MIT |
| **tini** | Ubuntu 24.04 package | Ubuntu archive | MIT |
| **DejaVu Fonts (`fonts-dejavu-core`)** | Ubuntu 24.04 package (`2.37-8`) | Ubuntu archive | Bitstream Vera / Public Domain (DejaVu) |
| **Chromium** (`arm64` only) | Ubuntu/xtradeb PPA | `ppa:xtradeb/apps` | BSD-3-Clause (with mixed third-party OSS licenses) |

### Copyleft / Weak Copyleft (GPL / LGPL / MPL)

| Component | Version / Pin | Upstream | License |
| :--- | :--- | :--- | :--- |
| **Zed Editor** | `v1.33.0` | `github.com/zed-industries/zed` | GPL-3.0-or-later (client) / Apache-2.0 (see upstream) |
| **noVNC** | Ubuntu 24.04 package | Ubuntu archive | MPL-2.0 |
| **websockify** | Ubuntu 24.04 package | Ubuntu archive | LGPL-3.0-only |
| **PCManFM** | Ubuntu 24.04 package | Ubuntu archive | GPL-2.0-or-later |
| **IceWM** | Ubuntu 24.04 package | Ubuntu archive | LGPL-2.0-only |
| **Xfce Terminal (`xfce4-terminal`)** | Ubuntu 24.04 package (`1.1.3`) | Ubuntu archive | GPL-2.0-or-later |
| **x11vnc** | Ubuntu 24.04 package | Ubuntu archive | GPL-2.0-or-later |
| **git** | Ubuntu 24.04 package | Ubuntu archive | GPL-2.0-only |
| **curl** | Ubuntu 24.04 package | Ubuntu archive | curl (MIT-like) |
| **wget** | Ubuntu 24.04 package | Ubuntu archive | GPL-3.0-or-later |

---

## Base Image & System Packages

- **`quay.io/toolbx/ubuntu-toolbox:24.04`** (pinned by digest in `Containerfile`): Ubuntu 24.04 LTS base image containing standard OS packages under mixed open-source licenses (GPL, LGPL, MIT, Apache-2.0, BSD, etc.).
- **Additional `apt` utilities** installed via `scripts/install-agent-deps.sh`: `sudo`, `jq`, `gnupg`, `python3-pip`, `python3-keyring`, `apt-transport-https`, `ca-certificates`, `libsecret-1-0`, `xvfb`, `xterm`, `dbus-x11`, `shared-mime-info`, `desktop-file-utils`, and `hicolor-icon-theme`. See `/usr/share/doc/<package>/copyright` inside the container image for authoritative package-level license notices.

For a complete, build-specific inventory of installed packages and versions, inspect the SPDX SBOM (`sbom-amd64.spdx.json` / `sbom-arm64.spdx.json`) attached to each GitHub Release or CI workflow run.
