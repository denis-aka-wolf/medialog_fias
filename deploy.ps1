[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$RepoRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$OutDir = Join-Path $RepoRoot 'out'
$BundleDir = Join-Path $OutDir 'bundle'
$WorkerSource = Join-Path $RepoRoot 'bin/medialog_fias_worker.dart'
$WorkerOutput = Join-Path $BundleDir 'bin/medialog_fias_worker.exe'
$WorkerReadme = Join-Path $BundleDir 'README-worker.md'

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
        Invoke-Checked -File 'dart' -Arguments @('format', 'bin', 'lib', 'test') -Step 'Format Dart source files'
        Invoke-Checked -File 'flutter' -Arguments @('analyze') -Step 'Static analysis'
        Invoke-Checked -File 'flutter' -Arguments @('test') -Step 'Run unit tests'

        if (Test-Path -LiteralPath $BundleDir) {
            Remove-Item -LiteralPath $BundleDir -Recurse -Force
        }

        Invoke-Checked -File 'dart' -Arguments @(
            'build',
            'cli',
            "--target=$WorkerSource",
            "--output=$OutDir"
        ) -Step 'Build standalone worker bundle'

        if (-not (Test-Path -LiteralPath $WorkerOutput -PathType Leaf)) {
            throw "Dart build completed without an error, but the worker EXE was not found: $WorkerOutput"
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
        Write-Host "Output directory: $BundleDir"
        Write-Host "Executable:       $($FileInfo.FullName)"
        Write-Host "Size:             $([math]::Round($FileInfo.Length / 1MB, 2)) MB"
        Write-Host "Documentation:    $WorkerReadme"
        Write-Host 'Keep the complete bundle directory: the worker may require native DLL files from bundle/lib.'
    }
    finally {
        Pop-Location
    }
}
catch {
    Write-Error $_
    exit 1
}
