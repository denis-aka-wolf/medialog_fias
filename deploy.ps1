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
        throw "Шаг '$Step' завершился с кодом $LASTEXITCODE."
    }
}

try {
    if ($env:OS -ne 'Windows_NT') {
        throw 'Этот скрипт предназначен для сборки Windows EXE и должен запускаться в Windows.'
    }

    if (-not (Test-Path -LiteralPath $WorkerSource -PathType Leaf)) {
        throw "Не найден исходный файл worker: $WorkerSource"
    }

    Push-Location $RepoRoot
    try {
        New-Item -ItemType Directory -Path $OutDir -Force | Out-Null

        Invoke-Checked -File 'flutter' -Arguments @('pub', 'get') -Step 'Получение зависимостей'
        Invoke-Checked -File 'dart' -Arguments @('format', '--output=none', '--set-exit-if-changed', 'bin', 'lib', 'test') -Step 'Проверка форматирования'
        Invoke-Checked -File 'flutter' -Arguments @('analyze') -Step 'Статический анализ'
        Invoke-Checked -File 'flutter' -Arguments @('test') -Step 'Модульные тесты'

        if (Test-Path -LiteralPath $WorkerOutput) {
            Remove-Item -LiteralPath $WorkerOutput -Force
        }

        Invoke-Checked -File 'dart' -Arguments @('compile', 'exe', $WorkerSource, '-o', $WorkerOutput) -Step 'Сборка автономного worker'

        if (-not (Test-Path -LiteralPath $WorkerOutput -PathType Leaf)) {
            throw 'Dart завершил сборку без ошибки, но EXE-файл не найден.'
        }

        Write-Host ''
        Write-Host '==> Проверка собранного EXE' -ForegroundColor Cyan
        & $WorkerOutput '--help'
        if ($LASTEXITCODE -ne 0) {
            throw "Проверка --help завершилась с кодом $LASTEXITCODE."
        }

        & $WorkerOutput '--version'
        if ($LASTEXITCODE -ne 0) {
            throw "Проверка --version завершилась с кодом $LASTEXITCODE."
        }

        Copy-Item -LiteralPath (Join-Path $RepoRoot 'docs/worker.md') -Destination $WorkerReadme -Force

        $FileInfo = Get-Item -LiteralPath $WorkerOutput
        Write-Host ''
        Write-Host 'Сборка и деплой завершены.' -ForegroundColor Green
        Write-Host "Каталог: $OutDir"
        Write-Host "Файл:    $($FileInfo.FullName)"
        Write-Host "Размер:  $([math]::Round($FileInfo.Length / 1MB, 2)) МБ"
        Write-Host "Документ: $WorkerReadme"
    }
    finally {
        Pop-Location
    }
}
catch {
    Write-Error $_
    exit 1
}
