[CmdletBinding()]
param(
    [ValidateSet('mage', 'mage-edit', 'flux', 'cutout')][string]$Model = 'mage',
    [string]$Root = $env:RWKVBUDDY_IMAGE_DIR
)
$ErrorActionPreference = 'Stop'
if (-not $Root) { $Root = Join-Path $env:USERPROFILE 'QwenImage' }
$Root = [IO.Path]::GetFullPath($Root)
$cli = Join-Path $Root 'bin\sd-cli.exe'
if ($Model -ne 'cutout' -and -not (Test-Path -LiteralPath $cli -PathType Leaf)) {
    throw "Install the Windows Vulkan build of stable-diffusion.cpp under $Root\bin first."
}
$models = Join-Path $Root 'models'
New-Item -Path $models -ItemType Directory -Force | Out-Null
$manifest = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'poster-weights.json') -Raw | ConvertFrom-Json

function Test-PosterWeight([string]$Path, $Entry) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    return (Get-Item -LiteralPath $Path).Length -eq $Entry.size -and
        (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash -eq $Entry.sha256
}

$weights = $manifest.$Model
if ($Model -eq 'mage-edit') {
    $weights += @($manifest.mage | Where-Object { $_.file -notlike 'diffusion_models/*' })
}
foreach ($entry in $weights) {
    $name = if ($entry.name) { $entry.name } else { $entry.file }
    $dest = Join-Path $models ([IO.Path]::GetFileName($name))
    if (Test-PosterWeight $dest $entry) {
        Write-Output "Verified $dest"
        continue
    }
    if (Test-Path -LiteralPath $dest) { throw "Unexpected local file, retained unchanged: $dest" }
    $url = "https://huggingface.co/$($entry.repo)/resolve/$($entry.revision)/$($entry.file)"
    $part = "$dest.part"
    if (-not (Test-PosterWeight $part $entry)) {
        & curl.exe --fail --location --proto '=https' --proto-redir '=https' --retry 4 --continue-at - --output $part $url
        if ($LASTEXITCODE -ne 0) { throw "Download interrupted. Run the script again to resume $part" }
        if (-not (Test-PosterWeight $part $entry)) { throw "Check failed. Inspect or move $part before retrying." }
    }
    [IO.File]::Move($part, $dest)
}
if ($Model -eq 'mage') {
    $source = Join-Path $models 'mage_flow_turbo_bf16.safetensors'
    $dest = Join-Path $models 'mage_flow_turbo_q8_0.gguf'
    if (-not (Test-Path -LiteralPath $dest)) {
        $work = Join-Path $models ("mage-" + [guid]::NewGuid().ToString() + '.gguf')
        & $cli -M convert -m $source --type q8_0 -o $work --backend cpu -t 12
        if ($LASTEXITCODE -ne 0 -or (Get-Item -LiteralPath $work).Length -lt 4GB) {
            throw "Conversion failed. The original BF16 file is still available."
        }
        [IO.File]::Move($work, $dest)
    }
}
Write-Output "Ready: $Model. Restart TECNO Buddy to refresh the model list."
