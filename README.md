
### Wise Linux Studio

Run Windows 11 on Linux (Fedora, Ubuntu/Debian, and Arch Linux) from one simple window — built for Creators (Adobe, 3D, Office) and Gamers, with experimental GPU passthrough preparation.

[GitHub Repository](https://github.com/t11man/Wise-Linux-studio?utm_source=chatgpt.com) · [GPL-3.0 License](https://www.gnu.org/licenses/gpl-3.0.html?utm_source=chatgpt.com)

### 📌 About

Wise Linux Studio is a GUI (Python/Tkinter + shell scripts) that builds and runs a Windows 11 virtual machine on Fedora, Ubuntu/Debian, and Arch Linux using libvirt, QEMU and KVM, with a fully unattended install.

On desktops with two GPUs it can also prepare a dedicated GPU for VFIO passthrough.

Linux already has powerful tools for virtualization and GPU passthrough, but they are scattered and complicated to configure. This project puts the essential steps in one window, with safety checks and a restore button.

Status (v1.1.2):

The VM-only workflow (buttons 5 and 6) is tested on real hardware (see below).

GPU isolation (buttons 1 to 3) edits your boot configuration as root, is experimental, and has not been tested on real dual-GPU hardware yet.

Please read the Safety & Status section before using it.

### ✨ Features

### 🖥 Windows 11 Virtual Machine

* Zero-touch install: Pick a Windows 11 ISO and press one button.

* UEFI, Secure Boot and a software TPM 2.0 are configured for you.

* Automatic resources: 50% of your RAM (minimum 4 GB) and a 60 GB thin-provisioned disk, or set your own values.

* Build once, launch any time. Your Windows files and apps persist between sessions.

Host protection:

* Requires at least 8 GB total host RAM (12 GB+ recommended).

* Allocates 50% RAM by default.

* Always preserves at least 3 GB of RAM headroom for the host Linux OS.

* Requires at least 25 GB of free disk space.

### 🎮 GPU Passthrough (VFIO) — Experimental

VFIO lets a virtual machine use real hardware directly, which is how near-native GPU performance is reached.

* Buttons 1 to 3 prepare a secondary GPU on a dual-GPU desktop (it is bound to `vfio-pci` at boot).

* When you build the VM after isolating a GPU, the builder attaches it (together with its audio function) only if all checks pass:

    * It is not the boot GPU.

    * IOMMU is active for it.

    * Its current driver is `vfio-pci`.

* Otherwise the VM uses emulated QXL graphics.

* None of this has been tested on real dual-GPU hardware yet.

* Windows shows its output on the monitor connected to the passed-through GPU. The viewer window only shows the emulated display.

### 🔍 GPU & IOMMU Scanner

* Read-only: it changes nothing and needs no root.

* Lists every GPU with its `boot_vga` flag, IOMMU group and whether it can be isolated.

* Warns when a GPU shares its IOMMU group with other devices.

### 🛡 Safety Features

* Safety lock: GPU isolation stays locked unless exactly one suitable secondary GPU is found. The GPU driving your display is never a candidate.

* Verify before changing: The GRUB and initramfs scripts re-scan the hardware by themselves and abort if it changed since your scan.

* Backups: The original GRUB configuration is saved in `/var/lib/wise-linux/` before the first change and is never overwritten.

* Restore System: One button removes what the tool added.

* Least privilege: Scanning needs no root; every system-changing step asks for your authentication through `pkexec`.

* Script checks: The GUI refuses to run scripts that are symlinks or group/world-writable.

* Sleep protection: The viewer runs under `systemd-inhibit` so the machine does not suspend while the VM runs.

### 🎯 Which Buttons Do I Need?

### Your goal → Required buttons

A Windows desktop inside Fedora (most users)

* Build Ghost VM once.

* Then press 6. Launch VM.

Check your hardware (changes nothing)

\- Scan GPU.

Turn on IOMMU in the kernel (when the scan asks for it)

* 2a. Enable IOMMU.

* Reboot and scan again.

Isolate a secondary GPU for passthrough

* 1, 2, 3.

* Reboot and scan again.

* Then 5 (experimental).

Undo what the tool changed

* Restore System.

* Reboot.

Check resources without building anything

\- Test Mode (Dry-Run).

### VM-only Workflow (Recommended)

* Press 5. Build Ghost VM and wait for Windows to install itself.

* Press 6. Launch VM whenever you want Windows.

### GPU Passthrough Workflow (Experimental)

* In the BIOS: enable VT-d / AMD-Vi, use UEFI, and connect your monitor to the motherboard (iGPU) port.

* Press 1. Scan GPU.

* If it reports that IOMMU is off in the kernel, press 2a. Enable IOMMU, reboot, and scan again.

* Read the scan table yourself. Your dedicated GPU must be marked as a candidate and the GPU driving your screen must not.

* Press 2. Setup GRUB, then 3. Build Initramfs, then reboot.

* Press 1. Scan GPU again. The build step only receives the GPU address from a scan made in the same session.

* Press 5. Build Ghost VM.

* Connect a cable or switch your monitor input to the dedicated GPU, and install its driver inside Windows.

### 🖥 Supported Platforms & Recommended Hardware

### Supported Distributions

Fedora and direct derivatives

Uses:

* `dnf`

* `grubby`

* `grub2-mkconfig`

* BLS entries

* `dracut`

Ubuntu / Debian

Includes Ubuntu, Debian, Linux Mint and Pop!_OS.

Uses:

* `apt-get`

* `update-grub`

* `/etc/initramfs-tools/modules`

* `update-initramfs`

Arch Linux and derivatives

Includes Arch, EndeavourOS, Manjaro and CachyOS.

Uses:

* `pacman`

* `grub-mkconfig`

* `/etc/mkinitcpio.conf`

* `mkinitcpio -P`

Arch bootloader note:

Phase 2 (VM-only workflow) works with any bootloader.

Phase 1 automated kernel parameter setup (2a. Enable IOMMU / 2. Setup GRUB) requires GRUB; if systemd-boot is detected (`/boot/loader/loader.conf`), the script warns safely and prints the manual entry flags instead of altering boot files.

### Recommended Hardware

For buttons 5 and 6:

* Hardware virtualization enabled in the BIOS (VT-x / AMD-V).

* At least 8 GB of host RAM (12 GB+ recommended).

* At least 25 GB of free disk space (about 80 GB recommended).

* UEFI.

* A Windows 11 ISO.

For GPU isolation (buttons 1 to 3):

* A desktop with two GPUs.

* CPU integrated GPU (iGPU) plus a dedicated NVIDIA or AMD GPU.

* UEFI.

* VT-d / AMD-Vi enabled.

* GRUB bootloader.

* Monitor connected to the iGPU port.

### Hardware & Compatibility Status

Dell Latitude E5550 (Fedora, single Intel iGPU)

* VM-only workflow tested.

* Scan GPU correctly identified the GPU.

* Safety lock kept the Phase 1 buttons locked.

* Tool directed the user to the VM workflow.

Ubuntu / Debian / Arch Linux

\- Supported since v1.1 (Phase 1 & Phase 2 multi-distro paths).

Desktop with iGPU + dedicated GPU

\- Experimental / Not tested on dual-GPU hardware yet.

Real GPU isolation and attaching

\- Not tested on dual-GPU hardware.

AMD GPUs

\- Untested.

Two dedicated GPUs

\- Untested.

Single dedicated GPU without an iGPU

\- Experimental / CLI-ready via `vm_launch.sh` (not yet exposed in GUI).

Other Linux distributions

\- Unsupported.

### 🚀 Install & Run

### One-Click Setup

Fedora, Ubuntu/Debian, and Arch Linux — recommended.

```bash
git clone https://github.com/t11man/Wise-Linux-studio.git
cd Wise-Linux-studio
chmod +x install.sh
./install.sh
```

`install.sh` automatically:

* Detects your distribution.

* Installs the required KVM/libvirt/GUI packages (`dnf`, `apt-get`, or `pacman`).

* Enables `libvirtd`.

* Ensures the default network is active and set to autostart.

* Adds your user to `libvirt` and `kvm`.

* Downloads `virtio-win.iso` if missing.

* Creates a desktop launcher.

Important: It never modifies GRUB, VFIO, or GPU drivers.

### Manual Setup / Launch

Fedora

```bash
sudo dnf install -y @virtualization qemu-kvm libvirt virt-install virt-viewer xorriso python3-tkinter polkit swtpm edk2-ovmf curl
```

Ubuntu / Debian

```bash
sudo apt update && sudo apt install -y qemu-kvm libvirt-daemon-system libvirt-clients virtinst virt-viewer xorriso python3-tk swtpm swtpm-tools ovmf curl polkitd pkexec
```

Or `policykit-1` on older Ubuntu.

Arch Linux

```bash
sudo pacman -S --needed qemu-full libvirt virt-install virt-viewer libisoburn tk polkit swtpm edk2-ovmf curl dnsmasq iptables-nft
```

Then run:

```bash
chmod 755 *.sh
python3 wise_linux_gui.py
```

The GUI refuses scripts that are group/world-writable.

### Downloads

* [Windows 11 ISO from Microsoft](https://www.microsoft.com/software-download/windows11?utm_source=chatgpt.com)

* [VirtIO Drivers ISO](https://fedorapeople.org/groups/virt/virtio-win/direct-downloads/stable-virtio/virtio-win.iso?utm_source=chatgpt.com)

Put `virtio-win.iso` in the project folder.

### 🪟 What the Unattended Windows Install Does

* Needs an English (`en-US`) Windows 11 ISO that includes the Pro edition. Other languages or editions are not supported yet.

* Wipes the VM's virtual disk only. Your real disks are never touched.

* Creates a local administrator account named after your Linux username, with an empty password and automatic login for convenience inside the local VM.

* This account is only as safe as access to your host machine: if other people can use your computer, or you expose the VM to a network, set a Windows password after the first login.

* Windows is not activated. You need your own license.

* Turns off Windows telemetry and the SysMain service.

### Profile Selection

Choose between:

Creator Mode

Clean debloated Windows 11 for Adobe, 3D apps, and Office without Steam.

Gaming Mode

Auto-installs Steam and launches Big Picture mode.

### VirtIO Guest Tools

Automatically installs VirtIO Guest Tools (`virtio-win-guest-tools.exe`) on first logon for:

* Seamless screen auto-resizing.

* SPICE display.

* Shared clipboard.

### 🛡 Safety & Status

Understand the risks before using buttons 1 to 4.

They change your boot configuration as root. A mistake can stop your PC from booting normally.

* Keep a Linux live USB ready and back up important files.

* Do not experiment on your only machine.

* Read the scan table carefully before pressing 2. Setup GRUB.

### Testing Status

Tested on a Dell Latitude E5550 running Fedora (single Intel iGPU):

* GUI.

* Read-only scan.

* Safety lock.

* Unattended Windows 11 install.

* VM workflow works.

* Safety lock correctly refused to unlock GPU isolation on single-GPU hardware.

Not tested on dual-GPU hardware:

* GRUB / initramfs steps and GPU isolation.

* Attaching the isolated GPU to the VM.

* Anti-cheat compatibility.

* AMD GPUs and other distributions remain untested / unsupported as applicable.

Treat GPU isolation as experimental until it has been tested and reviewed on real dual-GPU hardware.

### 🔐 Security & Transparency

### Why pkexec / Root Privileges Are Requested

Host boot & VFIO isolation

The following scripts require root to edit system configuration:

* `iommu_enable.sh`

* `grub_setup.sh`

* `initramfs_setup.sh`

* `restore_system.sh`

They edit `/etc/default/grub`, update Fedora BLS entries (`grubby`), write modprobe/dracut configs, and rebuild initramfs.

System VM Lifecycle

The following operations require root:

* `vm_builder.sh`

* `vm_launch.sh`

* Save & Pause VM (`virsh managedsave`).

They manage `qemu:///system` domains, stage ISOs under `/var/lib/libvirt/wise_isos`, and configure `/var/lib/libvirt/images`.

Unprivileged by Design

* `gpu_detect.sh` (hardware scan).

* `virt-viewer` (running under non-destructive `systemd-inhibit` on Wayland/X11).

These run strictly as your normal user without root privileges.

### Privacy & Network Activity

100% local & zero telemetry:

Wise Linux Studio has no telemetry, analytics, or hidden background network calls.

The only host network request is the optional download of the official Fedora `virtio-win.iso` during `install.sh` setup.

Inside the Windows guest, Gaming Mode downloads the official Steam installer.

### Platform & v1.1 Scope

Officially supports:

* Fedora.

* Ubuntu/Debian and derivatives.

* Arch Linux and derivatives.

Automated Phase 1 kernel parameter setup on Arch requires GRUB rather than systemd-boot.

`single_gpu_hooks.sh` remains CLI-only (invoked via `sudo ./vm_launch.sh --single-gpu`, not wired into the GUI).

### 🆘 Recovery: The PC Won't Boot Properly After GPU Isolation

### Boot Once Without the VFIO Arguments

At the GRUB menu:

* Select your Fedora entry and press `e`.

* On the line starting with `linux`, delete:

```text
vfio-pci.ids=...
intel_iommu=on
iommu=pt
rd.driver.pre=vfio-pci
```

3\. Press `Ctrl + X` to boot once.

If that still fails, pick an older kernel in the GRUB menu: only the initramfs of the current kernel is rebuilt by the tool.

### Undo the Changes

Once Fedora starts, press 4. Restore System and reboot.

To do it manually:

```bash
sudo cp /var/lib/wise-linux/grub.default.orig /etc/default/grub

sudo grubby --info=DEFAULT | grep -o 'vfio-pci.ids=[^ "]*'

# Note the value printed above

sudo grubby --update-kernel=ALL --remove-args="intel_iommu=on iommu=pt rd.driver.pre=vfio-pci"

sudo grubby --update-kernel=ALL --remove-args="vfio-pci.ids=XXXX:XXXX,XXXX:XXXX"

sudo rm -f /etc/modprobe.d/wise_linux_vfio.conf /etc/dracut.conf.d/wise_linux_vfio.conf

sudo dracut -f

sudo grub2-mkconfig -o /boot/grub2/grub.cfg

sudo reboot
```

### If Fedora Cannot Reach a Desktop

* Boot a Linux live USB.

* Mount your Fedora root partition.

* Restore `/etc/default/grub` from `/var/lib/wise-linux/grub.default.orig`.

* Remove the two configuration files above.

* Rebuild the boot configuration for your installation.

### ⚠️ Known Issues

* Suspending the host while the VM runs froze the desktop during early testing. `systemd-inhibit` now prevents automatic suspend, but closing a laptop lid needs more testing.

* Save & Pause VM is blocked when a GPU is passed through, because saving the state of a passed-through GPU is generally unsupported.

* Boot arguments are applied per distro:

    * Fedora: `grubby` + `grub2-mkconfig`.

    * Ubuntu/Debian: `update-grub`.

    * Arch GRUB: `grub-mkconfig`.

* Dual-GPU passthrough has not been verified on real dual-GPU hardware yet.

* Some AMD GPUs have a reset bug and may need a host reboot to come back.

* GPU detection relies on `boot_vga`. If your BIOS makes the dedicated GPU primary, the scanner may choose the other GPU. Always read the scan table.

* The builder only attaches a GPU that is already bound to `vfio-pci`. Isolate and reboot before building the VM.

* Rebuilding the VM deletes the existing one (the GUI asks first).

* Only English (`en-US`) Windows 11 ISOs with the Pro edition are supported.

* Supported distro families are Fedora, Ubuntu/Debian, and Arch Linux; other distributions/init systems are unsupported.

### 📁 Project Layout

| File                  | Purpose                                                                        |
| --------------------- | ------------------------------------------------------------------------------ |
| wise_linux_gui.py     | The graphical interface                                                        |
| distro_detect.sh      | Reusable host OS classifier (fedora, debian, arch, unsupported)                |
| install.sh            | One-click multi-distro dependency, libvirt, virtio-win.iso, and launcher setup |
| gpu_detect.sh         | Read-only GPU and IOMMU scanner                                                |
| iommu_enable.sh       | Adds the IOMMU kernel arguments only (button 2a)                               |
| grub_setup.sh         | Adds VFIO boot arguments, re-verifies hardware, keeps backups                  |
| initramfs_setup.sh    | Rebuilds the initramfs for VFIO                                                |
| restore_system.sh     | Removes what the tool added                                                    |
| vm_builder.sh         | Builds the Windows 11 VM (unattended)                                          |
| vm_launch.sh          | Starts and manages VM lifecycle, restores configurations, cleans hooks         |
| create_debloat_iso.sh | Builds the Windows answer ISO (Creator / Gaming profiles)                      |
| single_gpu_hooks.sh   | Single-GPU passthrough helper & libvirt hook (CLI-ready)                       |

### 🤝 Contributing

Wise Linux Studio is an full v1.1.2 now , and real hardware testing is the most valuable contribution right now.

Reviews from people who know:

* VFIO.

* libvirt/QEMU.

* Boot internals (GRUB, BLS, dracut, initramfs-tools, mkinitcpio).

* NVIDIA/AMD behavior.

Are very welcome.

When you open an issue, please include:

* CPU model and GPU models.

* Distribution and version (for example Fedora 43, Ubuntu 24.04, or Arch).

* Whether the PC has an iGPU or several dedicated GPUs.

* The scan table printed by 1. Scan GPU.

* Relevant logs and error messages.

### 💡 Why This Project Matters

GPU passthrough on Linux is powerful but notoriously unforgiving: a single wrong kernel argument or a misidentified GPU can leave a machine unable to boot normally, and the knowledge needed to do it safely is scattered across wikis, forum threads and distro-specific guides. Wise Linux Studio exists to close that gap. It puts the whole workflow — hardware scan, IOMMU check, boot configuration, initramfs rebuild, VM creation and restore — behind one window, across Fedora, Ubuntu/Debian and Arch, with safety as the first design rule rather than an afterthought.

That safety focus is deliberate, because this tool touches the most sensitive part of a Linux system: its boot configuration, as root. The scanner is read-only and needs no privileges. GPU isolation stays locked unless exactly one suitable secondary GPU is found, and the GPU driving your display is never a candidate. Original configurations are backed up before the first change and never overwritten, every system-changing step asks for authentication through `pkexec`, and a Restore button plus a documented manual recovery path exist for when something goes wrong. This is not theory: on a Dell Latitude E5550 with a single Intel GPU, the scan correctly identified the hardware, the safety lock refused to unlock the isolation steps, and the tool directed the user to the VM workflow instead — failing closed, as designed.

The project is maintained by a single developer, and it is honest about its status: the Windows 11 VM workflow is tested on real hardware, while dual-GPU isolation is still experimental and awaiting testing on real dual-GPU machines. That is exactly why careful review matters here. Root shell scripts that edit GRUB, BLS entries and initramfs across three distribution families are precisely the kind of code where an extra pair of expert eyes — human or AI-assisted — prevents real users from breaking real machines. Contributions, hardware test reports and security reviews are welcome.

### 📜 License

See [LICENSE](https://github.com/t11man/Wise-Linux-studio/blob/main/LICENSE?utm_source=chatgpt.com).

Provided as is, with no warranty. You use it at your own risk.
