param([Parameter(Mandatory=$true)][string]$Archive,[Parameter(Mandatory=$true)][string]$Destination)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.IO.Compression.FileSystem
$rootPath = [System.IO.Path]::GetFullPath($Destination).TrimEnd('\') + '\'
[System.IO.Directory]::CreateDirectory($rootPath) | Out-Null
$zip = [System.IO.Compression.ZipFile]::OpenRead($Archive)
try {
  foreach ($entry in $zip.Entries) {
    $targetPath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($rootPath, $entry.FullName))
    if (-not $targetPath.StartsWith($rootPath, [System.StringComparison]::OrdinalIgnoreCase)) { throw 'Invalid archive path' }
    if ([string]::IsNullOrEmpty($entry.Name)) { [System.IO.Directory]::CreateDirectory($targetPath) | Out-Null; continue }
    [System.IO.Directory]::CreateDirectory([System.IO.Path]::GetDirectoryName($targetPath)) | Out-Null
    [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry, $targetPath, $true)
  }
} finally { $zip.Dispose() }
