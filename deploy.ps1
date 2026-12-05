[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$OutDir = Join-Path $RepoRoot 'out'
$WorkerSource = Join-Path $RepoRoot 'bin/medialog_fias_worker.dart'
$WorkerOutput = Join-Path $OutDir 'medialog_fias_worker.exe'
$WorkerReadme = Join-Path $OutDir 'README-worker.md'

function Invoke-Checked {
    param(
        [Parameter(Mandatory = $true)][string]$File,
        [Parameter(Mandatory = $true)][string[]]$Arguments,
        [Parameter(Mandatory = $true)][string]$Step
    )

    Write-Host ''
    Write-Host "==> $Step" -ForegroundColor Cyan
    & $File @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Step '$Step' failed with exit code $LASTEXITCODE."
    }
}

try {
    if ($env:OS -ne 'Windows_NT') {
        throw 'This script builds a Windows EXE and must run on Windows.'
    }

    if (-not (Test-Path -LiteralPath $WorkerSource -PathType Leaf)) {
        throw "Worker source file was not found: $WorkerSource"
    }

    Push-Location $RepoRoot
    try {
        New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

        Invoke-Checked -File 'flutter' -Arguments @('pub', 'get') -Step 'Get dependencies'
        Invoke-Checked -File 'dart' -Arguments @('format', '--output=none', '--set-exit-if-changed', 'bin', 'lib', 'test') -Step 'Check formatting'
        Invoke-Checked -File 'flutter' -Arguments @('analyze') -Step 'Static analysis'
        Invoke-Checked -File 'flutter' -Arguments @('test') -Step 'Run unit tests'

        if (Test-Path -LiteralPath $WorkerOutput) {
            Remove-Item -LiteralPath $WorkerOutput -Force
        }

        Invoke-Checked -File 'dart' -Arguments @('compile', 'exe', $WorkerSource, '-o', $WorkerOutput) -Step 'Build standalone worker'

        if (-not (Test-Path -LiteralPath $WorkerOutput -PathType Leaf)) {
            throw 'Dart build completed without an error, but the EXE file was not found.'
        }

        Write-Host ''
        Write-Host '==> Verify the built EXE' -ForegroundColor Cyan
        & $WorkerOutput '--help'
        if ($LASTEXITCODE -ne 0) {
            throw "The --help check failed with exit code $LASTEXITCODE."
        }

        & $WorkerOutput '--version'
        if ($LASTEXITCODE -ne 0) {
            throw "The --version check failed with exit code $LASTEXITCODE."
        }

        Copy-Item -LiteralPath (Join-Path $RepoRoot 'docs/worker.md') -Destination $WorkerReadme -Force

        $FileInfo = Get-Item -LiteralPath $WorkerOutput
        Write-Host ''
        Write-Host 'Build and deployment completed.' -ForegroundColor Green
        Write-Host "Output directory: $OutDir"
        Write-Host "Executable:       $($FileInfo.FullName)"
        Write-Host "Size:             $([math]::Round($FileInfo.Length / 1MB, 2)) MB"
        Write-Host "Documentation:    $WorkerReadme"
    }
    finally {
        Pop-Location
    }
}
catch {
    Write-Error $_
    exit 1
}
