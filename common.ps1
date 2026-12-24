# Shared by desktop.ps1, tray.ps1 and helper.ps1.
$ErrorActionPreference = 'Stop'
$DataFolder = Join-Path $HOME '.agent-desktop'          # log and default screenshot
$MySid = [Security.Principal.WindowsIdentity]::GetCurrent().User
$PipeName = "agent-desktop-$MySid"

if (-not ('AgentDesktop.Sessions' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;
namespace AgentDesktop
{
    public static class Sessions
    {
        [DllImport("kernel32.dll")] public static extern uint WTSGetActiveConsoleSessionId();
        [DllImport("wtsapi32.dll")] static extern bool WTSIsChildSessionsEnabled(out bool enabled);
        [DllImport("wtsapi32.dll")] static extern bool WTSGetChildSessionId(out uint id);
        [DllImport("wtsapi32.dll", SetLastError = true)] static extern bool WTSLogoffSession(IntPtr server, uint id, bool wait);
        [DllImport("wtsapi32.dll", EntryPoint = "WTSQuerySessionInformationW")]
        static extern bool Query(IntPtr server, uint session, int what, out IntPtr data, out uint bytes);
        [DllImport("wtsapi32.dll")] static extern void WTSFreeMemory(IntPtr p);

        public static bool Enabled() { bool on; return WTSIsChildSessionsEnabled(out on) && on; }

        // The child desktop's session number, or -1 when there is none.
        public static int Child()
        {
            uint id;
            if (!WTSGetChildSessionId(out id) || id == 0 || id == 0xFFFFFFFF || id == WTSGetActiveConsoleSessionId()) return -1;
            return (int)id;
        }

        public static string LockState(int session)
        {
            IntPtr p; uint n;
            if (session < 0 || !Query(IntPtr.Zero, (uint)session, 25, out p, out n)) return "unknown";
            try { int f = n < 20 ? -1 : Marshal.ReadInt32(p, 16); return f == 0 ? "locked" : f == 1 ? "unlocked" : "unknown"; }
            finally { WTSFreeMemory(p); }
        }

        // True once someone is signed in and the session is really connected (not while the password is being asked).
        public static bool Active(int session)
        {
            IntPtr p; uint n;
            if (session < 0 || !Query(IntPtr.Zero, (uint)session, 25, out p, out n)) return false;
            try { return n >= 20 && Marshal.ReadInt32(p, 12) == 0; }   // WTSActive
            finally { WTSFreeMemory(p); }
        }

        // Signs out the child desktop only; can never sign out the main desktop.
        public static bool SignOutChild()
        {
            int id = Child();
            if (id < 0) return false;
            if (!WTSLogoffSession(IntPtr.Zero, (uint)id, false)) throw new Win32Exception(Marshal.GetLastWin32Error());
            return true;
        }
    }
}
'@
}

function Test-Helper { [IO.Directory]::GetFiles('\\.\pipe\') -contains "\\.\pipe\$PipeName" }

# Runs one of this folder's scripts in the given session, without administrator rights. Windows can
# only aim at a session through Task Scheduler, so a task without triggers is made, run and deleted.
function Start-InSession([string]$Script, [int]$Session) {
    $service = New-Object -ComObject Schedule.Service
    $service.Connect()
    $folder = $service.GetFolder('\')
    $task = $service.NewTask(0)
    $task.Settings.DisallowStartIfOnBatteries = $false
    $task.Settings.StopIfGoingOnBatteries = $false
    $task.Settings.ExecutionTimeLimit = 'PT0S'
    $task.Settings.Priority = 5
    $task.Principal.LogonType = 3     # use the signed-in user's own token; no password involved
    $task.Principal.RunLevel = 0      # never elevated
    $action = $task.Actions.Create(0)
    $action.Path = "$env:SystemRoot\System32\conhost.exe"   # --headless: no console window at all
    $action.WorkingDirectory = "$env:SystemRoot\System32"
    $action.Arguments = "--headless `"$PSHOME\powershell.exe`" -STA -NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot $Script)`""
    $name = "AgentDesktop-$([guid]::NewGuid().ToString('N'))"
    $registered = $folder.RegisterTaskDefinition($name, $task, 6, $null, $null, 3)
    try { [void]$registered.RunEx($null, 4, $Session, $null); Start-Sleep -Milliseconds 1500 }
    finally { $folder.DeleteTask($name, 0) }
}

function Write-Log([string]$Text) {
    try {
        if (-not (Test-Path $DataFolder)) { [void](New-Item -ItemType Directory $DataFolder) }
        $log = Join-Path $DataFolder 'agent-desktop.log'
        if ((Test-Path $log) -and (Get-Item $log).Length -gt 1MB) { Move-Item $log "$log.old" -Force }
        $pc = [AgentDesktop.Sessions]::LockState([int][AgentDesktop.Sessions]::WTSGetActiveConsoleSessionId())
        Add-Content $log "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')  PC $pc  $Text" -Encoding UTF8
    } catch { }
}
