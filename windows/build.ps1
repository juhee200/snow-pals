param(
    [string]$Version = ""
)

$ErrorActionPreference = "Stop"
$RepoRoot = Resolve-Path (Join-Path $PSScriptRoot "..")
$WinDir   = $PSScriptRoot
$GenDir   = Join-Path $WinDir "gen"
$OutDir   = Join-Path $RepoRoot "build\windows"

if ([string]::IsNullOrWhiteSpace($Version)) {
    $plist = Get-Content (Join-Path $RepoRoot "Info.plist") -Raw
    if ($plist -match "<key>CFBundleShortVersionString</key>\s*<string>([^<]+)</string>") {
        $Version = $Matches[1]
    } else {
        $Version = "1.6.2"
    }
}

New-Item -ItemType Directory -Force -Path $GenDir | Out-Null
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null

# 1. Generate multi-size AppIcon.ico from chiikawa idle PNG (using System.Drawing PNG-in-ICO format)
$icoPath = Join-Path $GenDir "AppIcon.ico"
$srcIconPng = Join-Path $RepoRoot "Resources\Themes\chiikawa\01_chiikawa_idle.png"

Add-Type -AssemblyName System.Drawing
$sizes = @(16, 32, 48, 64, 128, 256)
$pngBlobs = @()

$srcBmp = [System.Drawing.Bitmap]::new($srcIconPng)
foreach ($sz in $sizes) {
    $bmp = [System.Drawing.Bitmap]::new($sz, $sz, [System.Drawing.Imaging.PixelFormat]::Format32bppArgb)
    $g = [System.Drawing.Graphics]::FromImage($bmp)
    $g.InterpolationMode = [System.Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
    $g.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::HighQuality
    $g.Clear([System.Drawing.Color]::Transparent)

    $scale = [Math]::Min(($sz * 0.90) / $srcBmp.Width, ($sz * 0.90) / $srcBmp.Height)
    $dw = [int][Math]::Round($srcBmp.Width * $scale)
    $dh = [int][Math]::Round($srcBmp.Height * $scale)
    $dx = [int][Math]::Floor(($sz - $dw) / 2)
    $dy = [int][Math]::Floor(($sz - $dh) / 2)
    $g.DrawImage($srcBmp, $dx, $dy, $dw, $dh)
    $g.Dispose()

    $ms = [System.IO.MemoryStream]::new()
    $bmp.Save($ms, [System.Drawing.Imaging.ImageFormat]::Png)
    $bmp.Dispose()
    $pngBlobs += ,($sz, $ms.ToArray())
    $ms.Dispose()
}
$srcBmp.Dispose()

$fs = [System.IO.File]::Create($icoPath)
$bw = [System.IO.BinaryWriter]::new($fs)
# ICONDIR header
$bw.Write([uint16]0)
$bw.Write([uint16]1)
$bw.Write([uint16]$pngBlobs.Count)
$offset = 6 + (16 * $pngBlobs.Count)
foreach ($entry in $pngBlobs) {
    $sz = $entry[0]
    $bytes = $entry[1]
    $bw.Write([byte]($(if ($sz -ge 256) { 0 } else { $sz })))
    $bw.Write([byte]($(if ($sz -ge 256) { 0 } else { $sz })))
    $bw.Write([byte]0)
    $bw.Write([byte]0)
    $bw.Write([uint16]1)
    $bw.Write([uint16]32)
    $bw.Write([uint32]$bytes.Length)
    $bw.Write([uint32]$offset)
    $offset += $bytes.Length
}
foreach ($entry in $pngBlobs) {
    $bw.Write($entry[1])
}
$bw.Dispose()
$fs.Dispose()

# 2. Generate EmbeddedResources.h and resources.rc for all PNG assets under Resources/
$resRoot = Join-Path $RepoRoot "Resources"
$pngFiles = Get-ChildItem -Path $resRoot -Recurse -Filter "*.png" | Sort-Object FullName

$hdrLines = @(
    "#pragma once",
    "#include <windows.h>",
    "",
    "#define IDI_APP_ICON 101",
    "inline constexpr wchar_t kAppVersionWide[] = L`"v$Version`";",
    "",
    "struct EmbeddedPngEntry {",
    "    UINT resourceId;",
    "    const wchar_t* relativePath;",
    "};",
    "",
    "inline constexpr EmbeddedPngEntry kEmbeddedPngs[] = {"
)

$rcLines = @(
    "#include <windows.h>",
    "101 ICON `"AppIcon.ico`"",
    "1 24 `"../app.manifest`""
)

$nextId = 200
foreach ($f in $pngFiles) {
    $rel = $f.FullName.Substring($resRoot.Length + 1).Replace("\", "/")
    $absEsc = $f.FullName.Replace("\", "\\")
    $hdrLines += "    { $nextId, L`"$rel`" },"
    $rcLines  += "$nextId RCDATA `"$absEsc`""
    $nextId++
}
$hdrLines += "};"

[System.IO.File]::WriteAllLines((Join-Path $GenDir "EmbeddedResources.h"), $hdrLines, [System.Text.UTF8Encoding]::new($false))
[System.IO.File]::WriteAllLines((Join-Path $GenDir "resources.rc"), $rcLines, [System.Text.UTF8Encoding]::new($false))

# 3. Compile resources & C++ sources with MSVC (static CRT /MT -> zero external DLL dependencies)
Write-Host "[1/2] Compiling Windows resources..."
Push-Location $GenDir
& rc.exe /nologo /fo "resources.res" "resources.rc"
if ($LASTEXITCODE -ne 0) { throw "rc.exe failed" }
Pop-Location

$outExe = Join-Path $OutDir "SnowPals-$Version-win64.exe"
$srcFiles = @(
    (Join-Path $WinDir "src\WindowTracker.cpp"),
    (Join-Path $WinDir "src\SnowScene.cpp"),
    (Join-Path $WinDir "src\Overlay.cpp"),
    (Join-Path $WinDir "src\Updater.cpp"),
    (Join-Path $WinDir "src\main.cpp")
)

Write-Host "[2/2] Compiling SnowPals $Version (x64 Direct2D + DirectComposition)..."
& cl.exe /nologo /std:c++17 /O2 /EHsc /MT /utf-8 /W3 `
    /DUNICODE /D_UNICODE `
    /I"$WinDir\src" /I"$GenDir" `
    @srcFiles `
    (Join-Path $GenDir "resources.res") `
    /Fe:"$outExe" `
    /Fo:"$GenDir\" `
    /link /SUBSYSTEM:WINDOWS `
    user32.lib gdi32.lib shell32.lib ole32.lib dwmapi.lib shcore.lib `
    d3d11.lib dxgi.lib d2d1.lib dcomp.lib windowscodecs.lib advapi32.lib winhttp.lib

if ($LASTEXITCODE -ne 0) { throw "cl.exe failed" }

$hash = (Get-FileHash -Algorithm SHA256 $outExe).Hash.ToLower()
$sizeMb = [Math]::Round((Get-Item $outExe).Length / 1MB, 2)
Write-Host "Done: $outExe ($sizeMb MB)"
Write-Host "SHA256: $hash"
