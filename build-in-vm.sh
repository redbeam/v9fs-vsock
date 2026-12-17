#!/bin/bash
# Build (and optionally install) the 9p kmod RPMs for the running kernel
# inside a build container.
#
# Meant to run inside a CRC/OpenShift node (RHCOS) or a MicroShift VM (RHEL
# image mode) while the bundle is being made. Uses the specfiles and source
# tarball next to this script (run ./package-sources.sh first, or let this
# script do it).
#
# Build container:
#   RHCOS:     the cluster's Driver Toolkit matching the booted RHCOS version
#              (has kernel-devel for exactly this kernel plus all build tools)
#   otherwise: the booted bootc image; kernel-devel and the build tools are
#              installed with dnf, so the container needs RHEL repo access
#   Override with --image (required with --kver).

set -euo pipefail

SRCDIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUTDIR=""
IMAGE=""
AUTHFILE=""
KVER=""
INSTALL=0
SPECS=(kmod-9pnet_fd-vsock.spec kmod-9p.spec)
NODE_KUBECONFIG=/etc/kubernetes/static-pod-resources/kube-apiserver-certs/secrets/node-kubeconfigs/localhost.kubeconfig

usage() {
    cat <<EOF
Usage: sudo $0 [options]

  -i, --image IMAGE      build container image (default: autodetect)
  -a, --authfile FILE    registry auth file for pulling the image
                         (default: the node's pull secret, if present)
  -k, --kver KVER        kernel to build for (default: the running kernel);
                         for building outside the target VM, needs --image
  -s, --srcdir DIR       directory with the specfiles and source tarball
                         (default: $SRCDIR)
  -o, --outdir DIR       where to put the built RPMs (default: <srcdir>/rpms)
      --install          layer the built RPMs with rpm-ostree (needs a reboot)
  -h, --help             show this help
EOF
}

die() { echo "ERROR: $*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
    case "$1" in
        -i|--image)    IMAGE="$2"; shift 2 ;;
        -a|--authfile) AUTHFILE="$2"; shift 2 ;;
        -k|--kver)     KVER="$2"; shift 2 ;;
        -s|--srcdir)   SRCDIR="$(cd "$2" && pwd)"; shift 2 ;;
        -o|--outdir)   OUTDIR="$2"; shift 2 ;;
        --install)     INSTALL=1; shift ;;
        -h|--help)     usage; exit 0 ;;
        *)             usage >&2; exit 1 ;;
    esac
done

[[ $EUID -eq 0 ]] || die "must run as root (podman needs the node pull secret)"

OUTDIR="${OUTDIR:-$SRCDIR/rpms}"
RUNNING_KVER="$(uname -r)"
if [[ -z "$KVER" ]]; then
    KVER="$RUNNING_KVER"
elif [[ "$KVER" != "$RUNNING_KVER" ]]; then
    [[ -n "$IMAGE" ]] || die "--kver other than the running kernel needs --image"
    [[ $INSTALL -eq 0 ]] || die "--install only works for the running kernel"
fi

for spec in "${SPECS[@]}"; do
    [[ -f "$SRCDIR/$spec" ]] || die "$SRCDIR/$spec not found"
done

# Source tarball (the specs expect v9fs-vsock-<version>-<release>.tar.gz)
if ! compgen -G "$SRCDIR/v9fs-vsock-*.tar.gz" >/dev/null; then
    [[ -x "$SRCDIR/package-sources.sh" ]] || die "no source tarball and no package-sources.sh in $SRCDIR"
    (cd "$SRCDIR" && ./package-sources.sh)
fi

# Pull secret: OpenShift node, then MicroShift
if [[ -z "$AUTHFILE" ]]; then
    for f in /var/lib/kubelet/config.json /etc/crio/openshift-pull-secret; do
        [[ -f "$f" ]] && { AUTHFILE="$f"; break; }
    done
fi

if [[ -z "$IMAGE" ]]; then
    . /etc/os-release
    if [[ "${VARIANT_ID:-}" == coreos ]]; then
        # The driver-toolkit imagestream has one tag per RHCOS version;
        # "latest" may point to a different RHEL major, so match exactly
        rhcos_version="$(rpm-ostree status --json | jq -r '.deployments[] | select(.booted) | .version')"
        IMAGE="$(oc --kubeconfig "$NODE_KUBECONFIG" get imagestream driver-toolkit -n openshift \
            -o "jsonpath={.spec.tags[?(@.name==\"$rhcos_version\")].from.name}")" \
            || die "could not query the driver-toolkit imagestream (is the API server up?)"
        [[ -n "$IMAGE" ]] || die "no driver-toolkit tag for RHCOS $rhcos_version; pass --image"
    else
        IMAGE="$(bootc status --json | jq -r '.status.booted.image.image.image // empty')"
        [[ -n "$IMAGE" ]] || die "could not determine the booted bootc image; pass --image"
    fi
fi

echo "=== Kernel:  $KVER"
echo "=== Image:   $IMAGE"
echo "=== Sources: $SRCDIR"

WORKDIR="$(mktemp -d)"
trap 'rm -rf "$WORKDIR"' EXIT

# Runs inside the build container
BUILD_SCRIPT='
set -euo pipefail
missing=()
for pkg in rpm-build redhat-rpm-config gcc make elfutils-libelf-devel kmod cpio; do
    rpm -q "$pkg" >/dev/null 2>&1 || missing+=("$pkg")
done
# kernel-devel-<uname -r> is its name-version-release.arch (rpm -q cannot
# match versioned provides like "kernel-devel-uname-r = ...", dnf can)
rpm -q "kernel-devel-$KVER" >/dev/null 2>&1 \
    || missing+=("kernel-devel-uname-r = $KVER")
if [[ ${#missing[@]} -gt 0 ]]; then
    echo "=== Installing build dependencies: ${missing[*]}"
    dnf -y install "${missing[@]}"
fi

for spec in "$@"; do
    echo "=== Building $spec"
    rpmbuild -bb "/src/$spec" \
        --define "kver $KVER" \
        --define "_sourcedir /src" \
        --define "_rpmdir /out" \
        --define "_build_name_fmt %%{NAME}-%%{VERSION}-%%{RELEASE}.%%{ARCH}.rpm"
done

# Sanity check: every module must be built for the target kernel
for rpm in /out/*.rpm; do
    tmp=$(mktemp -d)
    (cd "$tmp" && rpm2cpio "$rpm" | cpio -idm --quiet)
    while IFS= read -r ko; do
        vermagic=$(modinfo -F vermagic "$ko" | cut -d" " -f1)
        [[ "$vermagic" == "$KVER" ]] || { echo "ERROR: $ko built for $vermagic" >&2; exit 1; }
        echo "    $(basename "$rpm"): $(basename "$ko") ($vermagic)"
    done < <(find "$tmp" -name "*.ko")
    rm -rf "$tmp"
done
'

podman run --rm --pull=missing \
    ${AUTHFILE:+--authfile "$AUTHFILE"} \
    --security-opt label=disable \
    -v "$SRCDIR:/src:ro" \
    -v "$WORKDIR:/out" \
    -e KVER="$KVER" \
    "$IMAGE" bash -c "$BUILD_SCRIPT" build "${SPECS[@]}"

mkdir -p "$OUTDIR"
mapfile -t BUILT < <(find "$WORKDIR" -name '*.rpm' -printf '%f\n' | sort)
[[ ${#BUILT[@]} -gt 0 ]] || die "no RPMs were built"
for rpm in "${BUILT[@]}"; do
    mv -f "$WORKDIR/$rpm" "$OUTDIR/"
done

echo "=== Built RPMs in $OUTDIR:"
printf '    %s\n' "${BUILT[@]}"

if [[ $INSTALL -eq 1 ]]; then
    echo "=== Layering with rpm-ostree"
    rpm-ostree install "${BUILT[@]/#/$OUTDIR/}"
    echo "=== Done; reboot to activate the new deployment"
fi
