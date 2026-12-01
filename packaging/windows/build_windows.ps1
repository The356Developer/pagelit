# Pagelit Windows Release & Installer Builder
Write-Host "========================================" -ForegroundColor Cyan
Write-Host "    Pagelit Windows Builder (x64)       " -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

$ErrorActionPreference = "Stop"
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot "..\..")).Path
$ReleaseDir = Join-Path $RepoRoot "build\windows\x64\runner\Release"
$DownloadsDir = Join-Path $RepoRoot "docs\downloads"

# Step 1: Flutter Release Build
Write-Host "[1/3] Building Flutter Windows Release..." -ForegroundColor Yellow
Set-Location $RepoRoot
flutter build windows --release
if ($LASTEXITCODE -ne 0) {
    Write-Host "Flutter build failed!" -ForegroundColor Red
    exit 1
}

if (!(Test-Path $DownloadsDir)) {
    New-Item -ItemType Directory -Path $DownloadsDir -Force | Out-Null
}

# Step 2: Portable ZIP archive
Write-Host "[2/3] Creating portable ZIP archive..." -ForegroundColor Yellow
$ZipPath = Join-Path $DownloadsDir "pagelit-windows-x64.zip"
if (Test-Path $ZipPath) {
    Remove-Item $ZipPath -Force
}
Compress-Archive -Path (Join-Path $ReleaseDir "*") -DestinationPath $ZipPath -CompressionLevel Optimal
Write-Host "Portable ZIP created: $ZipPath" -ForegroundColor Green

# Step 3: Inno Setup Installer (.exe)
Write-Host "[3/3] Checking for Inno Setup Compiler..." -ForegroundColor Yellow
$isccPaths = @(
    "C:\Program Files (x86)\Inno Setup 6\ISCC.exe",
    "C:\Program Files\Inno Setup 6\ISCC.exe",
    (Join-Path $env:LOCALAPPDATA "Programs\Inno Setup 6\ISCC.exe"),
    (Get-Command iscc -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)
)

$iscc = $isccPaths | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1

if ($iscc) {
    Write-Host "Compiling setup wizard with Inno Setup..." -ForegroundColor Green
    & $iscc (Join-Path $PSScriptRoot "installer.iss")
    if ($LASTEXITCODE -ne 0) {
        Write-Host "Inno Setup compilation failed!" -ForegroundColor Red
        exit 1
    }
    Write-Host "Installer created: $DownloadsDir\Pagelit-Setup-x64.exe" -ForegroundColor Green
} else {
    Write-Host "Inno Setup (ISCC.exe) not found. Portable ZIP is ready at $ZipPath." -ForegroundColor Yellow
}
