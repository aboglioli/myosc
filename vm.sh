#!/usr/bin/env bash
# Boots the newest image from out/ in qemu with UEFI firmware and a serial console.
# The root password is set through a systemd credential, so first boot does not prompt for it.
#
# Usage: vm.sh [fresh]
#   fresh   start from a new copy of the image instead of the previous VM disk
#
# The VM has UEFI Secure Boot and a software TPM, like a real install. The firmware starts with no keys,
# so the first boot enrols the image's keys and reboots once.
#
# Environment (all optional):
#   MYOSC_ROOT_PASSWORD   root password, default: myosc
#   MYOSC_DISK_SIZE       size of the VM disk, default: 32G
#   MYOSC_SECURE_BOOT     yes (default) or no
#   MYOSC_SERIAL_SOCKET   put the serial console on this unix socket and run in the background, for
#                         scripts/vm-console.py; default: the console is this terminal
#   MYOSC_SSH_PORT        port on this machine's loopback that reaches the VM's SSH, default: 2222
#   MYOSC_VM_NAME         name of the VM, default: vm; each name has its own disk, firmware variables and TPM
#   MYOSC_VM_IMAGE        image to start a fresh VM from, default: the newest in out/
#
# Build the image with EXTRA_CMDLINE="console=ttyS0" to see the boot on the serial console.

set -euo pipefail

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

newest_image() {
    find "$OUTPUT_DIR" -name "${IMAGE_NAME}-*_*.raw" -printf '%T@ %p\n' | sort -nr | head -1 | cut -d' ' -f2
}

prepare_disk() {
    local mode=${1:-}
    if [ ! -f "$DISK" ] || [ "$mode" = fresh ]; then
        cp --sparse=always "${MYOSC_VM_IMAGE:-$(newest_image)}" "$DISK"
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

firmware_arguments() {
    if [ "${MYOSC_SECURE_BOOT:-yes}" = yes ]; then
        echo "-machine q35,smm=on,accel=kvm -global driver=cfi.pflash01,property=secure,value=on"
        echo "-drive if=pflash,format=qcow2,readonly=on,file=$FIRMWARE_DIR/OVMF_CODE_4M.secboot.qcow2"
    else
        echo "-machine q35,accel=kvm"
        echo "-drive if=pflash,format=qcow2,readonly=on,file=$FIRMWARE_DIR/OVMF_CODE_4M.qcow2"
    fi
}

main() {
    local root_password_hash
    root_password_hash=$(openssl passwd -6 "${MYOSC_ROOT_PASSWORD:-$IMAGE_NAME}")
    prepare_disk "${1:-}"

    start_tpm
    local -a firmware
    mapfile -t firmware < <(firmware_arguments | xargs -n1)

    local -a console=(-nographic)
    if [ -n "${MYOSC_SERIAL_SOCKET:-}" ]; then
        console=(-display none -monitor none -serial "unix:$MYOSC_SERIAL_SOCKET,server=on,wait=off" -daemonize -pidfile "$OUTPUT_DIR/$VM_NAME.pid")
    fi

    exec "$(architecture_field qemu_system)" \
        "${firmware[@]}" -cpu host -m 4096 -smp 4 \
        -drive "if=pflash,format=qcow2,file=$FIRMWARE_VARIABLES" \
        -chardev "socket,id=tpm,path=$TPM_DIR/socket" -tpmdev emulator,id=tpm0,chardev=tpm \
        -device tpm-crb,tpmdev=tpm0 \
        -drive "file=$DISK,format=raw,if=virtio" \
        -netdev "user,id=net0,hostfwd=tcp:127.0.0.1:${MYOSC_SSH_PORT:-2222}-:22" -device virtio-net-pci,netdev=net0 \
        -smbios "type=11,value=io.systemd.credential:passwd.hashed-password.root=$root_password_hash" \
        "${console[@]}"
}

main "$@"
