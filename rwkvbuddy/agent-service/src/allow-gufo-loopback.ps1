param([Parameter(Mandatory=$true)][string]$Program)
$ErrorActionPreference = 'Stop'
$Program = [IO.Path]::GetFullPath($Program)
if (-not [IO.File]::Exists($Program) -or [IO.Path]::GetFileName($Program) -ne 'gufo.exe') { throw 'Invalid Gufo executable' }
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $isAdmin) {
  $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', ('"' + $PSCommandPath + '"'), '-Program', ('"' + $Program + '"'))
  try {
    $installer = Start-Process -FilePath "$PSHOME\powershell.exe" -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden -Wait -PassThru
    exit $installer.ExitCode
  } catch { Write-Error 'Windows permission confirmation was cancelled or administrator access is unavailable.'; exit 1 }
}
$hash = [Security.Cryptography.SHA256]::Create()
try { $suffix = [BitConverter]::ToString($hash.ComputeHash([Text.Encoding]::UTF8.GetBytes($Program.ToLowerInvariant()))).Replace('-', '').Substring(0, 16) } finally { $hash.Dispose() }
$ruleName = 'RWKVBuddy-Gufo-Loopback-' + $suffix
$existing = Get-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue
if ($existing) { Remove-NetFirewallRule -Name $ruleName }
New-NetFirewallRule -Name $ruleName -DisplayName 'RWKVBuddy Gufo (localhost only)' -Direction Inbound -Action Allow -Protocol TCP -Program $Program -LocalAddress 127.0.0.1 -RemoteAddress 127.0.0.1 -Profile Any | Out-Null
