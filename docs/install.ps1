# SnowPals Windows one-line installer (no extra runtime or SmartScreen download warning)
# Usage: irm https://juhee200.github.io/snow-pals/install.ps1 | iex
$ErrorActionPreference = "Stop"

$Repo   = "juhee200/snow-pals"
$ApiUrl = "https://api.github.com/repos/$Repo/releases/latest"

Write-Host "SnowPals installation starting... (Windows x64)" -ForegroundColor Cyan

# Ensure TLS 1.2 on older Windows 10 PowerShell 5.1 hosts
try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
} catch {}

# 1. Query latest GitHub Release
$headers = @{ "Accept" = "application/vnd.github+json"; "User-Agent" = "SnowPals-Installer" }
$release = Invoke-RestMethod -Uri $ApiUrl -Headers $headers
$tag     = $release.tag_name
$asset   = $release.assets | Where-Object { $_.name -like "*.exe" } | Select-Object -First 1

if (-not $asset -or -not $asset.browser_download_url) {
    throw "Could not find a Windows .exe asset in the latest release."
}

$installDir = Join-Path $env:LOCALAPPDATA "SnowPals"
$targetExe  = Join-Path $installDir "SnowPals.exe"
$tempExe    = Join-Path $installDir "SnowPals.download.exe"

New-Item -ItemType Directory -Force -Path $installDir | Out-Null

# 2. Download standalone .exe directly via PowerShell (no browser Zone.Identifier)
Write-Host "Downloading SnowPals $tag..." -ForegroundColor Cyan
Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tempExe -UseBasicParsing

# 3. Stop running instance if present and swap binary
Get-Process -ErrorAction SilentlyContinue | Where-Object { $_.ProcessName -like "SnowPals*" } | ForEach-Object {
    try { Stop-Process -Id $_.Id -Force -ErrorAction SilentlyContinue } catch {}
}
Start-Sleep -Milliseconds 300

Move-Item -Force -LiteralPath $tempExe -Destination $targetExe
try { Unblock-File -LiteralPath $targetExe -ErrorAction SilentlyContinue } catch {}

# 4. Create Start Menu shortcut so users can launch SnowPals from Windows Search
try {
    $startMenuDir = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs"
    $shortcutPath = Join-Path $startMenuDir "SnowPals.lnk"
    $wsh = New-Object -ComObject WScript.Shell
    $sc  = $wsh.CreateShortcut($shortcutPath)
    $sc.TargetPath       = $targetExe
    $sc.WorkingDirectory = $installDir
    $sc.IconLocation     = "$targetExe,0"
    $sc.Description      = "SnowPals - Falling Snow & Walking Desktop Pals"
    $sc.Save()
} catch {}

# 5. Launch SnowPals immediately
Write-Host "Installed to $targetExe ($tag)! Launching SnowPals..." -ForegroundColor Green
Start-Process -FilePath $targetExe
