<#
  Lets an agent start and use the agent desktop, also while the PC is locked. See SKILL.md.
  No param block on purpose: text that starts with "-" must arrive unchanged.
#>
. (Join-Path $PSScriptRoot 'common.ps1')
$command = [string]$args[0]
$rest = @($args | Select-Object -Skip 1 | ForEach-Object { [string]$_ })
if ($command -in 'send', 'bring', 'movable', 'windows') { . (Join-Path $PSScriptRoot 'move.ps1') }

function Send-Command([string]$Name, [string[]]$Values) {
    $pipe = New-Object IO.Pipes.NamedPipeClientStream '.', $PipeName, 'InOut', 'None', 'Anonymous'
    try {
        if (-not (Test-Ready)) { throw 'The agent desktop is not ready. Run: desktop.ps1 start' }
        try { $pipe.Connect(5000) } catch { throw 'The agent desktop is not ready. Run: desktop.ps1 start' }
        # Another account could have made a pipe with this name to read what is typed.
        if ($pipe.GetAccessControl().GetOwner([Security.Principal.SecurityIdentifier]) -ne $MySid) { throw 'The pipe belongs to another account. Nothing was sent.' }
        $utf8 = New-Object Text.UTF8Encoding $false
        $bytes = $utf8.GetBytes((@{ cmd = $Name; args = @($Values) } | ConvertTo-Json -Compress) + "`n")
        $pipe.Write($bytes, 0, $bytes.Length)
        $reply = (New-Object IO.StreamReader $pipe, $utf8).ReadLine() | ConvertFrom-Json
        if (-not $reply) { throw 'The agent desktop closed the connection.' }
        if (-not $reply.ok) { throw "Agent desktop: $($reply.result)" }
        $reply.result
    }
    finally { $pipe.Dispose() }
}

function Test-Tray {
    $m = $null
    if ([Threading.Mutex]::TryOpenExisting('Local\AgentDesktopTray', [ref]$m)) { $m.Dispose(); $true } else { $false }
}

# Ready = the tray icon is there, the desktop is connected and the helper answers.
function Test-Ready {
    $e = $null
    if (-not [Threading.EventWaitHandle]::TryOpenExisting('Local\AgentDesktopReady', [ref]$e)) { return $false }
    try { $e.WaitOne(0) -and (Test-Helper) } finally { $e.Dispose() }
}

function Get-State {
    if (Test-Ready) { return Send-Command 'status' }
    if (-not [AgentDesktop.Sessions]::Enabled()) { return 'not set up: the user must run setup.ps1 once (administrator prompt)' }
    if (-not (Test-Tray)) { return 'not running' }
    if ([AgentDesktop.Sessions]::LockState([int][AgentDesktop.Sessions]::WTSGetActiveConsoleSessionId()) -eq 'locked') {
        return 'waiting for sign-in, but the PC is locked: the user must unlock it and sign in in the "Agent desktop" window'
    }
    'waiting for sign-in: ask the user to type their password in the "Agent desktop" window'
}

function Assert-MainDesktop {
    if ([Diagnostics.Process]::GetCurrentProcess().SessionId -ne [int][AgentDesktop.Sessions]::WTSGetActiveConsoleSessionId()) { throw 'Run this from the main desktop.' }
}

# One step on the main desktop or, through the pipe, on the agent desktop.
function Step([string]$Side, [string]$Name, [string]$Value) {
    if ($Side -eq 'main') { Invoke-WindowStep $Name $Value } else { Send-Command 'step' @($Name, $Value) }
}

# Closes the window on one desktop and reopens its file on the other. Nothing is ever forced to close.
function Move-Window([string]$From, [string]$To, [string]$Number, [int]$Seconds) {
    $place = @{ main = 'the main desktop'; agent = 'the agent desktop' }
    $one = New-Object Threading.Mutex $false, 'Local\AgentDesktopMove'
    $owned = $false
    try {
        try { $owned = $one.WaitOne(0) } catch [Threading.AbandonedMutexException] { $owned = $true }
        if (-not $owned) { throw 'Another window is being moved. Try again in a moment.' }
        if ($Number -eq 'front') { $Number = Step $From 'front' }
        if ($Number -notmatch '^\d+$') { throw 'Give the window number from "windows" or "windows main".' }
        try { $json = Step $From 'resolve' $Number; [void](Step $To 'check' $json) }
        catch { throw "Not moved: $($_.Exception.Message -replace '^Agent desktop: ', '')." }
        $target = $json | ConvertFrom-Json
        [void](Step $From 'close' $Number)
        $until = (Get-Date).AddSeconds($Seconds)
        while ((Step $From 'isopen' $Number) -eq 'yes') {
            if ((Get-Date) -gt $until) { throw "Not moved: $($target.program) is still open on $($place[$From]), probably asking about unsaved work. Answer it there. If that closes the window, open the file on the other side by hand; otherwise try again." }
            Start-Sleep -Milliseconds 300
        }
        $problem = $null
        if ($target.single) {     # VS Code and Store apps cannot run on both desktops at once
            $until = (Get-Date).AddSeconds(20)
            while ((Step $From 'running' $json) -eq 'yes' -and -not $problem) {
                if ((Get-Date) -gt $until) { $problem = "$($target.program) did not finish closing" }
                Start-Sleep -Milliseconds 300
            }
        }
        if (-not $problem) { try { $new = Step $To 'open' $json } catch { $problem = $_.Exception.Message } }
        if ($problem) {
            try { [void](Step $From 'open' $json); $back = 'It was reopened where it was.' } catch { $back = 'It could not be reopened where it was either; open it by hand.' }
            throw "Not moved: $problem. $back"
        }
        Write-Log "moved $($target.program) from $From to $To"
        if ($new -eq '0') { "sent $($target.program) to $($place[$To]), but its window has not appeared yet" }
        else { "moved $($target.program) to $($place[$To]), window $new" }
    }
    finally { if ($owned) { $one.ReleaseMutex() }; $one.Dispose() }
}

function Invoke-AgentCommand {
    switch ($command) {
        'status' { Get-State }
        'start' {
            if (-not (Test-Ready) -and [AgentDesktop.Sessions]::Enabled()) {
                if (-not (Test-Tray)) { Start-InSession 'tray.ps1' ([int][AgentDesktop.Sessions]::WTSGetActiveConsoleSessionId()) }
                $until = (Get-Date).AddSeconds(45)
                while (-not (Test-Ready) -and (Get-Date) -lt $until) { Start-Sleep 1 }
            }
            Get-State
        }
        'close' {
            if ([AgentDesktop.Sessions]::SignOutChild()) { Write-Log 'close requested by the agent'; 'signing out the agent desktop' } else { 'it was not running' }
        }
        'screenshot' {
            if (-not $rest) {
                if (-not (Test-Path $DataFolder)) { [void](New-Item -ItemType Directory $DataFolder) }
                $rest = @(Join-Path $DataFolder 'screen.png')
            }
            Send-Command 'screenshot' @($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($rest[0]))
        }
        'typefile' { Send-Command 'type' @([IO.File]::ReadAllText($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($rest[0]))) }
        { $_ -in 'send', 'bring' } {
            Assert-MainDesktop
            $wait = if ($rest.Count -gt 1) { [int]$rest[1] } else { 25 }
            if (-not (Test-Ready)) { throw 'The agent desktop is not ready. Run: desktop.ps1 start' }
            if ($command -eq 'send') { Move-Window 'main' 'agent' $rest[0] $wait } else { Move-Window 'agent' 'main' $rest[0] $wait }
        }
        'movable' { Assert-MainDesktop; Step $rest[0] 'list' }     # for the tray menu
        'windows' {
            if ($rest[0] -ne 'main') { return Send-Command 'windows' @() }
            Assert-MainDesktop
            foreach ($w in (Step 'main' 'list' | ConvertFrom-Json)) {
                "$($w.handle)  $($w.program)  $($w.title)  $(if ($w.reason) { "[cannot be sent: $($w.reason)]" } else { '[can be sent]' })"
            }
        }
        { $_ -in 'open', 'focus', 'click', 'drag', 'scroll', 'type', 'key' } { Send-Command $command $rest }
        default { throw 'Commands: start status close windows screenshot open focus click drag scroll type typefile key send bring' }
    }
}

# The tray asks for JSON with only plain characters, so titles survive any console code page.
function Write-Json($Ok, $Result) {
    $json = @{ ok = $Ok; result = "$Result" } | ConvertTo-Json -Compress
    [Console]::Out.Write([regex]::Replace($json, '[^\x20-\x7e]', { param($m) '\u{0:x4}' -f [int]$m.Value[0] }))
}
try {
    if ($env:AGENT_DESKTOP_JSON) { Write-Json $true (Invoke-AgentCommand | Out-String).TrimEnd() } else { Invoke-AgentCommand }
}
catch {
    if ($env:AGENT_DESKTOP_JSON) { Write-Json $false $_.Exception.Message } else { [Console]::Error.WriteLine($_.Exception.Message) }
    exit 1
}
