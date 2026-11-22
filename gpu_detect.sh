#!/bin/bash
# Wise Linux - Pure Read-Only GPU & IOMMU Topology Scanner
set -euo pipefail
export LC_ALL=C

is_integrated_gpu() {
    local dev_path="$1" bdf="$2" desc="$3"
    local vendor bus
    vendor=$(cat "$dev_path/vendor" 2>/dev/null || echo "")
    bus=$(echo "$bdf" | cut -d: -f2)

    if [[ "$vendor" == "0x8086" ]] && [[ "$bus" == "00" ]]; then
        return 0
    fi
    if [[ "$vendor" == "0x1002" ]]; then
        local amd_discrete='Navi|Radeon RX|Radeon PRO|Radeon Pro|Radeon VII|Polaris|Ellesmere|Baffin|Lexa|Hawaii|Tonga|Fiji'
        local amd_integrated='Raphael|Phoenix|Rembrandt|Renoir|Cezanne|Barcelo|Lucienne|Picasso|Raven|Mendocino|Hawk|Strix|Granite|Radeon Graphics|Vega [0-9]+ Graphics'
        if [[ "$desc" =~ $amd_integrated ]] && ! [[ "$desc" =~ $amd_discrete ]]; then
            return 0
        fi
    fi
    return 1
}

echo "[*] Scanning PCI bus for GPUs and mapping IOMMU groups..."
echo ""

printf "%-12s | %-8s | %-6s | %-9s | %-34s | %-s\n" "PCI Slot" "boot_vga" "IOMMU" "Candidate" "Device Info" "Status / Warnings"
printf "%s\n" "----------------------------------------------------------------------------------------------------------------------------"

CANDIDATE_BDF=""
TOTAL_GPUS=0
CANDIDATE_COUNT=0

for dev in /sys/bus/pci/devices/*; do
    [[ -e "$dev/class" ]] || continue
    dev_class=$(cat "$dev/class")

    # Match VGA (0x0300xx), 3D Controller (0x0302xx), or Display Controller (0x0380xx)
    if [[ "$dev_class" =~ ^0x03(0[02]|80) ]]; then
        TOTAL_GPUS=$((TOTAL_GPUS + 1))
        bdf=$(basename "$dev")
        boot_vga=$(cat "$dev/boot_vga" 2>/dev/null || echo "0")

        iommu_group="N/A"
        if [[ -e "$dev/iommu_group" ]]; then
            target_link=$(readlink "$dev/iommu_group" 2>/dev/null || true)
            if [[ -n "$target_link" ]]; then
                iommu_group=$(basename "$target_link")
            fi
        fi

        desc="Unknown GPU"
        if command -v lspci >/dev/null 2>&1; then
            raw_desc=$(lspci -s "$bdf" -nn 2>/dev/null || true)
            if [[ -n "$raw_desc" ]]; then
                desc="${raw_desc#* }"
            fi
        fi

        is_candidate="NO"
        status_msg="Host Display (Protected)"

        if [[ "$boot_vga" != "1" ]]; then
            if is_integrated_gpu "$dev" "$bdf" "$desc"; then
                status_msg="Integrated GPU (Skipped)"
            elif [[ "$iommu_group" == "N/A" ]]; then
                status_msg="WARNING: IOMMU Disabled (Cannot Isolate)"
            else
                slot_prefix="${bdf%.*}"
                foreign_devices=0
                missing_func_iommu=0
                seen_foreign=""

                for func in /sys/bus/pci/devices/"${slot_prefix}".*; do
                    [[ -e "$func" ]] || continue
                    if [[ ! -e "$func/iommu_group" ]]; then
                        missing_func_iommu=1
                        break
                    fi
                    for group_dev in "$func/iommu_group/devices"/*; do
                        [[ -e "$group_dev" ]] || continue
                        group_bdf=$(basename "$group_dev")
                        if [[ "$group_bdf" == "${slot_prefix}."* ]]; then
                            continue
                        fi
                        group_class=$(cat "$group_dev/class" 2>/dev/null || echo "0x000000")
                        if [[ "$group_class" == 0x0604* ]]; then
                            continue
                        fi
                        case " $seen_foreign " in
                            *" $group_bdf "*) continue ;;
                        esac
                        seen_foreign="${seen_foreign} ${group_bdf}"
                        foreign_devices=$((foreign_devices + 1))
                    done
                done

                if (( missing_func_iommu == 1 )); then
                    status_msg="BLOCKED: Companion GPU function lacks IOMMU"
                elif (( foreign_devices > 0 )); then
                    status_msg="BLOCKED: Shares IOMMU group with $foreign_devices non-GPU device(s)"
                else
                    is_candidate="YES"
                    status_msg="Isolatable Secondary GPU"
                    CANDIDATE_BDF="$bdf"
                    CANDIDATE_COUNT=$((CANDIDATE_COUNT + 1))
                fi
            fi
        fi

        printf "%-12s | %-8s | %-6s | %-9s | %-34.34s | %-s\n" "$bdf" "$boot_vga" "$iommu_group" "$is_candidate" "$desc" "$status_msg"
    fi
done

printf "%s\n" "----------------------------------------------------------------------------------------------------------------------------"

if (( TOTAL_GPUS <= 1 )) || (( CANDIDATE_COUNT == 0 )); then
    echo "[!] SAFETY LOCK: No isolatable secondary non-boot GPU found (or IOMMU is disabled in BIOS/Kernel)."
    echo "[*] Read-only scan complete. Nothing written to disk."
    exit 0
fi

if (( CANDIDATE_COUNT > 1 )); then
    echo "[!] SAFETY LOCK: Multiple ($CANDIDATE_COUNT) non-boot GPUs detected. Refusing automatic selection."
    echo "[*] Read-only scan complete. Nothing written to disk."
    exit 0
fi

# Extract unique PCI IDs in the candidate GPU slot (Video + Audio functions)
SLOT_PREFIX="${CANDIDATE_BDF%.*}"
ID_LIST=""
for func in /sys/bus/pci/devices/"${SLOT_PREFIX}".*; do
    [[ -e "$func/vendor" ]] && [[ -e "$func/device" ]] || continue
    v=$(sed 's/^0x//' "$func/vendor")
    d=$(sed 's/^0x//' "$func/device")
    pair="${v}:${d}"
    case ",${ID_LIST}," in
        *",${pair},"*) continue ;;
    esac
    ID_LIST="${ID_LIST:+${ID_LIST},}${pair}"
done

if [[ -z "$ID_LIST" ]]; then
    echo "[!] SAFETY LOCK: Failed to read PCI vendor/device IDs for $CANDIDATE_BDF."
    exit 0
fi

echo "[+] Single valid isolation candidate verified (Read-only mode)."
echo "CANDIDATE_BDF=${CANDIDATE_BDF} CANDIDATE_IDS=${ID_LIST}"