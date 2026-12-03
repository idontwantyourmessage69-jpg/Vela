# Draws the 1024x1024 app icon (opaque, no alpha - iOS requirement).
# Original mark: a broken ring around an angular "V", white + one red accent on black.
# Run from the repo root:  powershell -File tools\make-icon.ps1
Add-Type -AssemblyName System.Drawing

$size = 1024
$dir = Join-Path $PSScriptRoot '..\Resources\Assets.xcassets\AppIcon.appiconset'
$out = Join-Path (Resolve-Path $dir).Path 'icon-1024.png'

$bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = 'AntiAlias'
$g.Clear([System.Drawing.Color]::Black)

$whiteC = [System.Drawing.Color]::FromArgb(240, 240, 240)
$accentC = [System.Drawing.Color]::FromArgb(230, 40, 55)
$white = New-Object System.Drawing.SolidBrush($whiteC)
$accent = New-Object System.Drawing.SolidBrush($accentC)

function New-Points([double[]]$xy) {
    $pts = @()
    for ($i = 0; $i -lt $xy.Length; $i += 2) { $pts += New-Object System.Drawing.PointF($xy[$i], $xy[$i + 1]) }
    return [System.Drawing.PointF[]]$pts
}

# Ring, open at the top (gap centred on 270 degrees).
$ringPen = New-Object System.Drawing.Pen($whiteC, 34)
$ringPen.StartCap = 'Flat'; $ringPen.EndCap = 'Flat'
$r = 330
$g.DrawArc($ringPen, (512 - $r), (512 - $r), (2 * $r), (2 * $r), 300, 300)

# Angular V: left arm white, right arm accent, meeting at a sharp point.
$g.FillPolygon($white,  (New-Points @(318,300, 420,300, 512,590, 512,730)))
$g.FillPolygon($accent, (New-Points @(706,300, 604,300, 512,590, 512,730)))

# Small accent diamond sitting in the ring's gap.
$g.FillPolygon($accent, (New-Points @(512,150, 540,182, 512,214, 484,182)))

$g.Dispose()
$bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output "Wrote $out"
