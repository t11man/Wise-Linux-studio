#!/bin/bash
# Wise Linux - VM Launcher
#   --normal        Start the VM with the virtual display (default)
#   --single-gpu    EXPERIMENTAL: close the Linux desktop and give your only (dedicated) GPU to Windows
#   --revert        Restore the normal VM configuration after a single-GPU session (always exits 0)
#   --revert-wait   Same, but waits until the VM has shut down first (used by the hook)
set -euo pipefail
export LC_ALL=C

SELF="$(readlink -f "$0")"
SCRIPT_DIR="$(cd "$(dirname "$SELF")" && pwd)"
HOOKS="${SCRIPT_DIR}/single_gpu_hooks.sh"
VM_NAME="WiseGhost_Win11"
STATE_DIR="/var/lib/wise-linux"
NORMAL_XML="${STATE_DIR}/${VM_NAME}.normal.xml"
STATE_FILE="${STATE_DIR}/single_gpu.state"
ARMED_FILE="${STATE_DIR}/single_gpu.armed"
HOOK_FILE="/etc/libvirt/hooks/qemu"
MODE="${1:---normal}"

if [[ $EUID -ne 0 ]]; then
    echo "[!] Root privileges required."
    exit 1
fi

virsh_cmd() {
    virsh --connect qemu:///system "$@"
}

restart_libvirt() {
    if systemctl is-active --quiet virtqemud 2>/dev/null || systemctl is-enabled --quiet virtqemud.socket 2>/dev/null; then
        systemctl restart virtqemud 2>/dev/null || true
    elif systemctl is-active --quiet libvirtd 2>/dev/null || systemctl is-enabled --quiet libvirtd.socket 2>/dev/null || systemctl is-enabled --quiet libvirtd 2>/dev/null; then
        systemctl restart libvirtd 2>/dev/null || true
    else
        systemctl restart virtqemud 2>/dev/null || systemctl restart libvirtd 2>/dev/null || true
    fi
}

uninstall_hooks() {
    local had_hook=0
    [[ -f "$HOOK_FILE" ]] && had_hook=1
    if [[ -f "$HOOKS" ]]; then
        bash "$HOOKS" --uninstall || true
    fi
    if (( had_hook == 1 )) && [[ ! -f "$HOOK_FILE" ]]; then
        restart_libvirt
    fi
}

domain_state() {
    local out
    if out=$(virsh_cmd domstate "$VM_NAME" 2>/dev/null); then
        out=$(printf '%s\n' "$out" | sed -n '1p')
        echo "${out:-missing}"
    else
        echo "missing"
    fi
}

# Put the VM definition back to its normal (virtual display) form
revert_config() {
    [[ -f "$NORMAL_XML" ]] || return 0
    if [[ ! -s "$NORMAL_XML" ]]; then
        echo "[!] Saved normal VM XML is empty; removing corrupt backup."
        rm -f "$NORMAL_XML"
        return 1
    fi
    local state
    state=$(domain_state)
    if [[ -z "$state" ]]; then
        state="missing"
    fi
    case "$state" in
        running|paused|"in shutdown")
            echo "[!] The VM is still running; cannot restore its normal configuration yet."
            return 1
            ;;
        missing)
            rm -f "$NORMAL_XML"
            return 0
            ;;
    esac
    echo "[*] Restoring the normal VM configuration (virtual display)..."
    if ! virsh_cmd define "$NORMAL_XML" > /dev/null; then
        echo "[!] Failed to restore normal VM configuration from $NORMAL_XML."
        return 1
    fi
    rm -f "$NORMAL_XML"
    return 0
}

# Create a single-GPU version of the VM XML: no virtual display, real GPU attached.
transform_xml() {
    local src="$1" dst="$2"
    shift 2
    python3 - "$src" "$dst" "$@" << 'PYEOF'
import sys
import xml.etree.ElementTree as ET

ET.register_namespace("qemu", "http://libvirt.org/schemas/domain/qemu/1.0")
ET.register_namespace("libosinfo", "http://libosinfo.org/xmlns/libvirt/domain/1.0")

src, dst, funcs = sys.argv[1], sys.argv[2], sys.argv[3:]
tree = ET.parse(src)
root = tree.getroot()
devices = root.find("devices")
if devices is None:
    sys.exit("No <devices> section in the VM XML")

for tag in ("graphics", "video"):
    for el in list(devices.findall(tag)):
        devices.remove(el)
for el in list(devices.findall("channel")):
    if el.get("type") == "spicevmc":
        devices.remove(el)
for el in list(devices.findall("redirdev")):
    if el.get("type") == "spicevmc":
        devices.remove(el)
for el in devices.findall("audio"):
    if el.get("type") == "spice":
        el.set("type", "none")

video = ET.SubElement(devices, "video")
ET.SubElement(video, "model", type="none")

def norm_addr(dom, bus, slot, fn):
    return (int(dom, 16), int(bus, 16), int(slot, 16), int(fn, 16))

existing = set()
for hd in devices.findall("hostdev"):
    addr = hd.find("./source/address")
    if hd.get("type") == "pci" and addr is not None:
        try:
            existing.add(norm_addr(addr.get("domain"), addr.get("bus"), addr.get("slot"), addr.get("function")))
        except (TypeError, ValueError):
            pass

for f in funcs:
    dom, bus, rest = f.split(":")
    slot, fn = rest.split(".")
    key = norm_addr(dom, bus, slot, fn)
    if key in existing:
        continue
    hd = ET.SubElement(devices, "hostdev", mode="subsystem", type="pci", managed="no")
    source = ET.SubElement(hd, "source")
    ET.SubElement(source, "address", domain="0x" + dom, bus="0x" + bus, slot="0x" + slot, function="0x" + fn)

tree.write(dst, encoding="unicode")
PYEOF
}

single_prepare() {
    local state check_out bdf dm funcs=() f fb tmp_normal tmp_xml

    if [[ ! -f "$HOOKS" ]]; then
        echo "[!] Missing single-GPU hooks helper: $HOOKS"
        return 1
    fi
    if [[ ! -x "$SELF" ]]; then
        echo "[!] Launcher script must be executable: $SELF"
        return 1
    fi

    state=$(domain_state)
    if [[ "$state" == "missing" || -z "$state" ]]; then
        echo "[!] The VM does not exist. Build it first with '5. Build Ghost VM'."
        return 1
    fi
    if [[ "$state" != "shut off" ]]; then
        echo "[!] The VM must be shut off before starting single-GPU mode (state: $state)."
        return 1
    fi

    if ! check_out=$(bash "$HOOKS" --check); then
        echo "$check_out"
        return 1
    fi
    echo "$check_out" | grep -v '^SINGLE_GPU_OK' || true
    bdf=$(echo "$check_out" | sed -n 's/^SINGLE_GPU_OK BDF=\([^ ]*\) DM=.*/\1/p')
    dm=$(echo "$check_out" | sed -n 's/^SINGLE_GPU_OK BDF=[^ ]* DM=\(.*\)$/\1/p')
    if [[ -z "$bdf" || -z "$dm" ]]; then
        echo "[!] Could not read the single-GPU check result."
        return 1
    fi

    mkdir -p "$STATE_DIR" || return 1
    chmod 700 "$STATE_DIR" || return 1

    # Keep the normal definition so it can be restored; never overwrite an existing valid backup
    if [[ ! -s "$NORMAL_XML" ]]; then
        tmp_normal=$(mktemp "${STATE_DIR}/${VM_NAME}.normal.XXXXXX") || return 1
        if ! virsh_cmd dumpxml --inactive "$VM_NAME" > "$tmp_normal" || [[ ! -s "$tmp_normal" ]]; then
            rm -f "$tmp_normal"
            echo "[!] Could not back up the normal VM XML."
            return 1
        fi
        chmod 600 "$tmp_normal" || { rm -f "$tmp_normal"; return 1; }
        mv -f "$tmp_normal" "$NORMAL_XML" || { rm -f "$tmp_normal"; return 1; }
    fi

    funcs=("$bdf")
    for f in /sys/bus/pci/devices/"${bdf%.*}".*; do
        if [[ -e "$f" ]]; then
            fb="$(basename "$f")"
            [[ "$fb" == "$bdf" ]] && continue
            funcs+=("$fb")
        fi
    done

    tmp_xml=$(mktemp "${STATE_DIR}/wise_single_gpu.XXXXXX.xml") || return 1
    if ! transform_xml "$NORMAL_XML" "$tmp_xml" "${funcs[@]}"; then
        rm -f "$tmp_xml"
        echo "[!] Could not prepare the single-GPU VM configuration."
        return 1
    fi
    if ! virsh_cmd define "$tmp_xml" > /dev/null; then
        rm -f "$tmp_xml"
        echo "[!] Could not define the single-GPU VM configuration."
        return 1
    fi
    rm -f "$tmp_xml"

    if ! bash "$HOOKS" --install "$bdf" "$dm" "$SELF"; then
        return 1
    fi
    if ! touch "$ARMED_FILE" || ! chmod 600 "$ARMED_FILE"; then
        return 1
    fi

    # The hook is only picked up after the libvirt daemon restarts
    restart_libvirt
    return 0
}

case "$MODE" in
    --revert)
        revert_config || true
        exit 0
        ;;
    --revert-wait)
        for _ in $(seq 1 60); do
            state=$(domain_state)
            case "$state" in
                running|paused|"in shutdown") sleep 2 ;;
                *) break ;;
            esac
        done
        revert_config || true
        exit 0
        ;;
    --normal)
        # Host Sleep Protection Note:
        # Suspending Fedora while a KVM/QEMU VM (especially with VFIO GPU passthrough) is running
        # can freeze the host desktop or hang the guest. Wise Linux Studio prevents host sleep
        # non-destructively via `systemd-inhibit --what=sleep:idle` on the foreground `virt-viewer`
        # session in wise_linux_gui.py (and NEVER masks system units like sleep.target).
        state=$(domain_state)
        if [[ "$state" == "missing" ]]; then
            echo "[!] The VM does not exist. Build it first with '5. Build Ghost VM'."
            exit 1
        fi
        if [[ "$state" == "running" ]]; then
            echo "[*] The VM is already running."
            exit 0
        fi
        if [[ "$state" == "paused" ]]; then
            echo "[*] The VM is paused. Resuming..."
            virsh_cmd resume "$VM_NAME"
            echo "[+] VM resumed."
            exit 0
        fi
        # Make sure a leftover single-GPU hook can never stop the desktop during a normal start
        uninstall_hooks
        if ! revert_config; then
            exit 1
        fi
        echo "[*] Starting $VM_NAME..."
        virsh_cmd start "$VM_NAME"
        echo "[+] VM started."
        exit 0
        ;;
    --single-gpu)
        if systemctl is-active --quiet wise-single-gpu-start.service 2>/dev/null; then
            echo "[!] A single-GPU start is already in progress."
            exit 1
        fi
        systemctl reset-failed wise-single-gpu-start.service 2>/dev/null || true

        rm -f "$ARMED_FILE"
        if ! single_prepare; then
            echo "[!] Single-GPU preparation failed. Restoring the normal configuration..."
            rm -f "$ARMED_FILE"
            uninstall_hooks
            revert_config || true
            exit 1
        fi
        echo "[!] Your Linux desktop will close in a few seconds and the screen will go dark."
        echo "[!] Windows will use your GPU. Shut Windows down normally to return to Linux."
        if ! systemd-run --no-block --collect --unit=wise-single-gpu-start \
            /bin/sh -c 'sleep 4; if ! virsh --connect qemu:///system start "$1"; then [ -f "$2" ] || rm -f "$3"; "$4" --revert; fi' \
            _ "$VM_NAME" "$STATE_FILE" "$ARMED_FILE" "$SELF" > /dev/null; then
            echo "[!] Failed to schedule single-GPU start. Restoring the normal configuration..."
            rm -f "$ARMED_FILE"
            uninstall_hooks
            revert_config || true
            exit 1
        fi
        exit 0
        ;;
    *)
        echo "Usage: $0 [--normal | --single-gpu | --revert | --revert-wait]"
        exit 1
        ;;
esac