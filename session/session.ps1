$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

if ($env:OS -ne 'Windows_NT') {
    throw 'Golden Terminal foreground Session Mode currently supports Windows only.'
}

Add-Type -AssemblyName System.Net.Http
$script:GoldenHttpClient = New-Object System.Net.Http.HttpClient
$script:GoldenHttpClient.Timeout = [TimeSpan]::FromSeconds(30)
$script:LastCloudResponseAt = Get-Date

$Base = 'https://mcp.goldenterminal.dev/golden-agent/'
$PairStart = $Base + 'pair/start'
$PairStatus = $Base + 'pair/status'
$PollUrl = $Base + 'poll'
$ResultUrl = $Base + 'result'

function Fail([string]$Message) {
    [Console]::Error.WriteLine('Golden Terminal: ' + $Message)
    exit 1
}

function Write-GoldenLine([string]$Text, [ConsoleColor]$Color = [ConsoleColor]::Gray) {
    Write-Host $Text -ForegroundColor $Color
}

function Write-GoldenChatGPTSteps {
    $origin = ([Uri]$Base).GetLeftPart([UriPartial]::Authority)
    Write-GoldenLine "  Help / Choose app  $origin/customer-auth/account/help" Cyan
    Write-GoldenLine '  [ NEXT IN CHATGPT ]  Keep this window open to stay connected.' Yellow
    Write-GoldenLine '  Already installed Golden Terminal in ChatGPT? Go to step 4.'
    Write-GoldenLine '  1. Open https://chatgpt.com/plugins and click + > Add custom MCP server.'
    Write-GoldenLine '  2. Name it Golden Terminal. Choose OAuth and paste this server URL.'
    Write-GoldenLine "     $origin/client-mcp" Cyan
    Write-GoldenLine '  3. Review the warning, click Create as a plugin and install it.'
    Write-GoldenLine '     When prompted, sign in with the same Golden account as here.'
    Write-GoldenLine '  4. Select Golden Terminal in a new chat and send this message.'
    Write-GoldenLine '     Show my Golden account reference and available computers.' White
    Write-GoldenLine '     Wait for me to confirm the right computer. Then run hostname' White
    Write-GoldenLine '     and show the result. Do not change anything.' White
}

# Windows may have a broken default-browser association. A launch failure
# must never cancel the account-bound pairing request.
# Discover browsers registered with Windows as well as known install locations.
function Get-GoldenBrowserExeFromCommand([string]$CommandLine) {
    if ([string]::IsNullOrWhiteSpace($CommandLine)) { return $null }
    $value = [Environment]::ExpandEnvironmentVariables($CommandLine.Trim())
    if ($value -match '^\s*"([^"]+?\.exe)"(?:\s|$)') { return $matches[1] }
    if ($value -match '^\s*([A-Za-z]:\\[^\r\n]*?\.exe)(?:\s|$)') { return $matches[1] }
    return $null
}

function Get-GoldenRegisteredBrowserPaths {
    $roots = @(
        'HKCU:\Software\Clients\StartMenuInternet'
        'HKLM:\SOFTWARE\Clients\StartMenuInternet'
        'HKLM:\SOFTWARE\WOW6432Node\Clients\StartMenuInternet'
    )
    foreach ($root in $roots) {
        try { $browsers = @(Get-ChildItem -LiteralPath $root -ErrorAction Stop) }
        catch { continue }
        foreach ($browser in $browsers) {
            try {
                $key = Get-Item -LiteralPath (Join-Path $browser.PSPath 'shell\open\command') -ErrorAction Stop
                $exe = Get-GoldenBrowserExeFromCommand ([string]$key.GetValue(''))
                if ($exe) { $exe }
            }
            catch {}
        }
    }
}

function Open-GoldenPairingBrowser([string]$Url) {
    try {
        Start-Process -FilePath $Url -ErrorAction Stop
        Write-GoldenLine '  Browser launch requested using the Windows default.' Green
        return $true
    }
    catch {}

    # Use registered browser executable paths first. This includes browsers
    # Golden has never heard of, as long as they are registered in Windows.
    $candidates = @(Get-GoldenRegisteredBrowserPaths)

    $folders = @(
        $env:ProgramFiles
        [Environment]::GetEnvironmentVariable('ProgramFiles(x86)')
        $env:LOCALAPPDATA
        $env:APPDATA
    ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique
    $browsers = @(
        @{ Name='Microsoft Edge'; Exe='msedge.exe'; Paths=@('Microsoft\Edge\Application\msedge.exe') }
        @{ Name='Google Chrome'; Exe='chrome.exe'; Paths=@('Google\Chrome\Application\chrome.exe') }
        @{ Name='Firefox'; Exe='firefox.exe'; Paths=@('Mozilla Firefox\firefox.exe') }
        @{ Name='Brave'; Exe='brave.exe'; Paths=@('BraveSoftware\Brave-Browser\Application\brave.exe') }
        @{ Name='Yandex Browser'; Exe='browser.exe'; Paths=@('Yandex\YandexBrowser\Application\browser.exe') }
        @{ Name='Opera'; Exe='launcher.exe'; Paths=@('Opera\launcher.exe','Programs\Opera\launcher.exe','Programs\Opera GX\launcher.exe') }
        @{ Name='Vivaldi'; Exe='vivaldi.exe'; Paths=@('Vivaldi\Application\vivaldi.exe') }
        @{ Name='Chromium'; Exe='chromium.exe'; Paths=@('Chromium\Application\chrome.exe') }
        @{ Name='Waterfox'; Exe='waterfox.exe'; Paths=@('Waterfox\waterfox.exe') }
        @{ Name='LibreWolf'; Exe='librewolf.exe'; Paths=@('LibreWolf\librewolf.exe') }
        @{ Name='Tor Browser'; Exe='firefox.exe'; Paths=@('Tor Browser\Browser\firefox.exe') }
        @{ Name='Zen Browser'; Exe='zen.exe'; Paths=@('Zen Browser\zen.exe','Zen\zen.exe') }
        @{ Name='Pale Moon'; Exe='palemoon.exe'; Paths=@('Pale Moon\palemoon.exe') }
    )
    foreach ($browser in $browsers) {
        foreach ($folder in $folders) {
            foreach ($relative in $browser.Paths) {
                $candidates += Join-Path -Path $folder -ChildPath $relative
            }
        }
        foreach ($keyRoot in @(
            'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths'
            'HKLM:\Software\Microsoft\Windows\CurrentVersion\App Paths'
            'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\App Paths'
        )) {
            try {
                $key = Get-Item -LiteralPath (Join-Path $keyRoot $browser.Exe) -ErrorAction Stop
                $exe = Get-GoldenBrowserExeFromCommand ([string]$key.GetValue(''))
                if ($exe) { $candidates += $exe }
            }
            catch {}
        }
        try {
            $cmd = Get-Command -Name $browser.Exe -CommandType Application -ErrorAction Stop | Select-Object -First 1
            if ($cmd -and $cmd.Source) { $candidates += $cmd.Source }
        }
        catch {}
    }

    # A browser registered in Windows need not appear in the fixed list above.
    # All candidates are full paths to real .exe files, never shell commands.
    $seen = @{}
    foreach ($candidate in $candidates) {
        if ([string]::IsNullOrWhiteSpace([string]$candidate)) { continue }
        $exe = [Environment]::ExpandEnvironmentVariables(([string]$candidate).Trim('"'))
        if (-not $exe.EndsWith('.exe',[StringComparison]::OrdinalIgnoreCase)) { continue }
        if ($seen.ContainsKey($exe.ToLowerInvariant())) { continue }
        $seen[$exe.ToLowerInvariant()] = $true
        if (-not (Test-Path -LiteralPath $exe -PathType Leaf)) { continue }
        try {
            Start-Process -FilePath $exe -ArgumentList @($Url) -ErrorAction Stop
            Write-GoldenLine '  Browser launch requested using an installed browser.' Green
            return $true
        }
        catch {}
    }
    return $false
}

function Write-GoldenBorder([string]$Left = '╔', [string]$Right = '╗') {
    Write-GoldenLine ($Left + ('═' * ($script:GoldenBoxWidth - 2)) + $Right) DarkYellow
}

function Write-GoldenBoxLine([string]$Text = '', [ConsoleColor]$Color = [ConsoleColor]::Gray) {
    $inner = $script:GoldenBoxWidth - 4
    if ($Text.Length -gt $inner) { $Text = $Text.Substring(0, $inner) }
    Write-GoldenLine ('║ ' + $Text.PadRight($inner) + ' ║') $Color
}

function Write-GoldenRule([string]$Title = '') {
    $inner = $script:GoldenBoxWidth - 2
    if ([string]::IsNullOrWhiteSpace($Title)) {
        Write-GoldenLine ('╠' + ('═' * $inner) + '╣') DarkYellow
        return
    }
    $label = '[ ' + $Title + ' ]'
    $free = [Math]::Max(0, $inner - $label.Length)
    $left = [int][Math]::Floor($free / 2)
    $right = $free - $left
    Write-GoldenLine ('╠' + ('═' * $left) + $label + ('═' * $right) + '╣') DarkYellow
}

function Write-GoldenSplash([string]$Authority) {
    try { $width = [Console]::WindowWidth } catch { $width = 100 }
    $script:GoldenBoxWidth = [Math]::Min(96, [Math]::Max(40, $width - 3))
    Clear-Host

    Write-GoldenBorder
    if ($script:GoldenBoxWidth -lt 86) {
        Write-GoldenBoxLine '>_  GOLDEN TERMINAL' Yellow
        Write-GoldenBoxLine 'Secure local execution for your AI assistant' Gray
        Write-GoldenRule 'CAPABILITIES'
        Write-GoldenBoxLine '[>] Shell & CLI execution' Gray
        Write-GoldenBoxLine '[N] Network & system inspection' Gray
        Write-GoldenBoxLine '[F] Files & paths via shell' Gray
        Write-GoldenBoxLine '[G] Git / Docker / local dev tools' Gray
        Write-GoldenBoxLine '[*] Browser-paired foreground session' Gray
        Write-GoldenRule
        Write-GoldenBoxLine ('SESSION  FOREGROUND   AUTHORITY  ' + $Authority.ToUpperInvariant()) DarkGray
        Write-GoldenBoxLine 'PRO PREVIEW · MULTI-TARGET · HIGHER LIMITS · ADVANCED OPS' DarkYellow
        Write-GoldenBorder '╚' '╝'
        Write-Host
        return
    }

    Write-GoldenBoxLine '>_  LOCAL · PRIVATE · USER CONTROLLED' Yellow
    Write-GoldenBoxLine 'WELCOME TO' White
    Write-GoldenBoxLine '' DarkYellow
    Write-GoldenBoxLine '  ██████╗  ██████╗ ██╗     ██████╗ ███████╗███╗   ██╗' Yellow
    Write-GoldenBoxLine ' ██╔════╝ ██╔═══██╗██║     ██╔══██╗██╔════╝████╗  ██║' Yellow
    Write-GoldenBoxLine ' ██║  ███╗██║   ██║██║     ██║  ██║█████╗  ██╔██╗ ██║' Yellow
    Write-GoldenBoxLine ' ██║   ██║██║   ██║██║     ██║  ██║██╔══╝  ██║╚██╗██║' Yellow
    Write-GoldenBoxLine ' ╚██████╔╝╚██████╔╝███████╗██████╔╝███████╗██║ ╚████║' Yellow
    Write-GoldenBoxLine '  ╚═════╝  ╚═════╝ ╚══════╝╚═════╝ ╚══════╝╚═╝  ╚═══╝' Yellow
    Write-GoldenBoxLine '' DarkYellow
    Write-GoldenBoxLine ' ████████╗███████╗██████╗ ███╗   ███╗██╗███╗   ██╗ █████╗ ██╗' Yellow
    Write-GoldenBoxLine ' ╚══██╔══╝██╔════╝██╔══██╗████╗ ████║██║████╗  ██║██╔══██╗██║' Yellow
    Write-GoldenBoxLine '    ██║   █████╗  ██████╔╝██╔████╔██║██║██╔██╗ ██║███████║██║' Yellow
    Write-GoldenBoxLine '    ██║   ██╔══╝  ██╔══██╗██║╚██╔╝██║██║██║╚██╗██║██╔══██║██║' Yellow
    Write-GoldenBoxLine '    ██║   ███████╗██║  ██║██║ ╚═╝ ██║██║██║ ╚████║██║  ██║███████╗' Yellow
    Write-GoldenBoxLine '    ╚═╝   ╚══════╝╚═╝  ╚═╝╚═╝     ╚═╝╚═╝╚═╝  ╚═══╝╚═╝  ╚═╝╚══════╝' Yellow
    Write-GoldenBoxLine '' DarkYellow
    Write-GoldenBoxLine 'Secure local execution for your AI assistant' Gray
    Write-GoldenRule 'CAPABILITIES'
    Write-GoldenBoxLine '[>] Shell & CLI       [N] Network & system       [P] Processes & services' Gray
    Write-GoldenBoxLine '[F] Files & paths     [G] Git / Docker / dev     [*] Browser-paired session' Gray
    Write-GoldenRule
    Write-GoldenBoxLine ('SESSION  FOREGROUND    TARGET  CONNECTED-DEVICE    AUTHORITY  ' + $Authority.ToUpperInvariant()) DarkGray
    Write-GoldenBoxLine 'PRO PREVIEW · MULTI-TARGET · HIGHER LIMITS · ADVANCED OPS' DarkYellow
    Write-GoldenBorder '╚' '╝'
    Write-Host
}

function Write-GoldenState([string]$Label, [string]$Value, [ConsoleColor]$Color = [ConsoleColor]::Gray) {
    Write-Host '  [' -NoNewline -ForegroundColor DarkYellow
    Write-Host '●' -NoNewline -ForegroundColor $Color
    Write-Host ('] {0,-18} ' -f $Label) -NoNewline -ForegroundColor DarkGray
    Write-Host $Value -ForegroundColor $Color
}

function Get-GoldenActivityWidth {
    try {
        return [Math]::Max(40, [Math]::Min($script:GoldenBoxWidth, [Console]::WindowWidth - 2))
    }
    catch { return [Math]::Max(40, $script:GoldenBoxWidth) }
}

function Clear-GoldenIdleLine {
    $width = Get-GoldenActivityWidth
    Write-Host ("`r" + (' ' * $width) + "`r") -NoNewline
}

function Write-GoldenActivityHeader {
    $width = Get-GoldenActivityWidth
    $label = '[ LIVE ACTIVITY ]'
    $line = '  ' + $label + ' '
    if ($line.Length -lt $width) { $line += ('─' * ($width - $line.Length)) }
    Write-GoldenLine $line DarkYellow
    $note = '  Real events only · commands are shown as received · no synthetic activity.'
    if ($note.Length -gt $width) { $note = $note.Substring(0, $width) }
    Write-GoldenLine $note DarkGray
}

function Write-GoldenActivity([string]$Symbol, [string]$Kind, [string]$Message, [ConsoleColor]$Color = [ConsoleColor]::Gray) {
    Clear-GoldenIdleLine
    $width = Get-GoldenActivityWidth
    $clock = (Get-Date).ToString('HH:mm:ss')
    $clean = [regex]::Replace([string]$Message, '[\x00-\x1F\x7F]', ' ')
    $clean = [regex]::Replace($clean, '\s+', ' ').Trim()
    $prefix = ('  {0}  [{1}]  {2,-8} ' -f $clock, $Symbol, $Kind.ToUpperInvariant())
    $available = [Math]::Max(8, $width - $prefix.Length)
    if ($clean.Length -gt $available) {
        $suffix = '...'
        $keep = [Math]::Max(1, $available - $suffix.Length)
        $clean = $clean.Substring(0, $keep) + $suffix
    }
    Write-Host $prefix -NoNewline -ForegroundColor DarkGray
    Write-Host $clean -ForegroundColor $Color
}

function Write-GoldenIdle([int]$Frame) {
    $frames = @('|','/','-','\')
    $symbol = $frames[$Frame % $frames.Count]
    $width = Get-GoldenActivityWidth
    $last = $script:LastCloudResponseAt.ToString('HH:mm:ss')
    $line = ('  {0}  [{1}]  WAITING   Golden Cloud online · waiting for real command · last response {2}' -f (Get-Date).ToString('HH:mm:ss'), $symbol, $last)
    if ($line.Length -gt $width) { $line = $line.Substring(0, $width) }
    Write-Host ("`r" + $line.PadRight($width)) -NoNewline -ForegroundColor DarkGray
}

function Get-GoldenCommandPreview($Task) {
    if ($null -eq $Task) { return 'request received' }
    if ([string]$Task.name -eq 'exec' -and $Task.args -and $Task.args.command) {
        $text = [string]$Task.args.command
        $text = [regex]::Replace($text, '[\x00-\x1F\x7F]', ' ')
        return ([regex]::Replace($text, '\s+', ' ').Trim())
    }
    return ('tool call ' + [string]$Task.name)
}

function Invoke-GoldenPoll([hashtable]$Headers, [int]$WaitMs, $Tools, [bool]$Animate = $false) {
    $request = New-Object -TypeName System.Net.Http.HttpRequestMessage -ArgumentList @([System.Net.Http.HttpMethod]::Post, $PollUrl)
    $response = $null
    try {
        $request.Headers.TryAddWithoutValidation('Authorization', [string]$Headers.Authorization) | Out-Null
        $request.Headers.TryAddWithoutValidation('X-Golden-Platform', 'Windows') | Out-Null
        if ($env:COMPUTERNAME -match '^[A-Za-z0-9][A-Za-z0-9_-]{0,62}$') {
            $request.Headers.TryAddWithoutValidation('X-Golden-Host', $env:COMPUTERNAME) | Out-Null
        }
        $json = JsonBody @{ wait_ms = $WaitMs; tools = $Tools }
        $request.Content = New-Object -TypeName System.Net.Http.StringContent -ArgumentList @($json, [Text.Encoding]::UTF8, 'application/json')
        $task = $script:GoldenHttpClient.SendAsync($request)
        $frame = 0
        while (-not $task.IsCompleted) {
            if ($Animate) { Write-GoldenIdle $frame }
            Start-Sleep -Milliseconds 250
            $frame++
        }
        if ($Animate) { Clear-GoldenIdleLine }
        $response = $task.GetAwaiter().GetResult()
        $body = $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
        $script:LastCloudResponseAt = Get-Date
        if (-not $response.IsSuccessStatusCode) {
            $ex = New-Object System.Exception(('Golden Cloud poll failed with HTTP ' + [int]$response.StatusCode))
            $ex.Data['StatusCode'] = [int]$response.StatusCode
            if ($ex.Data['StatusCode'] -eq 403) {
                try { $ex.Data['Disconnected'] = (($body | ConvertFrom-Json).error -eq 'SESSION_DISCONNECTED') } catch {}
            }
            throw $ex
        }
        if ([string]::IsNullOrWhiteSpace($body)) { throw 'Golden Cloud poll returned an empty response.' }
        return ($body | ConvertFrom-Json)
    }
    finally {
        if ($null -ne $response) { $response.Dispose() }
        $request.Dispose()
    }
}

function Write-GoldenTaskOutcome($Task, $Result, [long]$ElapsedMs) {
    $structured = $Result.structuredContent
    $isError = [bool]$Result.isError
    $status = [string]$structured.status
    if ([string]$Task.name -eq 'exec') {
        $exit = $(if ($null -eq $structured.exit_code) { 'n/a' } else { [string]$structured.exit_code })
        $stdoutBytes = $(if ($null -eq $structured.stdout) { 0 } else { [Text.Encoding]::UTF8.GetByteCount([string]$structured.stdout) })
        $stderrBytes = $(if ($null -eq $structured.stderr) { 0 } else { [Text.Encoding]::UTF8.GetByteCount([string]$structured.stderr) })
        $detail = ('exit {0} · {1} ms · stdout {2} B · stderr {3} B' -f $exit, $ElapsedMs, $stdoutBytes, $stderrBytes)
        if ($structured.truncated) { $detail += ' · truncated' }
    }
    else {
        $detail = ('{0} · {1} ms' -f $(if ($status) { $status } else { 'completed' }), $ElapsedMs)
    }
    if (-not $isError -and $status -eq 'success') {
        Write-GoldenActivity '✓' 'SUCCESS' $detail Green
    }
    else {
        $reason = $(if ($structured.reason) { [string]$structured.reason } elseif ($structured.error.code) { [string]$structured.error.code } else { 'command failed' })
        Write-GoldenActivity '×' 'FAILED' ($detail + ' · ' + $reason) Red
    }
}

function JsonBody($Value) {
    return ($Value | ConvertTo-Json -Depth 20 -Compress)
}

function ToolResult([hashtable]$Structured, [bool]$IsError = $false) {
    $text = JsonBody $Structured
    return @{
        isError = $IsError
        content = @(@{ type = 'text'; text = $text })
        structuredContent = $Structured
    }
}

function InvalidResult([string]$Message = 'INVALID_ARGUMENT') {
    return (ToolResult @{
        status = 'error'
        error = @{
            code = 'INVALID_ARGUMENT'
            message = $Message
            human_message = $Message
            retryable = $false
        }
    } $true)
}

function Invoke-LocalCommand($ArgsObject) {
    if ($null -eq $ArgsObject) { return (InvalidResult) }
    $names = @($ArgsObject.PSObject.Properties.Name)
    foreach ($name in $names) {
        if ($name -notin @('command','target','cwd','timeout')) { return (InvalidResult) }
    }

    $command = [string]$ArgsObject.command
    if ([string]::IsNullOrWhiteSpace($command) -or $command.Length -gt 32768) { return (InvalidResult) }
    if ($ArgsObject.target -and [string]$ArgsObject.target -ne 'local') { return (InvalidResult) }

    $timeout = 3.0
    if ($null -ne $ArgsObject.timeout) {
        try { $timeout = [double]$ArgsObject.timeout } catch { return (InvalidResult) }
        if ($timeout -lt 0.01 -or $timeout -gt 25) { return (InvalidResult) }
    }

    $cwd = (Get-Location).Path
    if ($ArgsObject.cwd) {
        $cwd = [string]$ArgsObject.cwd
        if (-not [System.IO.Directory]::Exists($cwd)) { return (InvalidResult 'Working directory is unavailable.') }
    }

    try {
        $wrappedCommand = "`$ProgressPreference = 'SilentlyContinue'; `$InformationPreference = 'SilentlyContinue'; " + $command
        $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($wrappedCommand))
        $exe = (Get-Process -Id $PID).Path
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exe
        $psi.Arguments = '-NoLogo -NoProfile -NonInteractive -EncodedCommand ' + $encoded
        $psi.WorkingDirectory = $cwd
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true

        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $psi
        if (-not $process.Start()) {
            return (ToolResult @{ status='error'; reason='execution_failed'; detail='PowerShell could not start.' } $true)
        }

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $completed = $process.WaitForExit([Math]::Max(1, [int]($timeout * 1000)))

        if (-not $completed) {
            try { $process.Kill() } catch {}
            try { $process.WaitForExit(2000) | Out-Null } catch {}
            return (ToolResult @{
                status = 'error'
                exit_code = $null
                stdout = ''
                stderr = ''
                truncated = $false
                reason = 'timeout'
                detail = 'Command exceeded the foreground Windows session timeout and was stopped.'
            } $true)
        }

        $stdout = [string]$stdoutTask.Result
        $stderr = [string]$stderrTask.Result
        $limit = 16384
        $truncated = $stdout.Length -gt $limit -or $stderr.Length -gt $limit
        if ($stdout.Length -gt $limit) { $stdout = $stdout.Substring($stdout.Length - $limit) }
        if ($stderr.Length -gt $limit) { $stderr = $stderr.Substring($stderr.Length - $limit) }

        $structured = @{
            status = $(if ($process.ExitCode -eq 0) { 'success' } else { 'error' })
            exit_code = [int]$process.ExitCode
            stdout = $stdout
            stderr = $stderr
            truncated = $truncated
            target = 'local'
        }
        return (ToolResult $structured ($process.ExitCode -ne 0))
    }
    catch {
        return (ToolResult @{
            status = 'error'
            reason = 'execution_failed'
            detail = 'PowerShell or working directory unavailable.'
        } $true)
    }
}

function Invoke-Task($Task) {
    if ($null -eq $Task -or -not $Task.request_id -or $Task.kind -ne 'call') {
        return (InvalidResult)
    }

    if ($Task.name -eq 'targets') {
        return (ToolResult @{
            status = 'success'
            targets = @(@{
                name = 'local'
                type = 'local'
                capabilities = @('exec')
            })
            publication = @{ client_catalog = 'unverified_by_server' }
        })
    }

    if ($Task.name -eq 'exec') {
        return (Invoke-LocalCommand $Task.args)
    }

    return (InvalidResult)
}

$Tools = @(
    @{
        name = 'targets'
        title = 'Available Windows session'
        description = 'Shows the currently connected foreground Windows session. Session Mode exposes only local; closing this PowerShell/CMD window disconnects it.'
        inputSchema = @{
            type = 'object'
            properties = @{}
            additionalProperties = $false
        }
    },
    @{
        name = 'exec'
        title = 'Run PowerShell command'
        description = 'Runs a bounded command in a child PowerShell process with the same Windows user and elevation level as this open Golden Terminal session. No background process control is exposed. Closing this window disconnects Golden Terminal.'
        inputSchema = @{
            type = 'object'
            properties = @{
                command = @{ type='string'; minLength=1; maxLength=32768 }
                target = @{ type='string'; enum=@('local'); default='local' }
                cwd = @{ type='string'; minLength=1; maxLength=4096 }
                timeout = @{ type='number'; minimum=0.01; maximum=25; default=3 }
            }
            required = @('command')
            additionalProperties = $false
        }
    }
)

try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = New-Object -TypeName Security.Principal.WindowsPrincipal -ArgumentList $identity
    $isAdmin = $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    $accessLabel = $(if ($isAdmin) { 'Administrator' } else { 'standard user' })
    Write-GoldenSplash $accessLabel
    Write-GoldenState 'Local user' $env:USERNAME Cyan
    Write-GoldenState 'Authority' $accessLabel $(if ($isAdmin) { [ConsoleColor]::Yellow } else { [ConsoleColor]::Gray })
    Write-GoldenState 'Golden Cloud' 'CONNECTING' Yellow
    Write-Host
    Write-GoldenLine '  Creating a temporary browser pairing request...' DarkGray
    $pair = Invoke-RestMethod -Method Post -Uri $PairStart -ContentType 'application/json' -Body '{}' -TimeoutSec 10
    if (-not $pair.pair_id -or -not $pair.pair_secret -or -not $pair.pair_url) {
        Fail 'pairing service returned an invalid response.'
    }

    Write-GoldenState 'Browser pairing' 'WAITING FOR AUTHORIZATION' Yellow
    $pairingUrl = [string]$pair.pair_url
    Write-GoldenLine '  Opening your browser to confirm this computer...' Gray
    $browserOpened = $false
    try { $browserOpened = Open-GoldenPairingBrowser $pairingUrl } catch {}
    if (-not $browserOpened) {
        Write-GoldenLine '  No browser could be opened automatically.' Yellow
    }
    Write-GoldenLine '  No browser window? Copy this link and open it yourself:' Gray
    Write-GoldenLine ('  ' + $pairingUrl) Cyan
    Write-GoldenLine '  This link expires soon. Do not share it. Keep PowerShell open.' DarkGray

    $deadline = [DateTimeOffset]::UtcNow.AddSeconds([Math]::Max(30, [int]$pair.expires_in))
    $pairHeaders = @{ Authorization = 'Pair ' + [string]$pair.pair_secret }
    $agentToken = $null

    while ([DateTimeOffset]::UtcNow -lt $deadline) {
        $state = Invoke-RestMethod -Method Post -Uri $PairStatus -Headers $pairHeaders -ContentType 'application/json' -Body (JsonBody @{ pair_id = [string]$pair.pair_id }) -TimeoutSec 10
        if ($state.status -eq 'paired' -and $state.agent_token) {
            $agentToken = [string]$state.agent_token
            break
        }
        Start-Sleep -Seconds 1
    }

    if (-not $agentToken) { Fail 'pairing expired. Run the command again.' }

    $agentHeaders = @{ Authorization = 'AgentSession ' + $agentToken }
    Write-Host
    Write-GoldenState 'Browser pairing' 'AUTHORIZED' Green
    Write-GoldenState 'Golden Cloud' 'CONNECTING SESSION' Yellow

    $first = $true
    while ($true) {
        try {
            $wait = $(if ($first) { 0 } else { 15000 })
            $poll = Invoke-GoldenPoll $agentHeaders $wait $Tools (-not $first)

            if ($first) {
                $first = $false
                Write-Host
                Write-GoldenState 'Golden Cloud' 'ONLINE' Green
                Write-GoldenState 'Local session' 'ACTIVE' Green
                Write-GoldenState 'Target' 'CONNECTED-DEVICE' Green
                Write-Host
                Write-GoldenChatGPTSteps
                Write-Host
                Write-GoldenActivityHeader
                Write-GoldenActivity '✓' 'SESSION' 'Foreground runtime connected to Golden Cloud.' Green
                Write-GoldenActivity '✓' 'CONTROL' ('Authority ' + $accessLabel.ToUpperInvariant() + ' · Ctrl+C or close this window to disconnect.') Green
            }

            if ($poll.status -eq 'idle') { continue }

            $preview = Get-GoldenCommandPreview $poll
            $toolName = ([string]$poll.name).ToUpperInvariant()
            $requestShort = $(if ($poll.request_id) { ([string]$poll.request_id).Substring(0, [Math]::Min(8, ([string]$poll.request_id).Length)) } else { 'unknown' })
            Write-GoldenActivity '>' $toolName $preview Yellow
            Write-GoldenActivity '~' 'RUNNING' ('connected-device · request ' + $requestShort) DarkYellow

            $timer = [Diagnostics.Stopwatch]::StartNew()
            $result = Invoke-Task $poll
            $timer.Stop()
            $localExecMs = [Math]::Max(0, [long]$timer.ElapsedMilliseconds)
            $resultBody = @{
                request_id = [string]$poll.request_id
                result = $result
                telemetry = @{ local_exec_ms = $localExecMs }
            }
            Invoke-RestMethod -Method Post -Uri $ResultUrl -Headers $agentHeaders -ContentType 'application/json' -Body (JsonBody $resultBody) -TimeoutSec 10 | Out-Null
            Write-GoldenTaskOutcome $poll $result $localExecMs
        }
        catch {
            Clear-GoldenIdleLine
            $failure = $_
            $statusCode = $failure.Exception.Data['StatusCode']
            if ($null -eq $statusCode -and $null -ne $failure.Exception.Response) {
                try { $statusCode = [int]$failure.Exception.Response.StatusCode } catch {}
            }
            if ($statusCode -eq 403) {
                $disconnected = $failure.Exception.Data['Disconnected']
                if (-not $disconnected -and $failure.ErrorDetails.Message) {
                    try { $disconnected = (($failure.ErrorDetails.Message | ConvertFrom-Json).error -eq 'SESSION_DISCONNECTED') } catch {}
                }
                if ($disconnected) {
                    Write-GoldenActivity '○' 'OFFLINE' 'Session disconnected from My Account.' Gray
                    break
                }
            }
            if ($statusCode -eq 401 -or $statusCode -eq 403) {
                Write-GoldenActivity '×' 'AUTH' 'Session authorization expired or was revoked.' Red
                Fail 'session authorization expired or was revoked. Run the command again.'
            }
            if ($first -and $statusCode -eq 429) {
                Fail 'Golden is busy. Check your connected computers in My Account at https://mcp.goldenterminal.dev/customer-auth/account#connections and retry.'
            }
            if ($first) {
                Fail ('could not connect the session: ' + $_.Exception.Message)
            }
            Write-GoldenActivity '!' 'RETRY' ('Golden Cloud connection interrupted · retrying in 1s · ' + $_.Exception.Message) Yellow
            Start-Sleep -Seconds 1
        }
    }
}
catch {
    Fail $_.Exception.Message
}
