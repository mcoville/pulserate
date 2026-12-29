#Requires -Version 5.1
<#
.SYNOPSIS
    One-command PulseRate build setup for Windows x64.
.DESCRIPTION
    Installs the pinned toolchain (Blood 0.0.26, portable LLVM 23.1.7) per-user
    if missing, then builds pulserate-ui.exe. Safe to re-run.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\setup.ps1
#>
$ErrorActionPreference = 'Stop'

$BloodVer = '0.0.26'
$LlvmVer = '23.1.7'
$LlvmDir = Join-Path $env:LOCALAPPDATA "Programs\LLVM\clang+llvm-$LlvmVer-x86_64-pc-windows-msvc\bin"

if (-not (Get-Command blood -ErrorAction SilentlyContinue)) {
    Write-Host "Installing Blood $BloodVer ..."
    $installer = Join-Path $env:TEMP "blood-install-$BloodVer.ps1"
    Invoke-WebRequest -Uri 'https://blood-lang.org/install.ps1' -OutFile $installer
    & powershell -ExecutionPolicy Bypass -File $installer -Version $BloodVer
    $env:Path = "$env:LOCALAPPDATA\Programs\Blood\bin;$env:Path"
}

if (-not (Test-Path (Join-Path $LlvmDir 'clang.exe'))) {
    Write-Host "Installing portable LLVM $LlvmVer ..."
    $zip = Join-Path $env:TEMP "clang+llvm-$LlvmVer-x86_64-pc-windows-msvc.zip"
    Invoke-WebRequest -Uri "https://github.com/llvm/llvm-project/releases/download/llvmorg-$LlvmVer/clang+llvm-$LlvmVer-x86_64-pc-windows-msvc.zip" -OutFile $zip
    $dest = Join-Path $env:LOCALAPPDATA 'Programs\LLVM'
    New-Item -ItemType Directory -Force -Path $dest | Out-Null
    Expand-Archive -Path $zip -DestinationPath $dest -Force
}
$env:Path = "$LlvmDir;$env:Path"

# Ensure user PATH persists both toolchains for future shells.
$userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
foreach ($entry in @("$env:LOCALAPPDATA\Programs\Blood\bin", $LlvmDir)) {
    if (($userPath -split ';') -notcontains $entry) {
        $userPath = ($userPath.TrimEnd(';') + ';' + $entry)
    }
}
[Environment]::SetEnvironmentVariable('Path', $userPath, 'User')

Write-Host "Blood: $(blood --version)"
blood build pulserate.main -o pulserate-ui.exe
Write-Host "Built pulserate-ui.exe — run it, or use DEMO mode with no server at all."
