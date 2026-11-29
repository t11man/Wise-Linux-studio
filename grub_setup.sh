#!/bin/bash
# Wise Linux - Hardened GRUB & Fedora BLS VFIO Configurator with Self-Verification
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

echo "[*] Re-verifying GPU topology before touching GRUB/BLS..."
SCAN_OUT=$(bash "$SCRIPT_DIR/gpu_detect.sh")

CANDIDATE_LINE=""
while IFS= read -r line; do
    if [[ "$line" == CANDIDATE_BDF=* ]]; then
        CANDIDATE_LINE="$line"
    fi
done <<< "$SCAN_OUT"

if [[ -z "$CANDIDATE_LINE" ]]; then
    echo "[!] SAFETY BLOCK: Internal re-scan found no valid isolatable GPU. Aborting GRUB setup."
    exit 1
fi

DETECTED_BDF=$(echo "$CANDIDATE_LINE" | sed -n 's/.*CANDIDATE_BDF=\([^ ]*\).*/\1/p')
DETECTED_IDS=$(echo "$CANDIDATE_LINE" | sed -n 's/.*CANDIDATE_IDS=\([^ ]*\).*/\1/p')

if [[ -z "$DETECTED_BDF" ]] || [[ -z "$DETECTED_IDS" ]]; then
    echo "[!] ERROR: Could not parse verified GPU IDs. Aborting."
    exit 1
fi

if ! [[ "$DETECTED_IDS" =~ ^[0-9a-fA-F:,]+$ ]]; then
    echo "[!] ERROR: Unexpected characters in detected PCI IDs ($DETECTED_IDS). Aborting."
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
    echo "[*] To enable VFIO manually on systemd-boot, add to /boot/loader/entries/*.conf:"
    echo "    ${IOMMU_FLAG} iommu=pt rd.driver.pre=vfio-pci vfio-pci.ids=${DETECTED_IDS}"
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

RUN_BACKUP=$(mktemp "${STATE_DIR}/grub.vfio.run.bak.XXXXXX")
cp -pf "$GRUB_FILE" "$RUN_BACKUP"
cp -pf "$GRUB_FILE" "${STATE_DIR}/grub.default.bak.$(date +%s)"

HAD_IOMMU_FLAG=0
HAD_IOMMU_PT=0
HAD_RD_PRE=0
OLD_DEFAULT_VFIO=""
GRUBBY_TOUCHED=0
MKCONFIG_TOUCHED=0

grep -Eq "(^|[[:space:]\"'])${IOMMU_FLAG}([[:space:]\"']|$)" "$RUN_BACKUP" && HAD_IOMMU_FLAG=1
grep -Eq "(^|[[:space:]\"'])iommu=pt([[:space:]\"']|$)" "$RUN_BACKUP" && HAD_IOMMU_PT=1
grep -Eq "(^|[[:space:]\"'])rd\.driver\.pre=vfio-pci([[:space:]\"']|$)" "$RUN_BACKUP" && HAD_RD_PRE=1
if command -v grubby >/dev/null 2>&1; then
    OLD_DEFAULT_VFIO=$(grubby --info=DEFAULT 2>/dev/null | tr ' "' '\n' | awk '/^vfio-pci\.ids=/ && !seen[$0]++ {printf "%s%s", (n++ ? " " : ""), $0}')
fi

rollback() {
    trap - ERR
    echo "[!] Error detected during GRUB configuration! Rolling back..."
    if [[ -f "$RUN_BACKUP" ]]; then
        cat "$RUN_BACKUP" > "$GRUB_FILE"
        rm -f "$RUN_BACKUP"
    fi
    if (( MKCONFIG_TOUCHED == 1 )); then
        case "$DISTRO" in
            fedora)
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
    fi
    if (( GRUBBY_TOUCHED == 1 )) && command -v grubby >/dev/null 2>&1; then
        local remove_list="vfio-pci.ids=${DETECTED_IDS}"
        (( HAD_RD_PRE == 0 )) && remove_list="${remove_list} rd.driver.pre=vfio-pci"
        (( HAD_IOMMU_FLAG == 0 )) && remove_list="${remove_list} ${IOMMU_FLAG}"
        (( HAD_IOMMU_PT == 0 )) && remove_list="${remove_list} iommu=pt"
        grubby --update-kernel=ALL --remove-args="$remove_list" >/dev/null 2>&1 || true
        if [[ -n "$OLD_DEFAULT_VFIO" ]]; then
            grubby --update-kernel=ALL --args="$OLD_DEFAULT_VFIO" >/dev/null 2>&1 || true
        fi
    fi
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
                        ""|intel_iommu=*|amd_iommu=*|iommu=pt|iommu=off|rd.driver.pre=vfio-pci|vfio-pci.ids=*) ;;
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

    # Post-write safety check: verify every preserved original non-VFIO word remains intact as a whole word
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

VFIO_ARGS="${IOMMU_FLAG} iommu=pt rd.driver.pre=vfio-pci vfio-pci.ids=${DETECTED_IDS}"
update_grub_cmdline "$GRUB_FILE" "$VFIO_ARGS"

if ! grep -Eq "^[[:space:]]*GRUB_CMDLINE_LINUX=.*vfio-pci\.ids=${DETECTED_IDS}([[:space:]\"]|$)" "$GRUB_FILE"; then
    echo "[!] Verification failed: vfio-pci.ids was not written to $GRUB_FILE."
    false
fi

VERIFIED_OUTPUT=0
case "$DISTRO" in
    fedora)
        echo "[*] Generating updated GRUB configuration at $GRUB_CFG..."
        MKCONFIG_TOUCHED=1
        grub2-mkconfig -o "$GRUB_CFG"

        # Update Fedora BLS entries directly via grubby (after grub2-mkconfig so BLS remains authoritative)
        if command -v grubby >/dev/null 2>&1; then
            echo "[*] Updating Fedora BLS boot entries via grubby..."
            GRUBBY_TOUCHED=1
            OLD_VFIO_ARGS=$(grubby --info=ALL 2>/dev/null | tr ' "' '\n' | awk '/^vfio-pci\.ids=/ && !seen[$0]++ {printf "%s%s", (n++ ? " " : ""), $0}')
            if [[ -n "$OLD_VFIO_ARGS" ]]; then
                grubby --update-kernel=ALL --remove-args="$OLD_VFIO_ARGS"
            fi
            grubby --update-kernel=ALL --remove-args="intel_iommu=on intel_iommu=off amd_iommu=on amd_iommu=off iommu=pt iommu=off rd.driver.pre=vfio-pci"
            grubby --update-kernel=ALL --args="${VFIO_ARGS}"
        fi

        # Verify active bootloader configuration contains vfio-pci.ids and IOMMU flag
        if [[ -d /boot/loader/entries ]] && compgen -G "/boot/loader/entries/*.conf" >/dev/null; then
            if command -v grubby >/dev/null 2>&1; then
                DEFAULT_INFO=$(grubby --info=DEFAULT 2>/dev/null || true)
                if grep -Eq "(^|[[:space:]\"])vfio-pci\.ids=${DETECTED_IDS}([[:space:]\"]|$)" <<< "$DEFAULT_INFO" && \
                   grep -Eq "(^|[[:space:]\"])${IOMMU_FLAG}([[:space:]\"]|$)" <<< "$DEFAULT_INFO"; then
                    VERIFIED_OUTPUT=1
                fi
            elif grep -Erq "(^|[[:space:]])vfio-pci\.ids=${DETECTED_IDS}([[:space:]]|$)" /boot/loader/entries/*.conf 2>/dev/null; then
                VERIFIED_OUTPUT=1
            fi
        elif grep -Eq "(^|[[:space:]\"])vfio-pci\.ids=${DETECTED_IDS}([[:space:]\"]|$)" "$GRUB_CFG" 2>/dev/null; then
            VERIFIED_OUTPUT=1
        fi
        ;;
    debian)
        echo "[*] Regenerating GRUB configuration via update-grub..."
        MKCONFIG_TOUCHED=1
        if command -v update-grub >/dev/null 2>&1; then
            update-grub
        else
            grub-mkconfig -o "$GRUB_CFG"
        fi
        if grep -Eq "(^|[[:space:]\"])vfio-pci\.ids=${DETECTED_IDS}([[:space:]\"]|$)" "$GRUB_CFG" 2>/dev/null && \
           grep -Eq "(^|[[:space:]\"])${IOMMU_FLAG}([[:space:]\"]|$)" "$GRUB_CFG" 2>/dev/null; then
            VERIFIED_OUTPUT=1
        fi
        ;;
    arch)
        echo "[*] Regenerating GRUB configuration at $GRUB_CFG..."
        MKCONFIG_TOUCHED=1
        grub-mkconfig -o "$GRUB_CFG"
        if grep -Eq "(^|[[:space:]\"])vfio-pci\.ids=${DETECTED_IDS}([[:space:]\"]|$)" "$GRUB_CFG" 2>/dev/null && \
           grep -Eq "(^|[[:space:]\"])${IOMMU_FLAG}([[:space:]\"]|$)" "$GRUB_CFG" 2>/dev/null; then
            VERIFIED_OUTPUT=1
        fi
        ;;
esac

if [[ "$VERIFIED_OUTPUT" -ne 1 ]]; then
    echo "[!] Verification failed: Active boot entries do not contain vfio-pci.ids=${DETECTED_IDS} and ${IOMMU_FLAG}."
    false
fi

rm -f "$RUN_BACKUP"
echo "[+] SUCCESS: GRUB & BLS configured and verified for GPU $DETECTED_BDF ($DETECTED_IDS)."