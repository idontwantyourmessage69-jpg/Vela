# Renders the alternate app icons (one per colour theme) plus small previews for the picker.
# Run from the repo root:  powershell -File tools\make-theme-icons.ps1
# Colours must match AppTheme in Sources/Music/Models.swift (tip = Watch accent, point = Listen accent).
$themes = [ordered]@{
    'Vela'   = @(@(242, 64, 77),  @(158, 115, 255))
    'Ocean'  = @(@(0, 200, 220),  @(80, 130, 255))
    'Sunset' = @(@(255, 140, 50), @(240, 70, 150))
    'Forest' = @(@(70, 205, 120), @(30, 175, 195))
    'Gold'   = @(@(255, 196, 70), @(255, 125, 45))
    'Mono'   = @(@(235, 235, 235), @(150, 150, 165))
    'Aurora'   = @(@(80, 230, 160),  @(150, 95, 255))
    'Cherry'   = @(@(255, 125, 175), @(235, 45, 85))
    'Midnight' = @(@(95, 155, 255),  @(125, 90, 255))
    'Lava'     = @(@(255, 110, 40),  @(215, 30, 60))
    'Lavender' = @(@(205, 170, 255), @(255, 140, 205))
    'Mint'     = @(@(140, 245, 205), @(40, 200, 175))
}
$assets = (Resolve-Path (Join-Path $PSScriptRoot '..\Resources\Assets.xcassets')).Path
$script = Join-Path $PSScriptRoot 'make-icon.ps1'

foreach ($name in $themes.Keys) {
    $tip = $themes[$name][0]; $point = $themes[$name][1]

    # Alternate app icon (the Vela theme uses the main AppIcon).
    if ($name -ne 'Vela') {
        $iconSet = Join-Path $assets "AppIcon-$name.appiconset"
        New-Item -ItemType Directory -Force $iconSet | Out-Null
        & $script -Tip $tip -Point $point -Out (Join-Path $iconSet 'icon-1024.png') | Out-Null
        Set-Content -Path (Join-Path $iconSet 'Contents.json') -Encoding ascii -Value @"
{
  "images" : [
    { "filename" : "icon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"@
    }

    # Preview for the in-app picker.
    $preview = Join-Path $assets "IconPreview-$name.imageset"
    New-Item -ItemType Directory -Force $preview | Out-Null
    & $script -Tip $tip -Point $point -Out (Join-Path $preview 'preview.png') -Size 180 | Out-Null
    Set-Content -Path (Join-Path $preview 'Contents.json') -Encoding ascii -Value @"
{
  "images" : [ { "filename" : "preview.png", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"@
    Write-Output "Rendered $name"
}
