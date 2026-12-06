# Package AR Remote Desktop for Windows into:
#   - AR-Remote-Host-<ver>-windows-x64.zip (portable)
#   - AR-Remote-Host-<ver>-windows-x64-setup.exe (Inno Setup installer when ISCC is available)
#   - AR-Remote-Client-<ver>-windows-x64.zip (Flutter Windows Desktop Client when built)
param(
    [string]$Version = ""
)

$ErrorActionPreference = "Stop"
$Root = Resolve-Path (Join-Path $PSScriptRoot "..")
if ([string]::IsNullOrWhiteSpace($Version)) {
    $CargoToml = Get-Content (Join-Path $Root "Cargo.toml") -Raw
    if ($CargoToml -match '(?m)^version\s*=\s*"([^"]+)"') {
        $Version = $Matches[1]
    } else {
        $Version = "0.2.0"
    }
}
$Dist = Join-Path $Root "dist"
New-Item -ItemType Directory -Force -Path $Dist | Out-Null

Set-Location $Root
if (-not (Test-Path "target\release\ar-host-ui.exe") -or -not (Test-Path "target\release\ar-host.exe")) {
    Write-Host "Building ar-host & ar-host-ui (release)..."
    cargo build --release -p ar-host -p ar-host-ui
}

$HostZip = Join-Path $Dist "AR-Remote-Host-$Version-windows-x64.zip"
if (Test-Path $HostZip) { Remove-Item $HostZip -Force }
Compress-Archive -Path "target\release\ar-host-ui.exe","target\release\ar-host.exe" -DestinationPath $HostZip

# Build Inno Setup .exe installer if ISCC is installed (pre-installed on GitHub windows-latest)
$Iscc = Get-Command iscc -ErrorAction SilentlyContinue
if (-not $Iscc -and (Test-Path "C:\Program Files (x86)\Inno Setup 6\ISCC.exe")) {
    $Iscc = Get-Command "C:\Program Files (x86)\Inno Setup 6\ISCC.exe"
}
if ($Iscc) {
    Write-Host "Building Windows installer (.exe) via Inno Setup..."
    & $Iscc.Source "/DAppVersion=$Version" "packaging\windows\ar-remote-host.iss"
} else {
    Write-Host "Inno Setup (iscc) not found; skipping .exe installer (portable .zip created)."
}

# Package Flutter Windows Client if built
$ClientDir = Join-Path $Root "apps\client\build\windows\x64\runner\Release"
if (Test-Path (Join-Path $ClientDir "ar_client.exe")) {
    $ClientZip = Join-Path $Dist "AR-Remote-Client-$Version-windows-x64.zip"
    if (Test-Path $ClientZip) { Remove-Item $ClientZip -Force }
    Compress-Archive -Path "$ClientDir\*" -DestinationPath $ClientZip
}

Write-Host "Windows packages ready in ${Dist}:"
Get-ChildItem $Dist | Format-Table Name, Length
