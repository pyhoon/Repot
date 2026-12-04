<#
.SYNOPSIS
    Verifies the ODT/ODS exports open and convert in LibreOffice.

.DESCRIPTION
    Builds and runs the B4J fixture suite (which emits test-items.odt,
    test-items.ods and typed-cells.ods), then for each file:

      1. opens it with soffice --headless --convert-to pdf and asserts
         exit code 0 and a produced PDF; then
      2. converts it a second time to text (ODT) or CSV (ODS) and asserts
         known values from the invoice survive the round trip, so a file
         that opens but carries no data still fails.

    LibreOffice must be installed (on this machine:
    C:\Program Files\LibreOffice\program\soffice.exe).

    The LibreOffice user profile is created inside the repository
    (.tmp\verify-odf-profile) and removed at the end, so the script works
    even when the default %APPDATA% location is not writable.

.PARAMETER NoBuild
    Reuse the existing test-items.odt / test-items.ods / typed-cells.ods
    instead of rebuilding.

.EXAMPLE
    .\tools\verify-odf.ps1

.EXAMPLE
    .\tools\verify-odf.ps1 -NoBuild
#>
[CmdletBinding()]
param(
    [switch]$NoBuild
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
$objects = Join-Path $root 'tests\B4J\Objects'

# --- Locate soffice ---------------------------------------------------------
$soffice = @(
    (Join-Path $env:ProgramFiles 'LibreOffice\program\soffice.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'LibreOffice\program\soffice.exe'),
    (Join-Path ${env:ProgramFiles} 'LibreOffice\bin\soffice.exe')
) | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $soffice) {
    $cmd = Get-Command 'soffice' -ErrorAction SilentlyContinue
    if ($cmd) { $soffice = $cmd.Source }
}
if (-not $soffice) {
    throw "soffice not found (looked in '$env:ProgramFiles\LibreOffice\program', PATH)"
}

# --- Inputs -----------------------------------------------------------------
$files = @('test-items.odt', 'test-items.ods', 'typed-cells.ods')

# Text a reader must recover from each exported document. This proves
# LibreOffice parsed the data, not merely that a PDF was produced.
$expectations = @{
    'test-items.odt' = @('Description', 'Annual support', 'Consumables pack')
    'test-items.ods' = @('Description', 'Annual support', 'Consumables pack')
    'typed-cells.ods' = @('Amount')
}

foreach ($f in $files) {
    if (-not (Test-Path (Join-Path $objects $f))) {
        throw "$f was not produced at $objects"
    }
}

# --- Build + run fixtures if needed ----------------------------------------
if (-not $NoBuild) {
    Write-Host "=== Building fixture checker ===" -ForegroundColor Cyan
    & (Join-Path $root 'tools\run-fixtures.ps1') | Out-String
    if ($LASTEXITCODE -ne 0) { throw "Fixture suite failed (exit $LASTEXITCODE)" }
    foreach ($f in $files) {
        if (-not (Test-Path (Join-Path $objects $f))) {
            throw "$f was not produced at $objects"
        }
    }
}

# --- Fresh LibreOffice profile + output dirs (inside the workspace) --------
$tmp = Join-Path $root '.tmp'
$profile = Join-Path $tmp 'verify-odf-profile'
$outRoot = Join-Path $tmp 'verify-odf-out'
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Path $profile -Force | Out-Null
New-Item -ItemType Directory -Path $outRoot -Force | Out-Null

$failed = $false

# file:// URL form for the UserInstallation env var (forward slashes).
$profileUrl = 'file:///' + ($profile -replace '\\', '/')

foreach ($f in $files) {
    $src = Join-Path $objects $f
    # test-items.odt and test-items.ods share a basename and LibreOffice
    # names the PDF after the input, so each file needs its own directory
    # keyed by the full file name (extension included).
    $outDir = Join-Path $outRoot $f
    New-Item -ItemType Directory -Path $outDir -Force | Out-Null

    Write-Host "=== Converting $f with LibreOffice headless ===" -ForegroundColor Cyan
    $argList = @('--headless', "-env:UserInstallation=$profileUrl", '--convert-to', 'pdf', '--outdir', $outDir, $src)
    $quotedArgs = ($argList | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $result = & cmd.exe /c "`"$soffice`" $quotedArgs 2>&1"
    $code = $LASTEXITCODE
    if ($code -ne 0) {
        Write-Host "FAILED: $f (LibreOffice exit code $code)" -ForegroundColor Red
        Write-Host ($result | Out-String)
        $failed = $true
        continue
    }
    $pdf = Get-ChildItem -Path $outDir -Filter '*.pdf' -ErrorAction SilentlyContinue
    if (-not $pdf) {
        Write-Host "FAILED: $f (no PDF produced)" -ForegroundColor Red
        $failed = $true
        continue
    }

    # Content check: convert the output a second time to text/CSV and assert
    # the data survives a full LibreOffice parse/write round trip.
    $textDir = Join-Path $outRoot ($f + '-text')
    New-Item -ItemType Directory -Path $textDir -Force | Out-Null
    if ($f -like '*.ods') { $filter = 'csv' } else { $filter = 'txt:Text' }
    $textArgs = @('--headless', "-env:UserInstallation=$profileUrl", '--convert-to', $filter, '--outdir', $textDir, $src)
    $quotedTextArgs = ($textArgs | ForEach-Object { '"' + $_ + '"' }) -join ' '
    $null = & cmd.exe /c "`"$soffice`" $quotedTextArgs 2>&1"
    $textCode = $LASTEXITCODE
    $produced = Get-ChildItem -Path $textDir -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($textCode -ne 0 -or -not $produced) {
        Write-Host "FAILED: $f (text extraction failed, exit $textCode)" -ForegroundColor Red
        $failed = $true
        continue
    }
    $text = Get-Content -Path $produced.FullName -Raw -Encoding UTF8
    $missing = @($expectations[$f] | Where-Object { $text -notmatch [regex]::Escape($_) })
    if ($missing.Count -gt 0) {
        Write-Host "FAILED: $f (text is missing: $($missing -join ', '))" -ForegroundColor Red
        $failed = $true
        continue
    }

    Write-Host ("OK: {0} (PDF {1} bytes; text matched {2} probes)" -f $f, $pdf.Length, $expectations[$f].Count)
}

Write-Host ""
# Release the profile: leftover soffice processes keep .pack files locked.
Get-Process -Name soffice, soffice.bin -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 500
Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue

if ($failed) {
    Write-Host "verify-odf: FAILED" -ForegroundColor Red
    exit 1
} else {
    Write-Host "verify-odf: PASSED" -ForegroundColor Green
    exit 0
}
