param(
    [string]$ApiUrl = "https://ruvo-test.hostless.app",
    [string]$DeviceId = "",
    [switch]$SkipTests
)

$ErrorActionPreference = "Stop"
$RepoRoot = Split-Path -Parent $PSScriptRoot
$AppDir = Join-Path $RepoRoot "mobile\black_delivery_app"
$ReleaseDir = Join-Path $RepoRoot "releases"

if (-not $ApiUrl.StartsWith("https://")) {
    throw "ApiUrl must start with https:// (got: $ApiUrl)"
}

$pubspec = Get-Content (Join-Path $AppDir "pubspec.yaml") -Raw
if ($pubspec -match "version:\s*([^\s]+)") {
    $Version = $Matches[1]
} else {
    throw "Could not read version from pubspec.yaml"
}

Write-Host "=== RUVO Release Builder ($Version) -> $ApiUrl ===" -ForegroundColor Cyan

Push-Location $AppDir
try {
    if (-not $SkipTests) {
        Write-Host "[1/5] Running flutter analyze..." -ForegroundColor Yellow
        flutter analyze --no-pub
        if ($LASTEXITCODE -ne 0) { throw "Release step failed with exit code $LASTEXITCODE." }
        Write-Host "[2/5] Running flutter test..." -ForegroundColor Yellow
        flutter test --no-pub
        if ($LASTEXITCODE -ne 0) { throw "Release step failed with exit code $LASTEXITCODE." }
    }

    Write-Host "[3/5] Building RUVO Rider (driver) APK..." -ForegroundColor Yellow
    flutter build apk --release --flavor driver --dart-define="RUVO_API_URL=$ApiUrl" --no-pub
    if ($LASTEXITCODE -ne 0) { throw "Release step failed with exit code $LASTEXITCODE." }

    Write-Host "[4/5] Building RUVO Order (customer) APK..." -ForegroundColor Yellow
    flutter build apk --release --flavor customer --dart-define="RUVO_API_URL=$ApiUrl" --no-pub
    if ($LASTEXITCODE -ne 0) { throw "Release step failed with exit code $LASTEXITCODE." }

    New-Item -ItemType Directory -Force -Path $ReleaseDir | Out-Null
    $RiderApk = Join-Path $ReleaseDir "RUVO-Rider-$Version.apk"
    $OrderApk = Join-Path $ReleaseDir "RUVO-Order-$Version.apk"
    Copy-Item "build\app\outputs\flutter-apk\app-driver-release.apk" $RiderApk -Force
    Copy-Item "build\app\outputs\flutter-apk\app-customer-release.apk" $OrderApk -Force

    if ($DeviceId -ne "") {
        Write-Host "Installing both APKs onto device $DeviceId..." -ForegroundColor Yellow
        adb -s $DeviceId install -r $RiderApk
        if ($LASTEXITCODE -ne 0) { throw "Release step failed with exit code $LASTEXITCODE." }
        adb -s $DeviceId install -r $OrderApk
        if ($LASTEXITCODE -ne 0) { throw "Release step failed with exit code $LASTEXITCODE." }
    }
} finally {
    Pop-Location
}

Write-Host "[5/5] Running live smoke test against $ApiUrl..." -ForegroundColor Yellow
python (Join-Path $PSScriptRoot "smoke_test.py") $ApiUrl
if ($LASTEXITCODE -ne 0) { throw "Release step failed with exit code $LASTEXITCODE." }
Write-Host "=== DONE: $RiderApk & $OrderApk ===" -ForegroundColor Green
