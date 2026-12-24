# One-time setup (administrator prompt). -Undo puts everything back.
param([switch]$Undo)
$ErrorActionPreference = 'Stop'
$me = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
if (-not $me.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Start-Process "$PSHOME\powershell.exe" -Verb RunAs -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" $(if ($Undo) { '-Undo' })"
    exit
}
try {
    if ((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').EditionID -like 'Core*') { throw 'Windows Home has no child sessions.' }
    Add-Type -Namespace AgentDesktop -Name Setup -MemberDefinition '[DllImport("wtsapi32.dll", SetLastError = true)] public static extern bool WTSEnableChildSessions(bool enable);'
    if (-not [AgentDesktop.Setup]::WTSEnableChildSessions(-not $Undo)) { throw "Windows refused (error $([Runtime.InteropServices.Marshal]::GetLastWin32Error()))." }
    $key = 'HKCU:\Software\Microsoft\Terminal Server Client'
    if ($Undo) { Remove-ItemProperty $key -Name RemoteDesktop_SuppressWhenMinimized -ErrorAction SilentlyContinue }
    else {
        if (-not (Test-Path $key)) { [void](New-Item $key) }
        [void](New-ItemProperty $key -Name RemoteDesktop_SuppressWhenMinimized -Value 2 -PropertyType DWord -Force)
    }
    Write-Host "Child sessions are now $(if ($Undo) { 'off' } else { 'on' })." -ForegroundColor Green
}
catch { Write-Host "Failed: $($_.Exception.Message)" -ForegroundColor Red }
[void](Read-Host 'Press Enter to close')
