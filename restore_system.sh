#!/bin/bash
# Wise Linux - Ultimate System Rescue & Restore Shield
set -euo pipefail
export LC_ALL=C

if [[ $EUID -ne 0 ]]; then
    echo "[!] ERROR: Root privileges required (run with sudo)."
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
if [[ -f "$SCRIPT_DIR/distro_detect.sh" ]]; then
    # shellcheck source=distro_detect.sh
    . "$SCRIPT_DIR/distro_detect.sh"
    DISTRO=$(detect_distro)
else
    DISTRO="fedora"
fi

VM_NAME="WiseGhost_Win11"
STATE_DIR="/var/lib/wise-linux"
ORIG_BACKUP="${STATE_DIR}/grub.default.orig"
BEFORE_RESTORE="${STATE_DIR}/grub.default.before-restore"
GRUB_FILE="/etc/default/grub"
HOOK_FILE="/etc/libvirt/hooks/qemu"

REAL_USER="${PKEXEC_UID:+$(id -nu "$PKEXEC_UID" 2>/dev/null || true)}"
REAL_USER="${REAL_USER:-${SUDO_USER:-${USER:-root}}}"
USER_HOME=$(getent passwd "$REAL_USER" | cut -d: -f6 || true)

# --- Helpers -----------------------------------------------------------------
# Arguments Wise Linux may add to the kernel command line (plain text and regex forms)
PLAIN_TOKENS=('intel_iommu=on' 'amd_iommu=on' 'iommu=pt' 'rd.driver.pre=vfio-pci')
REGEX_TOKENS=('intel_iommu=on' 'amd_iommu=on' 'iommu=pt' 'rd\.driver\.pre=vfio-pci')
IDS_REGEX='vfio-pci\.ids=[0-9a-fA-F:,]+'

# True if the ORIGINAL (pre-Wise) GRUB_CMDLINE_LINUX already contained this argument.
# Such arguments belong to the user and are never removed.
orig_has() {
    [[ -f "$ORIG_BACKUP" ]] || return 1
    grep -E '^[[:space:]]*GRUB_CMDLINE_LINUX=' "$ORIG_BACKUP" 2>/dev/null \
        | grep -qE "(^|[[:space:]\"'])$1([[:space:]\"']|$)"
}

# Remove only the arguments that Wise Linux added from GRUB_CMDLINE_LINUX
clean_flags() {
    local file="$1" tmp_file line prefix raw_val quote_char i pattern
    tmp_file=$(mktemp "${STATE_DIR}/grub.clean.XXXXXX")

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ ^([[:space:]]*GRUB_CMDLINE_LINUX=)(.*)$ ]]; then
            prefix="${BASH_REMATCH[1]}"
            raw_val="${BASH_REMATCH[2]}"
            quote_char='"'
            if [[ "$raw_val" =~ ^\"(.*)\"[[:space:]]*$ ]]; then
                raw_val="${BASH_REMATCH[1]}"
                quote_char='"'
            elif [[ "$raw_val" =~ ^\'(.*)\'[[:space:]]*$ ]]; then
                raw_val="${BASH_REMATCH[1]}"
                quote_char="'"
            fi

            for i in "${!REGEX_TOKENS[@]}"; do
                if ! orig_has "${REGEX_TOKENS[$i]}"; then
                    pattern="${REGEX_TOKENS[$i]}"
                    raw_val=$(printf '%s\n' "$raw_val" | sed -E "
                        :a
                        s/(^|[[:space:]])${pattern}([[:space:]]|$)/\1/g
                        ta
                    ")
                fi
            done

            if ! orig_has "$IDS_REGEX"; then
                raw_val=$(printf '%s\n' "$raw_val" | sed -E "
                    :a
                    s/(^|[[:space:]])${IDS_REGEX}([[:space:]]|$)/\1/g
                    ta
                ")
            fi

            raw_val=$(printf '%s\n' "$raw_val" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//')
            printf '%s%s%s%s\n' "$prefix" "$quote_char" "$raw_val" "$quote_char" >> "$tmp_file"
        else
            printf '%s\n' "$line" >> "$tmp_file"
        fi
    done < "$file"

    cat "$tmp_file" > "$file"
    rm -f "$tmp_file"
}
# --- end helpers ---------------------------------------------------------------

echo "[*] Wise Shield: Initiating full system safety check & restoration..."

# 1. Stop the VM cleanly (a forced power-off is only the last resort)
vm_state() {
    virsh --connect qemu:///system domstate "$VM_NAME" 2>/dev/null | head -n 1 || true
}

state=$(vm_state)
if [[ "$state" == "paused" ]]; then
    virsh --connect qemu:///system resume "$VM_NAME" >/dev/null 2>&1 || true
    state=$(vm_state)
fi
if [[ "$state" == "running" || "$state" == "in shutdown" ]]; then
    echo "[*] Asking Windows to shut down cleanly (waiting up to 60 seconds)..."
    virsh --connect qemu:///system shutdown "$VM_NAME" >/dev/null 2>&1 || true
    for _ in $(seq 1 30); do
        state=$(vm_state)
        if [[ "$state" == "shut off" ]]; then
            break
        fi
        sleep 2
    done
    if [[ "$state" != "shut off" ]]; then
        echo "[!] Windows did not shut down in time. Forcing power off."
        virsh --connect qemu:///system destroy "$VM_NAME" >/dev/null 2>&1 || true
    fi
fi

# 2. Remove only the ACL entry that could have been granted to the qemu user
if [[ -n "$USER_HOME" && -d "$USER_HOME" && "$REAL_USER" != "root" ]]; then
    setfacl -x u:qemu "$USER_HOME" 2>/dev/null || true
    setfacl -x u:libvirt-qemu "$USER_HOME" 2>/dev/null || true
fi

# 3. Remove GPU isolation configs, hooks, and single-GPU state files
echo "[*] Removing any GPU isolation configs and hooks..."
rm -f /tmp/wise_vfio.conf
rm -f /etc/modprobe.d/wise_linux_vfio.conf
rm -f /etc/dracut.conf.d/wise_linux_vfio.conf

# Clean Debian/Ubuntu initramfs-tools managed block if present
DEBIAN_MODULES="/etc/initramfs-tools/modules"
if [[ -f "$DEBIAN_MODULES" ]] && grep -q '^# >>> WISE-LINUX-VFIO-START' "$DEBIAN_MODULES" 2>/dev/null; then
    mkdir -p "$STATE_DIR"
    chmod 700 "$STATE_DIR"
    cp -pf "$DEBIAN_MODULES" "${STATE_DIR}/initramfs-tools.modules.before-restore.$(date +%s)"
    tmp_deb=$(mktemp "${STATE_DIR}/debian.clean.XXXXXX")
    awk '
        /^# >>> WISE-LINUX-VFIO-START/ { skip=1; next }
        /^# <<< WISE-LINUX-VFIO-END/   { skip=0; next }
        !skip { print }
    ' "$DEBIAN_MODULES" > "$tmp_deb"
    cat "$tmp_deb" > "$DEBIAN_MODULES"
    rm -f "$tmp_deb"
    echo "[*] Removed Wise Linux VFIO entries from $DEBIAN_MODULES."
fi

# Clean Arch mkinitcpio.conf modules added by Wise Linux (preserving pre-existing user modules)
ARCH_MKINITCPIO="/etc/mkinitcpio.conf"
ADDED_MODS_FILE="${STATE_DIR}/arch_added_modules"
if [[ "$DISTRO" == "arch" ]] && [[ -f "$ARCH_MKINITCPIO" ]] && [[ -f "$ADDED_MODS_FILE" ]]; then
    mkdir -p "$STATE_DIR"
    chmod 700 "$STATE_DIR"
    cp -pf "$ARCH_MKINITCPIO" "${STATE_DIR}/mkinitcpio.conf.before-restore.$(date +%s)"
    python3 - "$ARCH_MKINITCPIO" "$ADDED_MODS_FILE" << 'PYEOF'
import re
import sys

conf_path, added_path = sys.argv[1], sys.argv[2]
with open(added_path, "r") as f:
    to_remove = set(f.read().split())

if to_remove:
    with open(conf_path, "r") as f:
        text = f.read()
    pattern = re.compile(r"^([ \t]*MODULES=)(\([^)]*\)|\"[^\"]*\"|'[^']*')(.*)$", re.MULTILINE)
    matches = list(pattern.finditer(text))
    if matches:
        m = matches[-1]
        prefix, val, suffix = m.group(1), m.group(2), m.group(3)
        quote_mode = val[0]
        kept = [mod for mod in val[1:-1].split() if mod not in to_remove]
        if quote_mode == "(":
            new_val = "(" + " ".join(kept) + ")"
        else:
            new_val = f'{quote_mode}{" ".join(kept)}{quote_mode}'
        new_text = text[:m.start()] + prefix + new_val + suffix + text[m.end():]
        with open(conf_path, "w") as f:
            f.write(new_text)
PYEOF
    rm -f "$ADDED_MODS_FILE"
    echo "[*] Removed Wise Linux VFIO modules from $ARCH_MKINITCPIO."
fi

if [[ -f "$HOOK_FILE" ]]; then
    if grep -qE 'WISE-LINUX-SINGLE-GPU-HOOK|Wise Linux' "$HOOK_FILE"; then
        rm -f "$HOOK_FILE"
        echo "[*] Removed the Wise Linux libvirt hook."
    else
        echo "[*] Found a libvirt hook that does not belong to Wise Linux. Leaving it untouched."
    fi
fi
rm -f "${STATE_DIR}/single_gpu.conf" "${STATE_DIR}/single_gpu.state" "${STATE_DIR}/single_gpu.armed"

detect_grub_cfg() {
    case "$DISTRO" in
        fedora)
            if [[ -f /boot/grub2/grub.cfg ]]; then
                echo "/boot/grub2/grub.cfg"
            elif [[ -f /boot/efi/EFI/fedora/grub.cfg ]]; then
                if grep -q 'configfile' /boot/efi/EFI/fedora/grub.cfg 2>/dev/null && [[ -d /boot/grub2 ]]; then
                    echo "/boot/grub2/grub.cfg"
                else
                    echo "/boot/efi/EFI/fedora/grub.cfg"
                fi
            else
                echo ""
            fi
            ;;
        debian|arch)
            if [[ -f /boot/grub/grub.cfg ]]; then
                echo "/boot/grub/grub.cfg"
            elif [[ -f /boot/grub2/grub.cfg ]]; then
                echo "/boot/grub2/grub.cfg"
            else
                echo ""
            fi
            ;;
        *)
            echo ""
            ;;
    esac
}

GRUB_CFG=$(detect_grub_cfg)
GRUB_CHANGED=0

# 4. Clean /etc/default/grub (keeps every other setting, including later changes by the user)
if [[ -f "$GRUB_FILE" ]]; then
    if grep -E '^[[:space:]]*GRUB_CMDLINE_LINUX=' "$GRUB_FILE" | grep -qE 'vfio-pci|iommu'; then
        mkdir -p "$STATE_DIR"
        chmod 700 "$STATE_DIR"
        cp -pf "$GRUB_FILE" "$BEFORE_RESTORE"
        cp -pf "$GRUB_FILE" "${STATE_DIR}/grub.default.before-restore.$(date +%s)"
        echo "[*] Removing Wise Linux arguments from $GRUB_FILE (a copy was saved to $BEFORE_RESTORE)..."
        clean_flags "$GRUB_FILE"
        GRUB_CHANGED=1
    fi
elif [[ -f "$ORIG_BACKUP" ]]; then
    echo "[*] $GRUB_FILE is missing. Restoring it from the original backup ($ORIG_BACKUP)..."
    cp -pf "$ORIG_BACKUP" "$GRUB_FILE"
    GRUB_CHANGED=1
fi

case "$DISTRO" in
    fedora)
        # 5. Regenerate GRUB configuration first (before final BLS cleanup via grubby)
        if [[ "$GRUB_CHANGED" -eq 1 ]] && [[ -n "$GRUB_CFG" ]]; then
            echo "[*] Regenerating clean GRUB configuration at $GRUB_CFG..."
            grub2-mkconfig -o "$GRUB_CFG"
        fi

        # 6. Clean Fedora BLS kernel args via grubby (never touches arguments that existed before Wise Linux)
        if command -v grubby >/dev/null 2>&1; then
            echo "[*] Cleaning VFIO and IOMMU parameters from Fedora BLS entries..."
            remove_list=()
            for i in "${!PLAIN_TOKENS[@]}"; do
                if ! orig_has "${REGEX_TOKENS[$i]}"; then
                    remove_list+=("${PLAIN_TOKENS[$i]}")
                fi
            done
            if (( ${#remove_list[@]} > 0 )); then
                grubby --update-kernel=ALL --remove-args="${remove_list[*]}" || true
            fi
            if ! orig_has "$IDS_REGEX"; then
                while IFS= read -r vfio_arg; do
                    [[ -n "$vfio_arg" ]] || continue
                    grubby --update-kernel=ALL --remove-args="$vfio_arg" || true
                done < <(grubby --info=ALL 2>/dev/null | tr ' "' '\n' | grep -E '^vfio-pci\.ids=' | sort -u || true)
            fi
        fi

        # 7. Always rebuild clean initramfs before final verification checks
        if command -v dracut >/dev/null 2>&1; then
            echo "[*] Rebuilding clean initramfs..."
            dracut -f
        else
            echo "[!] WARNING: dracut not found; skipped initramfs rebuild."
        fi

        # 8. Verify vfio-pci.ids is absent from active boot configs
        if ! orig_has "$IDS_REGEX"; then
            LEFTOVER=0
            if command -v grubby >/dev/null 2>&1 && grubby --info=ALL 2>/dev/null | grep -qE "(^|[[:space:]\"])vfio-pci\.ids="; then
                echo "[!] WARNING: vfio-pci.ids still detected in Fedora BLS entries!"
                LEFTOVER=1
            fi
            if [[ "$GRUB_CHANGED" -eq 1 ]] && [[ -n "$GRUB_CFG" ]] && grep -qE "(^|[[:space:]\"])vfio-pci\.ids=" "$GRUB_CFG" 2>/dev/null; then
                echo "[!] WARNING: vfio-pci.ids still detected in $GRUB_CFG after regeneration!"
                LEFTOVER=1
            fi
            if [[ "$LEFTOVER" -eq 1 ]]; then
                exit 1
            fi
        fi
        ;;
    debian)
        if [[ "$GRUB_CHANGED" -eq 1 ]] && [[ -n "$GRUB_CFG" ]]; then
            echo "[*] Regenerating clean GRUB configuration via update-grub..."
            if command -v update-grub >/dev/null 2>&1; then
                update-grub
            else
                grub-mkconfig -o "$GRUB_CFG"
            fi
        fi
        if command -v update-initramfs >/dev/null 2>&1; then
            echo "[*] Rebuilding clean initramfs via update-initramfs..."
            update-initramfs -u -k all
        else
            echo "[!] WARNING: update-initramfs not found; skipped initramfs rebuild."
        fi
        if ! orig_has "$IDS_REGEX" && [[ "$GRUB_CHANGED" -eq 1 ]] && [[ -n "$GRUB_CFG" ]]; then
            if grep -qE "(^|[[:space:]\"])vfio-pci\.ids=" "$GRUB_CFG" 2>/dev/null; then
                echo "[!] WARNING: vfio-pci.ids still detected in $GRUB_CFG after regeneration!"
                exit 1
            fi
        fi
        ;;
    arch)
        if [[ "$GRUB_CHANGED" -eq 1 ]] && [[ -n "$GRUB_CFG" ]]; then
            echo "[*] Regenerating clean GRUB configuration at $GRUB_CFG..."
            grub-mkconfig -o "$GRUB_CFG"
        fi
        if command -v mkinitcpio >/dev/null 2>&1; then
            echo "[*] Rebuilding clean initramfs via mkinitcpio -P..."
            mkinitcpio -P
        else
            echo "[!] WARNING: mkinitcpio not found; skipped initramfs rebuild."
        fi
        if ! orig_has "$IDS_REGEX" && [[ "$GRUB_CHANGED" -eq 1 ]] && [[ -n "$GRUB_CFG" ]]; then
            if grep -qE "(^|[[:space:]\"])vfio-pci\.ids=" "$GRUB_CFG" 2>/dev/null; then
                echo "[!] WARNING: vfio-pci.ids still detected in $GRUB_CFG after regeneration!"
                exit 1
            fi
        fi
        ;;
    *)
        echo "[!] WARNING: Unsupported distro ($DISTRO); skipped distro-specific GRUB/initramfs rebuild."
        ;;
esac

echo "[+] Restore finished. Wise Linux configuration was removed."
echo "[!] REBOOT NOW to release the GPU (it stays reserved for the VM until you restart) and finish the restore."