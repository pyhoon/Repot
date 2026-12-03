<#
.SYNOPSIS
    Mirrors the shared fixture set into the B4A test project's assets.

.DESCRIPTION
    B4A can only read files packaged as assets, so tests/B4A/Files/fixtures
    is a copy of fixtures/. That copy used to be maintained by hand, which
    let it drift: v1.7's field-level formats and an M14 data row never
    reached the test APK, so the B4A suite ran against an older template.

    Run this after changing any fixture, before the emulator gate. Fonts are
    excluded: B4A renders with the system text stack, so bundling the TTFs
    would only bloat the test APK.

    -Check reports drift and exits 1 without writing anything, so CI can
    fail on a stale copy instead of running the suite against old data.

.EXAMPLE
    .\tools\sync-b4a-test-fixtures.ps1

.EXAMPLE
    .\tools\sync-b4a-test-fixtures.ps1 -Check
#>
[CmdletBinding()]
param(
    [switch]$Check
)

$repo = Split-Path -Parent $PSScriptRoot
$source = Join-Path $repo 'fixtures'
$dest = Join-Path $repo 'tests\B4A\Files\fixtures'

if (-not (Test-Path $source)) { throw "Fixtures folder not found: $source" }

# Fonts are test-only inputs for the desktop PDF exporter.
function Test-Excluded([string]$RelativePath) {
    return $RelativePath -like '_fonts*' -or $RelativePath -like '*.ttf'
}

$copied = 0
$drift = New-Object System.Collections.Generic.List[string]

Get-ChildItem $source -Recurse -File | ForEach-Object {
    $relative = $_.FullName.Substring($source.Length + 1)
    if (Test-Excluded $relative) { return }

    $target = Join-Path $dest $relative
    $same = (Test-Path $target) -and
            ((Get-FileHash $_.FullName).Hash -eq (Get-FileHash $target).Hash)

    if (-not $same) {
        $drift.Add($relative)
        if (-not $Check) {
            $parent = Split-Path -Parent $target
            if (-not (Test-Path $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
            Copy-Item -LiteralPath $_.FullName -Destination $target -Force
            $copied++
        }
    }
}

# Stale files in the asset copy that no longer exist in fixtures/.
if (Test-Path $dest) {
    Get-ChildItem $dest -Recurse -File | ForEach-Object {
        $relative = $_.FullName.Substring($dest.Length + 1)
        if (Test-Excluded $relative) { return }
        if (-not (Test-Path (Join-Path $source $relative))) {
            $drift.Add("$relative (stale)")
            if (-not $Check) {
                Remove-Item -LiteralPath $_.FullName -Force
                $copied++
            }
        }
    }
}

if ($Check) {
    if ($drift.Count -gt 0) {
        Write-Host "B4A test fixtures are stale:" -ForegroundColor Red
        $drift | ForEach-Object { Write-Host "  $_" }
        Write-Host "Run tools\sync-b4a-test-fixtures.ps1" -ForegroundColor Yellow
        exit 1
    }
    Write-Host "B4A test fixtures match fixtures/ (fonts excluded)." -ForegroundColor Green
    exit 0
}

if ($copied -eq 0) {
    Write-Host "B4A test fixtures already match fixtures/ (fonts excluded)." -ForegroundColor Green
} else {
    Write-Host "Synced $copied file(s) into tests\B4A\Files\fixtures." -ForegroundColor Green
}
