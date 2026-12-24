<#
  Runs INSIDE the child desktop (started by the tray) and carries out the commands from desktop.ps1.
  Listens on a local named pipe: no network port, and only your own account can connect.
#>
. (Join-Path $PSScriptRoot 'common.ps1')
. (Join-Path $PSScriptRoot 'move.ps1')
Add-Type -AssemblyName System.Windows.Forms, System.Drawing
Add-Type -ReferencedAssemblies System.Core, System.Windows.Forms, System.Drawing -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;
using System.Windows.Forms;

public static class LocalPipe
{
    [StructLayout(LayoutKind.Sequential)] struct SecurityAttributes { public int Length; public IntPtr Descriptor; public int Inherit; }
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern bool ConvertStringSecurityDescriptorToSecurityDescriptorW(string sddl, uint revision, out IntPtr descriptor, IntPtr size);
    [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
    static extern Microsoft.Win32.SafeHandles.SafePipeHandle CreateNamedPipeW(string name, uint open, uint mode, uint instances, uint outSize, uint inSize, uint timeout, ref SecurityAttributes security);

    public static System.IO.Pipes.NamedPipeServerStream Create(string name, string sddl)
    {
        SecurityAttributes a = new SecurityAttributes();
        a.Length = Marshal.SizeOf(typeof(SecurityAttributes));
        if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, 1, out a.Descriptor, IntPtr.Zero)) throw new System.ComponentModel.Win32Exception();
        try
        {
            // 0x80003 = both directions + FILE_FLAG_FIRST_PIPE_INSTANCE;  8 = PIPE_REJECT_REMOTE_CLIENTS
            Microsoft.Win32.SafeHandles.SafePipeHandle h = CreateNamedPipeW(@"\\.\pipe\" + name, 0x80003, 8, 1, 65536, 65536, 0, ref a);
            if (h.IsInvalid) throw new System.ComponentModel.Win32Exception();
            return new System.IO.Pipes.NamedPipeServerStream(System.IO.Pipes.PipeDirection.InOut, false, false, h);
        }
        finally { LocalFree(a.Descriptor); }
    }
}

public static class Hands
{
    [StructLayout(LayoutKind.Explicit, Size = 40)]
    struct KeyInput   // INPUT with KEYBDINPUT, 64-bit layout
    {
        [FieldOffset(0)] public uint type;
        [FieldOffset(8)] public ushort vk;
        [FieldOffset(10)] public ushort scan;
        [FieldOffset(12)] public uint flags;
    }
    struct RECT { public int L, T, R, B; }
    delegate bool EnumProc(IntPtr h, IntPtr l);

    [DllImport("user32.dll", SetLastError = true)] static extern uint SendInput(uint n, KeyInput[] i, int size);
    [DllImport("user32.dll")] static extern bool SetCursorPos(int x, int y);
    [DllImport("user32.dll")] static extern void mouse_event(uint flags, uint x, uint y, int data, UIntPtr extra);
    [DllImport("user32.dll")] static extern bool SetProcessDPIAware();
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("kernel32.dll")] static extern uint SetThreadExecutionState(uint flags);

    public static void Init()
    {
        SetProcessDPIAware();
        SetThreadExecutionState(0x80000001);   // no idle sleep while this runs; display may turn off
    }

    public static string Shot(string path)
    {
        Rectangle r = Screen.PrimaryScreen.Bounds;
        using (Bitmap b = new Bitmap(r.Width, r.Height))
        {
            using (Graphics g = Graphics.FromImage(b)) g.CopyFromScreen(r.Location, Point.Empty, r.Size);
            b.Save(path, ImageFormat.Png);
        }
        return r.Width + "x" + r.Height + " " + path;
    }

    public static void Click(int x, int y, string button, int times)
    {
        uint down = button == "right" ? 0x8u : button == "middle" ? 0x20u : 0x2u;
        SetCursorPos(x, y);
        Thread.Sleep(60);
        for (int i = 0; i < times; i++)
        {
            mouse_event(down, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(30);
            mouse_event(down * 2, 0, 0, 0, UIntPtr.Zero);
            Thread.Sleep(60);
        }
    }

    public static void Drag(int x1, int y1, int x2, int y2)
    {
        SetCursorPos(x1, y1);
        Thread.Sleep(100);
        mouse_event(0x2, 0, 0, 0, UIntPtr.Zero);
        try
        {
            for (int i = 1; i <= 25; i++) { SetCursorPos(x1 + (x2 - x1) * i / 25, y1 + (y2 - y1) * i / 25); Thread.Sleep(15); }
            Thread.Sleep(100);
        }
        finally { mouse_event(0x4, 0, 0, 0, UIntPtr.Zero); }
    }

    public static void Scroll(int x, int y, int notches)
    {
        SetCursorPos(x, y);
        Thread.Sleep(60);
        mouse_event(0x800, 0, 0, notches * 120, UIntPtr.Zero);
    }

    static void Send(ushort vk, ushort scan, uint flags)
    {
        KeyInput k = new KeyInput { type = 1, vk = vk, scan = scan, flags = flags };
        if (SendInput(1, new[] { k }, Marshal.SizeOf(typeof(KeyInput))) != 1)
            throw new Exception("Windows rejected the key (error " + Marshal.GetLastWin32Error() + ")");
    }

    public static void TypeText(string text)
    {
        foreach (char c in text.Replace("\r\n", "\n"))
        {
            if (c == '\n') { Send(0x0D, 0, 0); Send(0x0D, 0, 2); }
            else { Send(0, c, 4); Send(0, c, 6); }
            Thread.Sleep(20);
        }
    }

    public static void Press(string combo)   // e.g. ctrl+s, alt+f4, enter
    {
        List<ushort> keys = new List<ushort>();
        foreach (string part in combo.ToLowerInvariant().Split('+'))
        {
            string p = part.Trim();
            if (p == "ctrl") keys.Add(0x11);
            else if (p == "alt") keys.Add(0x12);
            else if (p == "shift") keys.Add(0x10);
            else if (p == "win") keys.Add(0x5B);
            else if (p == "esc") keys.Add(0x1B);
            else if (p == "backspace") keys.Add(0x08);
            else if (p.Length == 1 && char.IsLetterOrDigit(p[0])) keys.Add((ushort)char.ToUpperInvariant(p[0]));
            else keys.Add((ushort)(Keys)Enum.Parse(typeof(Keys), p, true));   // enter, tab, f5, delete, left...
        }
        foreach (ushort k in keys) { Send(k, 0, Extended(k)); Thread.Sleep(20); }
        for (int i = keys.Count - 1; i >= 0; i--) Send(keys[i], 0, Extended(keys[i]) | 2);
    }

    static uint Extended(ushort k) { return (k >= 0x21 && k <= 0x28) || k == 0x2D || k == 0x2E || k == 0x5B ? 1u : 0u; }

    public static string Windows()
    {
        StringBuilder all = new StringBuilder();
        IntPtr front = GetForegroundWindow();
        EnumWindows(delegate(IntPtr h, IntPtr l)
        {
            StringBuilder t = new StringBuilder(300);
            if (!IsWindowVisible(h) || GetWindowText(h, t, 300) == 0) return true;
            RECT r; GetWindowRect(h, out r);
            uint pid; GetWindowThreadProcessId(h, out pid);
            string name = "?";
            try { name = Process.GetProcessById((int)pid).ProcessName; } catch (Exception) { }
            all.AppendLine((h == front ? "* " : "  ") + h.ToInt64() + "  " + name + "  [" + r.L + "," + r.T + " " +
                (r.R - r.L) + "x" + (r.B - r.T) + "]" + (IsIconic(h) ? " minimized" : "") + "  " + t);
            return true;
        }, IntPtr.Zero);
        return all.ToString();
    }

    public static bool Focus(long handle)
    {
        IntPtr h = new IntPtr(handle);
        if (IsIconic(h)) ShowWindow(h, 9);
        SetForegroundWindow(h);
        Thread.Sleep(200);
        return GetForegroundWindow() == h;
    }
}
'@

$session = [Diagnostics.Process]::GetCurrentProcess().SessionId
$console = [AgentDesktop.Sessions]::WTSGetActiveConsoleSessionId()
if ($session -eq $console) { throw 'This is the main desktop. The helper only runs in the child desktop.' }
[Hands]::Init()

# Only this account may connect, only from this PC (Windows itself refuses remote clients), and not from
# low-integrity programs such as a hacked browser tab. Creation fails if the name is already taken.
$pipe = [LocalPipe]::Create($PipeName, "O:${MySid}D:P(D;;GA;;;NU)(A;;GA;;;$MySid)S:(ML;;NWNRNX;;;ME)")

function Invoke-Request($r) {
    $a = @($r.args)
    switch ($r.cmd) {
        'status'     { "ready: child session $session $([AgentDesktop.Sessions]::LockState($session)); PC $([AgentDesktop.Sessions]::LockState([int]$console))" }
        'windows'    { [Hands]::Windows() }
        'screenshot' { [Hands]::Shot($a[0]) }
        'open'       { if ($a.Count -gt 1) { Start-Process $a[0] -ArgumentList $a[1] } else { Start-Process $a[0] }; 'started' }
        'focus'      { if ([Hands]::Focus([long]$a[0])) { 'focused' } else { throw 'Windows did not bring it to the front' } }
        'click'      {
            $button = if ($a.Count -gt 2) { $a[2] } else { 'left' }
            $times = if ($a.Count -gt 3) { [int]$a[3] } else { 1 }
            [Hands]::Click([int]$a[0], [int]$a[1], $button, $times); 'clicked'
        }
        'drag'       { [Hands]::Drag([int]$a[0], [int]$a[1], [int]$a[2], [int]$a[3]); 'dragged' }
        'scroll'     { [Hands]::Scroll([int]$a[0], [int]$a[1], [int]$a[2]); 'scrolled' }
        'type'       { [Hands]::TypeText([string]$a[0]); "typed $(([string]$a[0]).Length) characters" }
        'step'       { Invoke-WindowStep ([string]$a[0]) ([string]$a[1]) }
        'key'        { [Hands]::Press([string]$a[0]); 'pressed' }
        default      { throw "Unknown command '$($r.cmd)'" }
    }
}

$utf8 = New-Object Text.UTF8Encoding $false
Write-Log "helper: started in session $session"
try {
    while ($true) {
        $pipe.WaitForConnection()
        try {
            $request = (New-Object IO.StreamReader $pipe, $utf8, $false, 4096, $true).ReadLine() | ConvertFrom-Json
            if (-not $request) { continue }
            try { $reply = @{ ok = $true; result = (Invoke-Request $request | Out-String).TrimEnd() } }
            catch { $reply = @{ ok = $false; result = $_.Exception.Message } }
            # Arguments can hold private text, so only coordinates and program names are logged.
            $detail = switch ($request.cmd) {
                { $_ -in 'click', 'drag', 'scroll', 'focus' } { @($request.args) -join ' ' }
                'step' { [string]@($request.args)[0] }
                'open' { [IO.Path]::GetFileName([string]@($request.args)[0]) }
            }
            if ("$($request.cmd) $detail" -notin 'step isopen', 'step running', 'step front', 'step list') { Write-Log "$($request.cmd) $detail $(if ($reply.ok) { 'ok' } else { 'FAILED' })" }
            $bytes = $utf8.GetBytes(($reply | ConvertTo-Json -Compress) + "`n")
            $pipe.Write($bytes, 0, $bytes.Length)
            $pipe.WaitForPipeDrain()
        }
        catch { Write-Log 'helper: a connection was dropped' }
        finally { try { $pipe.Disconnect() } catch { } }   # also needed after the other side vanished
    }
}
finally { $pipe.Dispose(); Write-Log 'helper: stopped' }
