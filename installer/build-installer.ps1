#Requires -Version 5.1
<#
.SYNOPSIS
    Builds PulseRate and packages it into a per-user NSIS installer.
.DESCRIPTION
    Reads the version from package.blood, builds pulserate-ui.exe (unless
    -SkipAppBuild), then runs makensis on installer\pulserate.nsi to produce
    dist\PulseRate-Setup-<version>.exe. Requires NSIS 3.x (e.g. winget install
    NSIS.NSIS); pass -NsisDir if makensis.exe is not on PATH / in Program Files.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\installer\build-installer.ps1
#>
param(
    [switch]$SkipAppBuild,
    [string]$NsisDir
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot

Push-Location $root
try {
    $pkg = Get-Content (Join-Path $root 'package.blood') -Raw
    if ($pkg -notmatch 'version:\s*"([^"]+)"') {
        throw 'Could not read version from package.blood'
    }
    $version = $Matches[1]

    if (-not $SkipAppBuild) {
        if (-not (Get-Command blood -ErrorAction SilentlyContinue)) {
            throw 'blood not found on PATH. Run .\setup.ps1 first or pass -SkipAppBuild.'
        }
        blood build pulserate.main -o pulserate-ui.exe
        if ($LASTEXITCODE -ne 0) { throw "blood build failed ($LASTEXITCODE)" }
    }
    if (-not (Test-Path (Join-Path $root 'pulserate-ui.exe'))) {
        throw 'pulserate-ui.exe missing. Build it first: blood build pulserate.main -o pulserate-ui.exe'
    }

    $candidates = @()
    if ($NsisDir) { $candidates += (Join-Path $NsisDir 'makensis.exe') }
    $cmd = Get-Command makensis -ErrorAction SilentlyContinue
    if ($cmd) { $candidates += $cmd.Source }
    $candidates += @(
        (Join-Path ${env:ProgramFiles(x86)} 'NSIS\makensis.exe'),
        (Join-Path $env:ProgramFiles 'NSIS\makensis.exe')
    )
    $makensis = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
    if (-not $makensis) {
        throw 'makensis.exe not found. Install NSIS 3.x (winget install NSIS.NSIS) or pass -NsisDir.'
    }

    New-Item -ItemType Directory -Force (Join-Path $root 'dist') | Out-Null
    & $makensis "/DAPP_VERSION=$version" (Join-Path $root 'installer\pulserate.nsi')
    if ($LASTEXITCODE -ne 0) { throw "makensis failed ($LASTEXITCODE)" }

    $out = Join-Path $root "dist\PulseRate-Setup-$version.exe"
    if (-not (Test-Path $out)) { throw "Installer not produced: $out" }
    $size = [math]::Round((Get-Item $out).Length / 1MB, 2)
    Write-Host "Built $out ($size MB)"
} finally {
    Pop-Location
}
