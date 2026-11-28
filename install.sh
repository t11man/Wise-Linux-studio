#!/bin/bash
# Wise Linux Studio - One-Click Multi-Distro Setup Script
# Supports: Fedora, Ubuntu/Debian (and derivatives), and Arch Linux (and derivatives).
# Installs dependencies, enables libvirt/KVM, configures the 'default' network,
# adds the current user to libvirt/kvm groups, fetches virtio-win.iso if missing,
# and installs a desktop launcher.
#
# SAFETY: This script NEVER modifies GRUB, BLS, dracut/initramfs/mkinitcpio, VFIO, IOMMU, or GPU drivers.
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
VIRTIO_ISO="${SCRIPT_DIR}/virtio-win.iso"
VIRTIO_URL="https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso"

if [[ ! -f "${SCRIPT_DIR}/distro_detect.sh" ]]; then
    echo "[!] Error: Missing helper ${SCRIPT_DIR}/distro_detect.sh"
    exit 1
fi
# shellcheck source=distro_detect.sh
. "${SCRIPT_DIR}/distro_detect.sh"

DISTRO="$(detect_distro)"
DISTRO_PRETTY="$(get_distro_pretty_name)"

# Determine the real non-root desktop user (handles both `./install.sh` and `sudo ./install.sh`)
if [[ $EUID -eq 0 ]]; then
    SUDO=""
    TARGET_USER="${SUDO_USER:-${PKEXEC_UID:+$(id -nu "$PKEXEC_UID" 2>/dev/null || true)}}"
else
    SUDO="sudo"
    TARGET_USER="${USER:-$(id -un)}"
fi

USER_HOME=""
if [[ -n "$TARGET_USER" ]] && [[ "$TARGET_USER" != "root" ]]; then
    USER_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6 || true)"
fi

echo "============================================================"
echo " Wise Linux Studio - Setup (${DISTRO_PRETTY})"
echo "============================================================"

# 1 & 2. Verify supported distro and install required packages (idempotent)
case "$DISTRO" in
    fedora)
        if ! command -v dnf >/dev/null 2>&1; then
            echo "[!] Error: 'dnf' package manager not found."
            exit 1
        fi
        PACKAGES=(
            qemu-kvm
            libvirt
            virt-install
            virt-viewer
            xorriso
            python3-tkinter
            polkit
            swtpm
            edk2-ovmf
            curl
        )
        echo "[*] Installing required Fedora packages..."
        $SUDO dnf install -y "${PACKAGES[@]}"
        ;;
    debian)
        if ! command -v apt-get >/dev/null 2>&1; then
            echo "[!] Error: 'apt-get' package manager not found."
            exit 1
        fi
        DEBIAN_PACKAGES=(
            qemu-kvm
            libvirt-daemon-system
            libvirt-clients
            virtinst
            virt-viewer
            xorriso
            python3-tk
            swtpm
            swtpm-tools
            ovmf
            curl
        )
        echo "[*] Updating apt package index..."
        $SUDO apt-get update
        # Handle polkitd/pkexec (Ubuntu 24.04+ / Debian 12+) vs policykit-1 (older Ubuntu/Debian)
        if apt-cache show pkexec >/dev/null 2>&1 && apt-cache show polkitd >/dev/null 2>&1; then
            DEBIAN_PACKAGES+=(polkitd pkexec)
        elif apt-cache show policykit-1 >/dev/null 2>&1; then
            DEBIAN_PACKAGES+=(policykit-1)
        elif apt-cache show pkexec >/dev/null 2>&1; then
            DEBIAN_PACKAGES+=(pkexec)
        fi
        echo "[*] Installing required Ubuntu/Debian packages..."
        $SUDO apt-get install -y "${DEBIAN_PACKAGES[@]}"
        ;;
    arch)
        if ! command -v pacman >/dev/null 2>&1; then
            echo "[!] Error: 'pacman' package manager not found."
            exit 1
        fi
        ARCH_PACKAGES=(
            qemu-full
            libvirt
            virt-install
            virt-viewer
            libisoburn
            tk
            polkit
            swtpm
            edk2-ovmf
            curl
            dnsmasq
            iptables-nft
        )
        echo "[*] Installing required Arch Linux packages..."
        $SUDO pacman -S --needed --noconfirm "${ARCH_PACKAGES[@]}"
        ;;
    *)
        echo "[!] Error: Unsupported Linux distribution (${DISTRO_PRETTY})."
        echo "[*] Wise Linux Studio officially supports: Fedora, Ubuntu/Debian (Mint, Pop!_OS), and Arch Linux (EndeavourOS, Manjaro, CachyOS)."
        exit 1
        ;;
esac

# 3. Enable and start libvirtd (with modular daemon fallback on modern Fedora)
echo "[*] Enabling and starting libvirt virtualization services..."
if systemctl list-unit-files libvirtd.service >/dev/null 2>&1; then
    $SUDO systemctl enable --now libvirtd
else
    $SUDO systemctl enable --now virtqemud.socket virtnetworkd.socket
fi

# 4. Ensure libvirt 'default' NAT network exists, is set to autostart, and is active
echo "[*] Checking libvirt 'default' network..."
if ! $SUDO virsh --connect qemu:///system net-info default >/dev/null 2>&1; then
    for net_xml in /usr/share/libvirt/networks/default.xml /etc/libvirt/qemu/networks/default.xml; do
        if [[ -f "$net_xml" ]]; then
            echo "[*] Defining 'default' network from $net_xml..."
            $SUDO virsh --connect qemu:///system net-define "$net_xml" >/dev/null
            break
        fi
    done
fi

if $SUDO virsh --connect qemu:///system net-info default >/dev/null 2>&1; then
    $SUDO virsh --connect qemu:///system net-autostart default >/dev/null
    NET_ACTIVE="$($SUDO virsh --connect qemu:///system net-info default | awk '/^Active:/ {print $2}')"
    if [[ "$NET_ACTIVE" != "yes" ]]; then
        echo "[*] Starting libvirt 'default' network..."
        $SUDO virsh --connect qemu:///system net-start default >/dev/null
    fi
    echo "[+] Libvirt 'default' network is active and set to autostart."
else
    echo "[!] WARNING: Could not define/find libvirt 'default' network. Check libvirt installation."
fi

# 5. Add invoking user to libvirt & kvm groups (idempotent)
GROUP_ADDED=0
if [[ -n "$TARGET_USER" ]] && [[ "$TARGET_USER" != "root" ]] && id "$TARGET_USER" >/dev/null 2>&1; then
    CURRENT_GROUPS=" $(id -nG "$TARGET_USER") "
    for grp in libvirt kvm; do
        if getent group "$grp" >/dev/null 2>&1 && [[ "$CURRENT_GROUPS" != *" $grp "* ]]; then
            echo "[*] Adding user '$TARGET_USER' to group '$grp'..."
            $SUDO usermod -aG "$grp" "$TARGET_USER"
            GROUP_ADDED=1
        fi
    done
    if (( GROUP_ADDED == 0 )); then
        echo "[+] User '$TARGET_USER' is already in 'libvirt' and 'kvm' groups."
    fi
else
    echo "[!] WARNING: No non-root user detected; skipping libvirt/kvm group assignment."
fi

# 6. Ensure scripts have safe non-group/world-writable executable permissions (required by GUI guard)
echo "[*] Setting safe executable permissions (chmod 755) on project scripts..."
chmod 755 "${SCRIPT_DIR}"/*.sh "${SCRIPT_DIR}/wise_linux_gui.py"

# 7. Download virtio-win.iso if missing
if [[ -f "$VIRTIO_ISO" ]] && [[ -s "$VIRTIO_ISO" ]]; then
    echo "[+] Found existing virtio-win.iso at: $VIRTIO_ISO"
else
    echo "[*] virtio-win.iso not found. Downloading from official Fedora repository..."
    echo "    URL: $VIRTIO_URL"
    TMP_ISO="${VIRTIO_ISO}.part"
    cleanup_iso() {
        rm -f "$TMP_ISO"
    }
    trap cleanup_iso EXIT

    if command -v curl >/dev/null 2>&1; then
        curl -fL --progress-bar "$VIRTIO_URL" -o "$TMP_ISO"
    elif command -v wget >/dev/null 2>&1; then
        wget --show-progress -O "$TMP_ISO" "$VIRTIO_URL"
    else
        echo "[!] Error: Neither curl nor wget is available to download virtio-win.iso."
        exit 1
    fi

    if [[ ! -s "$TMP_ISO" ]]; then
        echo "[!] Error: Downloaded virtio-win.iso is empty."
        exit 1
    fi

    mv -f "$TMP_ISO" "$VIRTIO_ISO"
    trap - EXIT
    if [[ -n "$TARGET_USER" ]] && [[ "$TARGET_USER" != "root" ]]; then
        chown "$TARGET_USER:$TARGET_USER" "$VIRTIO_ISO" 2>/dev/null || true
    fi
    echo "[+] Downloaded virtio-win.iso successfully."
fi

# 8. Create desktop launcher for the invoking user
if [[ -n "$USER_HOME" ]] && [[ -d "$USER_HOME" ]]; then
    APP_DIR="${USER_HOME}/.local/share/applications"
    DESKTOP_FILE="${APP_DIR}/wise-linux-studio.desktop"
    mkdir -p "$APP_DIR"
    cat > "$DESKTOP_FILE" << EOF
[Desktop Entry]
Type=Application
Name=Wise Linux Studio
Comment=Run Windows 11 on Linux (Creator & Gaming Studio)
Exec=python3 ${SCRIPT_DIR}/wise_linux_gui.py
Path=${SCRIPT_DIR}
Icon=virt-manager
Terminal=false
Categories=System;Emulator;Utility;
EOF
    chmod 644 "$DESKTOP_FILE"
    if [[ $EUID -eq 0 ]] && [[ -n "$TARGET_USER" ]] && [[ "$TARGET_USER" != "root" ]]; then
        chown -R "$TARGET_USER:$TARGET_USER" "$APP_DIR" 2>/dev/null || true
    fi
    echo "[+] Created desktop launcher: $DESKTOP_FILE"
else
    echo "[!] WARNING: Could not determine user home directory; skipped desktop launcher."
fi

echo ""
echo "============================================================"
echo " Setup Complete!"
echo "============================================================"
if (( GROUP_ADDED == 1 )); then
    echo "[!] NOTE: You were added to 'libvirt'/'kvm'. Please log out and log back in"
    echo "    (or reboot) once so group permissions take effect."
fi
echo "[*] Launch Wise Linux Studio from your app menu or run:"
echo "    python3 ${SCRIPT_DIR}/wise_linux_gui.py"
