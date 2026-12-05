# Renders every app icon (Bold V) plus small previews for the in-app icon picker.
# Run from the repo root:  powershell -File tools\make-theme-icons.ps1
# Must match AppIconStyle in Sources/IconPicker.swift, and the alternate icon list in project.yml
# (ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES).
#   Theme icons: gradient from the theme's Watch accent (top) to its Listen accent (point);
#                colours must match AppTheme in Sources/Music/Models.swift.
#   Solid / Multi-colour (one colour per bar) / Gradient styles.

$styles = [ordered]@{
    # name           = @{ Stops = ...; Direction = ...; Bars = ... }
    'Vela'      = @{ Stops = @(@(242, 64, 77), @(158, 115, 255)) }
    'Ocean'     = @{ Stops = @(@(0, 200, 220), @(80, 130, 255)) }
    'Sunset'    = @{ Stops = @(@(255, 140, 50), @(240, 70, 150)) }
    'Forest'    = @{ Stops = @(@(70, 205, 120), @(30, 175, 195)) }
    'Gold'      = @{ Stops = @(@(255, 196, 70), @(255, 125, 45)) }
    'Mono'      = @{ Stops = @(@(235, 235, 235), @(150, 150, 165)) }
    'Aurora'    = @{ Stops = @(@(80, 230, 160), @(150, 95, 255)) }
    'Cherry'    = @{ Stops = @(@(255, 125, 175), @(235, 45, 85)) }
    'Midnight'  = @{ Stops = @(@(95, 155, 255), @(125, 90, 255)) }
    'Lava'      = @{ Stops = @(@(255, 110, 40), @(215, 30, 60)) }
    'Lavender'  = @{ Stops = @(@(205, 170, 255), @(255, 140, 205)) }
    'Mint'      = @{ Stops = @(@(140, 245, 205), @(40, 200, 175)) }

    'Ruby'      = @{ Stops = @(, @(242, 64, 77)) }
    'Snow'      = @{ Stops = @(, @(240, 240, 245)) }
    'Violet'    = @{ Stops = @(, @(158, 115, 255)) }
    'Sky'       = @{ Stops = @(, @(70, 170, 255)) }
    'Lime'      = @{ Stops = @(, @(130, 230, 90)) }
    'Amber'     = @{ Stops = @(, @(255, 190, 60)) }

    'Rainbow'   = @{ Bars = @(@(255, 70, 70), @(255, 165, 50), @(255, 225, 70), @(80, 220, 120), @(80, 150, 255)) }
    'Neon'      = @{ Bars = @(@(255, 60, 200), @(180, 80, 255), @(80, 120, 255), @(40, 220, 255), @(60, 255, 170)) }
    'Pastel'    = @{ Bars = @(@(255, 170, 190), @(255, 210, 160), @(250, 240, 170), @(170, 230, 200), @(170, 200, 255)) }
    'Fire'      = @{ Bars = @(@(255, 220, 80), @(255, 140, 40), @(235, 50, 40), @(255, 140, 40), @(255, 220, 80)) }
    'Ice'       = @{ Bars = @(@(230, 250, 255), @(140, 220, 255), @(60, 140, 255), @(140, 220, 255), @(230, 250, 255)) }
    'Retro'     = @{ Bars = @(@(70, 200, 190), @(240, 200, 80), @(240, 140, 60), @(220, 80, 70), @(150, 80, 150)) }

    'Synthwave' = @{ Stops = @(@(255, 80, 200), @(120, 80, 255), @(40, 200, 255)); Direction = 'vertical' }
    'Sunrise'   = @{ Stops = @(@(255, 220, 90), @(255, 130, 60), @(240, 60, 120)); Direction = 'diagonal' }
    'Northern'  = @{ Stops = @(@(60, 240, 160), @(40, 190, 255), @(170, 90, 255)); Direction = 'horizontal' }
    'Candy'     = @{ Stops = @(@(255, 120, 200), @(140, 200, 255)); Direction = 'horizontal' }
    'Ember'     = @{ Stops = @(@(255, 210, 90), @(230, 40, 40)); Direction = 'vertical' }
    'Deep Sea'  = @{ Stops = @(@(60, 240, 230), @(30, 90, 220)); Direction = 'vertical' }
}

$assets = (Resolve-Path (Join-Path $PSScriptRoot '..\Resources\Assets.xcassets')).Path
$script = Join-Path $PSScriptRoot 'make-icon.ps1'
$iconJson = @"
{
  "images" : [
    { "filename" : "icon-1024.png", "idiom" : "universal", "platform" : "ios", "size" : "1024x1024" }
  ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"@
$previewJson = @"
{
  "images" : [ { "filename" : "preview.png", "idiom" : "universal" } ],
  "info" : { "author" : "xcode", "version" : 1 }
}
"@

foreach ($name in $styles.Keys) {
    $style = $styles[$name]
    $id = $name -replace ' ', ''
    $opts = @{}
    if ($style.Stops) { $opts.Stops = $style.Stops }
    if ($style.Bars) { $opts.Bars = $style.Bars }
    if ($style.Direction) { $opts.Direction = $style.Direction }

    # The Vela style is the main AppIcon; the rest are alternate icons.
    $iconSet = if ($name -eq 'Vela') { Join-Path $assets 'AppIcon.appiconset' } else { Join-Path $assets "AppIcon-$id.appiconset" }
    New-Item -ItemType Directory -Force $iconSet | Out-Null
    & $script @opts -Out (Join-Path $iconSet 'icon-1024.png') | Out-Null
    if ($name -ne 'Vela') { Set-Content -Path (Join-Path $iconSet 'Contents.json') -Encoding ascii -Value $iconJson }

    $preview = Join-Path $assets "IconPreview-$id.imageset"
    New-Item -ItemType Directory -Force $preview | Out-Null
    & $script @opts -Out (Join-Path $preview 'preview.png') -Size 180 | Out-Null
    Set-Content -Path (Join-Path $preview 'Contents.json') -Encoding ascii -Value $previewJson
    Write-Output "Rendered $name"
}

# The alternate icon names for project.yml.
($styles.Keys | Where-Object { $_ -ne 'Vela' } | ForEach-Object { 'AppIcon-' + ($_ -replace ' ', '') }) -join ' '
