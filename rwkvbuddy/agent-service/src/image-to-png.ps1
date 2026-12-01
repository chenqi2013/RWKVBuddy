param(
    [Parameter(Mandatory=$true)][string]$SourcePath,
    [Parameter(Mandatory=$true)][string]$OutputPath
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
Add-Type -AssemblyName System.Drawing
$image = [Drawing.Image]::FromFile($SourcePath)
try {
    if ([double]$image.Width * $image.Height -gt 100000000) { throw 'Image exceeds 100 megapixels' }
    $frames = [Drawing.Imaging.FrameDimension]::new($image.FrameDimensionsList[0])
    $pages = $image.GetFrameCount($frames)
    $scale = [Math]::Min(1, 4000 / [double][Math]::Max($image.Width, $image.Height))
    $width = [Math]::Max(1, [int][Math]::Round($image.Width * $scale))
    $height = [Math]::Max(1, [int][Math]::Round($image.Height * $scale))
    $bitmap = [Drawing.Bitmap]::new($width, $height)
    try {
        $graphics = [Drawing.Graphics]::FromImage($bitmap)
        try {
            $graphics.Clear([Drawing.Color]::White)
            $graphics.InterpolationMode = [Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $graphics.DrawImage($image, 0, 0, $width, $height)
        } finally { $graphics.Dispose() }
        $bitmap.Save($OutputPath, [Drawing.Imaging.ImageFormat]::Png)
    } finally { $bitmap.Dispose() }
    @{ width = $width; height = $height; pages = $pages; scaled = ($scale -lt 1) } | ConvertTo-Json -Compress
} finally { $image.Dispose() }
