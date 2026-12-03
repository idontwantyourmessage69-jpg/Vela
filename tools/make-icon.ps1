# Draws the 1024x1024 app icon (opaque, no alpha - iOS requirement).
# Run from the repo root:  powershell -File tools\make-icon.ps1
Add-Type -AssemblyName System.Drawing

$size = 1024
$out = Join-Path $PSScriptRoot '..\Resources\Assets.xcassets\AppIcon.appiconset\icon-1024.png'

$bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = 'AntiAlias'

# Background: red (Watch) to purple (Listen) diagonal gradient.
# Brush rect overshoots the canvas so GDI+ doesn't leave a dark 1px seam at the edges.
$rect = New-Object System.Drawing.Rectangle(-4, -4, ($size + 8), ($size + 8))
$bg = New-Object System.Drawing.Drawing2D.LinearGradientBrush($rect,
    [System.Drawing.Color]::FromArgb(242, 64, 77),
    [System.Drawing.Color]::FromArgb(96, 60, 230), 45.0)
$g.FillRectangle($bg, $rect)

$white = New-Object System.Drawing.SolidBrush([System.Drawing.Color]::White)

# Play triangle, slightly left of centre.
$tri = [System.Drawing.PointF[]]@(
    (New-Object System.Drawing.PointF(230, 300)),
    (New-Object System.Drawing.PointF(230, 724)),
    (New-Object System.Drawing.PointF(580, 512))
)
$g.FillPolygon($white, $tri)

# Two sound-wave arcs to the right, sharing a centre at (600, 512).
$pen = New-Object System.Drawing.Pen([System.Drawing.Color]::White, 44)
$pen.StartCap = 'Round'; $pen.EndCap = 'Round'
$g.DrawArc($pen, 460, 372, 280, 280, -45, 90)
$g.DrawArc($pen, 380, 292, 440, 440, -45, 90)

$g.Dispose()
$bmp.Save((Resolve-Path (Split-Path $out)).Path + '\icon-1024.png', [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output "Wrote $out"
