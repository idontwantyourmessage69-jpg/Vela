# Draws a 1024x1024 app icon (opaque, no alpha - iOS requirement): the "Bold V",
# five thick rounded equalizer bars stepping down to a point, on black, with a soft glow.
# Run from the repo root:  powershell -File tools\make-icon.ps1   (draws the main icon)
# tools\make-theme-icons.ps1 calls it for every alternate icon with:
#   -Stops    colours of a gradient across the whole V (one colour = solid)
#   -Direction vertical | horizontal | diagonal   (gradient direction)
#   -Bars     five colours, one per bar (multi-colour styles; overrides -Stops)
#   -Out / -Size
# Note: use 0.0 / 1.0 literals with [Math]::Max/Min - an integer 0 picks the int overload and rounds.
param(
    [object[]]$Stops = @(@(242, 64, 77), @(158, 115, 255)),
    [string]$Direction = 'vertical',
    [object[]]$Bars = @(),
    [string]$Out = '',
    [int]$Size = 1024
)
Add-Type -AssemblyName System.Drawing

$size = 1024
if (-not $Out) {
    $dir = Join-Path $PSScriptRoot '..\Resources\Assets.xcassets\AppIcon.appiconset'
    $Out = Join-Path (Resolve-Path $dir).Path 'icon-1024.png'
}

$bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = 'AntiAlias'
$g.Clear([System.Drawing.Color]::Black)

function Col($rgb, [double]$alpha = 1.0) {
    [System.Drawing.Color]::FromArgb([int]([Math]::Max(0.0, [Math]::Min(255.0, $alpha * 255))), [int]$rgb[0], [int]$rgb[1], [int]$rgb[2])
}

# Colour of the gradient at t (0..1).
function Sample([double]$t) {
    if ($Stops.Count -eq 1) { return $Stops[0] }
    $t = [Math]::Max(0.0, [Math]::Min(1.0, $t))
    $pos = $t * ($Stops.Count - 1)
    $i = [Math]::Min($Stops.Count - 2, [int][Math]::Floor($pos))
    $f = $pos - $i
    $a = $Stops[$i]; $b = $Stops[$i + 1]
    @(0, 1, 2 | ForEach-Object { $a[$_] + ($b[$_] - $a[$_]) * $f })
}

function RoundedBar([double]$x, [double]$y, [double]$w, [double]$h) {
    $p = New-Object System.Drawing.Drawing2D.GraphicsPath
    $r = $w   # fully rounded ends
    $p.AddArc([float]$x, [float]$y, [float]$r, [float]$r, 180, 180)
    $p.AddArc([float]$x, [float]($y + $h - $r), [float]$r, [float]$r, 0, 180)
    $p.CloseFigure()
    $p
}

# Geometry (from the 100-unit sketch, x10.24): bars 92 wide, 348 tall, 118 apart, stepping 123 down.
$barW = 94.0; $barH = 350.0; $gap = 118.0
$xs = @(225.0, 343.0, 465.0, 587.0, 705.0)
$ys = @(212.0, 335.0, 458.0, 335.0, 212.0)
$left = $xs[0]; $right = $xs[4] + $barW; $top = $ys[0]; $bottom = $ys[2] + $barH

# Where each bar sits along the gradient (for the glow colour).
function T([double]$x, [double]$y) {
    switch ($Direction) {
        'horizontal' { ($x - $left) / ($right - $left) }
        'diagonal'   { (($x - $left) / ($right - $left) + ($y - $top) / ($bottom - $top)) / 2 }
        default      { ($y - $top) / ($bottom - $top) }
    }
}

# One brush for the whole V (gradient), unless each bar has its own colour.
$shared = $null
if ($Bars.Count -eq 0 -and $Stops.Count -gt 1) {
    $p1 = New-Object System.Drawing.PointF([float]$left, [float]$top)
    $p2 = switch ($Direction) {
        'horizontal' { New-Object System.Drawing.PointF([float]$right, [float]$top) }
        'diagonal'   { New-Object System.Drawing.PointF([float]$right, [float]$bottom) }
        default      { New-Object System.Drawing.PointF([float]$left, [float]$bottom) }
    }
    $shared = New-Object System.Drawing.Drawing2D.LinearGradientBrush($p1, $p2, (Col $Stops[0]), (Col $Stops[-1]))
    $blend = New-Object System.Drawing.Drawing2D.ColorBlend($Stops.Count)
    $blend.Colors = [System.Drawing.Color[]]@($Stops | ForEach-Object { Col $_ })
    $blend.Positions = [float[]]@(0..($Stops.Count - 1) | ForEach-Object { $_ / ($Stops.Count - 1) })
    $shared.InterpolationColors = $blend
    $shared.WrapMode = 'TileFlipXY'
}

for ($i = 0; $i -lt 5; $i++) {
    $x = $xs[$i]; $y = $ys[$i]
    $glowRGB = if ($Bars.Count -eq 5) { $Bars[$i] } else { Sample (T ($x + $barW / 2) ($y + $barH / 2)) }

    # Soft glow: a few widening, fading copies behind the bar.
    # Many faint layers so the glow fades smoothly instead of in rings.
    for ($grow = 60; $grow -ge 4; $grow -= 4) {
        $k = @($grow, (0.028 * (1 - $grow / 64.0) + 0.006))
        $glow = RoundedBar ($x - $grow) ($y - $grow) ($barW + 2 * $grow) ($barH + 2 * $grow)
        $brush = New-Object System.Drawing.SolidBrush((Col $glowRGB $k[1]))
        $g.FillPath($brush, $glow); $brush.Dispose(); $glow.Dispose()
    }

    $bar = RoundedBar $x $y $barW $barH
    if ($Bars.Count -eq 5) {
        $brush = New-Object System.Drawing.SolidBrush((Col $Bars[$i]))
        $g.FillPath($brush, $bar); $brush.Dispose()
    } elseif ($shared) {
        $g.FillPath($shared, $bar)
    } else {
        $brush = New-Object System.Drawing.SolidBrush((Col $Stops[0]))
        $g.FillPath($brush, $bar); $brush.Dispose()
    }
    $bar.Dispose()
}
if ($shared) { $shared.Dispose() }
$g.Dispose()

if ($Size -ne 1024) {
    $small = New-Object System.Drawing.Bitmap($Size, $Size, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
    $gs = [System.Drawing.Graphics]::FromImage($small)
    $gs.InterpolationMode = 'HighQualityBicubic'
    $gs.DrawImage($bmp, 0, 0, $Size, $Size)
    $gs.Dispose()
    $bmp.Dispose()
    $bmp = $small
}
$bmp.Save($Out, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output "Wrote $Out"
