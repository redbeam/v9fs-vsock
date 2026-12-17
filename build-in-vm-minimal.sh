#!/bin/bash
set -euo pipefail
REF=${1:-build-in-vm}
OUT=$(mktemp -d)

if [ -f /var/lib/kubelet/config.json ]; then
    # OpenShift: Driver Toolkit tag matching the booted RHCOS version
    AUTH=/var/lib/kubelet/config.json
    RHCOS=$(rpm-ostree status --json | jq -r '.deployments[] | select(.booted) | .version')
    IMAGE=$(oc --kubeconfig /etc/kubernetes/static-pod-resources/kube-apiserver-certs/secrets/node-kubeconfigs/localhost.kubeconfig \
        get imagestream driver-toolkit -n openshift -o "jsonpath={.spec.tags[?(@.name==\"$RHCOS\")].from.name}")
else
    # MicroShift: the booted bootc image (needs RHEL repos for kernel-devel)
    AUTH=/etc/crio/openshift-pull-secret
    IMAGE=$(bootc status --json | jq -r '.status.booted.image.image.image')
fi

podman run --rm --authfile "$AUTH" --security-opt label=disable -v "$OUT:/out" -e REF="$REF" "${IMAGE:?no build image}" bash -c '
    set -e
    rpm -q "kernel-devel-$(uname -r)" rpm-build gcc make elfutils-libelf-devel redhat-rpm-config git >/dev/null || dnf -y install "kernel-devel-uname-r = $(uname -r)" rpm-build gcc make elfutils-libelf-devel redhat-rpm-config git
    git clone -q --depth 1 -b "$REF" https://github.com/redbeam/v9fs-vsock /tmp/v9fs
    cd /tmp/v9fs && ./package-sources.sh >/dev/null
    for spec in kmod-9pnet_fd-vsock kmod-9p; do
        rpmbuild -bb "$spec.spec" --define "_sourcedir $PWD" --define "_rpmdir /out"
    done'

podman rmi "$IMAGE" >/dev/null || true

rpm-ostree install "$OUT"/*/*.rpm
