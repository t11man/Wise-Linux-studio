#!/bin/bash
# Wise Linux - VM Builder (Windows 11 + optional GPU passthrough)
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ -f "${SCRIPT_DIR}/distro_detect.sh" ]]; then
    # shellcheck source=distro_detect.sh
    . "${SCRIPT_DIR}/distro_detect.sh"
    HOST_DISTRO="$(detect_distro)"
else
    HOST_DISTRO="fedora"
fi
WIN_ISO="${1:-}"
MODE="${2:---build}"
USER_RAM_GB="${3:-auto}"
USER_DISK_GB="${4:-auto}"
UI_CANDIDATE_BDF="${5:-}"
VM_PROFILE="${6:-creator}"

# --- Argument validation ---
if [ -z "$WIN_ISO" ] || [ ! -f "$WIN_ISO" ]; then
    echo "[!] Error: Valid Windows ISO required (argument 1)."; exit 1
fi
if [ ! -r "$WIN_ISO" ]; then
    echo "[!] Error: Windows ISO not readable: $WIN_ISO"; exit 1
fi
WIN_ISO="$(readlink -f "$WIN_ISO")"

case "$MODE" in
    --dry-run|--build) ;;
    *) echo "[!] Error: Invalid MODE '$MODE'. Use --dry-run or --build."; exit 1 ;;
esac
case "$VM_PROFILE" in
    creator|gaming) ;;
    *) echo "[!] Error: Invalid PROFILE '$VM_PROFILE'. Use creator or gaming."; exit 1 ;;
esac
if [ -n "$UI_CANDIDATE_BDF" ] && ! [[ "$UI_CANDIDATE_BDF" =~ ^[0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-7]$ ]]; then
    echo "[!] Error: Invalid GPU PCI address: $UI_CANDIDATE_BDF"; exit 1
fi

# --- Paths ---
VIRTIO_ISO="${SCRIPT_DIR}/virtio-win.iso"
DEBLOAT_ISO="${SCRIPT_DIR}/wise_debloat.iso"
VM_NAME="WiseGhost_Win11"
DISK_PATH="/var/lib/libvirt/images/${VM_NAME}.qcow2"
SAFE_ISO_DIR="/var/lib/libvirt/wise_isos"
STATE_DIR="/var/lib/wise-linux"

# --- Rollback state ---
COMMITTED=0
VM_BUILD_STARTED=0
OLD_DISK_EXISTED=0
DISK_BACKUP=""
OLD_XML=""
OLD_NVRAM_PATH=""
OLD_NVRAM_BACKUP=""

cleanup_on_exit() {
    local code=$?
    trap - EXIT
    if [ "$COMMITTED" -eq 0 ] && [ "$VM_BUILD_STARTED" -eq 1 ]; then
        echo ""
        echo "[!] Build failed (exit $code). Rolling back..."
        virsh destroy "$VM_NAME" 2>/dev/null || true
        virsh undefine "$VM_NAME" --nvram 2>/dev/null || virsh undefine "$VM_NAME" 2>/dev/null || true

        if [ -n "$DISK_BACKUP" ] && [ -f "$DISK_BACKUP" ]; then
            echo "[*] Restoring pre-existing disk from: $DISK_BACKUP"
            rm -f "$DISK_PATH" 2>/dev/null || true
            if mv "$DISK_BACKUP" "$DISK_PATH"; then
                echo "[+] Disk restored."
            else
                echo "[!] CRITICAL: Disk restore failed! Backup preserved at: $DISK_BACKUP"
            fi
        elif [ "$OLD_DISK_EXISTED" -eq 0 ]; then
            echo "[*] Removing newly-created disk (no pre-existing disk)."
            rm -f "$DISK_PATH" 2>/dev/null || true
        fi

        if [ -n "$OLD_NVRAM_BACKUP" ] && [ -f "$OLD_NVRAM_BACKUP" ] && [ -n "$OLD_NVRAM_PATH" ]; then
            if cp -a "$OLD_NVRAM_BACKUP" "$OLD_NVRAM_PATH" 2>/dev/null; then
                rm -f "$OLD_NVRAM_BACKUP" 2>/dev/null || true
            else
                echo "[!] WARNING: Failed to restore NVRAM. Backup preserved at: $OLD_NVRAM_BACKUP"
            fi
        fi

        if [ -n "$OLD_XML" ] && [ -s "$OLD_XML" ]; then
            echo "[*] Restoring previous VM definition..."
            if virsh define "$OLD_XML" >/dev/null 2>&1; then
                echo "[+] Previous VM definition restored."
                rm -f "$OLD_XML" 2>/dev/null || true
            else
                echo "[!] CRITICAL: Failed to restore VM definition! XML preserved at: $OLD_XML"
            fi
        fi
    fi
    exit "$code"
}
trap cleanup_on_exit EXIT

# --- ISO + path validation ---
if [ ! -f "$VIRTIO_ISO" ]; then echo "[!] Missing: $VIRTIO_ISO"; exit 1; fi
if [ ! -r "$VIRTIO_ISO" ]; then echo "[!] Not readable: $VIRTIO_ISO"; exit 1; fi
if [ ! -d "/var/lib/libvirt/images" ]; then echo "[!] Missing: /var/lib/libvirt/images"; exit 1; fi

# --- Resources ---
TOTAL_RAM_MB=$(free -m | awk '/^Mem:/{print $2}')
if ! [[ "$TOTAL_RAM_MB" =~ ^[0-9]+$ ]] || [ "$TOTAL_RAM_MB" -lt 1 ]; then
    echo "[!] Cannot determine total RAM."; exit 1
fi
AVAIL_RAW=$(df -B1 --output=avail /var/lib/libvirt/images 2>/dev/null | tail -1 | tr -d '[:space:]')
if ! [[ "$AVAIL_RAW" =~ ^[0-9]+$ ]]; then
    echo "[!] Cannot determine free disk space."; exit 1
fi
FREE_DISK_GB=$(( AVAIL_RAW / 1073741824 ))

# --- Safety guards (Host checks) ---
if [ "$TOTAL_RAM_MB" -lt 7500 ]; then
    echo "[!] SAFETY: Host has < 8GB RAM (${TOTAL_RAM_MB}MB). Hard minimum 8GB required (12GB+ recommended)."; exit 1
fi
if [ "$FREE_DISK_GB" -lt 25 ]; then
    echo "[!] SAFETY: < 25GB free disk (${FREE_DISK_GB}GB free). Need at least 25GB free disk space."; exit 1
fi

if [ "$USER_RAM_GB" = "auto" ]; then
    VM_RAM_MB=$(( TOTAL_RAM_MB * 50 / 100 ))
    if [ "$VM_RAM_MB" -lt 4096 ]; then
        VM_RAM_MB=4096
    fi
else
    if ! [[ "$USER_RAM_GB" =~ ^[0-9]+$ ]] || [ "$USER_RAM_GB" -lt 4 ]; then
        echo "[!] RAM must be an integer >= 4 GB."; exit 1
    fi
    VM_RAM_MB=$(( USER_RAM_GB * 1024 ))
fi

MAX_SAFE=$(( TOTAL_RAM_MB - 3072 ))
if [ "$VM_RAM_MB" -gt "$MAX_SAFE" ]; then
    echo "[!] SAFETY: VM RAM (${VM_RAM_MB}MB) leaves < 3GB headroom for host (Max safe: ${MAX_SAFE}MB)."; exit 1
fi

if [ "$USER_DISK_GB" = "auto" ]; then
    DISK_SIZE=60
else
    if ! [[ "$USER_DISK_GB" =~ ^[0-9]+$ ]] || [ "$USER_DISK_GB" -lt 40 ]; then
        echo "[!] Disk must be an integer >= 40 GB."; exit 1
    fi
    DISK_SIZE="$USER_DISK_GB"
fi

if [ "$FREE_DISK_GB" -lt "$DISK_SIZE" ]; then
    echo "[!] SAFETY: Disk size ${DISK_SIZE}GB > free ${FREE_DISK_GB}GB."; exit 1
fi

echo "[*] Host: ${TOTAL_RAM_MB}MB RAM (8GB min, 12GB+ recommended), ${FREE_DISK_GB}GB free"
echo "[*] VM  : ${VM_RAM_MB}MB RAM, ${DISK_SIZE}GB disk (thin-provisioned), Profile: ${VM_PROFILE}"

# --- GPU passthrough (slot-based, per-function vfio-pci check) ---
GPU_ARGS=()
DISPLAY_ARGS=(--graphics spice --video qxl)
if [ -n "$UI_CANDIDATE_BDF" ] && [ -d "/sys/bus/pci/devices/$UI_CANDIDATE_BDF" ]; then
    DEV="/sys/bus/pci/devices/$UI_CANDIDATE_BDF"
    BOOT_VGA=$(cat "$DEV/boot_vga" 2>/dev/null || echo "")
    CUR_DRV=""
    [ -e "$DEV/driver" ] && CUR_DRV=$(basename "$(readlink "$DEV/driver" 2>/dev/null)")

    if [ "$BOOT_VGA" = "0" ] && [ -e "$DEV/iommu_group" ] && [ "$CUR_DRV" = "vfio-pci" ]; then
        SLOT="${UI_CANDIDATE_BDF%.*}"
        SAFE=1
        FUNCS=()
        for fp in /sys/bus/pci/devices/"${SLOT}".*; do
            [ -e "$fp" ] || continue
            fb=$(basename "$fp")
            fd=""
            [ -e "$fp/driver" ] && fd=$(basename "$(readlink "$fp/driver" 2>/dev/null)")
            if [ "$fd" != "vfio-pci" ]; then
                SAFE=0
                break
            fi
            FUNCS+=("$fb")
        done
        if [ "$SAFE" -eq 1 ] && [ "${#FUNCS[@]}" -gt 0 ]; then
            echo "[+] GPU passthrough: $UI_CANDIDATE_BDF (${#FUNCS[@]} function(s))"
            for f in "${FUNCS[@]}"; do
                GPU_ARGS+=(--hostdev "pci_$(echo "$f" | tr ':.' '__')")
            done
        else
            echo "[*] GPU not fully isolated (some function not on vfio-pci). Using virtual display."
        fi
    else
        echo "[*] GPU not isolated. Using virtual display."
    fi
fi

# --- Dry-run: exit BEFORE any modification ---
if [ "$MODE" = "--dry-run" ]; then
    echo ""
    echo "[+] DRY-RUN passed. No files, VM, or network were modified."
    echo "[*] NOTE: This does NOT confirm virt-install or Windows install will succeed."
    exit 0
fi

# --- Build mode ---
if [ "$EUID" -ne 0 ]; then
    echo "[!] Error: Build mode requires root privileges (run with sudo)."; exit 1
fi
export LIBVIRT_DEFAULT_URI="qemu:///system"

# 1. Start libvirt daemon and verify 'default' network BEFORE touching any files or VMs
systemctl is-active --quiet libvirtd 2>/dev/null || \
systemctl is-active --quiet virtqemud 2>/dev/null || \
systemctl start libvirtd 2>/dev/null || \
systemctl start virtqemud.socket 2>/dev/null || true

if ! virsh net-info default >/dev/null 2>&1; then
    echo "[!] Error: libvirt network 'default' does not exist. Please define it first."; exit 1
fi
NET_ACTIVE=$(virsh net-info default | awk '/^Active:/ {print $2}')
if [ "$NET_ACTIVE" != "yes" ]; then
    echo "[*] Starting inactive libvirt network 'default'..."
    if ! virsh net-start default >/dev/null 2>&1; then
        echo "[!] Error: Failed to start libvirt network 'default'."; exit 1
    fi
fi

echo "[*] Generating debloat ISO (profile: $VM_PROFILE)..."
"${SCRIPT_DIR}/create_debloat_iso.sh" "$VM_PROFILE"
if [ ! -f "$DEBLOAT_ISO" ]; then
    echo "[!] Error: create_debloat_iso.sh did not produce $DEBLOAT_ISO"; exit 1
fi

mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

echo "[*] Preparing ISO staging..."
mkdir -p "$SAFE_ISO_DIR"
chmod 755 "$SAFE_ISO_DIR"
cp -f "$VIRTIO_ISO" "$SAFE_ISO_DIR/virtio-win.iso"
cp -f "$DEBLOAT_ISO" "$SAFE_ISO_DIR/wise_debloat.iso"
chmod a+r "$SAFE_ISO_DIR/virtio-win.iso" "$SAFE_ISO_DIR/wise_debloat.iso" 2>/dev/null || true

QEMU_USER=""
if id qemu >/dev/null 2>&1; then
    QEMU_USER="qemu"
elif id libvirt-qemu >/dev/null 2>&1; then
    QEMU_USER="libvirt-qemu"
elif id nobody >/dev/null 2>&1; then
    QEMU_USER="nobody"
fi

if [ "$WIN_ISO" != "$SAFE_ISO_DIR/win11.iso" ]; then
    rm -f "$SAFE_ISO_DIR/win11.iso"
    if [ -n "$QEMU_USER" ] && runuser -u "$QEMU_USER" -- test -r "$WIN_ISO" 2>/dev/null; then
        ln -sf "$WIN_ISO" "$SAFE_ISO_DIR/win11.iso"
        chcon -t virt_content_t "$WIN_ISO" 2>/dev/null || true
    else
        echo "[*] Staging Windows ISO into $SAFE_ISO_DIR for qemu/SELinux access..."
        cp --reflink=auto -f "$WIN_ISO" "$SAFE_ISO_DIR/win11.iso"
        chmod a+r "$SAFE_ISO_DIR/win11.iso" 2>/dev/null || true
    fi
fi
if [ -n "$QEMU_USER" ]; then
    QEMU_GROUP=$(id -gn "$QEMU_USER" 2>/dev/null || echo "$QEMU_USER")
    chown -R "${QEMU_USER}:${QEMU_GROUP}" "$SAFE_ISO_DIR" 2>/dev/null || true
fi
chcon -R -t virt_content_t "$SAFE_ISO_DIR" 2>/dev/null || true

# --- SMBIOS (host identity, preserved safely with non-empty fallback) ---
read_dmi() {
    local val
    val=$(cat "$1" 2>/dev/null | tr -cd '[:alnum:] ._-' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' || true)
    if [ -n "$val" ]; then
        printf '%s' "$val"
    else
        printf '%s' "$2"
    fi
}

HOST_VENDOR=$(read_dmi /sys/class/dmi/id/sys_vendor "ASUS")
HOST_PRODUCT=$(read_dmi /sys/class/dmi/id/product_name "System")
HOST_BIOS_VENDOR=$(read_dmi /sys/class/dmi/id/bios_vendor "AMI")
HOST_BIOS_VERSION=$(read_dmi /sys/class/dmi/id/bios_version "1.0")
HOST_BOARD_VENDOR=$(read_dmi /sys/class/dmi/id/board_vendor "$HOST_VENDOR")
HOST_BOARD_NAME=$(read_dmi /sys/class/dmi/id/board_name "$HOST_PRODUCT")

# --- CPU ---
TOTAL_CORES=$(nproc)
VM_CORES=$(( TOTAL_CORES * 50 / 100 ))
[ "$VM_CORES" -lt 2 ] && VM_CORES=2

# --- Safely stop and back up existing VM BEFORE arming destructive rollback ---
if [ -f "$DISK_PATH" ]; then
    OLD_DISK_EXISTED=1
fi

if virsh dominfo "$VM_NAME" >/dev/null 2>&1; then
    echo "[*] Stopping existing VM '$VM_NAME'..."
    VM_STATE=$(virsh domstate "$VM_NAME" 2>/dev/null | tr -d '[:space:]' || echo "")
    if [ "$VM_STATE" != "shutoff" ]; then
        virsh destroy "$VM_NAME" >/dev/null 2>&1 || true
        sleep 1
        VM_STATE=$(virsh domstate "$VM_NAME" 2>/dev/null | tr -d '[:space:]' || echo "")
        if [ "$VM_STATE" != "shutoff" ]; then
            echo "[!] Error: Failed to stop existing VM '$VM_NAME' (state: $VM_STATE). Aborting."; exit 1
        fi
    fi

    echo "[*] Backing up existing VM XML and NVRAM..."
    OLD_XML="${STATE_DIR}/${VM_NAME}.old.xml"
    if ! virsh dumpxml --inactive "$VM_NAME" > "$OLD_XML" 2>/dev/null || [ ! -s "$OLD_XML" ]; then
        rm -f "$OLD_XML" 2>/dev/null || true
        echo "[!] Error: Failed to dump valid XML for existing VM. Aborting without changes."; exit 1
    fi

    OLD_NVRAM_PATH=$(awk -F"[><]" '/<nvram/ {print $3; exit}' "$OLD_XML" || true)
    if [ -n "$OLD_NVRAM_PATH" ] && [ -f "$OLD_NVRAM_PATH" ]; then
        OLD_NVRAM_BACKUP="${STATE_DIR}/${VM_NAME}.old.nvram"
        if ! cp -a "$OLD_NVRAM_PATH" "$OLD_NVRAM_BACKUP"; then
            rm -f "$OLD_XML" "$OLD_NVRAM_BACKUP" 2>/dev/null || true
            echo "[!] Error: Failed to back up existing NVRAM. Aborting without changes."; exit 1
        fi
    fi

    if ! (virsh undefine "$VM_NAME" --nvram >/dev/null 2>&1 || virsh undefine "$VM_NAME" >/dev/null 2>&1); then
        if ! virsh dominfo "$VM_NAME" >/dev/null 2>&1; then
            VM_BUILD_STARTED=1
        else
            [ -n "$OLD_XML" ] && rm -f "$OLD_XML" 2>/dev/null || true
            [ -n "$OLD_NVRAM_BACKUP" ] && rm -f "$OLD_NVRAM_BACKUP" 2>/dev/null || true
        fi
        echo "[!] Error: Failed to undefine existing VM '$VM_NAME' (check snapshots or managedsave). Aborting."; exit 1
    fi

    # Arm rollback ONLY after backups are verified and old VM is undefined
    VM_BUILD_STARTED=1
else
    # No existing VM definition; arm rollback before moving any pre-existing disk
    VM_BUILD_STARTED=1
fi

# --- Backup existing disk AFTER VM is safely stopped and backed up ---
if [ -f "$DISK_PATH" ]; then
    TMP_BACKUP="${DISK_PATH}.bak.$(date +%s)"
    echo "[*] Backing up existing disk: $TMP_BACKUP"
    if ! mv "$DISK_PATH" "$TMP_BACKUP"; then
        echo "[!] Failed to back up disk. Aborting and restoring previous VM..."; exit 1
    fi
    DISK_BACKUP="$TMP_BACKUP"
fi

# --- Build ---
# UEFI/OVMF firmware configuration (preserves Fedora auto-selection verbatim)
BOOT_ARG="uefi,cdrom,hd,bootmenu.enable=no,firmware.feature0.name=secure-boot,firmware.feature0.enabled=yes"
if [[ "$HOST_DISTRO" != "fedora" ]] && ! compgen -G "/usr/share/qemu/firmware/*.json" >/dev/null 2>&1; then
    OVMF_LOADER=""
    OVMF_VARS=""
    for pair in \
        "/usr/share/edk2/ovmf/OVMF_CODE.secboot.fd:/usr/share/edk2/ovmf/OVMF_VARS.secboot.fd" \
        "/usr/share/OVMF/OVMF_CODE_4M.secboot.fd:/usr/share/OVMF/OVMF_VARS_4M.ms.fd" \
        "/usr/share/OVMF/OVMF_CODE_4M.ms.fd:/usr/share/OVMF/OVMF_VARS_4M.ms.fd" \
        "/usr/share/OVMF/OVMF_CODE.secboot.fd:/usr/share/OVMF/OVMF_VARS.ms.fd" \
        "/usr/share/OVMF/OVMF_CODE_4M.fd:/usr/share/OVMF/OVMF_VARS_4M.fd" \
        "/usr/share/OVMF/OVMF_CODE.fd:/usr/share/OVMF/OVMF_VARS.fd" \
        "/usr/share/edk2/x64/OVMF_CODE.secboot.4m.fd:/usr/share/edk2/x64/OVMF_VARS.4m.fd" \
        "/usr/share/edk2/x64/OVMF_CODE.4m.fd:/usr/share/edk2/x64/OVMF_VARS.4m.fd" \
        "/usr/share/edk2-ovmf/x64/OVMF_CODE.secboot.fd:/usr/share/edk2-ovmf/x64/OVMF_VARS.fd" \
        "/usr/share/edk2-ovmf/x64/OVMF_CODE.fd:/usr/share/edk2-ovmf/x64/OVMF_VARS.fd"; do
        l="${pair%%:*}"
        v="${pair##*:}"
        if [[ -f "$l" && -f "$v" ]]; then
            OVMF_LOADER="$l"
            OVMF_VARS="$v"
            break
        fi
    done
    if [[ -n "$OVMF_LOADER" && -n "$OVMF_VARS" ]]; then
        BOOT_ARG="uefi,cdrom,hd,bootmenu.enable=no,loader=${OVMF_LOADER},loader.readonly=yes,loader.type=pflash,nvram.template=${OVMF_VARS}"
    fi
fi

# KVM Windows 11 performance & stability optimizations:
# - Single-socket multi-core vCPU topology (sockets=1,cores=N,threads=1) aligns with Windows scheduler/licensing expectations
# - Hyper-V enlightenments (relaxed, vapic, spinlocks, synic, stimer) + hypervclock reduce guest timer & interrupt overhead
# - offset=localtime keeps the Windows hardware RTC synchronized with the host clock
# - Keep bus=sata for reliable unattended Win11 install; cache=writeback + discard=unmap improve I/O and reclaim sparse disk space
echo "[*] Building $VM_NAME..."
virt-install \
    --name "$VM_NAME" \
    --ram "$VM_RAM_MB" \
    --vcpus "$VM_CORES",sockets=1,cores="$VM_CORES",threads=1 \
    --cpu host-passthrough \
    --features kvm.hidden.state=on,smm.state=on,hyperv.relaxed.state=on,hyperv.vapic.state=on,hyperv.spinlocks.state=on,hyperv.spinlocks.retries=8191,hyperv.synic.state=on,hyperv.stimer.state=on \
    --clock offset=localtime,hypervclock_present=yes \
    --sysinfo bios.vendor="$HOST_BIOS_VENDOR",bios.version="$HOST_BIOS_VERSION",system.manufacturer="$HOST_VENDOR",system.product="$HOST_PRODUCT",baseBoard.manufacturer="$HOST_BOARD_VENDOR",baseBoard.product="$HOST_BOARD_NAME" \
    --os-variant win11 \
    --machine q35 \
    --boot "$BOOT_ARG" \
    --tpm backend.type=emulator,backend.version=2.0,model=tpm-tis \
    --disk path="$DISK_PATH",size="$DISK_SIZE",bus=sata,format=qcow2,cache=writeback,discard=unmap,sparse=yes \
    --cdrom "$SAFE_ISO_DIR/win11.iso" \
    --disk path="$SAFE_ISO_DIR/virtio-win.iso",device=cdrom \
    --disk path="$SAFE_ISO_DIR/wise_debloat.iso",device=cdrom \
    --network network=default,model=e1000e \
    "${DISPLAY_ARGS[@]}" \
    "${GPU_ARGS[@]}" \
    --events on_reboot=restart \
    --noautoconsole

# --- Success: preserve disk backup, clean up temporary XML/NVRAM backups ---
COMMITTED=1
[ -n "$OLD_XML" ] && rm -f "$OLD_XML" 2>/dev/null || true
[ -n "$OLD_NVRAM_BACKUP" ] && rm -f "$OLD_NVRAM_BACKUP" 2>/dev/null || true
rm -f "${STATE_DIR}/${VM_NAME}.normal.xml" 2>/dev/null || true

echo ""
echo "[+] SUCCESS: $VM_NAME built."
if [ -n "$DISK_BACKUP" ] && [ -f "$DISK_BACKUP" ]; then
    echo "[*] Old disk preserved at: $DISK_BACKUP"
    echo "    Delete manually ONLY after confirming Windows install works."
fi
echo "[*] NEXT: attach virt-viewer and complete Windows 11 install."