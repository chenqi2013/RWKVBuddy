[CmdletBinding()]
param([string]$Root = $env:RWKVBUDDY_IMAGE_DIR, [switch]$Mirror)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Join-Path $env:USERPROFILE 'QwenImage' }
$cache = Join-Path $Root 'buddy-download\asr-b5907'
$tools = Join-Path $Root 'media-tools\whisper-b5907'
New-Item -Path $cache -ItemType Directory -Force | Out-Null
$models = if ($Mirror) { 'https://hf-mirror.com' } else { 'https://huggingface.co' }

function Get-VideoComponent([string]$Name, [string]$Url, [string]$Sha) {
    $dest = Join-Path $cache $Name
    if (Test-Path -LiteralPath $dest) {
        if ((Get-FileHash -LiteralPath $dest).Hash -eq $Sha) { return }
        throw "Unexpected file, left unchanged: $dest"
    }
    & curl.exe --fail --location --proto '=https' --retry 2 --connect-timeout 15 --output "$dest.part" $Url
    if ($LASTEXITCODE -or (Get-FileHash -LiteralPath "$dest.part").Hash -ne $Sha) { throw "Download failed verification: $Name" }
    Move-Item -LiteralPath "$dest.part" -Destination $dest
}
Get-VideoComponent 'whisper.zip' "https://github.com/ggml-org/whisper.cpp/releases/download/b5907/whisper-bin-x64.zip" 'ecca07b277d943e9b9f4712856a144b857271a6b333104e511e1988e80db582b'
Get-VideoComponent 'ggml-base.bin' "$models/ggerganov/whisper.cpp/resolve/main/ggml-base.bin" '60ed5bc3dd14eea856493d334349b405782ddcaf0028d4b5df4088345fba2efe'
Get-VideoComponent 'ggml-silero-v6.2.0.bin' "$models/ggml-org/whisper-vad/resolve/main/ggml-silero-v6.2.0.bin" '2aa269b785eeb53a82983a20501ddf7c1d9c48e33ab63a41391ac6c9f7fb6987'
$stage = Join-Path $cache ([Guid]::NewGuid().ToString('N'))
Expand-Archive -LiteralPath (Join-Path $cache 'whisper.zip') -DestinationPath $stage
New-Item -Path $tools -ItemType Directory -Force | Out-Null
Get-ChildItem -LiteralPath (Join-Path $stage 'Release') -File | Where-Object {
    $_.Name -eq 'whisper-cli.exe' -or $_.Name -eq 'whisper.dll' -or $_.Name -like 'ggml*.dll'
} | Copy-Item -Destination $tools -Force
foreach ($name in 'ggml-base.bin','ggml-silero-v6.2.0.bin') {
    Copy-Item -LiteralPath (Join-Path $cache $name) -Destination $tools -Force
}
& (Join-Path $tools 'whisper-cli.exe') --help
if ($LASTEXITCODE) { throw "Cannot start whisper-cli in $tools" }
Write-Output "Offline video captions ready in $tools"
