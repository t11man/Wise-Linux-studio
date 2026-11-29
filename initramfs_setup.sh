#!/bin/bash
# Wise Linux - Hardened Initramfs VFIO Builder with Self-Verification & Rollback
set -euo pipefail
export LC_ALL=C

if [[ $EUID -ne 0 ]]; then
    echo "[!] ERROR: Root privileges required (run with sudo)."
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
EXPECTED_BDF="${1:-}"
EXPECTED_IDS="${2:-}"

if [[ ! -f "$SCRIPT_DIR/distro_detect.sh" ]]; then
    echo "[!] ERROR: Missing $SCRIPT_DIR/distro_detect.sh"
    exit 1
fi
# shellcheck source=distro_detect.sh
. "$SCRIPT_DIR/distro_detect.sh"
DISTRO=$(detect_distro)
if [[ "$DISTRO" == "unsupported" ]]; then
    echo "[!] ERROR: Unsupported Linux distribution ($(get_distro_pretty_name))."
    exit 1
fi

if [[ ! -f "$SCRIPT_DIR/gpu_detect.sh" ]]; then
    echo "[!] ERROR: Missing $SCRIPT_DIR/gpu_detect.sh"
    exit 1
fi

echo "[*] Re-verifying GPU topology before writing modprobe/dracut rules..."
SCAN_OUT=$(bash "$SCRIPT_DIR/gpu_detect.sh")

CANDIDATE_LINE=""
while IFS= read -r line; do
    if [[ "$line" == CANDIDATE_BDF=* ]]; then
        CANDIDATE_LINE="$line"
    fi
done <<< "$SCAN_OUT"

if [[ -z "$CANDIDATE_LINE" ]]; then
    echo "[!] SAFETY BLOCK: Internal re-scan found no valid isolatable GPU. Aborting initramfs setup."
    exit 1
fi

DETECTED_BDF=$(echo "$CANDIDATE_LINE" | sed -n 's/.*CANDIDATE_BDF=\([^ ]*\).*/\1/p')
DETECTED_IDS=$(echo "$CANDIDATE_LINE" | sed -n 's/.*CANDIDATE_IDS=\([^ ]*\).*/\1/p')

if [[ -z "$DETECTED_BDF" ]] || [[ -z "$DETECTED_IDS" ]]; then
    echo "[!] ERROR: Could not parse verified GPU IDs. Aborting."
    exit 1
fi

if ! [[ "$DETECTED_IDS" =~ ^[0-9a-fA-F:,]+$ ]]; then
    echo "[!] ERROR: Unexpected characters in the detected PCI IDs. Aborting."
    exit 1
fi

EXPECTED_BDF="${EXPECTED_BDF,,}"
EXPECTED_IDS="${EXPECTED_IDS,,}"
DETECTED_BDF="${DETECTED_BDF,,}"
DETECTED_IDS="${DETECTED_IDS,,}"

if [[ -n "$EXPECTED_BDF" ]] && [[ "$EXPECTED_BDF" != "$DETECTED_BDF" ]]; then
    echo "[!] SAFETY BLOCK: Candidate BDF changed since GUI scan ($EXPECTED_BDF != $DETECTED_BDF)! Aborting."
    exit 1
fi

if [[ -n "$EXPECTED_IDS" ]] && [[ "$EXPECTED_IDS" != "$DETECTED_IDS" ]]; then
    echo "[!] SAFETY BLOCK: Candidate PCI IDs changed since GUI scan ($EXPECTED_IDS != $DETECTED_IDS)! Aborting."
    exit 1
fi

case "$DISTRO" in
    fedora)
        if ! command -v dracut >/dev/null 2>&1; then
            echo "[!] ERROR: dracut was not found."
            exit 1
        fi
        ;;
    debian)
        if ! command -v update-initramfs >/dev/null 2>&1; then
            echo "[!] ERROR: update-initramfs was not found (install initramfs-tools)."
            exit 1
        fi
        ;;
    arch)
        if ! command -v mkinitcpio >/dev/null 2>&1; then
            echo "[!] ERROR: mkinitcpio was not found."
            exit 1
        fi
        if [[ ! -f /etc/mkinitcpio.conf ]]; then
            echo "[!] ERROR: /etc/mkinitcpio.conf not found."
            exit 1
        fi
        ;;
esac

if [[ -d /boot ]]; then
    BOOT_FREE_MB=$(df -Pm /boot 2>/dev/null | awk 'NR==2 {print $4}')
    if [[ "$BOOT_FREE_MB" =~ ^[0-9]+$ ]] && (( BOOT_FREE_MB < 100 )); then
        echo "[!] ERROR: Insufficient free space in /boot (${BOOT_FREE_MB}MB free, need at least 100MB)."
        exit 1
    fi
fi

STATE_DIR="/var/lib/wise-linux"
mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

MODPROBE_CONF="/etc/modprobe.d/wise_linux_vfio.conf"
DRACUT_CONF="/etc/dracut.conf.d/wise_linux_vfio.conf"
DEBIAN_MODULES="/etc/initramfs-tools/modules"
ARCH_MKINITCPIO="/etc/mkinitcpio.conf"
BACKUP_DIR=$(mktemp -d /tmp/wise_initramfs.XXXXXX)
IMG_BACKUP="${STATE_DIR}/initramfs.pre_run.bak"
ORIG_IMG=""
HAD_MODPROBE=0
HAD_DRACUT=0
HAD_DEBIAN_MODULES=0
HAD_ARCH_MKINITCPIO=0
DRACUT_RAN=0
INITRAMFS_RAN=0

resolve_running_initramfs_image() {
    local kver pkgbase=""
    kver="$(uname -r)"
    case "$DISTRO" in
        fedora)
            echo "/boot/initramfs-${kver}.img"
            ;;
        arch)
            if [[ -r "/usr/lib/modules/${kver}/pkgbase" ]]; then
                pkgbase=$(tr -d '[:space:]' < "/usr/lib/modules/${kver}/pkgbase" 2>/dev/null || true)
            fi
            pkgbase="${pkgbase:-linux}"
            echo "/boot/initramfs-${pkgbase}.img"
            ;;
        debian)
            echo "/boot/initrd.img-${kver}"
            ;;
        *)
            echo ""
            ;;
    esac
}

rollback_rebuild_or_restore() {
    local rebuild_rc=0
    echo "[*] Rebuilding the initramfs without the Wise Linux changes..."
    set +e
    case "$DISTRO" in
        fedora) dracut -f ;;
        debian) update-initramfs -u -k all ;;
        arch)   mkinitcpio -P ;;
    esac
    rebuild_rc=$?
    set -e

    if (( rebuild_rc == 0 )); then
        rm -f "$IMG_BACKUP"
        echo "[*] Rollback initramfs rebuild completed."
        return 0
    fi

    if [[ -n "$ORIG_IMG" && -f "$IMG_BACKUP" ]]; then
        if cp -f "$IMG_BACKUP" "$ORIG_IMG"; then
            rm -f "$IMG_BACKUP"
            echo "[!] WARNING: Rollback initramfs rebuild failed (exit $rebuild_rc), but the original running-kernel initramfs image ($ORIG_IMG) was restored from backup."
            echo "[!] Check /boot free space and system logs before rebooting."
            return 0
        fi
    fi

    echo "[!] CRITICAL: Rollback initramfs rebuild failed! Do NOT reboot yet — boot an older kernel or rebuild initramfs manually BEFORE rebooting."
    return 1
}

cleanup() {
    rm -rf "$BACKUP_DIR"
}
trap cleanup EXIT

if [[ -f "$MODPROBE_CONF" ]]; then
    cp -pf "$MODPROBE_CONF" "$BACKUP_DIR/modprobe.conf"
    HAD_MODPROBE=1
fi
if [[ "$DISTRO" == "fedora" ]] && [[ -f "$DRACUT_CONF" ]]; then
    cp -pf "$DRACUT_CONF" "$BACKUP_DIR/dracut.conf"
    HAD_DRACUT=1
fi
if [[ "$DISTRO" == "debian" ]] && [[ -f "$DEBIAN_MODULES" ]]; then
    if [[ ! -f "${STATE_DIR}/initramfs-tools.modules.orig" ]]; then
        cp -pf "$DEBIAN_MODULES" "${STATE_DIR}/initramfs-tools.modules.orig"
    fi
    cp -pf "$DEBIAN_MODULES" "${STATE_DIR}/initramfs-tools.modules.bak.$(date +%s)"
    cp -pf "$DEBIAN_MODULES" "$BACKUP_DIR/debian_modules"
    HAD_DEBIAN_MODULES=1
fi
if [[ "$DISTRO" == "arch" ]] && [[ -f "$ARCH_MKINITCPIO" ]]; then
    if [[ ! -f "${STATE_DIR}/mkinitcpio.conf.orig" ]]; then
        cp -pf "$ARCH_MKINITCPIO" "${STATE_DIR}/mkinitcpio.conf.orig"
    fi
    cp -pf "$ARCH_MKINITCPIO" "${STATE_DIR}/mkinitcpio.conf.bak.$(date +%s)"
    cp -pf "$ARCH_MKINITCPIO" "$BACKUP_DIR/mkinitcpio.conf"
    HAD_ARCH_MKINITCPIO=1
fi

rollback() {
    trap - ERR
    echo "[!] Error during initramfs setup! Rolling back configuration changes..."
    if [[ "$HAD_MODPROBE" -eq 1 ]]; then
        cp -pf "$BACKUP_DIR/modprobe.conf" "$MODPROBE_CONF"
    else
        rm -f "$MODPROBE_CONF"
    fi
    case "$DISTRO" in
        fedora)
            if [[ "$HAD_DRACUT" -eq 1 ]]; then
                cp -pf "$BACKUP_DIR/dracut.conf" "$DRACUT_CONF"
            else
                rm -f "$DRACUT_CONF"
            fi
            if [[ "$DRACUT_RAN" -eq 1 ]]; then
                rollback_rebuild_or_restore || true
            else
                rm -f "$IMG_BACKUP"
            fi
            ;;
        debian)
            if [[ "$HAD_DEBIAN_MODULES" -eq 1 ]]; then
                cp -pf "$BACKUP_DIR/debian_modules" "$DEBIAN_MODULES"
            fi
            if [[ "$INITRAMFS_RAN" -eq 1 ]]; then
                rollback_rebuild_or_restore || true
            else
                rm -f "$IMG_BACKUP"
            fi
            ;;
        arch)
            if [[ "$HAD_ARCH_MKINITCPIO" -eq 1 ]]; then
                cp -pf "$BACKUP_DIR/mkinitcpio.conf" "$ARCH_MKINITCPIO"
            fi
            if [[ "$INITRAMFS_RAN" -eq 1 ]]; then
                rollback_rebuild_or_restore || true
            else
                rm -f "$IMG_BACKUP"
            fi
            ;;
    esac
    exit 1
}
trap rollback ERR

mkdir -p "$(dirname "$MODPROBE_CONF")"

# 1. Force vfio-pci to load before GPU and HDMI audio drivers and claim the detected IDs
cat > "$MODPROBE_CONF" << EOF
softdep nvidia pre: vfio-pci
softdep nouveau pre: vfio-pci
softdep amdgpu pre: vfio-pci
softdep i915 pre: vfio-pci
softdep xe pre: vfio-pci
softdep snd_hda_intel pre: vfio-pci
options vfio-pci ids=${DETECTED_IDS}
EOF
chmod 644 "$MODPROBE_CONF"

if ! grep -Fqx "options vfio-pci ids=${DETECTED_IDS}" "$MODPROBE_CONF"; then
    echo "[!] Verification failed: $MODPROBE_CONF content mismatch."
    false
fi

# Snapshot the running kernel's current initramfs image before rebuilding (skip safely if absent, e.g. UKI)
ORIG_IMG="$(resolve_running_initramfs_image)"
rm -f "$IMG_BACKUP"
if [[ -n "$ORIG_IMG" && -f "$ORIG_IMG" ]]; then
    echo "[*] Saving pre-rebuild snapshot of $ORIG_IMG..."
    cp -a "$ORIG_IMG" "$IMG_BACKUP"
fi

# 2. Force early loading of VFIO drivers inside the initramfs and rebuild
case "$DISTRO" in
    fedora)
        mkdir -p "$(dirname "$DRACUT_CONF")"
        echo 'force_drivers+=" vfio vfio_iommu_type1 vfio_pci "' > "$DRACUT_CONF"
        chmod 644 "$DRACUT_CONF"

        if ! grep -Fqx 'force_drivers+=" vfio vfio_iommu_type1 vfio_pci "' "$DRACUT_CONF"; then
            echo "[!] Verification failed: $DRACUT_CONF content mismatch."
            false
        fi

        echo "[*] Rebuilding initramfs via dracut (this may take a moment)..."
        DRACUT_RAN=1
        dracut -f

        # 3. Verify the new initramfs really contains the VFIO modules
        MODULE_PATH=$(modinfo -F filename vfio-pci 2>/dev/null || true)
        if [[ "$MODULE_PATH" == "(builtin)" ]]; then
            echo "[*] vfio-pci is built into this kernel; no module check needed."
        elif [[ -z "$ORIG_IMG" || ! -f "$ORIG_IMG" ]]; then
            echo "[!] WARNING: initramfs image not found (${ORIG_IMG:-unknown}); VFIO modules not verified."
        else
            INITRD_LIST=$(lsinitrd 2>/dev/null || true)
            if [[ -z "$INITRD_LIST" ]]; then
                echo "[!] WARNING: Could not read the initramfs contents, so the VFIO modules could not be verified."
            elif ! grep -qE 'vfio[-_]pci\.ko' <<< "$INITRD_LIST"; then
                echo "[!] Verification failed: the new initramfs does not contain the vfio-pci module."
                false
            else
                echo "[+] Verified: the initramfs contains the VFIO modules."
            fi
        fi

        echo "[+] SUCCESS: initramfs rebuilt for $DETECTED_BDF ($DETECTED_IDS)."
        echo "[!] Reboot is required. Only the CURRENT kernel's initramfs was rebuilt: if the PC does not boot properly, pick an older kernel in the GRUB menu."
        ;;
    debian)
        mkdir -p "$(dirname "$DEBIAN_MODULES")"
        touch "$DEBIAN_MODULES"
        # Strip any prior Wise Linux managed block while preserving all existing user entries
        tmp_deb=$(mktemp "${STATE_DIR}/debian.modules.XXXXXX")
        awk '
            /^# >>> WISE-LINUX-VFIO-START/ { skip=1; next }
            /^# <<< WISE-LINUX-VFIO-END/   { skip=0; next }
            !skip { print }
        ' "$DEBIAN_MODULES" > "$tmp_deb"

        missing_mods=()
        for mod in vfio vfio_iommu_type1 vfio_pci; do
            if ! grep -Eq "^[[:space:]]*${mod}([[:space:]]|$)" "$tmp_deb"; then
                missing_mods+=("$mod")
            fi
        done
        if (( ${#missing_mods[@]} > 0 )); then
            {
                echo "# >>> WISE-LINUX-VFIO-START"
                for mod in "${missing_mods[@]}"; do
                    echo "$mod"
                done
                echo "# <<< WISE-LINUX-VFIO-END"
            } >> "$tmp_deb"
        fi
        cat "$tmp_deb" > "$DEBIAN_MODULES"
        rm -f "$tmp_deb"

        echo "[*] Rebuilding initramfs via update-initramfs (this may take a moment)..."
        INITRAMFS_RAN=1
        update-initramfs -u -k all

        MODULE_PATH=$(modinfo -F filename vfio-pci 2>/dev/null || true)
        if [[ "$MODULE_PATH" == "(builtin)" ]]; then
            echo "[*] vfio-pci is built into this kernel; no module check needed."
        elif [[ ! -f "$ORIG_IMG" ]]; then
            echo "[!] WARNING: initramfs image not found ($ORIG_IMG); VFIO modules not verified."
        elif ! command -v lsinitramfs >/dev/null 2>&1; then
            echo "[!] WARNING: lsinitramfs not found; VFIO modules in $ORIG_IMG not verified."
        else
            INITRD_LIST=$(lsinitramfs "$ORIG_IMG" 2>/dev/null || true)
            if [[ -z "$INITRD_LIST" ]]; then
                echo "[!] WARNING: Could not read $ORIG_IMG contents; VFIO modules not verified."
            elif ! grep -qE 'vfio[-_]pci\.ko' <<< "$INITRD_LIST"; then
                echo "[!] Verification failed: vfio-pci missing from $ORIG_IMG."
                false
            else
                echo "[+] Verified: $ORIG_IMG contains the VFIO modules."
            fi
        fi

        echo "[+] SUCCESS: initramfs rebuilt for $DETECTED_BDF ($DETECTED_IDS)."
        echo "[!] Reboot is required for VFIO to claim the secondary GPU at early boot."
        ;;
    arch)
        # Safely inject vfio_pci vfio vfio_iommu_type1 into MODULES=(...) preserving existing user modules
        ADDED_MODS_FILE="${STATE_DIR}/arch_added_modules"
        python3 - "$ARCH_MKINITCPIO" "$ADDED_MODS_FILE" << 'PYEOF'
import re
import sys

conf_path, added_path = sys.argv[1], sys.argv[2]
vfio_mods = ["vfio_pci", "vfio", "vfio_iommu_type1"]

with open(conf_path, "r") as f:
    text = f.read()

pattern = re.compile(r"^([ \t]*MODULES=)(\([^)]*\)|\"[^\"]*\"|'[^']*')(.*)$", re.MULTILINE)
matches = list(pattern.finditer(text))

added = []
if matches:
    m = matches[-1]
    prefix, val, suffix = m.group(1), m.group(2), m.group(3)
    quote_mode = val[0]
    inner = val[1:-1]
    existing = inner.split()
    to_prepend = [mod for mod in vfio_mods if mod not in existing]
    added = list(to_prepend)
    new_mods = to_prepend + existing
    if quote_mode == "(":
        new_val = "(" + " ".join(new_mods) + ")"
    else:
        new_val = f'{quote_mode}{" ".join(new_mods)}{quote_mode}'
    new_text = text[:m.start()] + prefix + new_val + suffix + text[m.end():]
else:
    added = list(vfio_mods)
    sep = "" if (not text or text.endswith("\n")) else "\n"
    new_text = text + sep + f'MODULES=({" ".join(vfio_mods)})\n'

with open(conf_path, "w") as f:
    f.write(new_text)

prev_added = set()
try:
    with open(added_path, "r") as f:
        prev_added = set(f.read().split())
except FileNotFoundError:
    pass
all_added = sorted(prev_added | set(added))
with open(added_path, "w") as f:
    if all_added:
        f.write(" ".join(all_added) + "\n")
PYEOF

        echo "[*] Rebuilding initramfs via mkinitcpio -P (this may take a moment)..."
        INITRAMFS_RAN=1
        mkinitcpio -P

        MODULE_PATH=$(modinfo -F filename vfio-pci 2>/dev/null || true)
        if [[ "$MODULE_PATH" == "(builtin)" ]]; then
            echo "[*] vfio-pci is built into this kernel; no module check needed."
        else
            ARCH_IMG="$ORIG_IMG"
            if [[ ! -f "$ARCH_IMG" ]]; then
                echo "[!] WARNING: initramfs image not found ($ARCH_IMG); VFIO modules not verified (UKI or custom boot layout)."
            elif ! command -v lsinitcpio >/dev/null 2>&1; then
                echo "[!] WARNING: lsinitcpio not found; VFIO modules in $ARCH_IMG not verified."
            else
                INITRD_LIST=$(lsinitcpio "$ARCH_IMG" 2>/dev/null || true)
                if [[ -z "$INITRD_LIST" ]]; then
                    echo "[!] WARNING: Could not read $ARCH_IMG contents; VFIO modules not verified."
                elif ! grep -qE 'vfio[-_]pci\.ko' <<< "$INITRD_LIST"; then
                    echo "[!] Verification failed: vfio-pci missing from $ARCH_IMG."
                    false
                else
                    echo "[+] Verified: $ARCH_IMG contains the VFIO modules."
                fi
            fi
        fi

        echo "[+] SUCCESS: mkinitcpio initramfs rebuilt for $DETECTED_BDF ($DETECTED_IDS)."
        echo "[!] Reboot is required for VFIO to claim the secondary GPU at early boot."
        ;;
esac

rm -f "$IMG_BACKUP"