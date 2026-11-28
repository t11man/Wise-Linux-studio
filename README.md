Wise Linux Studio

Run Windows 11 on Linux (Fedora, Ubuntu/Debian, and Arch Linux) from one simple window — built for Creators (Adobe, 3D, Office) and Gamers, with experimental GPU passthrough preparation.

[![Status](https://img.shields.io/badge/status-v1.1.0-blue)](https://github.com/t11man/Wise-Linux-studio)

[![Platform](https://img.shields.io/badge/platform-Fedora%20%7C%20Ubuntu%2FDebian%20%7C%20Arch-51A2DA)](https://github.com/t11man/Wise-Linux-studio)

[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)](https://www.gnu.org/licenses/gpl-3.0.html)

Wise Linux Studio is an GUI (Python/Tkinter + shell scripts) that builds and runs a Windows 11 virtual machine on **Fedora, Ubuntu/Debian, and Arch Linux** using libvirt, QEMU and KVM, with a fully unattended install. On desktops with two GPUs it can also prepare a dedicated GPU for VFIO passthrough.

Linux already has powerful tools for virtualization and GPU passthrough, but they are scattered and complicated to configure. This project puts the essential steps in one window, with safety checks and a restore button.

(v1.1.0). The VM-only workflow (buttons 5 and 6) is the main usable feature. GPU isolation (buttons 1 to 3) edits your boot configuration as root, is experimental, and has not been tested on real dual-GPU hardware yet. Please read the Safety & status section before using it.»

✨ Features

🖥 Windows 11 virtual machine

- Zero-touch install: pick a Windows 11 ISO and press one button.
- UEFI, Secure Boot and a software TPM 2.0 are configured for you.
- Automatic resources: 50% of your RAM (minimum 4 GB) and a 60 GB thin-provisioned disk, or set your own values.
- Build once, launch any time. Your Windows files and apps persist between sessions.
- Host protection: requires at least 8 GB total host RAM (12 GB+ recommended), allocates 50% RAM by default, always preserves at least 3 GB of RAM headroom for the host Linux OS, and requires at least 25 GB of free disk space.

🎮 GPU passthrough (VFIO), experimental

VFIO lets a virtual machine use real hardware directly, which is how near-native GPU performance is reached.

- Buttons 1 to 3 prepare a secondary GPU on a dual-GPU desktop (it is bound to "vfio-pci" at boot).
- When you build the VM after isolating a GPU, the builder attaches it (together with its audio function) only if all checks pass: it is not the boot GPU, IOMMU is active for it, and its current driver is "vfio-pci". Otherwise the VM uses emulated QXL graphics.
- None of this has been tested on real dual-GPU hardware yet.
- Windows shows its output on the monitor connected to the passed-through GPU. The viewer window only shows the emulated display.

🔍 GPU & IOMMU scanner

- Read-only: it changes nothing and needs no root.
- Lists every GPU with its "boot_vga" flag, IOMMU group and whether it can be isolated.
- Warns when a GPU shares its IOMMU group with other devices.

🛡 Safety features

- Safety lock: GPU isolation stays locked unless exactly one suitable secondary GPU is found. The GPU driving your display is never a candidate.
- Verify before changing: the GRUB and initramfs scripts re-scan the hardware by themselves and abort if it changed since your scan.
- Backups: the original GRUB configuration is saved in "/var/lib/wise-linux/" before the first change and is never overwritten.
- Restore System: one button removes what the tool added.
- Least privilege: scanning needs no root; every system-changing step asks for your authentication through "pkexec".
- Script checks: the GUI refuses to run scripts that are symlinks or group/world-writable.
- Sleep protection: the viewer runs under "systemd-inhibit" so the machine does not suspend while the VM runs.

🎯 Anti-cheat compatibility (untested) ( Everything said here is merely theoretical)

The VM builder hides the hypervisor flag and passes your host's motherboard and BIOS identifiers to Windows, so the VM looks less like a VM. This is intended to help with some games that detect virtual machines.

- Compatibility has not been tested.
- Kernel-level anti-cheats such as Riot Vanguard (Valorant) are expected to block virtual machines.
- Results can change with any game or anti-cheat update.
- These techniques may violate a game's terms of service. Use them at your own risk, and check your specific game first
- Using these techniques may result in your account being banned, not just blocked.

🎯 Which buttons do I need?

Goal| Buttons
A Windows desktop inside Fedora (most users)| 5. Build Ghost VM once, then 6. Launch VM
Check your hardware (changes nothing)| 1. Scan GPU
Turn on IOMMU in the kernel (when the scan asks for it)| 2a. Enable IOMMU, reboot, scan again
Isolate a secondary GPU for passthrough| 1, 2, 3, reboot, scan again, then 5 (experimental)
Undo what the tool changed| 4. Restore System, then reboot
Check resources without building anything| Test Mode (Dry-Run)

VM-only workflow (recommended)

1. Press 5. Build Ghost VM and wait for Windows to install itself.
2. Press 6. Launch VM whenever you want Windows.

GPU passthrough workflow (experimental)

1. In the BIOS: enable VT-d / AMD-Vi, use UEFI, and connect your monitor to the motherboard (iGPU) port.
2. Press 1. Scan GPU. If it reports that IOMMU is off in the kernel, press 2a. Enable IOMMU, reboot, and scan again.
3. Read the scan table yourself. Your dedicated GPU must be marked as a candidate and the GPU driving your screen must not.
4. Press 2. Setup GRUB, then 3. Build Initramfs, then reboot.
5. Press 1. Scan GPU again. The build step only receives the GPU address from a scan made in the same session.
6. Press 5. Build Ghost VM. Connect a cable or switch your monitor input to the dedicated GPU, and install its driver inside Windows.

🖥 Supported platforms & recommended hardware

Supported distributions:
- **Fedora** (and direct derivatives, tested on Fedora KDE): uses `dnf`, `grubby`, `grub2-mkconfig`, BLS entries, and `dracut`.
- **Ubuntu / Debian** (Ubuntu, Debian, Linux Mint, Pop!_OS): uses `apt-get`, `update-grub`, `/etc/initramfs-tools/modules`, and `update-initramfs`.
- **Arch Linux** (Arch, EndeavourOS, Manjaro, CachyOS): uses `pacman`, `grub-mkconfig`, `/etc/mkinitcpio.conf`, and `mkinitcpio -P`.
  - *Arch bootloader note*: Phase 2 (VM-only workflow) works with any bootloader. Phase 1 automated kernel parameter setup (`2a. Enable IOMMU` / `2. Setup GRUB`) requires **GRUB**; if `systemd-boot` is detected (`/boot/loader/loader.conf`), the script warns safely and prints the manual entry flags instead of altering boot files.

For buttons 5 and 6: hardware virtualization enabled in the BIOS (VT-x / AMD-V), at least 8 GB of host RAM (12 GB+ recommended), at least 25 GB of free disk space (about 80 GB recommended), UEFI, and a Windows 11 ISO.

For GPU isolation (buttons 1 to 3): a desktop with two GPUs, the CPU's integrated GPU (iGPU) plus a dedicated NVIDIA or AMD GPU, UEFI, VT-d / AMD-Vi enabled, GRUB bootloader, and the monitor connected to the iGPU port.

Configuration| Status
Fedora laptop with a single Intel iGPU| VM-only workflow tested
Ubuntu / Debian / Arch Linux| Supported in v1.1 (Phase 1 & Phase 2 multi-distro paths)
Desktop with iGPU + dedicated GPU| Experimental / Not tested on dual-GPU hardware yet
Real GPU isolation and attaching| Not tested on dual-GPU hardware
AMD GPUs| Untested
Two dedicated GPUs| Untested
Single dedicated GPU without an iGPU| Experimental / CLI-ready via vm_launch.sh (not yet exposed in GUI)
Other Linux distributions| Unsupported

🚀 Install & run

One-click setup (Fedora, Ubuntu/Debian, and Arch Linux — recommended):

```bash
git clone https://github.com/t11man/Wise-Linux-studio.git
cd Wise-Linux-studio
chmod +x install.sh
./install.sh
```

`install.sh` auto-detects your distribution, installs the required KVM/libvirt/GUI packages (`dnf`, `apt-get`, or `pacman`), enables `libvirtd`, ensures the `default` network is active and set to autostart, adds your user to `libvirt` and `kvm`, downloads `virtio-win.iso` if missing, and creates a desktop launcher. It never modifies GRUB, VFIO, or GPU drivers.

Manual setup / launch:

- **Fedora**: `sudo dnf install -y @virtualization qemu-kvm libvirt virt-install virt-viewer xorriso python3-tkinter polkit swtpm edk2-ovmf curl`
- **Ubuntu / Debian**: `sudo apt update && sudo apt install -y qemu-kvm libvirt-daemon-system libvirt-clients virtinst virt-viewer xorriso python3-tk swtpm swtpm-tools ovmf curl polkitd pkexec` (or `policykit-1` on older Ubuntu)
- **Arch Linux**: `sudo pacman -S --needed qemu-full libvirt virt-install virt-viewer libisoburn tk polkit swtpm edk2-ovmf curl dnsmasq iptables-nft`

Then run:

```bash
chmod 755 *.sh      # the GUI refuses scripts that are group/world-writable
python3 wise_linux_gui.py
```

Downloads

- Windows 11 ISO from Microsoft: https://www.microsoft.com/software-download/windows11
- VirtIO drivers (put "virtio-win.iso" in the project folder): https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso

🪟 What the unattended Windows install does

- Needs an English (en-US) Windows 11 ISO that includes the Pro edition. Other languages or editions are not supported yet.
- Wipes the VM's virtual disk only. Your real disks are never touched.
- Creates a local administrator account named after your Linux username, with an empty password and automatic login.
- Windows is not activated. You need your own license.
- Turns off Windows telemetry and the SysMain service.
- Profile Selection: Choose between **Creator Mode** (clean debloated Windows 11 for Adobe, 3D apps, and Office without Steam) or **Gaming Mode** (auto-installs Steam and launches Big Picture mode).
- Automatically installs VirtIO Guest Tools (virtio-win-guest-tools.exe) on first logon for seamless screen auto-resizing, SPICE display, and shared clipboard.

🛡 Safety & status

Understand the risks before using buttons 1 to 4. They change your boot configuration as root. A mistake can stop your PC from booting normally.

- Keep a Linux live USB ready and back up important files.
- Do not experiment on your only machine.
- Read the scan table carefully before pressing 2. Setup GRUB.

Area| Status
GUI, read-only scan, safety lock, unattended Windows 11 install| Tested on a Fedora laptop with a single Intel iGPU
GRUB / initramfs steps and GPU isolation| Not tested on dual-GPU hardware
Attaching the isolated GPU to the VM| Not tested
Anti-cheat compatibility| Not tested
AMD GPUs and other distributions| Untested / unsupported

Treat GPU isolation as experimental until it has been tested and reviewed on real dual-GPU hardware. See How this project was built below for how the code was written and reviewed.

🔐 Security & Transparency

- **Why `pkexec` / root privileges are requested**:
  - **Host boot & VFIO isolation**: `iommu_enable.sh`, `grub_setup.sh`, `initramfs_setup.sh`, and `restore_system.sh` require root to edit `/etc/default/grub`, update Fedora BLS entries (`grubby`), write modprobe/dracut configs, and rebuild initramfs.
  - **System VM lifecycle**: `vm_builder.sh`, `vm_launch.sh`, and `Save & Pause VM` (`virsh managedsave`) require root to manage `qemu:///system` domains, stage ISOs under `/var/lib/libvirt/wise_isos`, and configure `/var/lib/libvirt/images`.
  - **Unprivileged by design**: `gpu_detect.sh` (hardware scan) and `virt-viewer` (running under non-destructive `systemd-inhibit` on Wayland/X11) run strictly as your normal user without root privileges.
- **100% local & zero telemetry**: Wise Linux Studio has no telemetry, analytics, or hidden background network calls. The only host network request is the optional download of the official Fedora `virtio-win.iso` during `install.sh` setup (and inside the Windows guest, `Gaming Mode` downloads the official Steam installer).
- **Platform & v1.1 scope**: Officially supports Fedora, Ubuntu/Debian (and derivatives), and Arch Linux (and derivatives; automated Phase 1 kernel param setup requires GRUB rather than `systemd-boot`). `single_gpu_hooks.sh` remains CLI-only (invoked via `sudo ./vm_launch.sh --single-gpu`, not wired into the GUI).

🆘 Recovery: the PC won't boot properly after GPU isolation

1. Boot once without the VFIO arguments. At the GRUB menu:

1. Select your Fedora entry and press "e".
2. On the line starting with "linux", delete "vfio-pci.ids=...", "intel_iommu=on", "iommu=pt" and "rd.driver.pre=vfio-pci".
3. Press Ctrl + X to boot once.

If that still fails, pick an older kernel in the GRUB menu: only the initramfs of the current kernel is rebuilt by the tool.

2. Undo the changes. Once Fedora starts, press 4. Restore System in the tool and reboot. To do it manually:

sudo cp /var/lib/wise-linux/grub.default.orig /etc/default/grub
sudo grubby --info=DEFAULT | grep -o 'vfio-pci.ids=[^ "]*'      # note the value
sudo grubby --update-kernel=ALL --remove-args="intel_iommu=on iommu=pt rd.driver.pre=vfio-pci"
sudo grubby --update-kernel=ALL --remove-args="vfio-pci.ids=XXXX:XXXX,XXXX:XXXX"   # use the value printed above
sudo rm -f /etc/modprobe.d/wise_linux_vfio.conf /etc/dracut.conf.d/wise_linux_vfio.conf
sudo dracut -f
sudo grub2-mkconfig -o /boot/grub2/grub.cfg
sudo reboot

3. If Fedora cannot reach a desktop: boot a Linux live USB, mount your Fedora root partition, and restore "/etc/default/grub" from "/var/lib/wise-linux/grub.default.orig". Remove the two config files above and rebuild the boot configuration for your installation.

⚠️ Known issues

- Suspending the host while the VM runs froze the desktop during early testing. "systemd-inhibit" now prevents automatic suspend, but closing a laptop lid needs more testing.
- Save & Pause VM is blocked when a GPU is passed through, because saving the state of a passed-through GPU is generally unsupported.
- Boot arguments are applied per distro (`grubby` + `grub2-mkconfig` on Fedora, `update-grub` on Ubuntu/Debian, `grub-mkconfig` on Arch GRUB). Dual-GPU passthrough has not been verified on real dual-GPU hardware yet.
- Some AMD GPUs have a reset bug and may need a host reboot to come back.
- GPU detection relies on "boot_vga". If your BIOS makes the dedicated GPU primary, the scanner may choose the other GPU. Always read the scan table.
- The builder only attaches a GPU that is already bound to "vfio-pci". Isolate and reboot before building the VM.
- Rebuilding the VM deletes the existing one (the GUI asks first).
- Only English (en-US) Windows 11 ISOs with the Pro edition are supported.
- Supported distro families are Fedora, Ubuntu/Debian, and Arch Linux; other distributions/init systems are unsupported.

📁 Project layout

File| Purpose
"wise_linux_gui.py"| The graphical interface
"distro_detect.sh"| Reusable host OS classifier (`fedora`, `debian`, `arch`, `unsupported`)
"install.sh"| One-click multi-distro dependency, libvirt, virtio-win.iso, and launcher setup
"gpu_detect.sh"| Read-only GPU and IOMMU scanner
"iommu_enable.sh"| Adds the IOMMU kernel arguments only (button 2a)
"grub_setup.sh"| Adds VFIO boot arguments, re-verifies hardware, keeps backups
"initramfs_setup.sh"| Rebuilds the initramfs for VFIO
"restore_system.sh"| Removes what the tool added
"vm_builder.sh"| Builds the Windows 11 VM (unattended)
"vm_launch.sh"| Starts and manages VM lifecycle, restores configurations, cleans hooks
"create_debloat_iso.sh"| Builds the Windows answer ISO (Creator / Gaming profiles)
"single_gpu_hooks.sh"| Single-GPU passthrough helper & libvirt hook (CLI-ready)

🤝 Contributing

Wise Linux Studio is an early beta, and real hardware testing is the most valuable contribution right now. Reviews from people who know VFIO, libvirt/QEMU, Fedora boot internals (GRUB, BLS, dracut) and NVIDIA/AMD behavior are very welcome.

When you open an issue, please include:

- CPU model and GPU models
- Fedora version
- Whether the PC has an iGPU or several dedicated GPUs
- The scan table printed by 1. Scan GPU
- Relevant logs and error messages

📜 License

 see "LICENSE" (LICENSE). Provided as is, with no warranty. You use it at your own risk.
