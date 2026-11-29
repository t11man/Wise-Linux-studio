#!/bin/bash
# Wise Linux - Add IOMMU Kernel Parameters Only (Fedora BLS & GRUB Hardened)
set -euo pipefail
export LC_ALL=C

if [[ $EUID -ne 0 ]]; then
    echo "[!] ERROR: Root privileges required (run with sudo)."
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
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

CPU_VENDOR=$(awk -F: '/vendor_id/ {print $2; exit}' /proc/cpuinfo | tr -d ' ')
if [[ "$CPU_VENDOR" == "GenuineIntel" ]]; then
    IOMMU_FLAG="intel_iommu=on"
elif [[ "$CPU_VENDOR" == "AuthenticAMD" ]]; then
    IOMMU_FLAG="amd_iommu=on"
else
    echo "[!] ERROR: Unknown CPU vendor ($CPU_VENDOR). Cannot determine IOMMU parameter."
    exit 1
fi

if [[ "$DISTRO" == "arch" ]] && [[ -f /boot/loader/loader.conf || -f /efi/loader/loader.conf ]] && [[ ! -f /boot/grub/grub.cfg ]]; then
    echo "[!] ERROR: systemd-boot detected on Arch Linux."
    echo "[!] Automated kernel parameter setup on Arch supports GRUB only."
    echo "[*] To enable IOMMU manually on systemd-boot, add '${IOMMU_FLAG} iommu=pt' to /boot/loader/entries/*.conf"
    exit 1
fi

GRUB_FILE="/etc/default/grub"
if [[ ! -f "$GRUB_FILE" ]]; then
    echo "[!] ERROR: $GRUB_FILE not found."
    exit 1
fi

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
    esac
}

GRUB_CFG=$(detect_grub_cfg)
if [[ -z "$GRUB_CFG" ]]; then
    echo "[!] ERROR: Could not locate active grub.cfg."
    exit 1
fi

# 1. Persistent original backup (never overwritten if it exists)
STATE_DIR="/var/lib/wise-linux"
ORIG_BACKUP="${STATE_DIR}/grub.default.orig"
mkdir -p "$STATE_DIR"
chmod 700 "$STATE_DIR"

if [[ ! -f "$ORIG_BACKUP" ]]; then
    cp -pf "$GRUB_FILE" "$ORIG_BACKUP"
    echo "[*] Saved pristine original GRUB config to $ORIG_BACKUP"
fi

# Temporary snapshot for immediate rollback if this run fails
RUN_BACKUP=$(mktemp "${STATE_DIR}/grub.run.bak.XXXXXX")
cp -pf "$GRUB_FILE" "$RUN_BACKUP"
cp -pf "$GRUB_FILE" "${STATE_DIR}/grub.default.bak.$(date +%s)"

HAD_IOMMU_FLAG=0
HAD_IOMMU_PT=0
grep -Eq "(^|[[:space:]\"'])${IOMMU_FLAG}([[:space:]\"']|$)" "$RUN_BACKUP" && HAD_IOMMU_FLAG=1
grep -Eq "(^|[[:space:]\"'])iommu=pt([[:space:]\"']|$)" "$RUN_BACKUP" && HAD_IOMMU_PT=1

rollback() {
    trap - ERR
    echo "[!] Error detected during IOMMU configuration! Rolling back..."
    if [[ -f "$RUN_BACKUP" ]]; then
        cat "$RUN_BACKUP" > "$GRUB_FILE"
        rm -f "$RUN_BACKUP"
    fi
    case "$DISTRO" in
        fedora)
            if command -v grubby >/dev/null 2>&1; then
                local remove_list="intel_iommu=on amd_iommu=on"
                (( HAD_IOMMU_PT == 0 )) && remove_list="${remove_list} iommu=pt"
                grubby --update-kernel=ALL --remove-args="$remove_list" >/dev/null 2>&1 || true
                (( HAD_IOMMU_FLAG == 1 )) && grubby --update-kernel=ALL --args="$IOMMU_FLAG" >/dev/null 2>&1 || true
            fi
            grub2-mkconfig -o "$GRUB_CFG" >/dev/null 2>&1 || true
            ;;
        debian)
            if command -v update-grub >/dev/null 2>&1; then
                update-grub >/dev/null 2>&1 || true
            else
                grub-mkconfig -o "$GRUB_CFG" >/dev/null 2>&1 || true
            fi
            ;;
        arch)
            grub-mkconfig -o "$GRUB_CFG" >/dev/null 2>&1 || true
            ;;
    esac
    exit 1
}
trap rollback ERR

update_grub_cmdline() {
    local file="$1"
    local new_flags="$2"
    local tmp_file
    tmp_file=$(mktemp "${STATE_DIR}/grub.tmp.XXXXXX")
    local found=0
    local w
    local -a words=() keep=()

    while IFS= read -r line || [[ -n "$line" ]]; do
        if [[ "$line" =~ ^[[:space:]]*GRUB_CMDLINE_LINUX=(.*)$ ]]; then
            found=1
            local raw_val="${BASH_REMATCH[1]}"
            if [[ "$raw_val" =~ ^\"(.*)\"[[:space:]]*$ ]]; then
                raw_val="${BASH_REMATCH[1]}"
            elif [[ "$raw_val" =~ ^\'(.*)\'[[:space:]]*$ ]]; then
                raw_val="${BASH_REMATCH[1]}"
            fi

            words=()
            keep=()
            IFS=$' \t' read -r -a words <<< "$raw_val"
            if (( ${#words[@]} > 0 )); then
                for w in "${words[@]}"; do
                    case "$w" in
                        ""|intel_iommu=*|amd_iommu=*|iommu=pt|iommu=off) ;;
                        *) keep+=("$w") ;;
                    esac
                done
            fi
            if (( ${#keep[@]} > 0 )); then
                printf -v raw_val '%s ' "${keep[@]}"
                raw_val="${raw_val% }"
            else
                raw_val=""
            fi

            if [[ -n "$raw_val" ]]; then
                printf 'GRUB_CMDLINE_LINUX="%s %s"\n' "$new_flags" "$raw_val" >> "$tmp_file"
            else
                printf 'GRUB_CMDLINE_LINUX="%s"\n' "$new_flags" >> "$tmp_file"
            fi
        else
            printf '%s\n' "$line" >> "$tmp_file"
        fi
    done < "$file"

    if (( found == 0 )); then
        printf 'GRUB_CMDLINE_LINUX="%s"\n' "$new_flags" >> "$tmp_file"
    fi

    cat "$tmp_file" > "$file"
    rm -f "$tmp_file"

    # Post-write safety check: verify every preserved original word remains intact as a whole word
    if (( ${#keep[@]} > 0 )); then
        local check_line="" written_raw="" orig_w w_out matched
        local -a written_words=()
        while IFS= read -r check_line || [[ -n "$check_line" ]]; do
            if [[ "$check_line" =~ ^[[:space:]]*GRUB_CMDLINE_LINUX=(.*)$ ]]; then
                written_raw="${BASH_REMATCH[1]}"
                if [[ "$written_raw" =~ ^\"(.*)\"[[:space:]]*$ ]]; then
                    written_raw="${BASH_REMATCH[1]}"
                elif [[ "$written_raw" =~ ^\'(.*)\'[[:space:]]*$ ]]; then
                    written_raw="${BASH_REMATCH[1]}"
                fi
            fi
        done < "$file"

        IFS=$' \t' read -r -a written_words <<< "$written_raw"
        for orig_w in "${keep[@]}"; do
            matched=0
            if (( ${#written_words[@]} > 0 )); then
                for w_out in "${written_words[@]}"; do
                    if [[ "$w_out" == "$orig_w" ]]; then
                        matched=1
                        break
                    fi
                done
            fi
            if (( matched == 0 )); then
                echo "[!] Verification failed: Preserved kernel parameter '$orig_w' is missing or altered in $file."
                return 1
            fi
        done
    fi
}

ARGS="${IOMMU_FLAG} iommu=pt"
update_grub_cmdline "$GRUB_FILE" "$ARGS"

if ! grep -Eq "^[[:space:]]*GRUB_CMDLINE_LINUX=.*${IOMMU_FLAG}" "$GRUB_FILE"; then
    echo "[!] Verification failed: $IOMMU_FLAG was not written to $GRUB_FILE."
    false
fi

VERIFIED=0
case "$DISTRO" in
    fedora)
        echo "[*] Generating updated GRUB configuration at $GRUB_CFG..."
        grub2-mkconfig -o "$GRUB_CFG"

        # Update Fedora BLS entries directly via grubby (guarantees active boot entries get updated)
        if command -v grubby >/dev/null 2>&1; then
            echo "[*] Updating Fedora BLS boot entries via grubby..."
            grubby --update-kernel=ALL --remove-args="intel_iommu=on amd_iommu=on iommu=pt"
            grubby --update-kernel=ALL --args="${ARGS}"
        fi

        # Verify active bootloader configuration contains the flag
        if [[ -d /boot/loader/entries ]] && compgen -G "/boot/loader/entries/*.conf" >/dev/null; then
            if command -v grubby >/dev/null 2>&1 && grubby --info=DEFAULT 2>/dev/null | grep -q "$IOMMU_FLAG"; then
                VERIFIED=1
            elif grep -rq "$IOMMU_FLAG" /boot/loader/entries/*.conf 2>/dev/null; then
                VERIFIED=1
            fi
        elif grep -q "$IOMMU_FLAG" "$GRUB_CFG" 2>/dev/null; then
            VERIFIED=1
        fi
        ;;
    debian)
        echo "[*] Regenerating GRUB configuration via update-grub..."
        if command -v update-grub >/dev/null 2>&1; then
            update-grub
        else
            grub-mkconfig -o "$GRUB_CFG"
        fi
        if grep -q "$IOMMU_FLAG" "$GRUB_CFG" 2>/dev/null; then
            VERIFIED=1
        fi
        ;;
    arch)
        echo "[*] Regenerating GRUB configuration at $GRUB_CFG..."
        grub-mkconfig -o "$GRUB_CFG"
        if grep -q "$IOMMU_FLAG" "$GRUB_CFG" 2>/dev/null; then
            VERIFIED=1
        fi
        ;;
esac

if [[ "$VERIFIED" -ne 1 ]]; then
    echo "[!] Verification failed: Active boot entries do not contain $IOMMU_FLAG."
    false
fi

rm -f "$RUN_BACKUP"
echo "[+] SUCCESS: IOMMU kernel parameter enabled ($IOMMU_FLAG). Please REBOOT your system."