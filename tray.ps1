# The tray icon on the main desktop. Started by "desktop.ps1 start". -Check only tests that it loads.
param([switch]$Check)
. (Join-Path $PSScriptRoot 'common.ps1')
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
$single = New-Object Threading.Mutex $false, 'Local\AgentDesktopTray'
$owned = $false
try {
    if (-not $Check) {
        try { $owned = $single.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { exit }
    }
    Add-Type -Path (Join-Path $PSScriptRoot 'Tray.cs') -ReferencedAssemblies System.Windows.Forms, System.Drawing, Microsoft.CSharp, System.Core, System.Web.Extensions
    [AgentDesktop.Tray]::UseSharpPixels()
    [Windows.Forms.Application]::EnableVisualStyles()
    $tray = New-Object AgentDesktop.Tray
    $tray.ChildSession = [Func[int]] { [AgentDesktop.Sessions]::Child() }
    $tray.ChildActive = [Func[int, bool]] { param($id) [AgentDesktop.Sessions]::Active($id) }
    $tray.ChildUnlocked = [Func[int, bool]] { param($id) [AgentDesktop.Sessions]::LockState($id) -eq 'unlocked' }
    $tray.HelperRunning = [Func[bool]] { Test-Helper }
    $tray.StartHelper = [Action[int]] { param($id) Start-InSession 'helper.ps1' $id }
    $tray.SignOut = [Action] { [void][AgentDesktop.Sessions]::SignOutChild() }
    $readyEvent = New-Object Threading.EventWaitHandle $false, 'ManualReset', 'Local\AgentDesktopReady'
    $tray.SetReady = [Action[bool]] { param($on) if ($on) { [void]$readyEvent.Set() } else { [void]$readyEvent.Reset() } }
    $tray.PowerShell = "$PSHOME\powershell.exe"
    $tray.DesktopScript = Join-Path $PSScriptRoot 'desktop.ps1'
    $tray.Log = [Action[string]] { param($m) Write-Log $m }
    if ($Check) {
        [void]$tray.Handle; $tray.CreateControl(); $tray.Prepare(); $tray.Dispose()
        'tray loads and every setting is accepted'
        exit
    }
    [Windows.Forms.Application]::Run($tray)
}
catch {
    Write-Log "tray: failed: $($_.Exception.Message)"
    if ($Check) { throw }
    [void][Windows.Forms.MessageBox]::Show("The agent desktop could not start:`n$($_.Exception.Message)", 'Agent desktop')
}
finally { if ($owned) { $single.ReleaseMutex() } }
