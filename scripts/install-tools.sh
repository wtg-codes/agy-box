#!/bin/bash
set -euo pipefail

TARGETARCH="${1:-amd64}"
if [[ "$TARGETARCH" =~ arm ]]; then
    ARCH="arm64"
else
    ARCH="amd64"
fi

echo "Installing CNCF tools for ${ARCH}..."

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/agy-tools.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

CURL_FLAGS=(-fsSL --proto '=https' --tlsv1.2 --http1.1 --connect-timeout 5 --max-time 120 --retry 5 --retry-delay 2)

# Install kubectl
KUBECTL_VERSION="v1.36.1"
if [[ "$ARCH" = "amd64" ]]; then
    KUBECTL_SHA256="629d3f410e09bf49b64ae7079f7f0bda1191efed311f7d37fdbab0ad5b0ec2b7"
else
    KUBECTL_SHA256="59f7ee8e477fae658447607dc3c8790ac17a1b016c01c622c12070e969e2d4e7"
fi

curl "${CURL_FLAGS[@]}" "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${ARCH}/kubectl" -o "${WORK_DIR}/kubectl"
echo "${KUBECTL_SHA256}  ${WORK_DIR}/kubectl" | sha256sum -c -
install -o root -g root -m 0755 "${WORK_DIR}/kubectl" /usr/local/bin/kubectl

# Install k9s
K9S_VERSION="v0.50.18"
if [[ "$ARCH" = "amd64" ]]; then
    K9S_SHA256="0b697ed4aa80997f7de4deeed6f1fba73df191b28bf691b1f28d2f45fa2a9e9b"
else
    K9S_SHA256="d3dcc051d6be26ee911c00f583412802ebe203a189e51bc079332cb410c83b38"
fi

K9S_TARBALL="${WORK_DIR}/k9s_Linux_${ARCH}.tar.gz"
curl "${CURL_FLAGS[@]}" "https://github.com/derailed/k9s/releases/download/${K9S_VERSION}/k9s_Linux_${ARCH}.tar.gz" -o "$K9S_TARBALL"
echo "${K9S_SHA256}  ${K9S_TARBALL}" | sha256sum -c -
tar --no-same-owner --no-same-permissions -xzf "$K9S_TARBALL" -C "$WORK_DIR" k9s
install -o root -g root -m 0755 "${WORK_DIR}/k9s" /usr/local/bin/k9s

# Install helm
HELM_VERSION="v3.21.0"
if [[ "$ARCH" = "amd64" ]]; then
    HELM_SHA256="0093eb572e3d2380f094df162ddb525e219249de88957afe24cfbb19632acd36"
else
    HELM_SHA256="8de5a0c9a47431e59fd560e91e0779c8cf9316c383da7efb84128a4c339ecb2d"
fi

HELM_TARBALL="${WORK_DIR}/helm-${HELM_VERSION}-linux-${ARCH}.tar.gz"
curl "${CURL_FLAGS[@]}" "https://get.helm.sh/helm-${HELM_VERSION}-linux-${ARCH}.tar.gz" -o "$HELM_TARBALL"
echo "${HELM_SHA256}  ${HELM_TARBALL}" | sha256sum -c -
tar --no-same-owner --no-same-permissions -xzf "$HELM_TARBALL" -C "$WORK_DIR" "linux-${ARCH}/helm"
install -o root -g root -m 0755 "${WORK_DIR}/linux-${ARCH}/helm" /usr/local/bin/helm
