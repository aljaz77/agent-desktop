# "Send to": closes a window on one desktop and reopens the same file or folder on the other.
# Loaded by desktop.ps1 (main desktop) and helper.ps1 (agent desktop); each side only touches its own windows.
if (-not ('AgentDesktop.Win' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
namespace AgentDesktop
{
    public class WinInfo { public long Handle; public int Pid; public string Title; }
    public static class Win
    {
        delegate bool EnumProc(IntPtr h, IntPtr l);
        [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc p, IntPtr l);
        [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
        [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr h);
        [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr h, uint cmd);
        [DllImport("user32.dll")] static extern IntPtr GetAncestor(IntPtr h, uint flags);
        [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")] static extern int GetWindowLong(IntPtr h, int index);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
        [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
        [DllImport("user32.dll", SetLastError = true)] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
        [DllImport("dwmapi.dll")] static extern int DwmGetWindowAttribute(IntPtr h, int what, out int value, int size);
        [DllImport("shell32.dll", CharSet = CharSet.Unicode, SetLastError = true)] static extern IntPtr CommandLineToArgvW(string line, out int count);
        [DllImport("kernel32.dll")] static extern IntPtr LocalFree(IntPtr p);

        public static WinInfo Get(long handle)
        {
            IntPtr h = new IntPtr(handle);
            if (!IsWindow(h)) return null;
            StringBuilder t = new StringBuilder(1024);
            GetWindowText(h, t, 1024);
            uint pid; GetWindowThreadProcessId(h, out pid);
            return new WinInfo { Handle = handle, Pid = (int)pid, Title = t.ToString() };
        }

        // Ordinary program windows: the ones Alt+Tab would show.
        public static WinInfo[] List()
        {
            List<WinInfo> all = new List<WinInfo>();
            EnumWindows(delegate(IntPtr h, IntPtr l)
            {
                int cloaked;
                if (!IsWindowVisible(h) || GetWindow(h, 4) != IntPtr.Zero || (GetWindowLong(h, -20) & 0x80) != 0) return true;
                if (DwmGetWindowAttribute(h, 14, out cloaked, 4) == 0 && cloaked != 0) return true;
                WinInfo w = Get(h.ToInt64());
                if (w != null && w.Title != "" && w.Title != "Program Manager") all.Add(w);
                return true;
            }, IntPtr.Zero);
            return all.ToArray();
        }

        public static long Front() { return GetAncestor(GetForegroundWindow(), 3).ToInt64(); }
        public static bool IsOpen(long h) { return IsWindow(new IntPtr(h)) && IsWindowVisible(new IntPtr(h)); }
        public static bool HasDialog(long h) { return !IsWindowEnabled(new IntPtr(h)); }

        // The same as clicking X, so the program can still ask about unsaved work.
        public static void Close(long h)
        {
            if (!PostMessage(new IntPtr(h), 0x10, IntPtr.Zero, IntPtr.Zero)) throw new Exception("Windows did not allow closing it");
        }

        [DllImport("user32.dll")] static extern bool EnumChildWindows(IntPtr h, EnumProc p, IntPtr l);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
        [DllImport("oleacc.dll")] static extern int AccessibleObjectFromWindow(IntPtr h, uint what, ref Guid iid, [MarshalAs(UnmanagedType.IDispatch)] out object o);

        public static object OfficeView(long handle, string viewClass)
        {
            object found = null;
            EnumChildWindows(new IntPtr(handle), delegate(IntPtr h, IntPtr l)
            {
                StringBuilder c = new StringBuilder(100);
                GetClassName(h, c, 100);
                if (c.ToString() != viewClass) return true;
                Guid dispatch = new Guid("00020400-0000-0000-C000-000000000046");
                object o;
                if (AccessibleObjectFromWindow(h, 0xFFFFFFF0, ref dispatch, out o) != 0 || o == null) return true;
                found = o;
                return false;
            }, IntPtr.Zero);
            return found;
        }

        public static string[] SplitCommandLine(string line)
        {
            int n;
            if (string.IsNullOrEmpty(line)) return new string[0];
            IntPtr p = CommandLineToArgvW(line, out n);
            if (p == IntPtr.Zero) return new string[0];
            try
            {
                string[] r = new string[n];
                for (int i = 0; i < n; i++) r[i] = Marshal.PtrToStringUni(Marshal.ReadIntPtr(p, i * IntPtr.Size));
                return r;
            }
            finally { LocalFree(p); }
        }
    }
}
'@
}

$Browsers = 'chrome', 'msedge', 'firefox', 'brave', 'opera', 'vivaldi', 'arc'
$NeverMove = 'WindowsTerminal', 'cmd', 'powershell', 'pwsh', 'conhost', 'OpenConsole', 'mintty', 'claude', 'ApplicationFrameHost', 'TextInputHost'

# A path that comes from a title or command line is only trusted when it is a file on a drive letter.
# Network paths are not even looked at: a web page or document could put one in a title to make Windows sign in there.
function Test-LocalFile([string]$Path) {
    $Path -match '^[A-Za-z]:\\[^"<>|?*]+$' -and $Path -notmatch '\.(exe|com|scr|dll|msc|lnk)$' -and [IO.File]::Exists($Path)
}

function Find-PathInTitle([string]$Title) {
    if ($Title -notmatch '(?<![A-Za-z])[A-Za-z]:\\.+$') { return }
    $text = $Matches[0]
    while ($text) {
        if (Test-LocalFile $text.Trim()) { return $text.Trim() }
        $cut = $text.LastIndexOf(' ')
        if ($cut -lt 0) { return }
        $text = $text.Substring(0, $cut)
    }
}

function Find-NotepadPath([string]$Title) {
    $name = $Title -replace '^\*', '' -replace ' [-\u2013] [^-\u2013]*$', ''
    $folder = "$env:LOCALAPPDATA\Packages\Microsoft.WindowsNotepad_8wekyb3d8bbwe\LocalState\TabState"
    if (-not (Test-Path $folder)) { return }
    foreach ($file in Get-ChildItem $folder -Filter *.bin) {
        if ($file.Name -match '\.\d\.bin$') { continue }
        try {
            $stream = New-Object IO.FileStream $file.FullName, 'Open', 'Read', 'ReadWrite,Delete'
            try { $b = New-Object byte[] 70000; $n = $stream.Read($b, 0, $b.Length) } finally { $stream.Dispose() }
            $i = 2; $v = @()     # "NP", then three variable-length numbers: sequence, 1 = saved file, path length
            foreach ($k in 1..3) {
                $x = 0; $shift = 0
                do { $c = $b[$i]; $i++; $x = $x -bor (($c -band 127) -shl $shift); $shift += 7 } while ($c -band 128)
                $v += $x
            }
            if ($v[1] -ne 1 -or $i + 2 * $v[2] -gt $n) { continue }
            $path = [Text.Encoding]::Unicode.GetString($b, $i, 2 * $v[2])
            if ([IO.Path]::GetFileName($path) -eq $name -and (Test-LocalFile $path)) { $path }
        }
        catch { }
    }
}

# Asks the Office window itself for its document, so several running copies are no problem.
function Find-OfficePath([string]$Program, [long]$Handle, [string]$Title) {
    $class = @{ WINWORD = '_WwG'; EXCEL = 'EXCEL7'; POWERPNT = 'paneClassDC' }[$Program]
    $view = $null; $doc = $null
    try {
        $view = [AgentDesktop.Win]::OfficeView($Handle, $class)
        if (-not $view) { return }
        $doc = switch ($Program) { 'WINWORD' { $view.Document } 'EXCEL' { $view.Parent } default { $view.Presentation } }
        if (-not $doc) { return }
        if (-not $doc.Path) { throw 'it was never saved to a file. Save it first' }
        # Only a plainly opened document: the title of a recovered, protected or read-only one says more than
        # its name, and reopening the file could lose the recovered version.
        $plain = "^($([regex]::Escape($doc.Name))|$([regex]::Escape([IO.Path]::GetFileNameWithoutExtension($doc.Name)))) +- +(Word|Excel|PowerPoint)$"
        if ($Title -notmatch $plain) { throw 'it is recovered, protected, read-only or in an old format' }
        [string]$doc.FullName
    }
    finally {
        # Office would keep running in the background while something still points at it.
        foreach ($o in $doc, $view) { if ($o) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($o) } }
        $doc = $null; $view = $null; [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    }
}

function Get-VSCodeTarget($Window, [string[]]$Arguments) {
    $data = "$env:APPDATA\Code"; $extra = @()
    for ($i = 1; $i -lt $Arguments.Count; $i++) {
        if ($Arguments[$i] -match '^--(user-data-dir|extensions-dir)(?:=(.+))?$') {
            $name = $Matches[1]
            $value = if ($Matches[2]) { $Matches[2] } elseif ($i + 1 -lt $Arguments.Count) { $Arguments[$i + 1] }
            if ($value -notmatch '^[A-Za-z]:\\[^"<>|?*]+$') { throw 'its settings folder is unusual' }
            $value = $value.TrimEnd('\')
            if ($name -eq 'user-data-dir') { $data = $value }
            $extra += "--$name=$value"
        }
    }
    $state = [IO.File]::ReadAllText("$data\User\globalStorage\storage.json") | ConvertFrom-Json
    $uris = @($state.profileAssociations.workspaces.PSObject.Properties.Name) + @($state.backupWorkspaces.folders.folderUri) +
        @($state.windowsState.lastActiveWindow.folder) + @($state.windowsState.openedWindows.folder)
    $title = " - $($Window.Title -replace '^\u25CF ', '')"
    $found = @(foreach ($uri in $uris) {
        if ("$uri" -notmatch '^file:///[A-Za-z](:|%3A)/') { continue }
        $path = [Uri]::UnescapeDataString("$uri".Substring(8)).Replace('/', '\').TrimEnd('\')
        $name = [IO.Path]::GetFileName($path) -replace '\.code-workspace$', ' (Workspace)'
        if ($name -and $title.Contains(" - $name - ") -and (Test-Path -LiteralPath $path)) { $path }
    }) | Sort-Object -Unique
    if (@($found).Count -ne 1) { throw 'it is not clear which folder it has open' }
    @{ items = @($found); extra = $extra }
}

# Works out what a window has open. Throws a readable reason when that is not certain.
function Resolve-Window([long]$Handle) {
    $w = [AgentDesktop.Win]::Get($Handle)
    if (-not $w -or -not [AgentDesktop.Win]::IsOpen($Handle)) { throw 'that window does not exist any more' }
    $p = Get-CimInstance Win32_Process -Filter "ProcessId=$($w.Pid)"
    $program = [IO.Path]::GetFileNameWithoutExtension($p.Name)
    if ($Browsers -contains $program) { throw 'browsers are not supported yet' }
    if ($NeverMove -contains $program) { throw 'this program cannot be moved' }
    if (-not $p.ExecutablePath) { throw 'it runs as administrator' }
    if ([AgentDesktop.Win]::HasDialog($Handle)) { throw 'it has a dialog open. Answer that first' }
    $exe = $p.ExecutablePath; $items = @(); $extra = @()
    $arguments = [AgentDesktop.Win]::SplitCommandLine($p.CommandLine)
    switch ($program) {
        'explorer' {
            $exe = "$env:SystemRoot\explorer.exe"
            $shell = New-Object -ComObject Shell.Application
            $items = @(foreach ($tab in $shell.Windows()) { if ([long]$tab.HWND -eq $Handle) { [string]$tab.Document.Folder.Self.Path } })
        }
        'WINWORD'  { $items = @(Find-OfficePath 'WINWORD' $Handle $w.Title) }
        'EXCEL'    { $items = @(Find-OfficePath 'EXCEL' $Handle $w.Title) }
        'POWERPNT' { $items = @(Find-OfficePath 'POWERPNT' $Handle $w.Title) }
        'Code'     { $t = Get-VSCodeTarget $w $arguments; $items = $t.items; $extra = $t.extra }
        'Notepad'  { $items = @(Find-NotepadPath $w.Title | Sort-Object -Unique) }
        default {
            $items = @(Find-PathInTitle $w.Title)
            # Otherwise a program started with exactly one file, whose name is still in the title.
            if (-not $items -and $arguments.Count -eq 2 -and (Test-LocalFile $arguments[1]) -and
                $w.Title.IndexOf([IO.Path]::GetFileNameWithoutExtension($arguments[1]), [StringComparison]::OrdinalIgnoreCase) -ge 0) { $items = @($arguments[1]) }
        }
    }
    $items = @($items | Where-Object { $_ })
    if (-not $items) { throw 'it does not show which file it has open' }
    if ($program -ne 'explorer' -and $items.Count -gt 1) { throw 'several open files have that name' }
    $single = $program -eq 'Code'
    if ($exe -like "$env:ProgramFiles\WindowsApps\*") {     # Store apps start through their alias
        $single = $true
        $exe = "$env:LOCALAPPDATA\Microsoft\WindowsApps\$($p.Name)"
    }
    $target = @{ program = $program; exe = $exe; items = $items; extra = @($extra); single = $single; pid = $w.Pid }
    if ($single -and @([AgentDesktop.Win]::List() | Where-Object { (Get-Process -Id $_.Pid -ErrorAction SilentlyContinue).ProcessName -eq $program }).Count -gt 1) {
        throw "$program can only run on one desktop at a time and has more than one window open. Close the others first"
    }
    Assert-Target $target
    $target
}

# Run on the receiving side before anything is closed, and again before opening.
function Assert-Target($Target) {
    if ($Target.exe -notmatch '^[A-Za-z]:\\[^"]+\.exe$' -or -not (Get-Item -LiteralPath $Target.exe -Force -ErrorAction SilentlyContinue)) { throw "$($Target.program) cannot be started there" }
    foreach ($x in @($Target.extra)) { if ($x -and $x -notmatch '^--(user-data-dir|extensions-dir)=[A-Za-z]:\\[^"]+$') { throw 'unexpected program option' } }
    foreach ($item in @($Target.items)) {
        $ok = if ($item -match '"') { $false }
            elseif ($Target.program -eq 'explorer') { $item -match '^::\{' -or [IO.Directory]::Exists($item) }
            elseif ($Target.program -in 'WINWORD', 'EXCEL', 'POWERPNT') { $item -match '^https://' -or [IO.File]::Exists($item) }
            elseif ($Target.program -eq 'Code') { $item -match '^[A-Za-z]:\\' -and (Test-Path -LiteralPath $item) }
            else { Test-LocalFile $item }
        if (-not $ok) { throw 'the file or folder cannot be opened there' }
    }
}

function Open-Target($Target) {
    Assert-Target $Target
    $before = @([AgentDesktop.Win]::List() | ForEach-Object Handle)
    foreach ($item in @($Target.items)) {
        if ($item -match '^::\{') { $item = "shell:$item" }
        if ($item.EndsWith('\')) { $item += '\' }           # C:\ must not swallow the closing quote
        $line = (@($Target.extra | Where-Object { $_ } | ForEach-Object { "`"$_`"" }) + "`"$item`"") -join ' '
        Start-Process -FilePath $Target.exe -ArgumentList $line -WorkingDirectory $HOME
    }
    # Its number on this side, or 0 when nothing has appeared yet.
    $name = if ($Target.program -ne 'explorer') { [IO.Path]::GetFileNameWithoutExtension(@($Target.items)[0]) } else { '' }
    $until = (Get-Date).AddSeconds(20)
    do {
        Start-Sleep -Milliseconds 400
        foreach ($w in [AgentDesktop.Win]::List()) {
            if ($Target.program -eq 'explorer' -and $before -contains $w.Handle) { continue }
            if ($name -and $w.Title.IndexOf($name, [StringComparison]::OrdinalIgnoreCase) -lt 0) { continue }
            $process = Get-Process -Id $w.Pid -ErrorAction SilentlyContinue
            if ($process.ProcessName -eq $Target.program) { return $w.Handle }
        }
    } while ((Get-Date) -lt $until)
    0
}

# One step of a move on this side. Always answers with text, so it is the same locally and through the pipe.
function Invoke-WindowStep([string]$Step, [string]$Value) {
    switch ($Step) {
        'list' {
            $rows = @(foreach ($w in [AgentDesktop.Win]::List()) {
                $program = (Get-Process -Id $w.Pid -ErrorAction SilentlyContinue).ProcessName
                if ($program -in 'TextInputHost', 'ApplicationFrameHost') { continue }
                $reason = ''
                try { [void](Resolve-Window $w.Handle) } catch { $reason = $_.Exception.Message }
                @{ handle = $w.Handle; program = $program; title = $w.Title; reason = $reason }
            })
            ConvertTo-Json -InputObject $rows -Compress
        }
        'front'   { [string][AgentDesktop.Win]::Front() }
        'resolve' { ConvertTo-Json -InputObject (Resolve-Window ([long]$Value)) -Compress }
        'check'   { Assert-Target ($Value | ConvertFrom-Json); 'ok' }
        'close'   { [AgentDesktop.Win]::Close([long]$Value); 'ok' }
        'isopen'  { if ([AgentDesktop.Win]::IsOpen([long]$Value)) { 'yes' } else { 'no' } }
        'running' {
            $t = $Value | ConvertFrom-Json
            $mine = [Diagnostics.Process]::GetCurrentProcess().SessionId
            $left = if ($t.program -eq 'Code') { Get-Process -Id $t.pid -ErrorAction SilentlyContinue }
                else { Get-Process -Name $t.program -ErrorAction SilentlyContinue | Where-Object SessionId -eq $mine }
            if ($left) { 'yes' } else { 'no' }
        }
        'open'    { [string](Open-Target ($Value | ConvertFrom-Json)) }
        default   { throw "Unknown step '$Step'" }
    }
}
