#!/usr/bin/env bash
# Boots a selected local build in qemu with UEFI firmware and a serial console.
# The root password is set through a systemd credential, so first boot does not prompt for it.
#
# Usage: vm.sh [fresh]
#   fresh   start from a new copy of the image instead of the previous VM disk
#
# The VM has UEFI Secure Boot and a software TPM, like a real install. The firmware starts with no keys,
# so the first boot enrols the image's keys and reboots once. MYOSC_TPM=no is a machine without a TPM.
#
# Environment (all optional):
#   MYOSC_ROOT_PASSWORD   root password, default: myosc
#   MYOSC_DISK_SIZE       size of the VM disk, default: 32G
#   MYOSC_SECURE_BOOT     yes (default) or no
#   MYOSC_TPM             yes (default) or no
#   MYOSC_SERIAL_SOCKET   put the serial console on this unix socket and run in the background, for
#                         tests/vm/vm-console.py; default: the console is this terminal
#   MYOSC_SSH_PORT        port on this machine's loopback that reaches the VM's SSH, default: 2222
#   MYOSC_VM_NAME         name of the VM, default: vm; each name has its own disk, firmware variables and TPM
#   MYOSC_EXTRA_DISK      raw image file to attach as a second disk, default: none
#   MYOSC_VM_IMAGE        image to start a fresh VM from, default: VARIANT and MYOSC_VERSION
#
# Build the image with EXTRA_CMDLINE="console=ttyS0" to see the boot on the serial console.

set -euo pipefail
shopt -s inherit_errexit

cd "$(dirname "$(realpath "${BASH_SOURCE[0]}")")"

IMAGE_CONFIG=$PWD/config/image.conf
# shellcheck source=scripts/lib/image-identity.sh
source scripts/lib/image-identity.sh

readonly OUTPUT_DIR=out
readonly VM_NAME=${MYOSC_VM_NAME:-vm}
readonly DISK=$OUTPUT_DIR/$VM_NAME-disk.raw
readonly FIRMWARE_VARIABLES=$OUTPUT_DIR/$VM_NAME-firmware-variables.qcow2
readonly TPM_DIR=$OUTPUT_DIR/$VM_NAME-tpm
readonly FIRMWARE_DIR=/usr/share/edk2/ovmf

prepare_disk() {
    local mode=${1:-}
    if [ ! -f "$DISK" ] || [ "$mode" = fresh ]; then
        local image=${MYOSC_VM_IMAGE:-}
        [ -n "$image" ] || image=$(local_build_image "$OUTPUT_DIR/builds")
        mkdir -p "$OUTPUT_DIR"
        cp --sparse=always "$image" "$DISK"
        truncate --size="${MYOSC_DISK_SIZE:-32G}" "$DISK"
        rm -rf "$FIRMWARE_VARIABLES" "$TPM_DIR"
    fi
    [ -f "$FIRMWARE_VARIABLES" ] || cp "$FIRMWARE_DIR/OVMF_VARS_4M.qcow2" "$FIRMWARE_VARIABLES"
}

start_tpm() {
    mkdir -p "$TPM_DIR"
    swtpm socket --tpm2 --tpmstate "dir=$TPM_DIR" --ctrl "type=unixio,path=$TPM_DIR/socket" \
        --terminate --daemon
}

main() {
    local root_password_hash qemu
    root_password_hash=$(openssl passwd -6 "${MYOSC_ROOT_PASSWORD:-$IMAGE_NAME}")
    qemu=$(architecture_field qemu_system)
    prepare_disk "${1:-}"

    local -a firmware=(-machine 'q35,accel=kvm' -drive "if=pflash,format=qcow2,readonly=on,file=$FIRMWARE_DIR/OVMF_CODE_4M.qcow2")
    if [ "${MYOSC_SECURE_BOOT:-yes}" = yes ]; then
        firmware=(
            -machine 'q35,smm=on,accel=kvm' -global 'driver=cfi.pflash01,property=secure,value=on'
            -drive "if=pflash,format=qcow2,readonly=on,file=$FIRMWARE_DIR/OVMF_CODE_4M.secboot.qcow2"
        )
    fi

    local -a tpm=()
    if [ "${MYOSC_TPM:-yes}" = yes ]; then
        start_tpm
        tpm=(-chardev "socket,id=tpm,path=$TPM_DIR/socket" -tpmdev 'emulator,id=tpm0,chardev=tpm' -device 'tpm-crb,tpmdev=tpm0')
    fi

    local -a extra_disk=()
    [ -z "${MYOSC_EXTRA_DISK:-}" ] || extra_disk=(-drive "file=$MYOSC_EXTRA_DISK,format=raw,if=virtio")

    local -a console=(-nographic)
    if [ -n "${MYOSC_SERIAL_SOCKET:-}" ]; then
        console=(-display none -monitor none -serial "unix:$MYOSC_SERIAL_SOCKET,server=on,wait=off" -daemonize -pidfile "$OUTPUT_DIR/$VM_NAME.pid")
    fi

    exec "$qemu" \
        "${firmware[@]}" -cpu host -m 4096 -smp 4 \
        -drive "if=pflash,format=qcow2,file=$FIRMWARE_VARIABLES" \
        "${tpm[@]}" \
        -drive "file=$DISK,format=raw,if=virtio" \
        "${extra_disk[@]}" \
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${MYOSC_SSH_PORT:-2222}-:22" -device virtio-net-pci,netdev=net0 \
        -smbios "type=11,value=io.systemd.credential:passwd.hashed-password.root=$root_password_hash" \
        "${console[@]}"
}

main "$@"
