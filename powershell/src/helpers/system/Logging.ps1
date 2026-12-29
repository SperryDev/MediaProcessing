# Centralized logging helpers for MediaProcessing.

# Level ranking for threshold behavior (Debug < Info < Warning < Error < Silent)
$script:MediaProcessingLogLevelRank = @{
    Debug   = 10
    Info    = 20
    Warning = 30
    Error   = 40
    Silent  = 100
}

$script:MediaProcessingDefaultLogging = [PSCustomObject]@{
    consoleLevel = 'Info'
    fileLevel    = 'Debug'
    fileEnabled  = $true
    filePath     = $null
}

$script:MediaProcessingLoggingContext = $null
$script:MediaProcessingLastConsoleFunction = $null
$script:MediaProcessingHasConsoleOutput = $false
$script:MediaProcessingLastConsoleEventType = $null
$script:MediaProcessingCancellation = [PSCustomObject]@{
    IsRequested = $false
    Signal      = $null
    Registered  = $false
}

$script:MediaProcessingProgressState = [PSCustomObject]@{
    Step         = $null  # PSCustomObject { Label; Current; Total; Unit }
    Orchestrator = $null  # PSCustomObject { Label; Current; Total }
    Chunk        = $null  # PSCustomObject { Label; Current; Total } — only when batches > 1
    ActiveLines  = 0      # rows currently reserved at the bottom for bars + separator
}

# Thread-safe counter for parallel step progress.
# A System.int64[] (single-element) is a reference type — $using: in ForEach-Object -Parallel
# passes the same heap object to every runspace, making Interlocked.Increment visible on the
# main thread without any shared-memory or mutex overhead.
$script:MediaProcessingParallelCounter = [long[]]::new(1)   # [0] = current count
$script:MediaProcessingParallelRenderJob = $null             # Start-ThreadJob render loop

function script:Normalize-LogLevel {
    param([string]$Level, [string]$Fallback = 'Info')
    if ([string]::IsNullOrWhiteSpace($Level)) { return $Fallback }
    $l = $Level.Trim()
    switch -Regex ($l) {
        '^(?i)(debug|verbose)$' { return 'Debug' }
        '^(?i)info$'            { return 'Info' }
        '^(?i)warn(ing)?$'      { return 'Warning' }
        '^(?i)error$'           { return 'Error' }
        '^(?i)silent$'          { return 'Silent' }
        '^(?i)auto$'            { return $Fallback }   # 'auto' resolves to the caller's default
        default                 { return $Fallback }
    }
}

function script:Get-DefaultLogFilePath {
    param(
        [string]$BatchJsonPath,
        [string]$BasePath
    )

    if ($BatchJsonPath) {
        $folder = Split-Path -Path $BatchJsonPath -Parent
        $name = [System.IO.Path]::GetFileNameWithoutExtension($BatchJsonPath)
        if (-not [string]::IsNullOrWhiteSpace($folder) -and -not [string]::IsNullOrWhiteSpace($name)) {
            return (Join-Path -Path $folder -ChildPath ($name + '.log'))
        }
    }

    if ($BasePath -and (Test-Path -LiteralPath $BasePath)) {
        return (Join-Path -Path $BasePath -ChildPath 'MediaProcessing.log')
    }

    return (Join-Path -Path $env:TEMP -ChildPath 'MediaProcessing.log')
}

function Get-DefaultLoggingConfig {
    [CmdletBinding()]
    param(
        [string]$BatchJsonPath,
        [string]$BasePath
    )

    $filePath = script:Get-DefaultLogFilePath -BatchJsonPath $BatchJsonPath -BasePath $BasePath
    return [PSCustomObject]@{
        consoleLevel = 'Info'
        fileLevel    = 'Debug'
        fileEnabled  = $true
        filePath     = $filePath
    }
}

function Resolve-LoggingConfigFromBatch {
    [CmdletBinding()]
    param(
        [string]$BatchJsonPath,
        [string]$BasePath,
        [object]$OverrideLogging
    )

    $cfg = Get-DefaultLoggingConfig -BatchJsonPath $BatchJsonPath -BasePath $BasePath

    # Apply global settings logging as a fallback (set by Initialize-DestDir).
    # Batch JSON and OverrideLogging both take precedence over this.
    if ($null -ne $script:MediaProcessingGlobalLoggingFallback) {
        $glog = $script:MediaProcessingGlobalLoggingFallback
        if ($glog.PSObject.Properties.Name -contains 'consoleLevel') { $cfg.consoleLevel = script:Normalize-LogLevel -Level $glog.consoleLevel -Fallback $cfg.consoleLevel }
        if ($glog.PSObject.Properties.Name -contains 'fileLevel') { $cfg.fileLevel = script:Normalize-LogLevel -Level $glog.fileLevel -Fallback $cfg.fileLevel }
        if ($glog.PSObject.Properties.Name -contains 'fileEnabled') { $cfg.fileEnabled = [bool]$glog.fileEnabled }
        if ($glog.PSObject.Properties.Name -contains 'filePath' -and -not [string]::IsNullOrWhiteSpace([string]$glog.filePath)) {
            $cfg.filePath = [string]$glog.filePath
        }
    }

    # Apply logging config from the batch JSON (takes precedence over global fallback).
    if ($BatchJsonPath -and (Test-Path -LiteralPath $BatchJsonPath)) {
        try {
            $batchObj = Get-Content -LiteralPath $BatchJsonPath -Raw -Encoding UTF8 | ConvertFrom-Json
            if ($batchObj.PSObject.Properties.Name -contains 'logging' -and $null -ne $batchObj.logging) {
                $blog = $batchObj.logging
                if ($blog.PSObject.Properties.Name -contains 'consoleLevel') { $cfg.consoleLevel = script:Normalize-LogLevel -Level $blog.consoleLevel -Fallback $cfg.consoleLevel }
                if ($blog.PSObject.Properties.Name -contains 'fileLevel') { $cfg.fileLevel = script:Normalize-LogLevel -Level $blog.fileLevel -Fallback $cfg.fileLevel }
                if ($blog.PSObject.Properties.Name -contains 'fileEnabled') { $cfg.fileEnabled = [bool]$blog.fileEnabled }
                if ($blog.PSObject.Properties.Name -contains 'logFileEnabled') { $cfg.fileEnabled = [bool]$blog.logFileEnabled }
                if ($blog.PSObject.Properties.Name -contains 'filePath' -and -not [string]::IsNullOrWhiteSpace([string]$blog.filePath)) {
                    $cfg.filePath = [string]$blog.filePath
                }
            }
        } catch {
            Write-Verbose "Resolve-LoggingConfigFromBatch: could not read logging config from batch JSON: $_"
        }
    }

    if ($OverrideLogging) {
        if ($OverrideLogging.PSObject.Properties.Name -contains 'consoleLevel') { $cfg.consoleLevel = script:Normalize-LogLevel -Level $OverrideLogging.consoleLevel -Fallback $cfg.consoleLevel }
        if ($OverrideLogging.PSObject.Properties.Name -contains 'fileLevel') { $cfg.fileLevel = script:Normalize-LogLevel -Level $OverrideLogging.fileLevel -Fallback $cfg.fileLevel }
        if ($OverrideLogging.PSObject.Properties.Name -contains 'fileEnabled') { $cfg.fileEnabled = [bool]$OverrideLogging.fileEnabled }
        if ($OverrideLogging.PSObject.Properties.Name -contains 'logFileEnabled') { $cfg.fileEnabled = [bool]$OverrideLogging.logFileEnabled }
        if ($OverrideLogging.PSObject.Properties.Name -contains 'filePath' -and -not [string]::IsNullOrWhiteSpace([string]$OverrideLogging.filePath)) {
            $cfg.filePath = [string]$OverrideLogging.filePath
        }
    }

    if (-not $cfg.filePath) {
        $cfg.filePath = script:Get-DefaultLogFilePath -BatchJsonPath $BatchJsonPath -BasePath $BasePath
    }

    # Resolve any remaining 'auto' placeholders to module defaults.
    if ($cfg.consoleLevel -eq 'auto') { $cfg.consoleLevel = 'Info' }
    if ($cfg.fileLevel -eq 'auto') { $cfg.fileLevel = 'Debug' }

    return $cfg
}

function Initialize-ProcessingLogging {
    [CmdletBinding()]
    param(
        [string]$BatchJsonPath,
        [string]$BasePath,
        [object]$Logging
    )

    $cfg = Resolve-LoggingConfigFromBatch -BatchJsonPath $BatchJsonPath -BasePath $BasePath -OverrideLogging $Logging

    $script:MediaProcessingLoggingContext = [PSCustomObject]@{
        consoleLevel  = script:Normalize-LogLevel -Level $cfg.consoleLevel -Fallback 'Info'
        fileLevel     = script:Normalize-LogLevel -Level $cfg.fileLevel -Fallback 'Debug'
        fileEnabled   = [bool]$cfg.fileEnabled
        filePath      = [string]$cfg.filePath
        batchJsonPath = $BatchJsonPath
        basePath      = $BasePath
        startedAt     = (Get-Date)
    }
    $script:MediaProcessingLastConsoleFunction = $null
    $script:MediaProcessingHasConsoleOutput = $false
    $script:MediaProcessingLastConsoleEventType = $null

    if ($script:MediaProcessingLoggingContext.fileEnabled -and $script:MediaProcessingLoggingContext.filePath) {
        try {
            $parent = Split-Path -Path $script:MediaProcessingLoggingContext.filePath -Parent
            if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -Path $parent -ItemType Directory -Force -ErrorAction Stop | Out-Null }
            if (-not (Test-Path -LiteralPath $script:MediaProcessingLoggingContext.filePath)) {
                New-Item -Path $script:MediaProcessingLoggingContext.filePath -ItemType File -Force -ErrorAction Stop | Out-Null
            }
            else {
                # Ensure each run starts with a fresh log file so error reports do not
                # capture stale warnings or errors from prior pipeline executions.
                Set-Content -LiteralPath $script:MediaProcessingLoggingContext.filePath -Value '' -Encoding UTF8 -ErrorAction Stop
            }
        }
        catch {
            Write-Verbose "Initialize-ProcessingLogging: file sink unavailable: $($_.Exception.Message)"
            $script:MediaProcessingLoggingContext.fileEnabled = $false
        }
    }

    # Stamp the resolved log file path into batch.logs.logFile so the pipeline
    # batch records where its log is without carrying logging config fields.
    if ($BatchJsonPath -and (Test-Path -LiteralPath $BatchJsonPath) -and $script:MediaProcessingLoggingContext.filePath) {
        try {
            $__logBatch = Read-BatchJson -Path $BatchJsonPath
            if ($null -ne $__logBatch) {
                if (-not ($__logBatch.PSObject.Properties.Name -contains 'logs') -or $null -eq $__logBatch.logs) {
                    $__logBatch | Add-Member -NotePropertyName 'logs' -NotePropertyValue ([PSCustomObject]@{ logFile = ''; errorJsonFile = '' }) -Force
                }
                $__logBatch.logs | Add-Member -NotePropertyName 'logFile' -NotePropertyValue $script:MediaProcessingLoggingContext.filePath -Force
                [void](Write-BatchJson -BatchObject $__logBatch -Path $BatchJsonPath)
            }
        }
        catch {
            Write-Verbose "Initialize-ProcessingLogging: could not stamp logFile into batch — $($_.Exception.Message)"
        }
    }

    return $script:MediaProcessingLoggingContext
}

function script:Test-LogEnabledForThreshold {
    param(
        [string]$MessageLevel,
        [string]$ThresholdLevel
    )

    $m = script:Normalize-LogLevel -Level $MessageLevel -Fallback 'Info'
    $t = script:Normalize-LogLevel -Level $ThresholdLevel -Fallback 'Info'

    return ($script:MediaProcessingLogLevelRank[$m] -ge $script:MediaProcessingLogLevelRank[$t])
}

function script:Format-HumanProcessingLogLine {
    param(
        [string]$Timestamp,
        [string]$Level,
        [string]$EventType,
        [string]$Function,
        [string]$Message,
        [int]$StepIndex,
        [int]$StepTotal,
        [int]$BatchIndex,
        [int]$BatchTotal,
        [string]$FileName,
        [string]$Action,
        [string]$Outcome,
        [string]$Reason,
        [string]$Signal
    )

    $displayLevel = if ($EventType -eq 'FatalError') { 'FATAL' } elseif ($Level) { $Level.ToUpperInvariant() } else { 'INFO' }
    $displayTime = $Timestamp
    try { $displayTime = ([datetime]$Timestamp).ToLocalTime().ToString('HH:mm:ss') } catch { Write-Verbose 'Format-HumanProcessingLogLine: timestamp parse failed.' }

    $headlineParts = [System.Collections.ArrayList]::new()
    [void]$headlineParts.Add("[$displayTime]")
    [void]$headlineParts.Add("[$displayLevel]")

    # Keep human output stable and close to CLI examples.
    $prefix = switch ($EventType) {
        'FunctionStart' {
            ''
        }
        'BatchStart' {
            "$Function/$EventType -"
        }
        'BatchFinished' {
            "$Function/$EventType -"
        }
        'FunctionSummary' {
            ''
        }
        'StepStart' {
            ''
        }
        'StepSummary' {
            ''
        }
        'SummaryBlock' {
            "$Function/$EventType -"
        }
        default {
            if ($EventType -in @('Progress', 'StepError', 'FileAction', 'NoFilesFound', 'StepSkipped',
                                  'ModelCheck', 'ModelManifest', 'Setup', 'SecurityNotice',
                                  'SecurityExclusionAdded', 'SecurityExclusionSkipped', 'SecurityScanSummary',
                                  'SecurityScanClean', 'SecurityScanStart', 'SecurityScanFailed',
                                  'FatalError')) {
                ''
            }
            else {
                "$Function/$EventType -"
            }
        }
    }
    $detailParts = [System.Collections.ArrayList]::new()
    # Suppress batch detail when there is only one batch or the message already says "batch N of M".
    if ($BatchIndex -gt 0 -and $BatchTotal -gt 1 -and ($Message -notmatch '(?i)batch\s+\d+\s*(of|/)\s*\d+')) { [void]$detailParts.Add("batch $BatchIndex/$BatchTotal") }
    # Suppress step detail when the message already says "Step N of M" or "step N/M".
    if ($StepIndex -gt 0 -and $StepTotal -gt 0 -and ($Message -notmatch '(?i)step\s+\d+\s*(of|/)\s*\d+')) { [void]$detailParts.Add("step $StepIndex/$StepTotal") }
    # Suppress action detail when the action name already appears literally in the message.
    if ($Action -and ($Message -notmatch '(?i)action\s*:') -and ($Message -notmatch [regex]::Escape($Action))) { [void]$detailParts.Add("action: $Action") }
    if ($Outcome) { [void]$detailParts.Add("outcome: $Outcome") }
    if ($Signal) { [void]$detailParts.Add("signal: $Signal") }
    if ($FileName) {
        try { [void]$detailParts.Add("file: $([System.IO.Path]::GetFileName($FileName))") }
        catch { [void]$detailParts.Add("file: $FileName") }
    }
    if ($Reason) { [void]$detailParts.Add("reason: $Reason") }

    $msg = if ($Message) { $Message } else { '' }

    if ($EventType -eq 'FunctionStart' -and $msg -match '(?i)^starting\s+') {
        $prefix = ''
    }

    # Multi-line messages (e.g. pre-built tables) skip the prefix so columns stay aligned.
    if ($msg -match "`n") {
        $line = (($headlineParts -join ' ') + "`n" + $msg)
        return $line.Trim()
    }

    if (-not [string]::IsNullOrWhiteSpace($prefix)) { [void]$headlineParts.Add($prefix) }

    if ($EventType -eq 'FunctionSummary') {
        $msg = ($msg -replace '^(?i)(?:[^:]+\s+)?summary:\s*', 'Summary: ').Trim()
        $msg = ($msg -replace '^(?i)(photo|video|screenshot|live photo) rename completed\.\s*', '').Trim()
        # Strip trailing key=value stats — they are rendered as a table by Write-ProcessingLog.
        $msg = ($msg -replace '\.\s+\w+=\S+.*$', '.').Trim()
    }
    if ($EventType -eq 'StepSummary') {
        $msg = ($msg -replace '^(?i)(?:[^:]+\s+)?summary:\s*', 'Summary: ').Trim()
    }

    $line = (($headlineParts -join ' ') + ' ' + $msg)
    if ($detailParts.Count -gt 0) {
        $line = "$line ($($detailParts -join '; '))"
    }

    return $line.Trim()
}

# Renders an ASCII table with +---+ borders.
# Columns: array of @{ Header; Width; Align ('L'|'R') }
# Rows / FooterRows: arrays of string arrays, one string per column.
function script:Write-Table {
    param(
        [Parameter(Mandatory = $true)][hashtable[]]$Columns,
        [Parameter(Mandatory = $true)][string[][]]$Rows,
        [Parameter(Mandatory = $false)][string[][]]$FooterRows = @()
    )

    $sep = '  +' + (($Columns | ForEach-Object { '-' * ($_.Width + 2) }) -join '+') + '+'
    $hdr = '  |' + (($Columns | ForEach-Object {
        $h = $_.Header
        if ($_.Align -eq 'R') { " $($h.PadLeft($_.Width)) |" } else { " $($h.PadRight($_.Width)) |" }
    }) -join '') + ''

    Write-Information $sep -InformationAction Continue
    Write-Information $hdr -InformationAction Continue
    Write-Information $sep -InformationAction Continue
    foreach ($row in $Rows) {
        $line = '  |'
        for ($i = 0; $i -lt $Columns.Count; $i++) {
            $val = if ($i -lt $row.Count) { [string]$row[$i] } else { '' }
            if ($Columns[$i].Align -eq 'R') { $line += " $($val.PadLeft($Columns[$i].Width)) |" }
            else { $line += " $($val.PadRight($Columns[$i].Width)) |" }
        }
        Write-Information $line -InformationAction Continue
    }
    if ($FooterRows.Count -gt 0) {
        Write-Information $sep -InformationAction Continue
        foreach ($row in $FooterRows) {
            $line = '  |'
            for ($i = 0; $i -lt $Columns.Count; $i++) {
                $val = if ($i -lt $row.Count) { [string]$row[$i] } else { '' }
                if ($Columns[$i].Align -eq 'R') { $line += " $($val.PadLeft($Columns[$i].Width)) |" }
                else { $line += " $($val.PadRight($Columns[$i].Width)) |" }
            }
            Write-Information $line -InformationAction Continue
        }
    }
    Write-Information $sep -InformationAction Continue
}

# Parses "key=value; key=value" from a FunctionSummary message and renders a
# bordered two-column table.  Non-numeric values (model names, paths, etc.)
# are excluded — only numeric stats are shown.
function script:Format-KvSummaryTable {
    param([string]$Message)

    if ($Message -notmatch '\.\s+(\w+=\S+.*)$') { return @() }
    $statsPart = $Matches[1] -replace '\s*\(outcome:[^)]*\)', '' -replace '\s*\.$', ''

    $pairs = [System.Collections.Generic.List[System.Tuple[string,string]]]::new()
    foreach ($token in ($statsPart -split ';\s*|\s+(?=\w+=)')) {
        $token = $token.Trim()
        if ($token -match '^(\w+)=(.*)$') {
            $k = $Matches[1]; $v = $Matches[2].Trim()
            # Only include numeric values (integers, decimals, negative, byte sizes like "12.3 MB")
            if ($v -match '^-?\d[\d.,]*(\s+(bytes?|KB|MB|GB|TB))?$') {
                $pairs.Add([System.Tuple[string,string]]::new($k, $v))
            }
        }
    }
    if ($pairs.Count -eq 0) { return @() }

    $kw = ($pairs | ForEach-Object { $_.Item1.Length } | Measure-Object -Maximum).Maximum
    $vw = ($pairs | ForEach-Object { $_.Item2.Length } | Measure-Object -Maximum).Maximum
    $kw = [Math]::Max($kw, 4); $vw = [Math]::Max($vw, 5)

    $cols = @(
        @{ Header = 'Stat'; Width = $kw; Align = 'L' }
        @{ Header = 'Value'; Width = $vw; Align = 'R' }
    )
    $rows = @($pairs | ForEach-Object { [string[]]@($_.Item1, $_.Item2) })

    $lines = [System.Collections.ArrayList]::new()
    $sep = '  +' + (($cols | ForEach-Object { '-' * ($_.Width + 2) }) -join '+') + '+'
    [void]$lines.Add($sep)
    [void]$lines.Add('  |' + " $('Stat'.PadRight($kw)) |" + " $('Value'.PadLeft($vw)) |")
    [void]$lines.Add($sep)
    foreach ($p in $pairs) {
        [void]$lines.Add('  |' + " $($p.Item1.PadRight($kw)) |" + " $($p.Item2.PadLeft($vw)) |")
    }
    [void]$lines.Add($sep)
    return $lines.ToArray()
}

function script:Supports-ColorizedInformation {
    try {
        if ([Console]::IsOutputRedirected) { return $false }
        if ($Host -and $Host.UI -and $Host.UI.SupportsVirtualTerminal) { return $true }
    }
    catch { return $false }
    return $false
}

function script:Colorize-ProcessingLogLine {
    param(
        [Parameter(Mandatory = $true)][string]$Line,
        [Parameter(Mandatory = $true)][string]$Level
    )

    $supportsColorizedInformation = $false
    try {
        $supportsColorizedInformation = script:Supports-ColorizedInformation
    }
    catch {
        try {
            $supportsColorizedInformation = Supports-ColorizedInformation
        }
        catch {
            $supportsColorizedInformation = $false
        }
    }

    if (-not $supportsColorizedInformation) { return $Line }

    $esc = [char]27
    $reset = "${esc}[0m"
    $tsColor = "${esc}[32m" # green
    $lvlColor = switch ($Level) {
        'Error' { "${esc}[31m" }
        'Warning' { "${esc}[33m" }
        'Debug' { "${esc}[90m" }
        default { "${esc}[36m" } # info cyan
    }

    if ($Line -match '^(\[[0-9]{2}:[0-9]{2}:[0-9]{2}\])\s+(\[[A-Z]+\])\s+(.*)$') {
        $body = $Matches[3]
        $stepColor = "${esc}[32m"  # green
        $stepNameColor = "${esc}[33m"  # yellow
        $body = [regex]::Replace($body, '^(Step\s+\d+\s+of\s+\d+:)\s*(\S.*)?$', {
                param($m)
                $prefix = $stepColor + $m.Groups[1].Value + $reset
                $name = $m.Groups[2].Value
                if ($name) { return ($prefix + ' ' + $stepNameColor + $name + $reset) }
                return $prefix
            })
        $body = [regex]::Replace($body, '^(Beginning\s+batch\s+\d+\s+of\s+\d+\s+with\s+\d+\s+file\(s\)\.?)', { param($m) return ($stepColor + $m.Groups[1].Value + $reset) })
        $body = [regex]::Replace($body, '^(Finished\s+batch\s+\d+\s+of\s+\d+\s+with\s+\d+\s+file\(s\)\.?)', { param($m) return ($stepColor + $m.Groups[1].Value + $reset) })
        $body = [regex]::Replace($body, '(\(outcome:\s*([^\)]+)\))', {
                param($m)
                $outcomeText = $m.Groups[2].Value.Trim()
                $outcomeColor = if ($outcomeText -match '(?i)^success$') { "${esc}[32m" } else { "${esc}[31m" }
                return ($outcomeColor + $m.Groups[1].Value + $reset)
            })
        return ($tsColor + $Matches[1] + $reset + ' ' + $lvlColor + $Matches[2] + $reset + ' ' + $body)
    }
    return $Line
}

function script:Write-ProcessingPerfLog {
    param(
        [Parameter(Mandatory = $true)][string]$PerfLine
    )

    $ctx = $script:MediaProcessingLoggingContext
    $ts = (Get-Date).ToString('o')

    $supportsColor = $false
    try { $supportsColor = script:Supports-ColorizedInformation } catch { Write-Verbose "Write-ProcessingPerfLog: color check failed: $($_.Exception.Message)" }

    $displayTime = try { ([datetime]$ts).ToLocalTime().ToString('HH:mm:ss') } catch { '' }
    $humanLine = "[$displayTime] [PERF] $PerfLine"

    if ($supportsColor) {
        $esc      = [char]27
        $reset    = "${esc}[0m"
        $tsColor  = "${esc}[32m"   # green  — timestamp
        $lvlColor = "${esc}[31m"   # red    — [PERF]
        $stepColor = "${esc}[32m"  # green  — "Step N of M:"
        $timeColor = "${esc}[33m"  # yellow — elapsed time

        $coloredBody = $PerfLine
        # Color "Step N of M:" green
        $coloredBody = [regex]::Replace($coloredBody, '(Step\s+\d+\s+of\s+\d+:)', { param($m) return ($stepColor + $m.Groups[1].Value + $reset) })
        # Color the elapsed time (hh:mm:ss.mmm at end of the label segment, before the trailing reason in parens)
        $coloredBody = [regex]::Replace($coloredBody, '(\d{2}:\d{2}:\d{2}\.\d{3})(?=\s|$|\s*\()', { param($m) return ($timeColor + $m.Groups[1].Value + $reset) })
        $consoleLine = "${tsColor}[$displayTime]${reset} ${lvlColor}[PERF]${reset} $coloredBody"
    }
    else {
        $consoleLine = $humanLine
    }

    script:Clear-ActiveProgressBars
    Write-Information $consoleLine -InformationAction Continue
    script:Render-ActiveProgressBars

    if ($ctx -and $ctx.fileEnabled -and $ctx.filePath) {
        $structuredLine = "ts=$ts | level=Perf | event=PerfStep | message=$PerfLine"
        try { Add-Content -LiteralPath $ctx.filePath -Value $structuredLine -Encoding UTF8 -ErrorAction Stop }
        catch { Write-Verbose "Write-ProcessingPerfLog: file sink failed: $($_.Exception.Message)" }
    }
}

function Write-CleanMediaSummaryBlock {
    [CmdletBinding()]
    param(
        [Alias('SummaryTitle')]
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][pscustomobject]$Stats
    )

    $P = $Stats.PSObject.Properties.Name
    $S = { param($k) if ($P -contains $k -and $Stats.$k) { [string]$Stats.$k } else { '-' } }

    # Build rows as a list of string arrays — avoids PS unrolling issues with @()
    $rows   = [System.Collections.Generic.List[string[]]]::new()
    $footer = [System.Collections.Generic.List[string[]]]::new()

    $rows.Add([string[]]@('Find-MediaDuplicates',    [string]$Stats.DuplicatesFound,   (& $S 'DedupSpaceSaved')))
    $rows.Add([string[]]@('Repair-FileExtensions',   [string]$Stats.ExtensionsFixed,   '-'))
    $rows.Add([string[]]@('Check-Integrity Corrupt', [string]$Stats.CorruptDetected,   (& $S 'CorruptSpaceSaved')))
    $rows.Add([string[]]@('Repair-ExifMetadata',     [string]$Stats.ExifRepaired,      '-'))
    $rows.Add([string[]]@('Enrich-MediaMetadata',    [string]$Stats.MetadataEnriched,  '-'))
    $rows.Add([string[]]@('Convert-MovToMp4',        [string]$Stats.Converted,         (& $S 'MovSpaceSaved')))
    $rows.Add([string[]]@('Convert-StillMedia',      [string]$Stats.StillConverted,    (& $S 'StillSpaceSaved')))
    $rows.Add([string[]]@('Sync-FileDates',          [string]$Stats.DatesSynced,       '-'))
    $rows.Add([string[]]@('Rename-LivePhotos',        [string]$Stats.LivePhotosRenamed, '-'))
    $rows.Add([string[]]@('Rename-Photos',           [string]$Stats.PhotosRenamed,     '-'))
    $rows.Add([string[]]@('Rename-Screenshots',      [string]$Stats.ScreenshotsRenamed,'-'))
    $rows.Add([string[]]@('Rename-Videos',           [string]$Stats.VideosRenamed,     '-'))
    $footer.Add([string[]]@('Errors',      [string]$Stats.Errors,     '-'))
    $footer.Add([string[]]@('Total Files', [string]$Stats.TotalFiles, (& $S 'TotalSpaceSaved')))

    $hasSaved = $P -contains 'MovSpaceSaved' -or $P -contains 'StillSpaceSaved' -or $P -contains 'TotalSpaceSaved'
    $all = [System.Collections.Generic.List[string[]]]::new(); foreach ($r in $rows) { $all.Add($r) }; foreach ($r in $footer) { $all.Add($r) }
    $lw  = ($all | ForEach-Object { $_[0].Length } | Measure-Object -Maximum).Maximum; $lw = [Math]::Max($lw, 4)
    $cw  = ($all | ForEach-Object { $_[1].Length } | Measure-Object -Maximum).Maximum; $cw = [Math]::Max($cw, 5)
    $sw  = if ($hasSaved) { [Math]::Max(($all | ForEach-Object { $_[2].Length } | Measure-Object -Maximum).Maximum, 5) } else { 0 }

    if (-not [string]::IsNullOrWhiteSpace($Title)) {
        Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function 'Write-CleanMediaSummaryBlock' -Message $Title.Trim()
        Write-Information ("  {0}" -f $Title.Trim()) -InformationAction Continue
    }

    # File-type breakdown — shown above the pipeline table when present
    $bd = if ($P -contains 'FileBreakdown' -and $Stats.FileBreakdown) { $Stats.FileBreakdown } else { $null }
    if ($null -ne $bd -and $bd.ByExtension -and $bd.ByExtension.Count -gt 0) {
        $brows = [System.Collections.Generic.List[string[]]]::new()
        foreach ($ext in $bd.ByExtension.Keys) { $brows.Add([string[]]@($ext, [string]$bd.ByExtension[$ext])) }
        $blw = [Math]::Max(($brows | ForEach-Object { $_[0].Length } | Measure-Object -Maximum).Maximum, 9)
        $bcw = [Math]::Max(($brows | ForEach-Object { $_[1].Length } | Measure-Object -Maximum).Maximum, 5)
        $bcols = @(@{ Header = 'Extension'; Width = $blw; Align = 'L' }, @{ Header = 'Count'; Width = $bcw; Align = 'R' })
        script:Write-Table -Columns $bcols -Rows $brows.ToArray()
        Write-Information '' -InformationAction Continue
    }

    $cols = if ($hasSaved) {
        @(@{ Header = 'Step'; Width = $lw; Align = 'L' }, @{ Header = 'Count'; Width = $cw; Align = 'R' }, @{ Header = 'Saved'; Width = $sw; Align = 'R' })
    } else {
        @(@{ Header = 'Step'; Width = $lw; Align = 'L' }, @{ Header = 'Count'; Width = $cw; Align = 'R' })
    }
    script:Write-Table -Columns $cols -Rows $rows.ToArray() -FooterRows $footer.ToArray()
}

function Write-InstagramSectionSummaryBlock {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$SectionName,
        [Parameter(Mandatory = $true)][pscustomobject]$Stats
    )

    $rows   = [System.Collections.Generic.List[string[]]]::new()
    $footer = [System.Collections.Generic.List[string[]]]::new()
    $rows.Add([string[]]@('Files in',            [string]$Stats.FilesIn))
    $rows.Add([string[]]@('Non-media files',     [string]$Stats.NonMediaFiles))
    $rows.Add([string[]]@('Matched',             [string]$Stats.Matched))
    $rows.Add([string[]]@('Orphans',             [string]$Stats.Orphans))
    $rows.Add([string[]]@('GPS embedded',        [string]$Stats.GPSEmbedded))
    $rows.Add([string[]]@('Repair-ExifMetadata', [string]$Stats.ExifRepaired))
    $rows.Add([string[]]@('Convert-MovToMp4',    [string]$Stats.Converted))
    $rows.Add([string[]]@('Convert-StillMedia',  [string]$Stats.StillConverted))
    $rows.Add([string[]]@('Sync-FileDates',      [string]$Stats.DatesSynced))
    $footer.Add([string[]]@('Errors', [string]$Stats.Errors))

    $all = [System.Collections.Generic.List[string[]]]::new(); foreach ($r in $rows) { $all.Add($r) }; foreach ($r in $footer) { $all.Add($r) }
    $lw  = [Math]::Max(($all | ForEach-Object { $_[0].Length } | Measure-Object -Maximum).Maximum, 4)
    $cw  = [Math]::Max(($all | ForEach-Object { $_[1].Length } | Measure-Object -Maximum).Maximum, 5)
    $cols = @(@{ Header = 'Step'; Width = $lw; Align = 'L' }, @{ Header = 'Count'; Width = $cw; Align = 'R' })

    Write-ProcessingLog -Level 'Info' -EventType 'SummaryBlock' -Function 'Repair-InstagramMetadata' `
        -Message ("Section summary: $SectionName")
    script:Write-Table -Columns $cols -Rows $rows.ToArray() -FooterRows $footer.ToArray()
}

function Write-SnapchatSummaryBlock {
    [CmdletBinding()]
    param(
        [Alias('SummaryTitle')]
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][pscustomobject]$Stats
    )

    Write-ProcessingLog -Level 'Info' -EventType 'SummaryBlock' -Function 'Repair-SnapchatMetadata' -Message $Title

    $rows   = [System.Collections.Generic.List[string[]]]::new()
    $footer = [System.Collections.Generic.List[string[]]]::new()
    $rows.Add([string[]]@('Memories matched',    [string]($Stats.MemoriesProcessed  - $Stats.MemoriesOrphans)))
    $rows.Add([string[]]@('Chat media matched',  [string]($Stats.ChatMediaProcessed - $Stats.ChatOrphans)))
    $rows.Add([string[]]@('Gallery matched',     [string]($Stats.GalleryProcessed   - $Stats.GalleryOrphans)))
    $rows.Add([string[]]@('Orphans',             [string]$Stats.OrphansRenamed))
    $rows.Add([string[]]@('GPS embedded',        [string]$Stats.GPSEmbedded))
    $rows.Add([string[]]@('Repair-ExifMetadata', [string]$Stats.ExifRepaired))
    $rows.Add([string[]]@('Metadata written',    [string]$Stats.MetadataWritten))
    $rows.Add([string[]]@('Convert-MovToMp4',    [string]$Stats.Converted))
    $rows.Add([string[]]@('Convert-StillMedia',  [string]$Stats.StillConverted))
    $rows.Add([string[]]@('Find-Duplicates',     [string]$Stats.DuplicatesFound))
    $rows.Add([string[]]@('Check-Integrity',     [string]$Stats.CorruptDetected))
    $rows.Add([string[]]@('Sync-FileDates',      [string]$Stats.DatesSynced))
    $rows.Add([string[]]@('Rename-LivePhotos',   [string]$Stats.LivePhotosPaired))
    $rows.Add([string[]]@('Rename-Screenshots',  [string]$Stats.ScreenshotsRenamed))
    $footer.Add([string[]]@('Errors',          [string]$Stats.Errors))
    $footer.Add([string[]]@('Total processed', [string]($Stats.MemoriesProcessed + $Stats.ChatMediaProcessed + $Stats.GalleryProcessed)))

    $all = [System.Collections.Generic.List[string[]]]::new(); foreach ($r in $rows) { $all.Add($r) }; foreach ($r in $footer) { $all.Add($r) }
    $lw  = [Math]::Max(($all | ForEach-Object { $_[0].Length } | Measure-Object -Maximum).Maximum, 4)
    $cw  = [Math]::Max(($all | ForEach-Object { $_[1].Length } | Measure-Object -Maximum).Maximum, 5)
    $cols = @(@{ Header = 'Step'; Width = $lw; Align = 'L' }, @{ Header = 'Count'; Width = $cw; Align = 'R' })
    script:Write-Table -Columns $cols -Rows $rows.ToArray() -FooterRows $footer.ToArray()
}

function Write-TikTokSummaryBlock {
    [CmdletBinding()]
    param(
        [Alias('SummaryTitle')]
        [Parameter(Mandatory = $true)][string]$Title,
        [Parameter(Mandatory = $true)][pscustomobject]$Stats
    )

    Write-ProcessingLog -Level 'Info' -EventType 'SummaryBlock' -Function 'Repair-TikTokMedia' -Message $Title

    $rows   = [System.Collections.Generic.List[string[]]]::new()
    $footer = [System.Collections.Generic.List[string[]]]::new()
    $rows.Add([string[]]@('Videos downloaded',   [string][int]$Stats.VideosDownloaded))
    $rows.Add([string[]]@('Cover images',        [string][int]$Stats.CoverImagesDownloaded))
    $rows.Add([string[]]@('Repair-ExifMetadata', [string][int]$Stats.ExifRepaired))
    $rows.Add([string[]]@('Metadata written',    [string][int]$Stats.MetadataEnriched))
    $rows.Add([string[]]@('Convert-MovToMp4',    [string][int]$Stats.Converted))
    $rows.Add([string[]]@('Convert-StillMedia',  [string][int]$Stats.StillConverted))
    $rows.Add([string[]]@('Thumbnails embedded', [string][int]$Stats.ThumbnailsEmbedded))
    $rows.Add([string[]]@('Find-Duplicates',     [string][int]$Stats.DuplicatesFound))
    $rows.Add([string[]]@('Check-Integrity',     [string][int]$Stats.CorruptDetected))
    $rows.Add([string[]]@('Sync-FileDates',      [string][int]$Stats.DatesSynced))
    $footer.Add([string[]]@('Errors', [string][int]$Stats.Errors))

    $all = [System.Collections.Generic.List[string[]]]::new(); foreach ($r in $rows) { $all.Add($r) }; foreach ($r in $footer) { $all.Add($r) }
    $lw  = [Math]::Max(($all | ForEach-Object { $_[0].Length } | Measure-Object -Maximum).Maximum, 4)
    $cw  = [Math]::Max(($all | ForEach-Object { $_[1].Length } | Measure-Object -Maximum).Maximum, 5)
    $cols = @(@{ Header = 'Step'; Width = $lw; Align = 'L' }, @{ Header = 'Count'; Width = $cw; Align = 'R' })
    script:Write-Table -Columns $cols -Rows $rows.ToArray() -FooterRows $footer.ToArray()
}

function Start-ProcessingPerfTrace {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)][string]$Label = 'MediaProcessing'
    )

    if (-not $PSCmdlet.ShouldProcess($Label, 'Start processing perf trace')) { return }

    $script:MediaProcessingPerfState = [PSCustomObject]@{
        Enabled         = $true
        Label           = $Label
        TotalStopwatch  = [System.Diagnostics.Stopwatch]::StartNew()
        StepStopwatch   = [System.Diagnostics.Stopwatch]::StartNew()
        CurrentStep     = $null
        CurrentFunction = $null
        PerfSteps       = [System.Collections.ArrayList]::new()
    }

    script:Write-ProcessingPerfLog ("{0}: started" -f $Label)
}

function script:Format-PerfElapsed {
    param([Parameter(Mandatory = $true)][TimeSpan]$Elapsed)
    return ('{0:00}:{1:00}:{2:00}.{3:000}' -f [int]$Elapsed.TotalHours, $Elapsed.Minutes, $Elapsed.Seconds, $Elapsed.Milliseconds)
}

function script:Get-PerfStepLabel {
    param(
        [Parameter(Mandatory = $true)][string]$Function,
        [string]$EventType,
        [string]$Message,
        [int]$StepIndex,
        [int]$StepTotal,
        [int]$BatchIndex,
        [int]$BatchTotal,
        [string]$Action
    )

    $name = if (-not [string]::IsNullOrWhiteSpace($Action)) {
        $Action
    }
    elseif (-not [string]::IsNullOrWhiteSpace($Message)) {
        $Message -replace '^Step\s+\d+\s+of\s+\d+:\s*', ''
    }
    else {
        $EventType
    }

    $coords = [System.Collections.ArrayList]::new()
    if ($BatchIndex -gt 0 -and $BatchTotal -gt 0) { [void]$coords.Add("batch $BatchIndex/$BatchTotal") }
    if ($StepIndex -gt 0 -and $StepTotal -gt 0) { [void]$coords.Add("step $StepIndex/$StepTotal") }
    $suffix = if ($coords.Count -gt 0) { ' (' + ($coords -join ', ') + ')' } else { '' }
    if ($Function -eq 'Invoke-MediaPipeline') {
        return ("{0}{1}" -f $name, $suffix)
    }
    return ("{0}/{1}{2}" -f $Function, $name, $suffix)
}

function script:Complete-ProcessingPerfStep {
    param([Parameter(Mandatory = $true)][string]$Reason)

    $state = $script:MediaProcessingPerfState
    if (-not $state -or -not $state.Enabled -or [string]::IsNullOrWhiteSpace($state.CurrentStep)) { return }

    $elapsedText = script:Format-PerfElapsed -Elapsed $state.StepStopwatch.Elapsed
    script:Write-ProcessingPerfLog ("{0}: {1} ({2})" -f $state.CurrentStep, $elapsedText, $Reason)
    $state.CurrentStep = $null
    $state.CurrentFunction = $null
    $state.StepStopwatch.Reset()
}

function Stop-ProcessingPerfTrace {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    if (-not $PSCmdlet.ShouldProcess('Processing perf trace', 'Stop processing perf trace')) { return }

    $state = $script:MediaProcessingPerfState
    if (-not $state -or -not $state.Enabled) { return }

    script:Complete-ProcessingPerfStep -Reason 'stop'
    $state.TotalStopwatch.Stop()
    $elapsedFormatted = script:Format-PerfElapsed -Elapsed $state.TotalStopwatch.Elapsed
    script:Write-ProcessingPerfLog ("{0}: total {1}" -f $state.Label, $elapsedFormatted)
    Write-ProcessingLog -Level 'Info' -EventType 'FunctionSummary' -Function $state.Label -Message ("Elapsed: {0}" -f $elapsedFormatted)
    script:Persist-ProcessingPerfToBatch -PerfState $state
    $script:MediaProcessingPerfState = $null
}

function Write-ProcessingPerfStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][TimeSpan]$Elapsed
    )

    script:Write-ProcessingPerfLog ("{0}: {1}" -f $Label, (script:Format-PerfElapsed -Elapsed $Elapsed))

    $state = $script:MediaProcessingPerfState
    if ($state -and $state.Enabled) {
        if (-not ($state.PSObject.Properties.Name -contains 'PerfSteps')) {
            $state | Add-Member -NotePropertyName 'PerfSteps' -NotePropertyValue ([System.Collections.ArrayList]::new()) -Force
        }
        [void]$state.PerfSteps.Add([ordered]@{
            step     = ($state.PerfSteps.Count + 1)
            function = $Label
            timeInMs = [math]::Round($Elapsed.TotalMilliseconds, 1)
        })
    }
}

function script:Persist-ProcessingPerfToBatch {
    param(
        [Parameter(Mandatory = $true)][PSCustomObject]$PerfState
    )

    if ($null -eq $PerfState -or -not ($PerfState.PSObject.Properties.Name -contains 'PerfSteps') -or $PerfState.PerfSteps.Count -eq 0) {
        return
    }
    if (-not $script:MediaProcessingLoggingContext -or [string]::IsNullOrWhiteSpace($script:MediaProcessingLoggingContext.batchJsonPath)) {
        return
    }
    $batchPath = $script:MediaProcessingLoggingContext.batchJsonPath
    if (-not (Test-Path -LiteralPath $batchPath)) { return }

    try {
        $batch = Read-BatchJson -Path $batchPath
        if ($null -eq $batch) { return }

        $perfEntries = [System.Collections.ArrayList]::new()
        foreach ($entry in @($PerfState.PerfSteps)) {
            [void]$perfEntries.Add([ordered]@{
                step     = [int]$entry.step
                function = [string]$entry.function
                timeInMs = [double]$entry.timeInMs
            })
        }

        $batch | Add-Member -NotePropertyName 'perf' -NotePropertyValue $perfEntries -Force
        [void](Write-BatchJson -BatchObject $batch -Path $batchPath)
    }
    catch {
        Write-Verbose "Persist-ProcessingPerfToBatch: failed: $($_.Exception.Message)"
    }
}

function script:Write-ProcessingWarning {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Function,
        [Parameter(Mandatory = $true)][string]$Message
    )

    if ($null -ne $script:MediaProcessingLoggingContext) {
        Write-ProcessingLog -Level 'Warning' -EventType 'MetadataParseWarning' -Function $Function -Message $Message
        return
    }
    Write-Warning $Message
}

function Write-ProcessingLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Level,
        [Parameter(Mandatory = $true)][string]$EventType,
        [Parameter(Mandatory = $true)][string]$Function,
        [string]$Message,
        [int]$StepIndex,
        [int]$StepTotal,
        [int]$BatchIndex,
        [int]$BatchTotal,
        [string]$FileName,
        [string]$Action,
        [string]$Outcome,
        [string]$Reason,
        [string]$Signal
    )

    $ctx = $script:MediaProcessingLoggingContext
    if (-not $ctx) {
        $ctx = Initialize-ProcessingLogging -BatchJsonPath $null -BasePath (Get-Location).Path
    }

    $lvl = script:Normalize-LogLevel -Level $Level -Fallback 'Info'
    $ts = (Get-Date).ToString('o')

    $parts = [System.Collections.ArrayList]::new()
    [void]$parts.Add("ts=$ts")
    [void]$parts.Add("level=$lvl")
    [void]$parts.Add("event=$EventType")
    [void]$parts.Add("function=$Function")
    if ($StepIndex -gt 0 -and $StepTotal -gt 0) { [void]$parts.Add("step=$StepIndex/$StepTotal") }
    if ($BatchIndex -gt 0 -and $BatchTotal -gt 0) { [void]$parts.Add("batch=$BatchIndex/$BatchTotal") }
    if ($FileName) { [void]$parts.Add("file=$FileName") }
    if ($Action) { [void]$parts.Add("action=$Action") }
    if ($Outcome) { [void]$parts.Add("outcome=$Outcome") }
    if ($Reason) { [void]$parts.Add("reason=$Reason") }
    if ($Signal) { [void]$parts.Add("signal=$Signal") }
    if ($Message) { [void]$parts.Add("message=$Message") }

    $structuredLine = ($parts -join ' | ')
    $humanLine = script:Format-HumanProcessingLogLine -Timestamp $ts -Level $lvl -EventType $EventType -Function $Function -Message $Message -StepIndex $StepIndex -StepTotal $StepTotal -BatchIndex $BatchIndex -BatchTotal $BatchTotal -FileName $FileName -Action $Action -Outcome $Outcome -Reason $Reason -Signal $Signal

    $perfState = $script:MediaProcessingPerfState
    if ($perfState -and $perfState.Enabled) {
        if ($EventType -eq 'StepStart') {
            script:Complete-ProcessingPerfStep -Reason 'next-step'
            $perfState.CurrentStep = script:Get-PerfStepLabel -Function $Function -EventType $EventType -Message $Message -StepIndex $StepIndex -StepTotal $StepTotal -BatchIndex $BatchIndex -BatchTotal $BatchTotal -Action $Action
            $perfState.CurrentFunction = $Function
            $perfState.StepStopwatch.Restart()
        }
        elseif ($EventType -in @('BatchFinished', 'FunctionSummary') -and $perfState.CurrentFunction -eq $Function) {
            script:Complete-ProcessingPerfStep -Reason $EventType
        }
    }

    # Console sink
    if (script:Test-LogEnabledForThreshold -MessageLevel $lvl -ThresholdLevel $ctx.consoleLevel) {
        # Clear active progress bars so the log line writes to a clean line.
        script:Clear-ActiveProgressBars

        # Auto-update orchestrator bar when any orchestrator emits StepStart
        # with explicit StepIndex/StepTotal coordinates.
        if ($EventType -eq 'StepStart' -and $StepIndex -gt 0 -and $StepTotal -gt 0) {
            $orchState = $script:MediaProcessingProgressState.Orchestrator
            if (-not $orchState) {
                $script:MediaProcessingProgressState.Orchestrator = [PSCustomObject]@{
                    Label   = $Function
                    Current = $StepIndex
                    Total   = $StepTotal
                }
            }
            else {
                $orchState.Current = $StepIndex
                $orchState.Total = $StepTotal
            }
        }

        # Auto-clear step bar when the function announces it is done.
        if ($EventType -eq 'FunctionSummary') {
            $script:MediaProcessingProgressState.Step = $null
        }

        # Blank line before every StepStart so each step block is visually separated.
        # This also handles the back-to-back StepStart case (steps with no body output).
        if ($EventType -eq 'StepStart' -and $script:MediaProcessingHasConsoleOutput) {
            Write-Information '' -InformationAction Continue
        }

        # Blank line before BatchFinished to visually close the batch.
        if ($EventType -eq 'BatchFinished' -and $script:MediaProcessingHasConsoleOutput) {
            Write-Information '' -InformationAction Continue
        }

        if ($EventType -eq 'FunctionStart' -and $script:MediaProcessingHasConsoleOutput -and $script:MediaProcessingLastConsoleFunction -and $script:MediaProcessingLastConsoleFunction -ne $Function) {
            # Do not insert an extra blank line right after a StepStart or BatchFinished;
            # both already provide visual separation.
            if ($script:MediaProcessingLastConsoleEventType -ne 'StepStart' -and
                $script:MediaProcessingLastConsoleEventType -ne 'BatchFinished') {
                Write-Information '' -InformationAction Continue
            }
        }

        $consoleLine = script:Colorize-ProcessingLogLine -Line $humanLine -Level $lvl

        switch ($lvl) {
            'Error'   {
                if ($EventType -eq 'FatalError') {
                    Write-Host $consoleLine -ForegroundColor Red
                } else {
                    Write-Host $consoleLine
                }
            }
            'Warning' { Write-Host $consoleLine }
            'Debug'   { Write-Verbose $consoleLine }
            default   { Write-Information $consoleLine -InformationAction Continue }
        }

        # Render key=value stats from FunctionSummary messages as a two-column table.
        if ($EventType -eq 'FunctionSummary' -and $Message) {
            $tableLines = script:Format-KvSummaryTable -Message $Message
            foreach ($tl in $tableLines) {
                Write-Information $tl -InformationAction Continue
            }
        }

        # Blank line after BatchFinished to separate it from the next batch or summary.
        if ($EventType -eq 'BatchFinished') {
            Write-Information '' -InformationAction Continue
        }

        # Blank line after FunctionSummary to visually close the function block.
        if ($EventType -eq 'FunctionSummary') {
            Write-Information '' -InformationAction Continue
        }

        # Redraw progress bars below the newly written log line.
        script:Render-ActiveProgressBars

        $script:MediaProcessingHasConsoleOutput = $true
        $script:MediaProcessingLastConsoleEventType = $EventType
        if ($EventType -eq 'FunctionStart') {
            $script:MediaProcessingLastConsoleFunction = $Function
        }
    }

    # File sink
    if ($ctx.fileEnabled -and $ctx.filePath -and (script:Test-LogEnabledForThreshold -MessageLevel $lvl -ThresholdLevel $ctx.fileLevel)) {
        try { Add-Content -LiteralPath $ctx.filePath -Value $structuredLine -Encoding UTF8 -ErrorAction Stop }
        catch { Write-Verbose "Write-ProcessingLog: failed writing file sink '$($ctx.filePath)': $($_.Exception.Message)" }
    }
}

# ---------------------------------------------------------------------------
# Progress bar rendering — ANSI inline bars, yellow fill, pinned to bottom
# ---------------------------------------------------------------------------

function script:Test-ProgressRenderEnabled {
    try {
        if ([Console]::IsOutputRedirected) { return $false }
        # Only enable ANSI bars in the standard console host (pwsh.exe / Windows Terminal).
        # Other hosts such as the VSCode PowerShell extension (PSES) intercept Console I/O
        # at a low level: raw [Console]::Write() output is fed back into the REPL loop where
        # [ characters in bar text trigger a WildcardPatternException and crash the session.
        if ($Host.Name -ne 'ConsoleHost') { return $false }
        if ($Host.UI -and $Host.UI.SupportsVirtualTerminal) { return $true }
    }
    catch { Write-Verbose "Test-ProgressRenderEnabled failure: $($_.Exception.Message)" }
    return $false
}

function script:Get-TerminalHeight {
    $h = 0
    try { $h = $Host.UI.RawUI.WindowSize.Height } catch { Write-Verbose "Get-TerminalHeight window size check failure: $($_.Exception.Message)" }
    if ($h -le 0) { try { $h = [Console]::WindowHeight } catch { Write-Verbose "Get-TerminalHeight console window height failure: $($_.Exception.Message)" } }
    if ($h -le 0 -or $h -gt 500) { $h = 24 }
    return $h
}

function script:Format-ProgressBar {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][int]$Current,
        [Parameter(Mandatory = $true)][int]$Total,
        [string]$Unit = 'files',
        [int]$Width = 0,
        [int]$LabelWidth = 0   # when > 0, pad label so [ brackets align across bars
    )

    if ($Width -le 0) {
        try { $Width = [Console]::WindowWidth } catch { $Width = 80 }
        if ($Width -le 0 -or $Width -gt 400) { $Width = 80 }
    }

    # Pad the label to a common width so [ brackets align when two bars are shown.
    $displayLabel = if ($LabelWidth -gt $Label.Length) { $Label.PadRight($LabelWidth) } else { $Label }

    $pct = if ($Total -gt 0) { [int]([math]::Floor(100.0 * $Current / $Total)) } else { 0 }
    $pct = [math]::Max(0, [math]::Min(100, $pct))

    # Status text appears after the closing bracket; compute it first so we know its width.
    $statusText = " $Current/$Total $Unit. $pct%"

    # Layout: "DisplayLabel [YELLOW_FILL EMPTY] STATUS_TEXT"
    # space + '[' + ']' + ' ' + 1 safety = 4 overhead chars between label and status.
    $innerWidth = $Width - $displayLabel.Length - 4 - $statusText.Length
    if ($innerWidth -lt 8) { $innerWidth = 8 }

    # Yellow fill covers pct% of the full inner width.
    $fillWidth = [math]::Min([int]([math]::Floor($pct * $innerWidth / 100.0)), $innerWidth)
    $emptyWidth = $innerWidth - $fillWidth

    $esc = [char]27
    $reset = "${esc}[0m"
    $yellowBg = "${esc}[43m"
    $black = "${esc}[30m"

    $fill = if ($fillWidth -gt 0) { $yellowBg + $black + (' ' * $fillWidth) + $reset } else { '' }
    $empty = if ($emptyWidth -gt 0) { ' ' * $emptyWidth }                                 else { '' }

    return ($displayLabel + ' [' + $fill + $empty + ']' + $statusText)
}

# Returns the visible terminal height and width.
function script:Get-BarDimensions {
    $w = 0; $h = 0
    try { $w = [Console]::WindowWidth }
    catch { Write-Verbose "Get-BarDimensions: WindowWidth lookup failed: $($_.Exception.Message)" }
    if ($w -le 0 -or $w -gt 400) { $w = 80 }
    $h = script:Get-TerminalHeight
    return @{ W = $w; H = $h }
}

function script:Clear-ActiveProgressBars {
    param([switch]$ResetScrollRegion)
    if (-not (script:Test-ProgressRenderEnabled)) { return }
    $n = $script:MediaProcessingProgressState.ActiveLines
    if ($n -le 0 -and -not $ResetScrollRegion) { return }
    try {
        $esc = [char]27
        $dim = script:Get-BarDimensions
        $h = $dim.H
        # Erase each reserved row (bars + separator). Reset colors before erase so
        # \e[2K fills with the default background, not whatever color was active.
        for ($i = 0; $i -lt $n; $i++) {
            $row = $h - $i
            [Console]::Write("${esc}[${row};1H${esc}[0m${esc}[2K")
        }
        if ($ResetScrollRegion) {
            [Console]::Write("${esc}[r")          # reset to full-screen scroll
            [Console]::Write("${esc}[${h};1H")    # cursor at bottom of full screen
        }
        else {
            # Return cursor to the bottom of whatever scroll region is currently active.
            # Keep ActiveLines at its current value so Render-ActiveProgressBars can detect
            # when barCount increases and needs to scroll content up to protect prior log lines.
            $scrollBot = $h - $n
            if ($scrollBot -lt 1) { $scrollBot = 1 }
            [Console]::Write("${esc}[${scrollBot};1H")
        }
    }
    catch { Write-Verbose "Clear-ActiveProgressBars: $($_.Exception.Message)" }
}

function script:Render-ActiveProgressBars {
    if (-not (script:Test-ProgressRenderEnabled)) { return }
    $state = $script:MediaProcessingProgressState
    $hasStep = $null -ne $state.Step
    $hasOrch = $null -ne $state.Orchestrator
    $hasChunk = $null -ne $state.Chunk
    if (-not $hasStep -and -not $hasOrch -and -not $hasChunk) { $state.ActiveLines = 0; return }
    try {
        $esc = [char]27
        $dim = script:Get-BarDimensions
        $w = $dim.W
        $h = $dim.H

        # Build ordered bar list: Chunk (top) → Orchestrator (middle) → Step (bottom).
        $bars = [System.Collections.ArrayList]::new()
        if ($hasChunk) { [void]$bars.Add(@{ S = $state.Chunk; Unit = 'batches' }) }
        if ($hasOrch) { [void]$bars.Add(@{ S = $state.Orchestrator; Unit = 'steps' }) }
        if ($hasStep) { [void]$bars.Add(@{ S = $state.Step; Unit = $state.Step.Unit; }) }

        $barCount = $bars.Count
        $totalReserved = $barCount + 2   # +1 separator row above bars, +1 blank buffer row above that
        $scrollBot = $h - $totalReserved
        if ($scrollBot -lt 1) { $scrollBot = 1 }

        # Erase rows that were reserved before but are no longer needed.
        for ($i = $totalReserved; $i -lt $state.ActiveLines; $i++) {
            $row = $h - $i
            [Console]::Write("${esc}[${row};1H${esc}[0m${esc}[2K")
        }

        # When reserved rows grow, scroll existing content up before shrinking the scroll region.
        if ($totalReserved -gt $state.ActiveLines -and $state.ActiveLines -gt 0) {
            $scrollUp = $totalReserved - $state.ActiveLines
            for ($su = 0; $su -lt $scrollUp; $su++) {
                [Console]::Write([char]10)
            }
        }

        [Console]::Write("${esc}[1;${scrollBot}r")

        # Blank buffer row between scroll region and separator — explicitly cleared every
        # render so it stays blank even on first render (when ActiveLines was 0 and
        # Clear-ActiveProgressBars was a no-op).
        $bufRow = $scrollBot + 1
        [Console]::Write("${esc}[${bufRow};1H${esc}[0m${esc}[2K")

        # Blank separator row immediately above the bars.
        $sepRow = $h - $barCount
        [Console]::Write("${esc}[${sepRow};1H${esc}[0m${esc}[2K")

        # Align [ brackets across all visible bars.
        $labelW = ($bars | ForEach-Object { $_.S.Label.Length } | Measure-Object -Maximum).Maximum

        # Draw bars top-to-bottom (bars[0] = top = second-to-last reserved row, etc.)
        for ($i = 0; $i -lt $barCount; $i++) {
            $row = $h - ($barCount - 1 - $i)
            $b = $bars[$i]
            $bar = script:Format-ProgressBar -Label $b.S.Label -Current $b.S.Current -Total $b.S.Total -Unit $b.Unit -Width ($w - 1) -LabelWidth $labelW
            [Console]::Write("${esc}[${row};1H${esc}[0m${esc}[2K$bar")
        }

        $state.ActiveLines = $totalReserved
        [Console]::Write("${esc}[${scrollBot};1H")
    }
    catch { Write-Verbose "Render-ActiveProgressBars: terminal write failed: $($_.Exception.Message)" }
}

# ---------------------------------------------------------------------------
# Public progress bar API
# ---------------------------------------------------------------------------

function Initialize-OrchestratorProgressBar {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][int]$Total
    )
    if (script:Test-ProgressRenderEnabled) {
        # Suppress native PowerShell Write-Progress so it cannot render inside our ANSI scroll region.
        if (-not ($script:MediaProcessingProgressState.PSObject.Properties.Name -contains 'SavedProgressPreference')) {
            $script:MediaProcessingProgressState | Add-Member -NotePropertyName SavedProgressPreference -NotePropertyValue $global:ProgressPreference -Force
        }
        $global:ProgressPreference = 'SilentlyContinue'
    }

    script:Clear-ActiveProgressBars
    $script:MediaProcessingProgressState.Orchestrator = [PSCustomObject]@{ Label = $Label; Current = 0; Total = $Total }
    $script:MediaProcessingProgressState.Step = $null
    script:Render-ActiveProgressBars

    if (-not (script:Test-ProgressRenderEnabled)) {
        Write-Progress -Activity $Label -Status "0 / $Total steps" -PercentComplete 0 -Id 1 -ParentId 0
    }
}

function Advance-OrchestratorProgressBar {
    [CmdletBinding()]
    param([int]$By = 1)
    $o = $script:MediaProcessingProgressState.Orchestrator
    if (-not $o) { return }
    script:Clear-ActiveProgressBars
    $o.Current = [math]::Min($o.Total, $o.Current + $By)
    script:Render-ActiveProgressBars
    if (-not (script:Test-ProgressRenderEnabled)) {
        $pct = if ($o.Total -gt 0) { [int]($o.Current / $o.Total * 100) } else { 0 }
        Write-Progress -Activity $o.Label -Status "$($o.Current) / $($o.Total) steps" -PercentComplete $pct -Id 1 -ParentId 0
    }
}

function Initialize-StepProgressBar {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][int]$Total,
        [string]$Unit = 'files'
    )
    script:Clear-ActiveProgressBars
    $script:MediaProcessingProgressState.Step = [PSCustomObject]@{ Label = $Label; Current = 0; Total = $Total; Unit = $Unit }
    script:Render-ActiveProgressBars
    if (-not (script:Test-ProgressRenderEnabled)) {
        Write-Progress -Activity $Label -Status "0 / $Total $Unit" -PercentComplete 0 -Id 2 -ParentId 1
    }
}

function Update-StepProgressBar {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param([Parameter(Mandatory = $true)][int]$Current)
    if (-not $PSCmdlet.ShouldProcess('Update step progress', "Set progress to $Current")) { return }
    $s = $script:MediaProcessingProgressState.Step
    if (-not $s) { return }
    script:Clear-ActiveProgressBars
    $s.Current = $Current
    script:Render-ActiveProgressBars
    if (-not (script:Test-ProgressRenderEnabled)) {
        $pct = if ($s.Total -gt 0) { [int]($Current / $s.Total * 100) } else { 0 }
        Write-Progress -Activity $s.Label -Status "$Current / $($s.Total) $($s.Unit)" -PercentComplete $pct -Id 2 -ParentId 1
    }
}

function Complete-StepProgressBar {
    [CmdletBinding()]
    param()
    $s = $script:MediaProcessingProgressState.Step
    if ($s) {
        script:Clear-ActiveProgressBars
        $s.Current = $s.Total
        script:Render-ActiveProgressBars
        if (script:Test-ProgressRenderEnabled) { Start-Sleep -Milliseconds 350 }
        if (-not (script:Test-ProgressRenderEnabled)) {
            Write-Progress -Activity $s.Label -Id 2 -Completed
        }
    }
    script:Clear-ActiveProgressBars
    $script:MediaProcessingProgressState.Step = $null
    script:Render-ActiveProgressBars
}

function Set-StepProgress {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory=$true)][string]$Label,
        [Parameter(Mandatory=$true)][int]$Current,
        [Parameter(Mandatory=$true)][int]$Total,
        [string]$Unit = 'files'
    )

    if ($Total -le 0) { $Total = 1 }
    if ($Current -lt 0) { $Current = 0 }
    if ($Current -gt $Total) { $Current = $Total }

    $state = $script:MediaProcessingProgressState.Step
    if (-not $state -or $state.Label -ne $Label -or $state.Total -ne $Total -or $state.Unit -ne $Unit) {
        Initialize-StepProgressBar -Label $Label -Total $Total -Unit $Unit
    }

    Update-StepProgressBar -Current $Current

    if ($Current -ge $Total) {
        Complete-StepProgressBar
    }
}

function Initialize-ChunkProgressBar {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][int]$Total
    )
    script:Clear-ActiveProgressBars
    $script:MediaProcessingProgressState.Chunk = [PSCustomObject]@{ Label = $Label; Current = 0; Total = $Total }
    script:Render-ActiveProgressBars
    if (-not (script:Test-ProgressRenderEnabled)) {
        Write-Progress -Activity $Label -Status "0 / $Total batches" -PercentComplete 0 -Id 0
    }
}

function Advance-ChunkProgressBar {
    [CmdletBinding()]
    param([int]$By = 1)
    $c = $script:MediaProcessingProgressState.Chunk
    if (-not $c) { return }
    script:Clear-ActiveProgressBars
    $c.Current = [math]::Min($c.Total, $c.Current + $By)
    script:Render-ActiveProgressBars
    if (-not (script:Test-ProgressRenderEnabled)) {
        $pct = if ($c.Total -gt 0) { [int]($c.Current / $c.Total * 100) } else { 0 }
        Write-Progress -Activity $c.Label -Status "$($c.Current) / $($c.Total) batches" -PercentComplete $pct -Id 0
    }
}

function Clear-AllProgressBars {
    [CmdletBinding()]
    param()
    if (-not (script:Test-ProgressRenderEnabled)) {
        if ($script:MediaProcessingProgressState.Step) { Write-Progress -Activity $script:MediaProcessingProgressState.Step.Label -Id 2 -Completed }
        if ($script:MediaProcessingProgressState.Orchestrator) { Write-Progress -Activity $script:MediaProcessingProgressState.Orchestrator.Label -Id 1 -Completed }
        if ($script:MediaProcessingProgressState.Chunk) { Write-Progress -Activity $script:MediaProcessingProgressState.Chunk.Label -Id 0 -Completed }
    }
    script:Clear-ActiveProgressBars
    $script:MediaProcessingProgressState.Step = $null
    $script:MediaProcessingProgressState.Orchestrator = $null
    $script:MediaProcessingProgressState.Chunk = $null
    $script:MediaProcessingProgressState.ActiveLines = 0
    # Reset the terminal scroll region so normal output uses the full screen again.
    if (script:Test-ProgressRenderEnabled) {
        try {
            $esc = [char]27
            $h = script:Get-TerminalHeight
            [Console]::Write("${esc}[r")           # reset scroll region to full screen
            [Console]::Write("${esc}[0m")          # reset colors
            [Console]::Write("${esc}[${h};1H")     # cursor at bottom of full screen
        }
        catch { Write-Verbose "Clear-AllProgressBars: scroll region reset failed: $($_.Exception.Message)" }
    }
    # Restore native progress preference that was suppressed when bars were initialized.
    if ($script:MediaProcessingProgressState.PSObject.Properties.Name -contains 'SavedProgressPreference') {
        $global:ProgressPreference = $script:MediaProcessingProgressState.SavedProgressPreference
        $script:MediaProcessingProgressState.PSObject.Properties.Remove('SavedProgressPreference')
    }
}

# ---------------------------------------------------------------------------
# Thread-safe parallel progress — Option A pattern
#
# The main thread is blocked inside ForEach-Object -Parallel, so it cannot
# poll and render.  Instead a Start-ThreadJob render loop polls the shared
# Interlocked counter and writes ANSI bar text directly to [Console]::Write,
# which is thread-safe.  The main thread owns all other console writes
# (log lines, orchestrator bar); the render job only overwrites the step-bar
# row at the very bottom of the scroll region.
#
# Usage:
#
#   $counter = $script:MediaProcessingParallelCounter   # ref to shared [long[]]
#   Start-ParallelStepProgress -Label 'Repairing EXIF' -Total $files.Count
#   try {
#       $files | ForEach-Object -Parallel {
#           $c = $using:counter
#           # ... do work per file ...
#           [System.Threading.Interlocked]::Increment([ref]$c[0]) | Out-Null
#       } -ThrottleLimit $ThrottleLimit
#   }
#   finally { Stop-ParallelStepProgress }
# ---------------------------------------------------------------------------

function Start-ParallelStepProgress {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][int]$Total,
        [string]$Unit = 'files',
        [int]$RefreshMs = 200
    )
    if (-not $PSCmdlet.ShouldProcess('progress bar', "Start parallel step '$Label'")) { return }
    if (-not (script:Test-ProgressRenderEnabled)) { return }

    # Clean up any stale render job from a prior run before starting a new one.
    if ($null -ne $script:MediaProcessingParallelRenderJob) {
        Stop-ParallelStepProgress
    }

    # Reset counter to 0.
    [System.Threading.Volatile]::Write([ref]$script:MediaProcessingParallelCounter[0], 0L)

    # Draw the initial bar at 0% on the main thread (safe — no parallel work yet).
    Initialize-StepProgressBar -Label $Label -Total $Total -Unit $Unit

    # Snapshot all values the render job needs; these are value types or immutable
    # strings so no sharing hazard.  The counter array is a reference type and IS
    # intentionally shared.
    $counterRef   = $script:MediaProcessingParallelCounter
    $labelVal     = $Label
    $totalVal     = $Total
    $unitVal      = $Unit
    $refreshMsVal = $RefreshMs

    # Render loop: runs on a background thread, never touches $script:* state.
    # It writes only to the bottom terminal row that the step bar already owns.
    $script:MediaProcessingParallelRenderJob = Start-ThreadJob -ScriptBlock {
        param($Counter, $Label, $Total, $Unit, $RefreshMs)

        $esc      = [char]27
        $reset    = "${esc}[0m"
        $yellowBg = "${esc}[43m"
        $black    = "${esc}[30m"

        while ($true) {
            Start-Sleep -Milliseconds $RefreshMs

            $current = [System.Threading.Volatile]::Read([ref]$Counter[0])
            if ($current -lt 0) { break }   # Stop-ParallelStepProgress signalled
            $current = [math]::Min($Total, $current)

            # Build bar inline (mirrors Format-ProgressBar logic).
            $w = 0
            try { $w = [Console]::WindowWidth } catch { Write-Verbose "ParallelRender: WindowWidth unavailable" }
            if ($w -le 0 -or $w -gt 400) { $w = 80 }
            $h = 0
            try { $h = [Console]::WindowHeight } catch { Write-Verbose "ParallelRender: WindowHeight unavailable" }
            if ($h -le 0 -or $h -gt 500) { $h = 24 }

            $pct        = if ($Total -gt 0) { [int]([math]::Floor(100.0 * $current / $Total)) } else { 0 }
            $statusText = " $current/$Total $Unit. $pct%"
            $innerWidth = $w - $Label.Length - 4 - $statusText.Length
            if ($innerWidth -lt 8) { $innerWidth = 8 }
            $fillWidth  = [math]::Min([int]([math]::Floor($pct * $innerWidth / 100.0)), $innerWidth)
            $emptyWidth = $innerWidth - $fillWidth
            $fill       = if ($fillWidth -gt 0)  { $yellowBg + $black + (' ' * $fillWidth) + $reset } else { '' }
            $empty      = if ($emptyWidth -gt 0) { ' ' * $emptyWidth } else { '' }
            $bar        = $Label + ' [' + $fill + $empty + ']' + $statusText

            # Position cursor at the step-bar row (bottom row of the scroll region)
            # and overwrite in place.  [Console]::Write is thread-safe.
            [Console]::Write("${esc}[${h};1H${esc}[2K$bar${esc}[0m")
        }
    } -ArgumentList $counterRef, $labelVal, $totalVal, $unitVal, $refreshMsVal
}

function Stop-ParallelStepProgress {
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $false)][switch]$Force
    )
    if (-not $Force -and -not $PSCmdlet.ShouldProcess('progress bar', 'Stop parallel step')) { return }

    # Signal the render loop to exit (value -1 = sentinel).
    [System.Threading.Volatile]::Write([ref]$script:MediaProcessingParallelCounter[0], -1L)

    if ($null -ne $script:MediaProcessingParallelRenderJob) {
        $job = $script:MediaProcessingParallelRenderJob
        if ($job.State -eq 'Running') {
            $null = Stop-Job -Job $job -ErrorAction SilentlyContinue
        }
        $null = $job | Wait-Job -Timeout 2
        $null = $job | Remove-Job -Force -ErrorAction SilentlyContinue
        $script:MediaProcessingParallelRenderJob = $null
    }

    Complete-StepProgressBar
}

function Register-ProcessingCancellationHandler {
    [CmdletBinding()]
    param()

    if ($script:MediaProcessingCancellation.Registered) { return }

    try {
        [Console]::TreatControlCAsInput = $false
        $handler = [ConsoleCancelEventHandler] {
            param($src, $cancelInfo)
            $null = $src  # required by delegate signature; sender not used
            $script:MediaProcessingCancellation.IsRequested = $true
            $script:MediaProcessingCancellation.Signal = 'Ctrl+C'
            # Reset the ANSI scroll region immediately so the terminal is usable
            # even if the pipeline's finally block is skipped (e.g. debugger kill).
            try { Clear-AllProgressBars }
            catch { Write-Verbose "CancellationHandler: Clear-AllProgressBars failed: $($_.Exception.Message)" }
            try {
                Write-ProcessingLog -Level 'Warning' -EventType 'UserCancellation' -Function 'Pipeline' -Signal 'Ctrl+C' -Message 'User requested cancellation.'
            }
            catch { Write-Verbose "CancellationHandler: failed to write cancellation log: $($_.Exception.Message)" }
            $cancelInfo.Cancel = $true
        }
        [Console]::CancelKeyPress += $handler
        $script:MediaProcessingCancellation | Add-Member -NotePropertyName Handler -NotePropertyValue $handler -Force
        $script:MediaProcessingCancellation.Registered = $true
    }
    catch {
        Write-Verbose "Register-ProcessingCancellationHandler: unable to register Ctrl+C handler: $($_.Exception.Message)"
    }
}

function Unregister-ProcessingCancellationHandler {
    [CmdletBinding()]
    param()

    if (-not $script:MediaProcessingCancellation.Registered) { return }

    try {
        if ($script:MediaProcessingCancellation.PSObject.Properties.Name -contains 'Handler' -and $script:MediaProcessingCancellation.Handler) {
            [Console]::CancelKeyPress -= $script:MediaProcessingCancellation.Handler
        }
    }
    catch {
        Write-Verbose "Unregister-ProcessingCancellationHandler: handler removal failed: $($_.Exception.Message)"
    }
    finally {
        $script:MediaProcessingCancellation.IsRequested = $false
        $script:MediaProcessingCancellation.Signal = $null
        $script:MediaProcessingCancellation.Registered = $false
        if ($script:MediaProcessingCancellation.PSObject.Properties.Name -contains 'Handler') {
            $script:MediaProcessingCancellation.PSObject.Properties.Remove('Handler') | Out-Null
        }
    }
}

function Test-ProcessingCancellationRequested {
    [CmdletBinding()]
    param()
    return [bool]$script:MediaProcessingCancellation.IsRequested
}

function Get-ProcessingCancellationSignal {
    [CmdletBinding()]
    param()
    return $script:MediaProcessingCancellation.Signal
}

