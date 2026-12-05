# Build AR Remote Desktop Host (CLI + native Neobrutalism GUI) on Windows 10/11
$ErrorActionPreference = "Stop"

Set-Location (Join-Path $PSScriptRoot "..")
Write-Host "Building ar-host & ar-host-ui (release) for Windows..."
cargo build --release -p ar-host -p ar-host-ui

Write-Host "Built Windows Host binaries:"
Get-Item target\release\ar-host.exe, target\release\ar-host-ui.exe | Format-Table Name, Length
