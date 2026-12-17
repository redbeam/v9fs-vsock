# kmod RPM spec file for 9p filesystem module

%define kmod_name 9p
# Keep in sync with VERSION / RELEASE in package-sources.sh
%define kmod_driver_version 1.0
%define kmod_rpm_release 2

# Build for the running kernel by default (inside a build container that is
# the host's kernel); override with --define "kver <uname -r of the target>"
%{!?kver: %global kver %(uname -r)}

# Disable debug package generation
%global debug_package %{nil}

Name:           kmod-%{kmod_name}
Version:        %{kmod_driver_version}
Release:        %{kmod_rpm_release}%{?dist}
Summary:        9P filesystem kernel module
Group:          System Environment/Kernel
License:        GPLv3
URL:            https://github.com/redbeam/v9fs-vsock
Source0:        v9fs-vsock-%{version}-%{kmod_rpm_release}.tar.gz

BuildRequires:  kernel-devel-uname-r = %{kver}
BuildRequires:  redhat-rpm-config
BuildRequires:  gcc
BuildRequires:  make
BuildRequires:  elfutils-libelf-devel

# Module subpackages pull themselves in via Supplements, so this package
# carries no kernel list and builds for different kernels can coexist

%description
This is a meta-package that automatically installs the 9P filesystem kernel
module matching your currently installed kernel.

The 9P filesystem (Plan 9 Filesystem Protocol) allows mounting remote
filesystems using the Plan 9 protocol. This module provides the VFS
layer that integrates with the Linux kernel filesystem infrastructure.

Requires the 9pnet core module and a transport module (like 9pnet_fd)
to function.

Usage:
  mount -t 9p -o trans=fd,rfdno=<rfd>,wfdno=<wfd> <tag> <mountpoint>
  mount -t 9p -o trans=tcp <address> <mountpoint>
  mount -t 9p -o trans=vsock <CID> <mountpoint>

Install this package to get the appropriate kernel module for your system.

# Generate the kernel-specific subpackage for %%{kver}
%{expand:%(
kver=%{kver}
# Strip dist tag and arch from kernel version for package naming
# e.g., 6.12.0-211.77.1.el10_2.x86_64 -> 6.12.0-211.77.1
kver_short=$(echo "$kver" | sed 's/\.[^.]*\.[^.]*$//')
cat <<EOF

%%package -n kmod-%{kmod_name}-${kver_short}
Summary: %{summary} for kernel ${kver}
Group: System Environment/Kernel
Requires: kmod-9pnet_fd-vsock-${kver_short}
Supplements: (kmod-%{kmod_name} and kernel-core-uname-r = ${kver})
Requires(post): /usr/sbin/depmod
Requires(postun): /usr/sbin/depmod

%%description -n kmod-%{kmod_name}-${kver_short}
This package provides the %{kmod_name} kernel module built for kernel ${kver}.

%%post -n kmod-%{kmod_name}-${kver_short}
/sbin/depmod -a ${kver} > /dev/null 2>&1 || :

%%postun -n kmod-%{kmod_name}-${kver_short}
/sbin/depmod -a ${kver} > /dev/null 2>&1 || :

%%files -n kmod-%{kmod_name}-${kver_short}
%%defattr(-,root,root,-)
/lib/modules/${kver}/extra/%{kmod_name}/

EOF
)}

%prep
%setup -q -n v9fs-vsock-%{version}-%{kmod_rpm_release}

%build
kver=%{kver}
kmod_kernel_dir="/usr/src/kernels/${kver}"

echo "Building for kernel: ${kver}"
echo "Kernel headers at: ${kmod_kernel_dir}"

# rhel-compat/ adapts to the target kernel's API (see rhel-compat/BASE)
srcdir=rhel-compat

# Build 9pnet only to link 9p against its symbols, so an unresolved or
# mismatched symbol fails the build (kmod-9pnet_fd-vsock installs it)
%{__make} %{?_smp_mflags} -C "$kmod_kernel_dir" \
    M="${PWD}/$srcdir/net/9p" \
    CONFIG_NET_9P=m \
    CONFIG_NET_9P_FD=m \
    modules

# Build the module
%{__make} %{?_smp_mflags} -C "$kmod_kernel_dir" \
    M="${PWD}/$srcdir/fs/9p" \
    CONFIG_9P_FS=m \
    KBUILD_EXTRA_SYMBOLS="${PWD}/$srcdir/net/9p/Module.symvers" \
    modules

%install
kver=%{kver}
kmod_kernel_dir="/usr/src/kernels/${kver}"

echo "Installing modules for kernel: ${kver}"

srcdir=rhel-compat

# Install the module
%{__make} -C "$kmod_kernel_dir" \
    M="${PWD}/$srcdir/fs/9p" \
    INSTALL_MOD_PATH=%{buildroot} \
    INSTALL_MOD_DIR=extra/%{kmod_name} \
    CONFIG_9P_FS=m \
    KBUILD_EXTRA_SYMBOLS="${PWD}/$srcdir/net/9p/Module.symvers" \
    modules_install

# Remove unwanted files
find %{buildroot} -name "*.cmd" -delete
find %{buildroot} -name ".*.d" -delete
rm -f %{buildroot}/lib/modules/${kver}/modules.*

# Strip debug info from the modules
for module in $(find %{buildroot}/lib/modules/${kver} -type f -name \*.ko 2>/dev/null); do
    %{__strip} --strip-debug "$module"
done

%clean
rm -rf %{buildroot}

%files
%defattr(-,root,root,-)
%doc README.md
%license LICENSE

%changelog
* Wed Dec 16 2026 Matus Skvarla <mskvarla@redhat.com> - 1.0-2
- Build for the running kernel (or the kver macro) from rhel-compat/
  sources, for building inside a container in the target VM
- Link the 9p module against the 9pnet build instead of allowing
  unresolved symbols

* Wed Nov 11 2026 Matus Skvarla <mskvarla@redhat.com> - 1.0-2
- Rebase rhel/ sources onto kernel-6.12.0-264.9.1.el10_3
- Rebase linux/ sources onto v7.3.3
- Adapt to ->mkdir() returning a dentry, ->create() without the excl
  argument, netfs_write_remote_i_size() and .mmap_prepare

* Thu May 7 2026 Matus Skvarla <mskvarla@redhat.com> - 1.0-1
- Initial kmod package for 9P filesystem module
- Provides VFS layer for 9P filesystem
- Enables mounting remote filesystems via Plan 9 protocol
