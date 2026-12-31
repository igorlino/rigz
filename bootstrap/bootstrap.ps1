<#
.SYNOPSIS
  Prepares a new Windows 10 or 11 for rigz in WSL2. It can run again; run it from an elevated PowerShell.
.DESCRIPTION
  Enables WSL2, installs the newest Ubuntu LTS distribution (or -Distro), installs the two Windows
  programs that the first steps need (gsudo and Windows Terminal, or -Apps), installs the MesloLGS NF
  font for Powerlevel10k, and writes a first %UserProfile%\.wslconfig. When a restart is pending, the
  distribution installs at the next sign-in.

  It ends with the steps that are left for you. The first of them runs the bootstrap of rigz inside
  Ubuntu: that installs Homebrew and rigz, and runs rigz setup, which installs the core Windows
  apps of the catalog of rigz. An optional app of the catalog comes later (rigz apps install -k <app>).

  With -Plan it prints what it would do, changes nothing, and needs no elevation.
#>
param(
    [string]$Distro = '',
    [string[]]$Apps = @('gerardog.gsudo', 'Microsoft.WindowsTerminal'),
    [switch]$SkipApps,
    [switch]$SkipFonts,
    [string]$NetworkingMode = '',
    [switch]$Plan
)

$ErrorActionPreference = 'Stop'
function Step($m) { Write-Host "==> $m" -ForegroundColor Cyan }
function Ok($m)   { Write-Host "  [ok]   $m" -ForegroundColor Green }
function Warn($m) { Write-Host "  [warn] $m" -ForegroundColor Yellow }
function Planned($m) { Write-Host "  [plan] would $m" -ForegroundColor Gray }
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

# The values go into commands and into a file: a name is letters, digits, dots and dashes only.
if ($Distro -and $Distro -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { throw "-Distro is not the name of a distribution: $Distro" }
if ($NetworkingMode -notmatch '^[A-Za-z]*$') { throw "-NetworkingMode is not a mode of WSL: $NetworkingMode" }
foreach ($id in $Apps) {
    if ($id -notmatch '^[A-Za-z0-9][A-Za-z0-9.+_-]*$') { throw "-Apps holds a value that is not the id of a winget package: $id" }
}

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $Plan -and -not $isAdmin) { throw 'Run from an elevated (Administrator) PowerShell, or with -Plan to see what it would do.' }
if ($Plan) { Step 'Plan only: nothing is changed' }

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
    $state = ''
    if ($Plan) {
        # Without elevation the state of a feature cannot be read.
        try { $state = [string](Get-WindowsOptionalFeature -Online -FeatureName $f).State } catch { $state = 'unknown' }
    } else {
        $state = [string](Get-WindowsOptionalFeature -Online -FeatureName $f).State
    }
    if ($state -eq 'Enabled') { Ok "$f enabled"; continue }
    if ($Plan) {
        if ($state -eq 'unknown') { Planned "enable $f when it is not enabled (its state needs elevation to read)" }
        else { Planned "enable $f; a restart is needed after it"; $rebootPending = $true }
        continue
    }
    Enable-WindowsOptionalFeature -Online -FeatureName $f -NoRestart | Out-Null
    $rebootPending = $true
    Warn "$f enabled; a restart is required before the distribution can start."
}
if ($Plan) {
    Planned 'update WSL and make version 2 the default (wsl --update, wsl --set-default-version 2)'
} else {
    Invoke-Wsl --update | Out-Null
    Invoke-Wsl --set-default-version 2 | Out-Null
}

if (-not $Distro) { $Distro = Resolve-UbuntuLts }
Step "Ensuring WSL distribution $Distro"
if ((Get-WslDistros) -contains $Distro) {
    Ok "$Distro already installed"
} elseif ($Plan) {
    Planned "install $Distro (wsl --install -d $Distro --no-launch), at the next sign-in when a restart is pending"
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
        New-ItemProperty -Path $runOnce -Name 'rigz-wsl-distro' -Value "powershell.exe -NoProfile -NoExit -Command $cmd" -PropertyType String -Force | Out-Null
        if ($rebootPending) { Warn "$Distro needs a restart first; it installs at next sign-in (create your Linux user there)." }
        else { Warn "$Distro not registered (wsl exit $code); retrying at next sign-in, or run now: $cmd" }
    }
}

Step 'Writing a first .wslconfig (an existing file is kept)'
$cfg = Join-Path $env:USERPROFILE '.wslconfig'
if (Test-Path $cfg) {
    Ok ".wslconfig exists ($cfg); add missing keys later with: rigz tool wsl -w"
} else {
    $lines = @('[wsl2]', 'localhostForwarding=true')
    if ($NetworkingMode -and $build -ge 22000) { $lines += "networkingMode=$NetworkingMode" }
    if ($build -ge 22000) { $lines += @('', '[experimental]', 'autoMemoryReclaim=gradual', 'sparseVhd=true') }
    if ($Plan) {
        Planned "write $cfg with: $(($lines | Where-Object { $_ }) -join ', ')"
    } else {
        Set-Content -Path $cfg -Value $lines -Encoding ascii
        Ok "Wrote $cfg"
    }
}

if (-not $SkipApps) {
    Step 'Installing the Windows programs of the first steps with winget'
    if (-not (Get-Command winget.exe -ErrorAction SilentlyContinue)) {
        Warn 'winget.exe missing. Install "App Installer" from the Microsoft Store, then re-run.'
    } else {
        foreach ($id in $Apps) {
            winget.exe list --id $id -e --accept-source-agreements 2>&1 | Out-Null
            if ($LASTEXITCODE -eq 0) { Ok "$id already installed"; continue }
            if ($Plan) { Planned "install $id with winget"; continue }
            winget.exe install --id $id -e --silent --disable-interactivity --accept-source-agreements --accept-package-agreements
            if ($LASTEXITCODE -eq 0) { Ok "$id installed" } else { Warn "$id failed (exit $LASTEXITCODE)" }
        }
    }
}

if (-not $SkipFonts) {
    Step 'Installing MesloLGS NF (Powerlevel10k) for the current user'
    $dir = Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'
    if (-not $Plan) { New-Item -ItemType Directory -Force -Path $dir | Out-Null }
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
        if ($Plan) {
            if (Test-Path $file) { Ok "MesloLGS NF $n is there" } else { Planned "download MesloLGS NF $n, check its sha256, and register it for this user" }
            continue
        }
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
    if (-not $Plan) { Ok 'MesloLGS NF installed; select it in Windows Terminal (Ubuntu profile > Appearance > Font face)' }
}

if ((Get-Command sudo.exe -ErrorAction SilentlyContinue) -and (Get-Command gsudo.exe -ErrorAction SilentlyContinue)) {
    Warn 'Both Windows 11 sudo.exe and gsudo.exe exist; rigz prefers gsudo.exe.'
}

Step 'Steps left for you'
Write-Host "  1. Restart Windows if a feature was just enabled. $Distro then finishes its install at sign-in; create your Linux user there."
Write-Host '  2. In Ubuntu, run the bootstrap of rigz. It installs Homebrew and rigz, then runs rigz setup, which installs the core Windows apps of the catalog (1Password, Docker Desktop, VS Code and others). Read the file before you run it:'
@(
    'sudo apt-get update && sudo apt-get install -y curl ca-certificates',
    'v="$(curl -fsSLI -o /dev/null -w ''%{url_effective}'' https://github.com/igorlino/rigz/releases/latest)"; v="${v##*/v}"',
    'curl -fsSLO "https://github.com/igorlino/rigz/releases/download/v$v/bootstrap.sh"',
    'curl -fsSLO "https://github.com/igorlino/rigz/releases/download/v$v/rigz-$v-checksums.txt"',
    'sha256sum -c --ignore-missing "rigz-$v-checksums.txt"',
    'bash bootstrap.sh -n     # what it would do',
    'bash bootstrap.sh        # with an overlay: bash bootstrap.sh -o <folder or git address>'
) | ForEach-Object { Write-Host "       $_" }
@(
    '3. Open a new terminal in Ubuntu, then: rigz doctor. It names what is still missing, and what waits for you.',
    '4. The optional Windows apps of the catalog: rigz apps list, then rigz apps install -k <app>.',
    '5. If you use 1Password: in Settings > Developer, enable "Integrate with 1Password CLI" and "Use the SSH agent", and sign in to every account.',
    '6. If you use Docker Desktop: rigz tool docker -a enables its WSL integration for this distribution.',
    '7. To bring the data of an older WSL home: rigz tool wsl -R <archive>, with an archive that rigz tool wsl -B wrote on the old machine.'
) | ForEach-Object { Write-Host "  $_" }
