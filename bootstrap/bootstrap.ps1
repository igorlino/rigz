<#
.SYNOPSIS
  Fresh Windows 10/11 host bootstrap for wtoolz. Idempotent; run from an elevated PowerShell.
.DESCRIPTION
  Enables WSL2, installs the newest Ubuntu LTS distro (or -Distro), installs core winget apps, installs
  the MesloLGS NF font for Powerlevel10k, and writes a baseline %UserProfile%\.wslconfig. When a reboot
  is pending, the distro install is scheduled for the next sign-in. Afterwards, inside Ubuntu:
  git clone this repo, then run `bash modules/tool-wsl/wsl.sh -b`, `exec zsh`, `just setup`, `rigz doctor`.
#>
param(
    [string]$Distro = '',
    [string[]]$Apps = @('gerardog.gsudo', 'Microsoft.WindowsTerminal', 'Microsoft.VisualStudioCode',
                        'AgileBits.1Password', 'AgileBits.1Password.CLI', 'Docker.DockerDesktop'),
    [switch]$SkipApps,
    [switch]$SkipFonts,
    [string]$NetworkingMode = ''
)

$ErrorActionPreference = 'Stop'
function Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "  [ok]   $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  [warn] $m" -ForegroundColor Yellow }
# wsl.exe prints UTF-16; strip NULs. Local 'Continue' keeps PS 5.1 from throwing on redirected stderr.
function Invoke-Wsl { $ErrorActionPreference = 'Continue'; (& wsl.exe @args 2>$null) -replace "`0", '' }
function Get-WslDistros { Invoke-Wsl -l -q | ForEach-Object { $_.Trim() } | Where-Object { $_ } }
# Newest even-year Ubuntu-XX.04 offered by `wsl --list --online`; falls back when the catalog is unreachable.
function Resolve-UbuntuLts {
    $lts = foreach ($l in (Invoke-Wsl --list --online)) {
        if ($l -match '^\s*\*?\s*(Ubuntu-(\d{2})\.04)\s' -and [int]$Matches[2] % 2 -eq 0) { $Matches[1] }
    }
    $best = $lts | Sort-Object { [version]($_ -replace '^Ubuntu-', '') } -Descending | Select-Object -First 1
    if ($best) { $best } else { 'Ubuntu-26.04' }
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) { throw 'Run from an elevated (Administrator) PowerShell.' }

Step 'Checking Windows build and virtualization'
$build = [Environment]::OSVersion.Version.Build
if ($build -lt 19041) { throw "Windows build $build is too old for WSL2 (need 19041+)." }
if ($build -ge 22000) { Ok "Windows 11 (build $build)" } else { Warn "Windows 10 (build $build); Windows 11 is recommended. Win11-only .wslconfig keys will be skipped." }
$cs = Get-CimInstance Win32_ComputerSystem
if (-not ($cs.HypervisorPresent -or (Get-CimInstance Win32_Processor | Select-Object -First 1).VirtualizationFirmwareEnabled)) {
    Warn 'Hardware virtualization looks disabled. Enable Intel VT-x / AMD-V (SVM) in BIOS/UEFI before WSL2 will start.'
}

Step 'Enabling WSL2 platform'
$rebootPending = $false
foreach ($f in 'Microsoft-Windows-Subsystem-Linux', 'VirtualMachinePlatform') {
    $state = (Get-WindowsOptionalFeature -Online -FeatureName $f).State
    if ($state -ne 'Enabled') {
        Enable-WindowsOptionalFeature -Online -FeatureName $f -NoRestart | Out-Null
        $rebootPending = $true
        Warn "$f enabled; a reboot is required before the distro can start."
    } else { Ok "$f enabled" }
}
Invoke-Wsl --update | Out-Null
Invoke-Wsl --set-default-version 2 | Out-Null

if (-not $Distro) { $Distro = Resolve-UbuntuLts }
Step "Ensuring WSL distro $Distro"
if ((Get-WslDistros) -contains $Distro) {
    Ok "$Distro already installed"
} else {
    if (-not $rebootPending) {
        & wsl.exe --install -d $Distro --no-launch
        $code = $LASTEXITCODE
    }
    if (-not $rebootPending -and $code -eq 0 -and ((Get-WslDistros) -contains $Distro)) {
        Ok "$Distro installed; launch it once from Windows Terminal to create your Linux user"
    } else {
        # wsl --install -d fails or registers nothing until the WSL platform is active, so retry at next sign-in.
        $cmd = "wsl.exe --install -d $Distro"
        $runOnce = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'
        if (-not (Test-Path $runOnce)) { New-Item -Path $runOnce | Out-Null }
        New-ItemProperty -Path $runOnce -Name 'wtoolz-wsl-distro' -Value "powershell.exe -NoProfile -NoExit -Command $cmd" -PropertyType String -Force | Out-Null
        if ($rebootPending) { Warn "$Distro needs a reboot first; it installs at next sign-in (create your Linux user there)." }
        else { Warn "$Distro not registered (wsl exit $code); retrying at next sign-in, or run now: $cmd" }
    }
}

Step 'Writing baseline .wslconfig (existing file is kept)'
$cfg = Join-Path $env:USERPROFILE '.wslconfig'
if (Test-Path $cfg) {
    Ok ".wslconfig exists ($cfg); add missing keys later with: rigz tool wsl -w"
} else {
    $lines = @('[wsl2]', 'localhostForwarding=true')
    if ($NetworkingMode -and $build -ge 22000) { $lines += "networkingMode=$NetworkingMode" }
    if ($build -ge 22000) { $lines += @('', '[experimental]', 'autoMemoryReclaim=gradual', 'sparseVhd=true') }
    Set-Content -Path $cfg -Value $lines -Encoding ascii
    Ok "Wrote $cfg"
}

if (-not $SkipApps) {
    Step 'Installing core apps with winget'
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        Warn 'winget.exe missing. Install "App Installer" from the Microsoft Store, then re-run.'
    } else {
        foreach ($id in $Apps) {
            winget.exe list --id $id -e --accept-source-agreements 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { Ok "$id already installed"; continue }
            winget.exe install --id $id -e --silent --disable-interactivity --accept-source-agreements --accept-package-agreements
            if ($LASTEXITCODE -eq 0) { Ok "$id installed" } else { Warn "$id failed (exit $LASTEXITCODE)" }
        }
    }
}

if (-not $SkipFonts) {
    Step 'Installing MesloLGS NF (Powerlevel10k) for the current user'
    $dir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $key = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Fonts'
    # The four faces: a commit of romkatv/powerlevel10k-media, and the sha256 of each file.
    # modules/tool-omz/data/downloads.json holds the same pins; change both together.
    $fontCommit = '145eb9fbc2f42ee408dacd9b22d8e6e0e553f83d'
    $fontHashes = @{
        'Regular'     = 'd97946186e97f8d7c0139e8983abf40a1d2d086924f2c5dbf1c29bd8f2c6e57d'
        'Bold'        = 'b6c0199cf7c7483c8343ea020658925e6de0aeb318b89908152fcb4d19226003'
        'Italic'      = '6f357bcbe2597704e157a915625928bca38364a89c22a4ac36e7a116dcd392ef'
        'Bold Italic' = '56b4131adecec052c4b324efb818dd326d586dbc316fc68f98f1cae2eb8d1220'
    }
    foreach ($n in 'Regular', 'Bold', 'Italic', 'Bold Italic') {
        $file = Join-Path $dir "MesloLGS NF $n.ttf"
        if (-not (Test-Path $file)) {
            $url = "https://raw.githubusercontent.com/romkatv/powerlevel10k-media/$fontCommit/" + [uri]::EscapeDataString("MesloLGS NF $n.ttf")
            $part = "$file.part"
            Invoke-WebRequest -Uri $url -OutFile $part -UseBasicParsing
            if ((Get-FileHash -Algorithm SHA256 -Path $part).Hash.ToLower() -ne $fontHashes[$n]) {
                Remove-Item -Force $part
                Warn "MesloLGS NF $n does not match its pinned sha256; it was not installed."
                continue
            }
            Move-Item -Force $part $file
        }
        New-ItemProperty -Path $key -Name "MesloLGS NF $n (TrueType)" -Value $file -PropertyType String -Force | Out-Null
    }
    Ok 'MesloLGS NF installed; select it in Windows Terminal (Ubuntu profile > Appearance > Font face)'
}

if ((Get-Command sudo.exe -ErrorAction SilentlyContinue) -and (Get-Command gsudo.exe -ErrorAction SilentlyContinue)) {
    Warn 'Both Windows 11 sudo.exe and gsudo.exe exist; rigz prefers gsudo.exe.'
}

Step 'Manual steps remaining'
@(
    "Reboot if any feature was just enabled; $Distro finishes installing at sign-in. Create your Linux user there.",
    'Inside Ubuntu: git clone this repo to ~/projects/wtoolz, then: bash modules/tool-wsl/wsl.sh -b ; exec zsh ; brew bundle --file modules/apps/data/Brewfile.linux ; just setup ; rigz doctor',
    '1Password > Settings > Developer: enable "Integrate with 1Password CLI" and "Use the SSH agent"; sign in to every account.',
    'Docker Desktop > Settings > Resources > WSL integration: enable your Ubuntu distro.',
    'Restore home data from a backup: rigz tool wsl -R <wtoolz-home-*.tar.gz>',
    'Sign in to Chrome (sync) and restore PowerToys / ShareX / Rainmeter settings from their own backups.'
) | ForEach-Object { Write-Host "  - $_" }
