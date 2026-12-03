# Draws the 1024x1024 app icon (opaque, no alpha - iOS requirement).
# A frozen frame of Vela's 3D visualizer: a sphere of points pushed out by a spectrum,
# circled by a tilted ring of bars. Red-to-purple on black.
# Run from the repo root:  powershell -File tools\make-icon.ps1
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
    $c = for ($k = 0; $k -lt 3; $k++) { [int][Math]::Min(255, ($red[$k] + ($purple[$k] - $red[$k]) * $t) * $bright) }
    [System.Drawing.Color]::FromArgb([int]([Math]::Max(0.0, [Math]::Min(255, $alpha * 255))), $c[0], $c[1], $c[2])
}

# A believable frozen spectrum: strong bass falling toward the treble, with ripples.
$bands = 32
$levels = for ($i = 0; $i -lt $bands; $i++) {
    $x = $i / ($bands - 1)
    [Math]::Max(0.1, [Math]::Min(1.0, 0.22 + 0.75 * [Math]::Exp(-$x * 2.2) + 0.16 * [Math]::Sin($x * 5 * [Math]::PI + 0.8)))
}

$cx = 512.0; $cy = 465.0
$tilt = 0.42

# ---- Ring of bars (projection shared with the app's ring visualizer) ----
$ringR = 365.0
$dist = $ringR * 3.4
$ringY = 175.0   # floor of the ring sits below the sphere's centre
$bars = @()
$barCount = 64
for ($k = 0; $k -lt $barCount; $k++) {
    $th = $k / $barCount * 2 * [Math]::PI
    # Smooth, varied heights around the ring (two overlapping waves), colour sweeping red -> purple -> red.
    $lvl = 0.35 + 0.35 * [Math]::Sin($th * 3 + 0.4) * [Math]::Sin($th * 2 + 1.1) + 0.25 * [Math]::Abs([Math]::Sin($th * 5))
    $lvl = [Math]::Max(0.12, [Math]::Min(1.0, $lvl))
    $x = $ringR * [Math]::Cos($th); $z = $ringR * [Math]::Sin($th)
    $h = 14 + $lvl * 95
    $yb = -$ringY; $yt = -$ringY + $h
    $zb = $z * [Math]::Cos($tilt) - $yb * [Math]::Sin($tilt)
    $sb = $dist / ($dist + $zb)
    $zt2 = $z * [Math]::Cos($tilt) - $yt * [Math]::Sin($tilt)
    $st = $dist / ($dist + $zt2)
    $bars += [pscustomobject]@{
        BX = $cx + $x * $sb; BY = $cy - ($yb * [Math]::Cos($tilt) + $z * [Math]::Sin($tilt)) * $sb
        TX = $cx + $x * $st; TY = $cy - ($yt * [Math]::Cos($tilt) + $z * [Math]::Sin($tilt)) * $st
        D = $zb; S = $sb; L = $lvl; T = (1 + [Math]::Cos($th - 0.9)) / 2
    }
}

function Draw-Bar($b) {
    $near = [Math]::Max(0.0, [Math]::Min(1.0, ($b.S - 0.78) / 0.42))
    $w = 9 * $b.S
    $glow = New-Object System.Drawing.Pen((Mix $b.T 1 (0.06 + 0.10 * $near)), ($w * 2.8))
    $glow.StartCap = 'Round'; $glow.EndCap = 'Round'
    $g.DrawLine($glow, [float]$b.BX, [float]$b.BY, [float]$b.TX, [float]$b.TY)
    $pen = New-Object System.Drawing.Pen((Mix $b.T (0.6 + 0.4 * $b.L) (0.35 + 0.65 * $near)), $w)
    $pen.StartCap = 'Round'; $pen.EndCap = 'Round'
    $g.DrawLine($pen, [float]$b.BX, [float]$b.BY, [float]$b.TX, [float]$b.TY)
    $glow.Dispose(); $pen.Dispose()
}

$far = $bars | Where-Object { $_.D -gt 0 } | Sort-Object { -$_.D }
$near = $bars | Where-Object { $_.D -le 0 } | Sort-Object { -$_.D }

foreach ($b in $far) { Draw-Bar $b }

# ---- Core glow ----
$coreR = 300.0
$path = New-Object System.Drawing.Drawing2D.GraphicsPath
$path.AddEllipse([float]($cx - $coreR), [float]($cy - 60 - $coreR), [float]($coreR * 2), [float]($coreR * 2))
$pgb = New-Object System.Drawing.Drawing2D.PathGradientBrush($path)
$pgb.CenterColor = (Mix 0.55 0.9 0.55)
$pgb.SurroundColors = @([System.Drawing.Color]::FromArgb(0, 0, 0, 0))
$g.FillPath($pgb, $path)

# ---- Sphere of points ----
$count = 700
$sphereR = 230.0
$sDist = $sphereR * 3.6
$spin = 0.6
$sTilt = 0.3
$golden = [Math]::PI * (3 - [Math]::Sqrt(5))
$dots = for ($i = 0; $i -lt $count; $i++) {
    $yu = 1 - ($i + 0.5) / $count * 2
    $rr = [Math]::Sqrt([Math]::Max(0.0, 1 - $yu * $yu))
    $phi = $golden * $i
    $x = [Math]::Cos($phi) * $rr; $z = [Math]::Sin($phi) * $rr
    $band = [Math]::Min($bands - 1, [int]([Math]::Abs($yu) * ($bands - 1)))
    $lvl = $levels[$band]
    # Gentle swell at the equator (bass) so it stays a clean globe.
    $r = $sphereR * (0.94 + 0.08 * (1 - $yu * $yu))
    $xr = $x * [Math]::Cos($spin) + $z * [Math]::Sin($spin)
    $zr = -$x * [Math]::Sin($spin) + $z * [Math]::Cos($spin)
    $yr = $yu * [Math]::Cos($sTilt) - $zr * [Math]::Sin($sTilt)
    $zt = $yu * [Math]::Sin($sTilt) + $zr * [Math]::Cos($sTilt)
    $s = $sDist / ($sDist + $zt * $r)
    # Colour runs top (red) to bottom (purple) so the gradient reads smoothly at small sizes.
    [pscustomobject]@{ X = $cx + $xr * $r * $s; Y = $cy - 60 - $yr * $r * $s; D = $zt; S = $s; L = $lvl; T = (1 - $yr) / 2 }
}
foreach ($d in ($dots | Sort-Object { -$_.D })) {
    $front = (1 - $d.D) / 2
    $rad = 4.6 * $d.S * (0.8 + $d.L * 0.5)
    $brush = New-Object System.Drawing.SolidBrush((Mix $d.T (0.5 + 0.5 * $front) (0.15 + 0.85 * $front)))
    $g.FillEllipse($brush, [float]($d.X - $rad), [float]($d.Y - $rad), [float]($rad * 2), [float]($rad * 2))
    $brush.Dispose()
}

foreach ($b in $near) { Draw-Bar $b }

$g.Dispose()
$bmp.Save($out, [System.Drawing.Imaging.ImageFormat]::Png)
$bmp.Dispose()
Write-Output "Wrote $out"
