# All user text is data from a UTF-8 JSON file. Nothing is evaluated or used as a path.
$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Drawing
$spec=Get-Content -LiteralPath 'layout.json' -Raw -Encoding UTF8 | ConvertFrom-Json
$art=[Drawing.Image]::FromFile((Join-Path (Get-Location) 'art.png'))
$w=$art.Width*2
$h=$art.Height*2
$variants=@($spec.variants)
$format=[Drawing.StringFormat]::new()
$format.Alignment='Center'
$format.LineAlignment='Center'
$format.FormatFlags='NoWrap'
$format.Trimming='None'

function New-PosterCanvas($bmp) {
  $canvas=[Drawing.Graphics]::FromImage($bmp)
  $canvas.SmoothingMode='AntiAlias'
  $canvas.InterpolationMode='HighQualityBicubic'
  $canvas.TextRenderingHint='AntiAliasGridFit'
  return $canvas
}
function Draw-PosterText([string]$text,$x,$y,$width,$height,$size,$color,$bold) {
  if(!$text){return}
  $style=if($bold){[Drawing.FontStyle]::Bold}else{[Drawing.FontStyle]::Regular}
  $brush=[Drawing.SolidBrush]::new([Drawing.ColorTranslator]::FromHtml($color))
  $rect=[Drawing.RectangleF]::new($x,$y,$width,$height)
  try {
    do {
      $font=[Drawing.Font]::new($family,[float]$size,$style,[Drawing.GraphicsUnit]::Pixel)
      $m=$g.MeasureString($text,$font)
      if($m.Width -le $width -and $m.Height -le $height){break}
      $font.Dispose()
      $size=[Math]::Floor($size*0.94)
      if($size -lt 14){throw 'Poster text is too long for the selected canvas'}
    }while($true)
    $g.DrawString($text,$font,$brush,$rect,$format)
  }finally{$brush.Dispose();if($font){$font.Dispose()}}
}
function Draw-PosterCard($x,$y,$width,$height) {
  $path=[Drawing.Drawing2D.GraphicsPath]::new()
  $d=[Math]::Min(42.0,$height*0.42)
  $path.AddArc([float]$x,$y,$d,$d,180,90)
  $path.AddArc([float]($x+$width-$d),$y,$d,$d,270,90)
  $path.AddArc([float]($x+$width-$d),($y+$height-$d),$d,$d,0,90)
  $path.AddArc([float]$x,($y+$height-$d),$d,$d,90,90)
  $path.CloseFigure()
  $fill=[Drawing.Drawing2D.LinearGradientBrush]::new($path.GetBounds(),[Drawing.Color]::FromArgb(220,56,48,62),[Drawing.Color]::FromArgb(232,18,17,26),90.0)
  $stroke=[Drawing.Pen]::new([Drawing.Color]::FromArgb(145,238,204,194),2)
  $g.FillPath($fill,$path)
  $g.DrawPath($stroke,$path)
  $path.Dispose();$fill.Dispose();$stroke.Dispose()
}
function Draw-PosterIcon($x,$y,$size,$index) {
  $save=$g.Save()
  $g.TranslateTransform($x,$y)
  $g.ScaleTransform($size/48,$size/48)
  $pen=[Drawing.Pen]::new([Drawing.ColorTranslator]::FromHtml('#F9C9B7'),2.5)
  if($index -eq 0){
    $g.DrawEllipse($pen,5,5,38,38);$g.DrawEllipse($pen,15,15,18,18)
  }elseif($index -eq 1){
    $g.DrawPolygon($pen,[Drawing.Point[]]@([Drawing.Point]::new(3,17),[Drawing.Point]::new(24,6),[Drawing.Point]::new(45,17),[Drawing.Point]::new(24,28)))
    foreach($a in 24,32){$g.DrawLine($pen,3,$a,24,($a+11));$g.DrawLine($pen,24,($a+11),45,$a)}
  }else{
    $g.DrawLine($pen,27,4,10,27);$g.DrawLine($pen,10,27,36,21);$g.DrawLine($pen,36,21,19,44)
  }
  $pen.Dispose();$g.Restore($save)
}
function Draw-PosterFade($top,$height,$first,$last){
  $rect=[Drawing.Rectangle]::new(0,$top,$w,$height)
  $fill=[Drawing.Drawing2D.LinearGradientBrush]::new($rect,[Drawing.Color]::FromArgb($first,9,8,16),[Drawing.Color]::FromArgb($last,9,8,16),90.0)
  # Avoid sampling the wrapped opaque edge at the transparent end.
  if($first -eq 0){$rect.Y+=2}
  $rect.Height-=2
  $g.FillRectangle($fill,$rect);$fill.Dispose()
}
$families=@{ja='Yu Gothic';ko='Malgun Gothic';zh='Microsoft YaHei';th='Tahoma'}
for($i=0;$i -lt $variants.Count;$i++){
  $v=$variants[$i]
  $family=$families[$v.lang]
  if(!$family){$family='Segoe UI'}
  $bmp=[Drawing.Bitmap]::new($w,$h)
  $g=New-PosterCanvas $bmp
  try{
    $g.Clear([Drawing.Color]::FromArgb(10,9,16))
    $g.DrawImage($art,[Drawing.Rectangle]::new(0,0,$w,$h))
    if($v.title -or $v.tagline){
      Draw-PosterFade 0 ($h*.32) 250 0
      Draw-PosterText $v.title ($w*.045) ($h*.014) ($w*.91) ($h*.103) ($h*.076) '#FFFFFF' $true
      Draw-PosterText $v.tagline ($w*.06) ($h*.115) ($w*.88) ($h*.052) ($h*.031) '#FFE4D7' $false
    }
    $n=@($v.points).Count
    if($v.price -or $v.spec -or $n){Draw-PosterFade ($h*.65) ($h*.35) 0 254}
    $x=$w*.052
    $span=$w-2*$x
    if($v.price -or $v.spec){
      $y=if($n){$h*.76}else{$h*.85}
      $bh=$h*.109
      Draw-PosterCard $x $y $span $bh
      $half=if($v.price -and $v.spec){$span/2}else{$span}
      if($half -lt $span){
        $line=[Drawing.Pen]::new([Drawing.Color]::FromArgb(95,255,235,225),2)
        $g.DrawLine($line,($w/2),($y+$bh*.2),($w/2),($y+$bh*.8));$line.Dispose()
      }
      Draw-PosterText $v.price ($x+18) $y ($half-36) $bh ($h*.058) '#FFD6C3' $true
      Draw-PosterText $v.spec ($w-$x-$half+18) $y ($half-36) $bh ($h*.035) '#FFFFFF' $true
    }
    if($n){
      $space=$w*.012
      $cw=($span-($n-1)*$space)/$n
      $ch=$h*.076
      $y=$h*.882
      $sz=[Math]::Min($cw*.134,$ch*.46)
      for($j=0;$j -lt $n;$j++){
        $left=$x+$j*($cw+$space)
        Draw-PosterCard $left $y $cw $ch
        Draw-PosterIcon ($left+$cw*.062) ($y+($ch-$sz)/2) $sz $j
        Draw-PosterText $v.points[$j] ($left+$cw*.087+$sz) $y ($cw*.87-$sz) $ch ($h*.024) '#FFF9F5' $true
      }
    }
    $bmp.Save((Join-Path (Get-Location) "poster-$i.png"),[Drawing.Imaging.ImageFormat]::Png)
  }finally{$g.Dispose();$bmp.Dispose()}
}
$art.Dispose()
if($variants.Count -gt 1){
  $cols=if($variants.Count -eq 4){2}else{[Math]::Min(3,$variants.Count)}
  $rows=[Math]::Ceiling($variants.Count/$cols)
  $pw=800;$ph=[int]($pw*$h/$w)
  $sheet=[Drawing.Bitmap]::new(($cols*($pw+28)+28),($rows*($ph+110)+24))
  $g=New-PosterCanvas $sheet
  $g.Clear([Drawing.Color]::FromArgb(20,20,29))
  $family='Microsoft YaHei'
  for($i=0;$i -lt $variants.Count;$i++){
    $img=[Drawing.Image]::FromFile((Join-Path (Get-Location) "poster-$i.png"))
    $x=28+($i%$cols)*($pw+28);$y=[int]([Math]::Floor($i/$cols)*($ph+110))
    Draw-PosterText $variants[$i].label $x $y $pw 98 46 '#FFFFFF' $true
    $g.DrawImage($img,[Drawing.Rectangle]::new($x,($y+98),$pw,$ph))
    $img.Dispose()
  }
  $sheet.Save((Join-Path (Get-Location) 'sheet.png'),[Drawing.Imaging.ImageFormat]::Png)
  $g.Dispose();$sheet.Dispose()
}
$format.Dispose()
