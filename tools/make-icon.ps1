# Draws the 1024x1024 app icon (opaque, no alpha - iOS requirement).
# Vela's 3D visualizer sphere glowing behind a "V" whose two strokes are audio waveforms
# (rows of equalizer bars running along each arm). Red-to-purple on black.
# Run from the repo root:  powershell -File tools\make-icon.ps1
# Note: use 0.0 / 1.0 literals with [Math]::Max/Min - an integer 0 picks the int overload and rounds.
Add-Type -AssemblyName System.Drawing

$size = 1024
$dir = Join-Path $PSScriptRoot '..\Resources\Assets.xcassets\AppIcon.appiconset'
$out = Join-Path (Resolve-Path $dir).Path 'icon-1024.png'

$bmp = New-Object System.Drawing.Bitmap($size, $size, [System.Drawing.Imaging.PixelFormat]::Format24bppRgb)
$g = [System.Drawing.Graphics]::FromImage($bmp)
$g.SmoothingMode = 'AntiAlias'
$g.Clear([System.Drawing.Color]::Black)

$red = @(235, 45, 70)
$purple = @(150, 105, 255)
function Mix([double]$t, [double]$bright, [double]$alpha) {
    $t = [Math]::Max(0.0, [Math]::Min(1.0, $t))
    $c = for ($k = 0; $k -lt 3; $k++) { [int][Math]::Min(255.0, ($red[$k] + ($purple[$k] - $red[$k]) * $t) * $bright) }
    [System.Drawing.Color]::FromArgb([int]([Math]::Max(0.0, [Math]::Min(255.0, $alpha * 255))), $c[0], $c[1], $c[2])
}

$cx = 512.0; $cy = 490.0

# ---- Core glow ----
$coreR = 360.0
$path = New-Object System.Drawing.Drawing2D.GraphicsPath
$path.AddEllipse([float]($cx - $coreR), [float]($cy - $coreR), [float]($coreR * 2), [float]($coreR * 2))
$pgb = New-Object System.Drawing.Drawing2D.PathGradientBrush($path)
$pgb.CenterColor = (Mix 0.55 0.8 0.45)
$pgb.SurroundColors = @([System.Drawing.Color]::FromArgb(0, 0, 0, 0))
$g.FillPath($pgb, $path)

# ---- Sphere of points (background) ----
$count = 760
$sphereR = 300.0
$sDist = $sphereR * 3.6
$spin = 0.6
$sTilt = 0.3
$golden = [Math]::PI * (3 - [Math]::Sqrt(5))
$dots = for ($i = 0; $i -lt $count; $i++) {
    $yu = 1 - ($i + 0.5) / $count * 2
    $rr = [Math]::Sqrt([Math]::Max(0.0, 1 - $yu * $yu))
    $phi = $golden * $i
    $x = [Math]::Cos($phi) * $rr; $z = [Math]::Sin($phi) * $rr
    $r = $sphereR * (0.94 + 0.08 * (1 - $yu * $yu))
    $xr = $x * [Math]::Cos($spin) + $z * [Math]::Sin($spin)
    $zr = -$x * [Math]::Sin($spin) + $z * [Math]::Cos($spin)
    $yr = $yu * [Math]::Cos($sTilt) - $zr * [Math]::Sin($sTilt)
    $zt = $yu * [Math]::Sin($sTilt) + $zr * [Math]::Cos($sTilt)
    $s = $sDist / ($sDist + $zt * $r)
    [pscustomobject]@{ X = $cx + $xr * $r * $s; Y = $cy - $yr * $r * $s; D = $zt; S = $s; T = (1 - $yr) / 2 }
}
foreach ($d in ($dots | Sort-Object { -$_.D })) {
    $front = (1 - $d.D) / 2
    $rad = 4.2 * $d.S
    # Dimmer than before: the sphere is the backdrop, the V is the subject.
    $brush = New-Object System.Drawing.SolidBrush((Mix $d.T (0.45 + 0.45 * $front) (0.10 + 0.5 * $front)))
    $g.FillEllipse($brush, [float]($d.X - $rad), [float]($d.Y - $rad), [float]($rad * 2), [float]($rad * 2))
    $brush.Dispose()
}

# ---- The V: upright equalizer bars whose centres follow the V ----
$top = 262.0; $bottom = 772.0; $halfWidth = 270.0
$perArm = 10
$step = $halfWidth / $perArm
$columns = @()
for ($i = -$perArm; $i -le $perArm; $i++) {
    $x = $cx + $i * $step
    $f = [Math]::Abs($i) / $perArm              # 0 at the point, 1 at the outer tips
    $y = $bottom - ($bottom - $top) * $f        # centre on the V line
    $phase = if ($i -lt 0) { 0.4 } else { 1.9 }
    $wave = 0.4 + 0.6 * [Math]::Abs([Math]::Sin([Math]::Abs($i) * 1.05 + $phase))
    $half = 26 + 46 * $wave
    $columns += ,@($x, $y, $half, $f)
}
foreach ($c in $columns) {
    $x = $c[0]; $y = $c[1]; $half = $c[2]; $f = $c[3]
    $tcol = 1.0 - $f                            # colour: red at the tips, purple at the point
    $glow = New-Object System.Drawing.Pen((Mix $tcol 1.0 0.16), 38)
    $glow.StartCap = 'Round'; $glow.EndCap = 'Round'
    $g.DrawLine($glow, [float]$x, [float]($y - $half), [float]$x, [float]($y + $half))
    $pen = New-Object System.Drawing.Pen((Mix $tcol 1.0 1.0), 16)
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    $g.DrawLine($pen, [float]$x, [float]($y - $half), [float]$x, [float]($y + $half))
    $glow.Dispose(); $pen.Dispose()
}
$g.Dispose()
$bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output "Wrote $out"
