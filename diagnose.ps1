param(
    [ValidateSet('UDP', 'UDP + TCP', 'Direct')]
    [string]$Mode,
    [ValidateSet('5', '30', '60')]
    [int]$DurationMinutes = 5
)

$ErrorActionPreference = 'Stop'
$launcher = Join-Path $PSScriptRoot 'zapret24games-udp.cmd'
$reportPath = Join-Path $PSScriptRoot 'diagnostics.txt'
$report = [System.Collections.Generic.List[string]]::new()
$processNames = @{}
$localAddresses = [System.Collections.Generic.HashSet[string]]::new()
$socketSummary = [System.Collections.Generic.HashSet[string]]::new()
$socketOwners = @{}
$profileFlows = @{}
$connections = @{}
$provider = 'Microsoft-Windows-Kernel-Network'
$providerId = [guid]'7dd42a49-5329-4832-8dfd-43d979153a88'
$traceName = 'zapret24games-' + [guid]::NewGuid().ToString('N')
$traceDirectory = Join-Path ([System.IO.Path]::GetTempPath()) $traceName
$tracePath = Join-Path $traceDirectory 'network.etl'
$traceRunning = $false
$result = 0

$networkEvents = @{
    10 = 'TCP', 'IPv4', 'Sent'
    11 = 'TCP', 'IPv4', 'Received'
    12 = 'TCP', 'IPv4', 'Connect'
    14 = 'TCP', 'IPv4', 'Retransmit'
    26 = 'TCP', 'IPv6', 'Sent'
    27 = 'TCP', 'IPv6', 'Received'
    28 = 'TCP', 'IPv6', 'Connect'
    30 = 'TCP', 'IPv6', 'Retransmit'
    42 = 'UDP', 'IPv4', 'Sent'
    43 = 'UDP', 'IPv4', 'Received'
    58 = 'UDP', 'IPv6', 'Sent'
    59 = 'UDP', 'IPv6', 'Received'
}

function Assert-ZapretStopped {
    if (Get-Process -Name winws, winws2 -ErrorAction SilentlyContinue) {
        throw 'Zapret уже запущен. Закройте его окно и повторите диагностику.'
    }
}

function Save-ProcessNames {
    foreach ($process in Get-Process) {
        if (-not $processNames.ContainsKey($process.Id)) {
            $processNames[$process.Id] = $process.ProcessName
        } elseif ($processNames[$process.Id] -ne $process.ProcessName) {
            $processNames[$process.Id] = 'Multiple process names'
        }
    }
}

function Save-SocketSummary {
    foreach ($interface in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        foreach ($address in $interface.GetIPProperties().UnicastAddresses.Address) {
            $null = $localAddresses.Add($address.ToString().Split('%')[0])
        }
    }
    foreach ($line in (& netstat.exe -ano)) {
        if ($line -notmatch '^\s+(TCP|UDP)\s+(\S+)\s+(\S+)\s+(?:(\S+)\s+)?(\d+)\s*$') { continue }
        $protocol, $local, $remote, $state, $ownerId = $Matches[1], $Matches[2], $Matches[3], $Matches[4], [int]$Matches[5]
        $owner = $processNames[$ownerId]
        if (-not $owner -or $local -match '^(127\.|\[::1\]:)') { continue }
        $family = if ($local.StartsWith('[')) { 'IPv6' } else { 'IPv4' }
        if ($protocol -eq 'UDP') {
            $null = $socketSummary.Add("$owner $family UDP local socket")
        } elseif ($state -in @('ESTABLISHED', 'SYN_SENT') -and $remote -match ':(\d+)$') {
            $null = $socketSummary.Add("$owner $family TCP remote port $($Matches[1]) $state")
        }
        if ($family -eq 'IPv4' -and $state -ne 'LISTENING') {
            $key = "$protocol $local"
            if (-not $socketOwners.ContainsKey($key)) { $socketOwners[$key] = @{} }
            $socketOwners[$key][$ownerId] = $owner
        }
    }
}

function Get-NetworkAddress($value, [string]$family) {
    if ($null -eq $value) { return }
    $bytes = if ($family -eq 'IPv4' -and $value -isnot [byte[]]) {
        [BitConverter]::GetBytes([uint32]([int64]$value -band 4294967295L))
    } else {
        [byte[]]$value
    }
    if ($bytes.Length -in @(4, 16)) { [System.Net.IPAddress]::new([byte[]]$bytes).ToString() }
}

function Add-NetworkTimeline([datetime]$markedAt, [datetime]$firstEventAt, [hashtable]$timeline) {
    $report.Add('')
    $report.Add('Network activity per second (last 120 seconds before marker)')
    $report.Add('Local interval start | total sends/receives | sends/receives per process and remote port')
    $report.Add('Only active ports are listed. Missing ports have 0/0 observed events. The first interval may be partial.')

    $availableSeconds = [math]::Ceiling(($markedAt - $firstEventAt).TotalSeconds)
    $rowCount = [math]::Max(1, [math]::Min(120, [int]$availableSeconds))
    for ($index = $rowCount - 1; $index -ge 0; $index--) {
        $start = $markedAt.AddSeconds(-1 - $index)
        if ($start -lt $firstEventAt) { $start = $firstEventAt }
        $time = $start.ToLocalTime().ToString('HH:mm:ss.fff')
        $sent = 0
        $received = 0
        $parts = [System.Collections.Generic.List[string]]::new()
        $bucket = $timeline[$index]
        if ($bucket) {
            foreach ($key in ($bucket.Keys | Sort-Object)) {
                $counts = $bucket[$key]
                $sent += $counts.Sent
                $received += $counts.Received
                $parts.Add("$key $($counts.Sent)/$($counts.Received)")
            }
        }
        $row = "$time | $sent/$received"
        if ($parts.Count) { $row += ' | ' + ($parts -join ' | ') }
        $report.Add($row)
    }
}

function Add-NetworkReport([datetime]$markedAt) {
    if (-not (Test-Path -LiteralPath $tracePath -PathType Leaf)) {
        throw 'Windows не сохранила файл сетевых событий.'
    }

    $eventsRead = 0
    $networkEventsRead = 0
    $timeline = @{}
    $traceReadFailed = $false
    $firstEventAt = $null
    $lastEventAt = $null
    $report.Add("ETW trace bytes: $((Get-Item -LiteralPath $tracePath).Length)")
    try {
        Get-WinEvent -Path $tracePath -Oldest | ForEach-Object {
            $eventsRead++
            if ($_.ProviderId -eq $providerId -or $_.ProviderName -eq $provider) {
                $networkEventsRead++
                $eventAt = if ($_.TimeCreated) { $_.TimeCreated.ToUniversalTime() } else { $null }
                if ($null -ne $eventAt -and $eventAt -le $markedAt) {
                    if ($null -eq $firstEventAt -or $eventAt -lt $firstEventAt) { $firstEventAt = $eventAt }
                    if ($null -eq $lastEventAt -or $eventAt -gt $lastEventAt) { $lastEventAt = $eventAt }
                }
                $eventId = [int]$_.Id
                if (-not $networkEvents.ContainsKey($eventId) -and $null -ne $_.Opcode) {
                    $eventId = [int]$_.Opcode
                }
                $protocol, $family, $action = $networkEvents[$eventId]
                $fields = $_.Properties
                if ($protocol -and $fields.Count -ge 6) {
                    $secondsAgo = if ($null -ne $eventAt) { ($markedAt - $eventAt).TotalSeconds } else { $null }
                    if ($null -eq $secondsAgo -or $secondsAgo -ge 0) {
                        $ownerId = [int]$fields[0].Value
                        $owner = $processNames[$ownerId]
                        if (-not $owner) { $owner = "Unidentified process PID $ownerId" }
                        $portField = if ($action -eq 'Received') { 5 } else { 4 }
                        $destination = Get-NetworkAddress $fields[2].Value $family
                        $source = Get-NetworkAddress $fields[3].Value $family
                        if ($localAddresses.Contains($destination) -and -not $localAddresses.Contains($source)) {
                            $portField = 5
                        } elseif ($localAddresses.Contains($source) -and -not $localAddresses.Contains($destination)) {
                            $portField = 4
                        }
                        $rawPort = [int]$fields[$portField].Value
                        $remotePort = (($rawPort -band 0xff) -shl 8) -bor (($rawPort -shr 8) -band 0xff)
                        $key = "$owner $family $protocol remote port $remotePort"
                        if (-not $connections.ContainsKey($key)) {
                            $connections[$key] = @{
                                Protocol = $protocol; Sent = 0; Received = 0; Connect = 0; Retransmit = 0
                                RecentSent = 0; RecentReceived = 0; LastSend = $null; LastReceive = $null
                            }
                        }
                        $entry = $connections[$key]
                        $entry[$action]++
                        if ($null -ne $secondsAgo) {
                            if ($secondsAgo -le 120 -and $action -in @('Sent', 'Received')) {
                                # Bucket 0 covers the final second, including the marker itself.
                                $index = [math]::Max(0, [int][math]::Ceiling($secondsAgo) - 1)
                                if (-not $timeline.ContainsKey($index)) { $timeline[$index] = @{} }
                                $bucket = $timeline[$index]
                                if (-not $bucket.ContainsKey($key)) {
                                    $bucket[$key] = @{ Sent = 0; Received = 0 }
                                }
                                $bucket[$key][$action]++
                            }
                            if ($action -eq 'Sent') {
                                $entry.LastSend = [math]::Round($secondsAgo, 1)
                                if ($secondsAgo -le 30) { $entry.RecentSent++ }
                            } elseif ($action -eq 'Received') {
                                $entry.LastReceive = [math]::Round($secondsAgo, 1)
                                if ($secondsAgo -le 30) { $entry.RecentReceived++ }
                            }
                        }
                    }
                }
            }
        }
    } catch {
        if ($_.FullyQualifiedErrorId -notlike 'NoMatchingEventsFound*') {
            $traceReadFailed = $true
            $report.Add("ETW read error: $($_.Exception.Message.Replace($traceDirectory, '<temp>'))")
        }
    }

    $report.Add("ETW records read: $eventsRead")
    $report.Add("Kernel network records read: $networkEventsRead")
    if ($null -ne $firstEventAt) {
        $report.Add("First retained network event: $($firstEventAt.ToLocalTime().ToString('o'))")
        $report.Add("Last retained network event: $($lastEventAt.ToLocalTime().ToString('o'))")
    } else {
        $report.Add('Retained network event timestamps: not observed')
    }
    $report.Add('')
    $report.Add('Network activity by process and remote port')
    foreach ($key in ($connections.Keys | Sort-Object)) {
        $entry = $connections[$key]
        $send = if ($null -ne $entry.LastSend) { "$($entry.LastSend) s before marker" } else { 'not observed' }
        $receive = if ($null -ne $entry.LastReceive) { "$($entry.LastReceive) s before marker" } else { 'not observed' }
        $line = "$key, sends: $($entry.Sent), receives: $($entry.Received), last 30 s sends/receives: $($entry.RecentSent)/$($entry.RecentReceived), last send: $send, last receive: $receive"
        if ($entry.Protocol -eq 'TCP') {
            $line += ", connect events: $($entry.Connect), retransmissions: $($entry.Retransmit)"
        }
        $report.Add($line)
    }
    if (-not $connections.Count) {
        $report.Add('No TCP or UDP port activity was read from the Windows trace.')
        $report.Add('Windows socket snapshots by process')
        foreach ($socket in ($socketSummary | Sort-Object)) { $report.Add($socket) }
    }
    if ($traceReadFailed -or $null -eq $firstEventAt) {
        $report.Add('Network activity per second unavailable: incomplete trace or missing timestamps.')
    } else {
        Add-NetworkTimeline $markedAt $firstEventAt $timeline
    }
}

function Add-ProfileReport {
    $summary = @{}
    foreach ($flow in $profileFlows.Values) {
        $owners = @{}
        foreach ($endpoint in @($flow.Local, $flow.Wildcard)) {
            if ($socketOwners.ContainsKey($endpoint)) {
                foreach ($owner in $socketOwners[$endpoint].GetEnumerator()) {
                    $owners[$owner.Key] = $owner.Value
                }
            }
        }
        $process = switch ($owners.Count) {
            0 { 'Unidentified process' }
            1 { $owners.Values | Select-Object -First 1 }
            default { 'Multiple possible processes' }
        }
        $key = "$process IPv4 $($flow.Protocol) remote port $($flow.RemotePort)"
        if (-not $summary.ContainsKey($key)) {
            $summary[$key] = @{ Packets = 0; ProfileMatched = $false; Actions = 0 }
        }
        $row = $summary[$key]
        $row.Packets += $flow.Packets
        $row.ProfileMatched = $row.ProfileMatched -or $flow.ProfileMatched
        $row.Actions += $flow.Actions
    }

    $report.Add('')
    $report.Add('WinWS2 outbound traffic matched to Windows sockets')
    foreach ($key in ($summary.Keys | Sort-Object)) {
        $row = $summary[$key]
        $report.Add("$key, packets seen: $($row.Packets), profile matched: $($row.ProfileMatched), strategy actions logged: $($row.Actions)")
    }
    if (-not $summary.Count) { $report.Add('No outbound TCP or UDP packet headers were logged by WinWS2.') }
}

if ($Mode -eq 'Direct') { $reportPath = Join-Path $PSScriptRoot 'diagnostics-direct.txt' }
$report.Add('zapret24games connection diagnostics')
$report.Add("Windows build: $([Environment]::OSVersion.Version)")

try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Для записи сетевых событий Windows запустите diagnose.cmd от имени администратора.'
    }

    if (-not $Mode) {
        if ([Console]::IsInputRedirected) { throw 'Откройте diagnose.cmd в отдельном окне и выберите режим.' }
        Write-Host '1. UDP'
        Write-Host '2. UDP + TCP'
        Write-Host '3. Без Zapret'
        do {
            $choice = Read-Host 'Выберите режим диагностики (1, 2 или 3)'
        } until ($choice -in @('1', '2', '3'))
        $Mode = @{ '1' = 'UDP'; '2' = 'UDP + TCP'; '3' = 'Direct' }[$choice]
    }
    $useZapret = $Mode -ne 'Direct'
    if (-not $useZapret) { $reportPath = Join-Path $PSScriptRoot 'diagnostics-direct.txt' }
    $report.Add("Mode: $Mode")
    if (-not $PSBoundParameters.ContainsKey('Mode') -and -not $PSBoundParameters.ContainsKey('DurationMinutes')) {
        Write-Host ''
        Write-Host '1. 5 минут'
        Write-Host '2. 30 минут'
        Write-Host '3. 60 минут'
        do {
            $durationChoice = Read-Host 'Выберите длительность (1, 2 или 3; Enter — 5 минут)'
        } until ($durationChoice -in @('', '1', '2', '3'))
        if ($durationChoice) {
            $DurationMinutes = @{ '1' = 5; '2' = 30; '3' = 60 }[$durationChoice]
        }
    }
    $report.Add("Capture limit: ${DurationMinutes} min")
    Assert-ZapretStopped

    $profileArguments = @()
    if ($Mode -eq 'UDP + TCP') { $profileArguments += '--tcp' }
    if ($useZapret) {
        $validation = @(& $launcher @profileArguments --check 2>&1)
        $validationCode = $LASTEXITCODE
        $report.Add("Configuration check exit code: $validationCode")
        foreach ($line in $validation) { $report.Add(([string]$line).Replace($PSScriptRoot, '<project>')) }
        if ($validationCode -ne 0) { throw 'Проверка конфигурации Zapret завершилась ошибкой.' }
    }

    Save-ProcessNames
    Save-SocketSummary
    [void][System.IO.Directory]::CreateDirectory($traceDirectory)
    $startOutput = @(& logman.exe create trace $traceName -p $provider '0xffffffffffffffff' -o $tracePath -f bincirc -max 32 -ets 2>&1)
    if ($LASTEXITCODE -ne 0) {
        $report.Add(($startOutput -join ' ').Replace($traceDirectory, '<temp>'))
        throw 'Windows не запустила запись сетевых событий.'
    }
    $traceRunning = $true
    $report.Add("Capture started: $([DateTimeOffset]::Now.ToString('o'))")
    $session = $null
    $read = $null
    $captureStarted = $false
    $startupMessages = [System.Collections.Generic.List[string]]::new()
    $outboundPacket = $false
    $profileFlow = $null
    $stopReason = "Time limit (${DurationMinutes} min)"

    try {
        if ($useZapret) {
            $start = [System.Diagnostics.ProcessStartInfo]::new()
            $start.FileName = $env:ComSpec
            $start.Arguments = '/d /s /c ""{0}" {1} --diagnose 2>&1"' -f $launcher, ($profileArguments -join ' ')
            $start.WorkingDirectory = $PSScriptRoot
            $start.UseShellExecute = $false
            $start.CreateNoWindow = $true
            $start.RedirectStandardOutput = $true
            $session = [System.Diagnostics.Process]::Start($start)
            $read = $session.StandardOutput.ReadLineAsync()
        }

        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        $nextSnapshot = 0
        $nextSocketSnapshot = 0
        Write-Host "Идёт запись сетевых событий. Лимит — ${DurationMinutes} мин. Нажмите Enter для завершения."
        while ($clock.Elapsed.TotalMinutes -lt $DurationMinutes) {
            if (-not [Console]::IsInputRedirected -and [Console]::KeyAvailable) {
                if ([Console]::ReadKey($true).Key -eq [ConsoleKey]::Enter) {
                    $stopReason = 'Enter pressed'
                    break
                }
            }
            if ($clock.Elapsed.TotalSeconds -ge $nextSnapshot) {
                if (-not $useZapret) { Assert-ZapretStopped }
                Save-ProcessNames
                $nextSnapshot = $clock.Elapsed.TotalSeconds + 1
            }
            if ($clock.Elapsed.TotalSeconds -ge $nextSocketSnapshot) {
                Save-SocketSummary
                $nextSocketSnapshot = $clock.Elapsed.TotalSeconds + 4
            }
            if (-not $read -or -not $read.IsCompleted) {
                Start-Sleep -Milliseconds 25
                continue
            }
            $line = $read.GetAwaiter().GetResult()
            if ($null -eq $line) {
                $stopReason = 'WinWS2 exited'
                break
            }
            switch -Regex ($line) {
                'capture is started' {
                    $captureStarted = $true
                    Write-Host 'WinDivert запущен.'
                }
                '^packet: id=\d+ len=\d+ (outbound|inbound)\b' {
                    $outboundPacket = $Matches[1] -eq 'outbound'
                    $profileFlow = $null
                }
                '^IP4: (\S+) => \S+ proto=(TCP|UDP)\b.*\bsport=(\d+) dport=(\d+)\b' {
                    if ($outboundPacket) {
                        $sourceAddress, $protocol, $sourcePort, $remotePort = $Matches[1], $Matches[2].ToUpperInvariant(), $Matches[3], $Matches[4]
                        $local = "$protocol ${sourceAddress}:$sourcePort"
                        $key = "$local>$remotePort"
                        if (-not $profileFlows.ContainsKey($key)) {
                            $profileFlows[$key] = @{
                                Protocol = $protocol; Local = $local; Wildcard = "$protocol 0.0.0.0:$sourcePort"
                                RemotePort = $remotePort; Packets = 0; ProfileMatched = $false; Actions = 0
                            }
                        }
                        $profileFlow = $profileFlows[$key]
                        $profileFlow.Packets++
                    }
                }
                '(?:desync profile \d+ \(gaming(?:_tcp)?\) matches|^using cached desync profile \d+ \(gaming(?:_tcp)?\))' {
                    if ($profileFlow) { $profileFlow.ProfileMatched = $true }
                }
                '^(?:LUA: )?(?:fake: [0-9a-f]{2}(?:\s|$)|multisplit: sending part)' {
                    if ($profileFlow) {
                        $profileFlow.ProfileMatched = $true
                        $profileFlow.Actions++
                    }
                }
                default {
                    if (-not $captureStarted -and $startupMessages.Count -lt 12 -and $line -match 'error|fail|denied|cannot|unable') {
                        $startupMessages.Add($line.Replace($PSScriptRoot, '<project>'))
                    }
                }
            }
            $read = $session.StandardOutput.ReadLineAsync()
        }
        $markedAt = [DateTimeOffset]::Now
        Write-Host 'Формирование отчёта...'
        $report.Add("Capture marker: $($markedAt.ToString('o'))")
        $report.Add("Stop reason: $stopReason")
        Save-ProcessNames
        Save-SocketSummary
    } finally {
        try {
            if ($session) {
                if ($session.HasExited) {
                    $report.Add("WinWS2 exit code: $($session.ExitCode)")
                } else {
                    & taskkill.exe /PID $session.Id /T /F 2>$null | Out-Null
                    if ($LASTEXITCODE -ne 0) { $report.Add("WinWS2 stop exit code: $LASTEXITCODE") }
                }
                $session.Dispose()
            }
        } finally {
            if ($traceRunning) {
                $stopOutput = @(& logman.exe stop $traceName -ets 2>&1)
                if ($LASTEXITCODE -eq 0) {
                    $traceRunning = $false
                } else {
                    $report.Add(($stopOutput -join ' ').Replace($traceDirectory, '<temp>'))
                }
            }
        }
    }

    if ($useZapret) {
        $report.Add("WinDivert capture started: $captureStarted")
        $report.AddRange($startupMessages)
        if (-not $captureStarted) { $result = 1 }
    }
    if ($traceRunning) { throw "Не удалось завершить сеанс Windows $traceName." }
    Add-NetworkReport $markedAt.UtcDateTime
    if ($useZapret) { Add-ProfileReport }
} catch {
    $report.Add("Diagnostic status: $($_.Exception.Message.Replace($traceDirectory, '<temp>').Replace($PSScriptRoot, '<project>'))")
    Write-Host $_.Exception.Message
    $result = 1
} finally {
    if (-not $traceRunning -and [System.IO.Directory]::Exists($traceDirectory)) {
        try {
            [System.IO.File]::Delete($tracePath)
            [System.IO.Directory]::Delete($traceDirectory)
        } catch {
            $report.Add('Windows did not release all temporary trace files.')
        }
    }
    Set-Content -LiteralPath $reportPath -Value $report -Encoding UTF8
    Write-Host "Отчёт сохранён в $reportPath"
}

exit $result
