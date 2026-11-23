#!/bin/bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
WORK_DIR="${SCRIPT_DIR}/debloat_temp"
OUTPUT_ISO="${SCRIPT_DIR}/wise_debloat.iso"
PROFILE="${1:-creator}"
case "$PROFILE" in
    gaming|creator) ;;
    *) PROFILE="creator" ;;
esac

ISO_TOOL="$(command -v mkisofs || command -v genisoimage || command -v xorrisofs || true)"
if [ -z "$ISO_TOOL" ]; then
    echo "[!] Error: Missing ISO creation tool (install xorriso or genisoimage)." >&2
    exit 1
fi

REAL_USER="${PKEXEC_UID:+$(id -nu "$PKEXEC_UID" 2>/dev/null || true)}"
REAL_USER="${REAL_USER:-${SUDO_USER:-${USER:-}}}"
if [ -z "$REAL_USER" ] || [ "$REAL_USER" = "root" ]; then
    REAL_USER="WiseGamer"
fi
SAFE_XML_USER=$(printf '%s' "$REAL_USER" | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g; s/"/\&quot;/g')

trap 'rm -rf "$WORK_DIR"' EXIT
rm -rf "$WORK_DIR"
mkdir -p "$WORK_DIR"

# 1. Base post-install script: always install VirtIO Guest Tools silently
cat << 'EOF' > "${WORK_DIR}/wise_console.ps1"
$ProgressPreference = 'SilentlyContinue'

# Scan CD/DVD drives (D: through Z:) for virtio-win-guest-tools.exe and install silently
$drives = 68..90 | ForEach-Object { [char]$_ + ':' }
foreach ($d in $drives) {
    $guestTools = "$d\virtio-win-guest-tools.exe"
    if (Test-Path $guestTools) {
        Write-Output "Installing VirtIO Guest Tools from $guestTools..."
        Start-Process -FilePath $guestTools -ArgumentList "/install /passive /norestart" -Wait
        break
    }
}
EOF

# 2. If gaming profile selected, append Steam installation and Big Picture auto-launch
if [ "$PROFILE" = "gaming" ]; then
    cat << 'EOF' >> "${WORK_DIR}/wise_console.ps1"

# Gaming Profile: Download & install Steam and start in Big Picture mode
$steamInstaller = "$env:TEMP\SteamSetup.exe"
for ($i = 0; $i -lt 5; $i++) {
    try {
        Invoke-WebRequest -UseBasicParsing -Uri "https://cdn.cloudflare.steamstatic.com/client/installer/SteamSetup.exe" -OutFile $steamInstaller -ErrorAction Stop
        break
    } catch {
        Start-Sleep -Seconds 5
    }
}
if (Test-Path $steamInstaller) {
    Start-Process -FilePath $steamInstaller -ArgumentList "/S" -Wait
    if (Test-Path "C:\Program Files (x86)\Steam\steam.exe") {
        $runKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
        if (-not (Test-Path $runKey)) {
            New-Item -Path $runKey -Force | Out-Null
        }
        Set-ItemProperty -Path $runKey -Name "WiseSteamBigPicture" -Value '"C:\Program Files (x86)\Steam\steam.exe" -tenfoot'
    }
}
EOF
fi

cat << EOF > "${WORK_DIR}/autounattend.xml"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend">
    <settings pass="windowsPE">
        <component name="Microsoft-Windows-PnpCustomizationsWinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
            <DriverPaths>
                <PathAndCredentials wcm:action="add" wcm:keyValue="1"><Path>D:\viostor\w11\amd64</Path></PathAndCredentials>
                <PathAndCredentials wcm:action="add" wcm:keyValue="2"><Path>E:\viostor\w11\amd64</Path></PathAndCredentials>
                <PathAndCredentials wcm:action="add" wcm:keyValue="3"><Path>F:\viostor\w11\amd64</Path></PathAndCredentials>
                <PathAndCredentials wcm:action="add" wcm:keyValue="4"><Path>D:\NetKVM\w11\amd64</Path></PathAndCredentials>
                <PathAndCredentials wcm:action="add" wcm:keyValue="5"><Path>E:\NetKVM\w11\amd64</Path></PathAndCredentials>
                <PathAndCredentials wcm:action="add" wcm:keyValue="6"><Path>F:\NetKVM\w11\amd64</Path></PathAndCredentials>
            </DriverPaths>
        </component>
        <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS">
            <SetupUILanguage><UILanguage>en-US</UILanguage></SetupUILanguage>
            <InputLocale>en-US</InputLocale><SystemLocale>en-US</SystemLocale><UILanguage>en-US</UILanguage><UserLocale>en-US</UserLocale>
        </component>
        <component name="Microsoft-Windows-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
            <RunSynchronous>
                <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add"><Order>2</Order><Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassRAMCheck /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
            </RunSynchronous>
            <DiskConfiguration>
                <Disk wcm:action="add">
                    <DiskID>0</DiskID><WillWipeDisk>true</WillWipeDisk>
                    <CreatePartitions>
                        <CreatePartition wcm:action="add"><Order>1</Order><Type>EFI</Type><Size>100</Size></CreatePartition>
                        <CreatePartition wcm:action="add"><Order>2</Order><Type>MSR</Type><Size>16</Size></CreatePartition>
                        <CreatePartition wcm:action="add"><Order>3</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition>
                    </CreatePartitions>
                    <ModifyPartitions>
                        <ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Format>FAT32</Format><Label>System</Label></ModifyPartition>
                        <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>3</PartitionID><Letter>C</Letter><Format>NTFS</Format><Label>WiseOS</Label></ModifyPartition>
                    </ModifyPartitions>
                </Disk>
            </DiskConfiguration>
            <ImageInstall>
                <OSImage>
                    <InstallFrom><MetaData wcm:action="add"><Key>/IMAGE/NAME</Key><Value>Windows 11 Pro</Value></MetaData></InstallFrom>
                    <InstallTo><DiskID>0</DiskID><PartitionID>3</PartitionID></InstallTo>
                </OSImage>
            </ImageInstall>
            <UserData><AcceptEula>true</AcceptEula><FullName>$SAFE_XML_USER</FullName><Organization>WiseLinux</Organization></UserData>
        </component>
    </settings>
    <settings pass="specialize">
        <component name="Microsoft-Windows-Deployment" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
            <RunSynchronous>
                <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg add "HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection" /v AllowTelemetry /t REG_DWORD /d 0 /f</Path></RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add"><Order>2</Order><Path>sc config DiagTrack start= disabled</Path></RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add"><Order>3</Order><Path>sc config SysMain start= disabled</Path></RunSynchronousCommand>
            </RunSynchronous>
        </component>
    </settings>
    <settings pass="oobeSystem">
        <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
            <OOBE><HideEULAPage>true</HideEULAPage><HideLocalAccountScreen>true</HideLocalAccountScreen><HideOEMRegistrationScreen>true</HideOEMRegistrationScreen><HideOnlineAccountScreens>true</HideOnlineAccountScreens><HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE><ProtectYourPC>3</ProtectYourPC></OOBE>
            <UserAccounts><LocalAccounts><LocalAccount wcm:action="add"><Name>$SAFE_XML_USER</Name><Group>Administrators</Group><Password><Value></Value><PlainText>true</PlainText></Password></LocalAccount></LocalAccounts></UserAccounts>
            <AutoLogon><Enabled>true</Enabled><Username>$SAFE_XML_USER</Username><Password><Value></Value><PlainText>true</PlainText></Password></AutoLogon>
            <FirstLogonCommands>
                <SynchronousCommand wcm:action="add">
                    <Order>1</Order>
                    <CommandLine>powershell -ExecutionPolicy Bypass -Command "Get-Volume | Where-Object {\$_.FileSystemLabel -eq 'WISE_DEBLOAT' -and \$_.DriveLetter} | ForEach-Object { &amp; ([string]\$_.DriveLetter + ':\wise_console.ps1') }"</CommandLine>
                </SynchronousCommand>
            </FirstLogonCommands>
        </component>
    </settings>
</unattend>
EOF

"$ISO_TOOL" -o "$OUTPUT_ISO" -J -r -V "WISE_DEBLOAT" "$WORK_DIR"
echo "[+] SUCCESS: Zero-Touch Console ISO created for '$REAL_USER' (Profile: $PROFILE)!"