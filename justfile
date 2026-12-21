# AGY Box Manager - Universal Justfile

set shell := ["bash", "-euo", "pipefail", "-c"]
set positional-arguments := true

manager := if path_exists("./agy-box-manager") == "true" { "./agy-box-manager" } else { "agy-box-manager" }

# Launch the interactive TUI manager
agy:
    @{{manager}}

# Pull the official release image and create a new stable box (default: --mode sandbox; optional: --mode workstation)
agy-install *args:
    @{{manager}} install "$@"

# Build a box image from the local repository (main -> stable channel, other branches -> dev channel)
agy-box-dev *args:
    @{{manager}} dev "$@"

# Enter a box shell (auto-selects when 1 box exists, or pass name | stable | dev)
agy-enter *args:
    @{{manager}} enter "$@"

# Enter a dev-channel box shell
agy-enter-dev *args:
    @{{manager}} enter dev "$@"

# Start or manage VDI Web Desktop for a box (auto-selects when 1 box exists, or pass name | stable | dev)
agy-desktop *args:
    @{{manager}} desktop "$@"

# Start or manage VDI Web Desktop for a dev-channel box
agy-desktop-dev *args:
    @{{manager}} desktop dev "$@"

# View manager and per-box diagnostic logs (e.g. just agy-logs, just agy-logs dev --vdi)
agy-logs *args:
    @{{manager}} logs "$@"

# Show status of all managed AGY Boxes and preserved storage directories
agy-status:
    @{{manager}} status

# Run host and workspace health diagnostics
agy-doctor *args:
    @{{manager}} doctor "$@"

# Alias of agy-doctor
agy-check *args:
    @{{manager}} doctor "$@"

# Update toolchain, IDE extensions, and container OS packages
agy-update *args:
    @{{manager}} update "$@"

# Remove a box or all boxes (pass --all, --purge, --keep, -y)
agy-clean *args:
    @{{manager}} clean "$@"

# Remove a dev-channel box
agy-clean-dev *args:
    @{{manager}} clean dev "$@"

# Install/update the Antigravity toolchain inside a box
agy-update-toolchain *args:
    @{{manager}} update-toolchain "$@"

# Install/update the Antigravity toolchain inside a dev-channel box
agy-update-toolchain-dev *args:
    @{{manager}} update-toolchain dev "$@"

# Install agy-box-manager globally to ~/.local/bin
agy-install-global:
    @{{manager}} install-global

# Remove the global agy-box-manager CLI installation
agy-uninstall-global *args:
    @{{manager}} uninstall-global "$@"

# Prune exited agy-box-managed containers, dangling agy-box images, and labeled unused volumes (pass -y/--yes to skip prompt)
agy-prune *args:
    @yes=false; \
    for arg in "$@"; do \
        case "$arg" in \
            -y|--yes) yes=true ;; \
            *) echo "Usage: just agy-prune [-y|--yes]" >&2; exit 2 ;; \
        esac; \
    done; \
    runtime="$(command -v podman >/dev/null 2>&1 && echo "podman" || echo "docker")"; \
    if [ "$yes" != "true" ]; then \
        if [ ! -t 0 ]; then \
            echo "Refusing to prune without a TTY; pass -y/--yes to confirm." >&2; \
            exit 1; \
        fi; \
        read -r -p "Prune stopped agy-box-managed containers, dangling agy-box images, and labeled unused volumes via ${runtime}? [y/N] " reply; \
        case "$reply" in [yY]|[yY][eE][sS]) ;; *) echo "Aborted."; exit 0 ;; esac; \
    fi; \
    echo "Cleaning up agy-box resources via ${runtime}..."; \
    "$runtime" container prune -f --filter "label=agy-box.managed=true"; \
    "$runtime" image prune -f --filter "label=org.opencontainers.image.source=https://github.com/wtg-codes/agy-box"; \
    "$runtime" volume prune -f --filter "label=agy-box.managed=true"

# Build and test the local image inside an isolated container
agy-test:
    @./scripts/test-box.sh

# Run full host E2E test against the official published GHCR image
agy-e2e tag="latest":
    @PULL=true VDI_TEST=true IMAGE_NAME="ghcr.io/wtg-codes/agy-box:$1" ./scripts/test-box.sh

# Run active container assertions inside a running box (sandbox or workstation)
agy-assert *args:
    @{{manager}} enter "$@" -- bash -s < ./scripts/assert-box.sh

# Build a local development box and configure agy-box-manager completions
setup-box:
    @{{manager}} dev --no-enter

# Teardown local development box
teardown-box:
    @{{manager}} clean dev --purge -y

# Run Bats unit tests for manager and installation scripts
test-scripts:
    @if command -v bats >/dev/null 2>&1; then \
        bats tests/; \
    elif [ -f ./node_modules/.bin/bats ]; then \
        ./node_modules/.bin/bats tests/; \
    else \
        echo "bats not found locally, falling back to container..."; \
        runtime="$(command -v podman >/dev/null 2>&1 && echo "podman" || echo "docker")"; \
        "$runtime" run --rm -v "$(pwd):/code:z" -w /code docker.io/bats/bats:latest tests/; \
    fi
