# shellcheck shell=bash disable=SC2034
# NVIDIA proprietary kernel modules of the 580 branch (Maxwell, Pascal and Volta), rebuilt from the source RPM inside
# RPM Fusion's akmod-nvidia-580xx. The open modules do not bind on these GPUs, so a module that comes out open is an error.

BUILD_PACKAGES=(rpm-build kmodtool elfutils-libelf-devel dnf5-plugins)

build_module() {
    local kernel_version=$1 workdir=$2 rpm_output=$3 source_rpm module_rpm license

    dnf5 --assumeyes download akmod-nvidia-580xx --destdir="$workdir/akmod"
    (cd "$workdir/akmod" && rpm2cpio ./akmod-nvidia-580xx-*.rpm | cpio --extract --make-directories --quiet)
    source_rpm=$(find "$workdir/akmod/usr/src/akmods" -name 'nvidia-580xx-kmod-*.src.rpm' | head -1)
    [ -n "$source_rpm" ] || { echo "No nvidia-580xx-kmod source RPM in akmod-nvidia-580xx" >&2; return 1; }

    dnf5 --assumeyes --setopt=install_weak_deps=False builddep "$source_rpm"
    rpmbuild --rebuild "$source_rpm" \
        --define "_topdir $workdir/rpmbuild" \
        --define "kernels $kernel_version" \
        --define "kmod_name nvidia-580xx" \
        --define "_without_kmod_nvidia_detect 1" \
        --target x86_64

    module_rpm=$(find "$workdir/rpmbuild/RPMS" -name 'kmod-nvidia-580xx-*.rpm' -not -name '*debug*' | head -1)
    [ -n "$module_rpm" ] || { echo "The nvidia-580xx module RPM was not built" >&2; return 1; }
    mkdir -p "$workdir/module"
    (cd "$workdir/module" && rpm2cpio "$module_rpm" | cpio --extract --make-directories --quiet)
    license=$(modinfo --field=license "$(find "$workdir/module" -name 'nvidia.ko*' | head -1)")
    [ "$license" != "Dual MIT/GPL" ] || { echo "The nvidia-580xx module was built open ($license): it would not bind on these GPUs" >&2; return 1; }

    cp "$module_rpm" "$rpm_output/"
}
