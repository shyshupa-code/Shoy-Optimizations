<#
    shoy  -  Windows optimizer for gaming PCs and laptops
    discord.gg/ZCTaFrsBw

    Needs administrator rights (it asks for them itself).
    Everything runs in PowerShell (WPF window), no extra software needed.
    A restore point is created before anything is changed, and every tweak
    can be undone from the same window.

    Start it: double-click start_shoy.bat.
    shoy does not download or execute remote scripts.
#>

$ErrorActionPreference = 'Continue'
$script:Version       = '8.1.0'
$script:Discord       = 'discord.gg/ZCTaFrsBw'
$script:ProcessTarget = 80

# ---------------------------------------------------------------------------
#  Admin and STA check
# ---------------------------------------------------------------------------
$script:SelfPath = $PSCommandPath
if (-not $script:SelfPath) { $script:SelfPath = $MyInvocation.MyCommand.Path }

$identity  = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    if ($script:SelfPath) {
        try {
            Start-Process -FilePath 'powershell.exe' -Verb RunAs -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', ('"' + $script:SelfPath + '"'))
        } catch {
            Write-Host 'shoy needs administrator rights.' -ForegroundColor Yellow
        }
    } else {
        Write-Host 'shoy needs administrator rights. Open PowerShell as Administrator and run the command again.' -ForegroundColor Yellow
    }
    return
}

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    if ($script:SelfPath) {
        Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-STA', '-File', ('"' + $script:SelfPath + '"'))
    } else {
        Write-Host 'Please run shoy in Windows PowerShell (powershell.exe).' -ForegroundColor Yellow
    }
    return
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

# one window only
$script:Mutex = New-Object System.Threading.Mutex($false, 'Global\shoy_single_instance')
$gotMutex = $false
try { $gotMutex = $script:Mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $gotMutex = $true }
if (-not $gotMutex) {
    [void][System.Windows.MessageBox]::Show('shoy is already running. Look for its window in the taskbar.', 'shoy', 'OK', 'Information')
    return
}

# ---------------------------------------------------------------------------
#  Folders
# ---------------------------------------------------------------------------
$script:Root   = ($env:SystemDrive + '\shoy')
$script:BakDir = ($script:Root + '\backup')
try { New-Item -ItemType Directory -Path $script:BakDir -Force | Out-Null } catch { }
$script:LogDir  = ($script:Root + '\logs')
$script:SnapDir = ($script:Root + '\backups')
foreach ($d in @($script:LogDir, $script:SnapDir)) { try { New-Item -ItemType Directory -Path $d -Force | Out-Null } catch { } }
$script:LogFile = ($script:LogDir + '\shoy_' + (Get-Date -Format 'yyyyMMdd') + '.log')

# ---------------------------------------------------------------------------
#  Log and UI pump
# ---------------------------------------------------------------------------
$script:Window = $null
$script:LogBox = $null
$script:Busy   = $false
$script:LogLines = 0
$script:PumpWatch = [System.Diagnostics.Stopwatch]::StartNew()
$script:Bulk   = $false

function Update-Ui {
    param([switch]$Soft)
    if ($Soft -and ($script:PumpWatch.ElapsedMilliseconds -lt 60)) { return }
    $script:PumpWatch.Restart()
    if ($script:Window) {
        try { $script:Window.Dispatcher.Invoke([Action]{ }, [System.Windows.Threading.DispatcherPriority]::Background) } catch { }
    }
}

function Add-LogLine {
    param([string]$line)
    try { [System.IO.File]::AppendAllText($script:LogFile, $line + "`r`n") } catch { }
    if ($script:LogBox) {
        $script:LogBox.AppendText($line + "`r`n")
        $script:LogLines++
        if ($script:LogLines -ge 60) {
            $script:LogLines = 0
            try {
                if ($script:LogBox.Text.Length -gt 40000) { $script:LogBox.Text = $script:LogBox.Text.Substring($script:LogBox.Text.Length - 24000) }
            } catch { }
        }
        if ($script:PumpWatch.ElapsedMilliseconds -ge 60) {
            $script:LogBox.ScrollToEnd()
            Update-Ui
        }
    } else {
        Write-Host $line
    }
}

function Write-Log {
    param([string]$Message)
    Add-LogLine ('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message)
}

# ---------------------------------------------------------------------------
#  Background runner
#  Slow work (registry, services, WMI, apps, processes) runs in its own runspace.
#  The window keeps drawing and answering clicks while it runs, so Windows never
#  shows "not responding". If the runner cannot start, the work runs in the window
#  thread like before.
# ---------------------------------------------------------------------------
$script:BgLib = $null
$script:BgLibTried = $false
$script:BgBroken = $false

function Test-BgSimple {
    param($Val, [int]$Depth = 0)
    if ($null -eq $Val) { return $true }
    if (($Val -is [string]) -or ($Val -is [bool]) -or ($Val -is [int]) -or ($Val -is [long]) -or ($Val -is [double]) -or ($Val -is [char]) -or ($Val -is [byte]) -or ($Val -is [datetime])) { return $true }
    if ($Depth -ge 4) { return $false }
    if ($Val -is [System.Collections.IDictionary]) {
        foreach ($k in $Val.Keys) { if (-not (Test-BgSimple $k ($Depth + 1))) { return $false } }
        foreach ($x in $Val.Values) { if (-not (Test-BgSimple $x ($Depth + 1))) { return $false } }
        return $true
    }
    if ($Val -is [System.Collections.IEnumerable]) {
        $i = 0
        foreach ($x in $Val) {
            $i++
            if ($i -gt 4000) { return $false }
            if (-not (Test-BgSimple $x ($Depth + 1))) { return $false }
        }
        return $true
    }
    return $false
}

function Get-BgLibrary {
    if ($script:BgLibTried) { return $script:BgLib }
    $script:BgLibTried = $true
    try {
        $skip = @('Write-Log', 'Add-LogLine', 'Update-Ui', 'Show-Toast', 'Get-Ui', 'Show-Fatal', 'Add-LogLine')
        $strict = New-Object System.Text.StringBuilder
        $loose = New-Object System.Text.StringBuilder
        $n = 0; $nl = 0
        foreach ($c in @(Get-Command -CommandType Function -ErrorAction SilentlyContinue)) {
            if ($skip -contains [string]$c.Name) { continue }
            $file = ''
            try { $file = [string]$c.ScriptBlock.File } catch { }
            if (-not $file) { continue }
            if ([string]$c.ModuleName) { continue }
            $text = ('function ' + [string]$c.Name + " {`r`n" + [string]$c.Definition + "`r`n}`r`n")
            [void]$loose.Append($text); $nl++
            if ((-not $script:SelfPath) -or [string]::Equals($file, [string]$script:SelfPath, [System.StringComparison]::OrdinalIgnoreCase)) { [void]$strict.Append($text); $n++ }
        }
        if ($n -gt 20) { $script:BgLib = $strict.ToString() }
        elseif ($nl -gt 20) { $script:BgLib = $loose.ToString() }
    } catch { }
    return $script:BgLib
}

function Get-BgVariables {
    $res = @{}
    $never = @('PSBoundParameters', 'args', 'input', 'Error', 'MyInvocation', 'PSCommandPath', 'PSScriptRoot', 'xaml', 'PerfSrc', 'PadSrc', 'BgLib')
    foreach ($v in @(Get-Variable -Scope Script -ErrorAction SilentlyContinue)) {
        $name = [string]$v.Name
        if ($never -contains $name) { continue }
        $val = $v.Value
        if ($null -eq $val) { continue }
        if (Test-BgSimple $val) { $res[$name] = $val }
    }
    return $res
}

function New-BgSession {
    if ($null -ne (Get-Variable -Name BgLogQueue -ErrorAction SilentlyContinue)) { throw 'background runner unavailable' }
    $lib = Get-BgLibrary
    if ((-not $lib) -or $script:BgBroken) { throw 'background runner unavailable' }
    try {
        $q = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
        $rs = [runspacefactory]::CreateRunspace()
        $rs.ApartmentState = 'MTA'
        $rs.Open()
        foreach ($kv in (Get-BgVariables).GetEnumerator()) {
            try { $rs.SessionStateProxy.SetVariable([string]$kv.Key, $kv.Value) } catch { }
        }
        $rs.SessionStateProxy.SetVariable('BgLogQueue', $q)
        return @{ Rs = $rs; Q = $q; Ready = $false }
    } catch {
        $script:BgBroken = $true
        throw 'background runner unavailable'
    }
}

function Close-BgSession {
    param($Session)
    if (-not $Session) { return }
    try { $Session.Rs.Close() } catch { }
    try { $Session.Rs.Dispose() } catch { }
}

function Invoke-Bg {
    param([string]$Script, [object[]]$ArgList = @(), $Session = $null, [int]$TimeoutSec = 1200)
    $own = $false
    if (-not $Session) { $Session = New-BgSession; $own = $true }
    $ps = $null
    try {
        $ps = [powershell]::Create()
        $ps.Runspace = $Session.Rs
        if (-not $Session.Ready) {
            $pre = @'
$ErrorActionPreference = 'Continue'
$ProgressPreference = 'SilentlyContinue'
function Write-Log { param([string]$Message) [void]$BgLogQueue.Enqueue(('[{0}] {1}' -f (Get-Date -Format 'HH:mm:ss'), $Message)) }
function Update-Ui { param([switch]$Soft) }
function Show-Toast { param($Text) }
function Get-Ui { param($Name) return $null }
'@
            $asm = "try { Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase } catch { }`r`n"
            [void]$ps.AddScript(($asm + $script:BgLib + "`r`n" + $pre), $false)
            [void]$ps.AddStatement()
        }
        [void]$ps.AddScript($Script, $true)
        foreach ($a in $ArgList) { [void]$ps.AddArgument($a) }
        $h = $ps.BeginInvoke()
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $line = $null
        while (-not $h.IsCompleted) {
            while ($Session.Q.TryDequeue([ref]$line)) { Add-LogLine $line }
            Update-Ui
            Start-Sleep -Milliseconds 25
            if ($sw.Elapsed.TotalSeconds -gt $TimeoutSec) {
                try { [void]$ps.BeginStop($null, $null) } catch { }
                Add-LogLine ('[{0}] stopped: this step took longer than {1} seconds' -f (Get-Date -Format 'HH:mm:ss'), $TimeoutSec)
                break
            }
        }
        while ($Session.Q.TryDequeue([ref]$line)) { Add-LogLine $line }
        $out = @()
        if ($h.IsCompleted) {
            try { $out = @($ps.EndInvoke($h)); $Session.Ready = $true } catch {
                $m = [string]$_.Exception.Message
                if ($_.Exception.InnerException) { $m = [string]$_.Exception.InnerException.Message }
                throw $m
            }
        }
        while ($Session.Q.TryDequeue([ref]$line)) { Add-LogLine $line }
        return $out
    } finally {
        if ($ps) { try { $ps.Dispose() } catch { } }
        if ($own) { Close-BgSession $Session }
    }
}

# runs one named function in the background, falls back to the window thread
function Invoke-BgFn {
    param([string]$Name, [object[]]$ArgList = @(), [int]$TimeoutSec = 1200)
    $res = $null
    $ran = $false
    try {
        $res = @(Invoke-Bg -Script 'param($fn, $a) & $fn @a' -ArgList @($Name, $ArgList) -TimeoutSec $TimeoutSec)
        $ran = $true
    } catch {
        if ([string]$_.Exception.Message -ne 'background runner unavailable') { throw }
    }
    if ($ran) { return $res }
    return @(& $Name @ArgList)
}

# runs one tweak scriptblock (Apply or Undo) in a shared background session
function Invoke-BgTweak {
    param([scriptblock]$Block, $Session = $null)
    if ($Session) {
        [void](Invoke-Bg -Script 'param($t) & ([scriptblock]::Create($t))' -ArgList @($Block.ToString()) -Session $Session)
        return
    }
    & $Block
}

# ---------------------------------------------------------------------------
#  Registry helpers
# ---------------------------------------------------------------------------
function Set-Reg {
    param([string]$Path, [string]$Name, $Value, [string]$Type = 'DWord')
    try {
        if (-not (Test-Path -LiteralPath $Path)) { New-Item -Path $Path -Force | Out-Null }
        New-ItemProperty -LiteralPath $Path -Name $Name -Value $Value -PropertyType $Type -Force | Out-Null
        $shown = [string]$Value
        if ($Value -is [byte[]]) { $shown = ('binary, {0} bytes' -f $Value.Length) }
        elseif (($Type -eq 'DWord') -and ($Value -is [int]) -and ($Value -lt 0)) { $shown = ('0x{0:X8}' -f [int]$Value) }
        Write-Log ('[OK] Registry: {0} -> {1}' -f $Name, $shown)
    } catch {
        Write-Log ('   could not write {0} : {1}' -f $Path, $Name)
    }
}

function Remove-Reg {
    param([string]$Path, [string]$Name)
    try { Remove-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction SilentlyContinue } catch { }
}

function Remove-RegKey {
    param([string]$Path)
    try {
        if (Test-Path -LiteralPath $Path) { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue }
    } catch { }
}

function Get-RegValue {
    param([string]$Path, [string]$Name)
    try { return (Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop).$Name } catch { return $null }
}

# ---------------------------------------------------------------------------
#  Services (original start types are saved, so they can be restored)
# ---------------------------------------------------------------------------
function Get-ServiceStart {
    param([string]$Name)
    $v = Get-RegValue ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $Name) 'Start'
    if ($null -eq $v) { return $null }
    return [int]$v
}

function Disable-Svc {
    param([string[]]$Names)
    $file = ($script:BakDir + '\services.txt')
    foreach ($n in $Names) {
        if (Test-SvcProtected $n) { Write-Log ('   protected, left alone: ' + $n); continue }
        $start = Get-ServiceStart $n
        if ($null -eq $start) { continue }
        $known = $false
        if (Test-Path -LiteralPath $file) {
            $known = [bool](Select-String -LiteralPath $file -Pattern ('^' + [regex]::Escape($n) + '=') -Quiet)
        }
        if (-not $known) { Add-Content -LiteralPath $file -Value ('{0}=0x{1:x}' -f $n, $start) }
        try { Stop-Service -Name $n -Force -ErrorAction SilentlyContinue } catch { }
        Set-Reg ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $n) 'Start' 4
        Write-Log ('[OK] Service stopped and disabled: ' + $n)
        Update-Ui -Soft
    }
}

function Restore-Svc {
    param([string[]]$Names)
    $file = ($script:BakDir + '\services.txt')
    if (-not (Test-Path -LiteralPath $file)) { Write-Log '   no service backup found'; return }
    foreach ($line in (Get-Content -LiteralPath $file)) {
        $p = $line -split '=', 2
        if ($p.Count -lt 2) { continue }
        if ($Names -and ($Names -notcontains $p[0])) { continue }
        try { $num = [Convert]::ToInt32(($p[1].Trim() -replace '^0x', ''), 16) } catch { continue }
        Set-Reg ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $p[0]) 'Start' $num
    }
}

# ---------------------------------------------------------------------------
#  Scheduled tasks
# ---------------------------------------------------------------------------
function Split-TaskPath {
    param([string]$Full)
    $i = $Full.LastIndexOf('\')
    return [pscustomobject]@{ Path = $Full.Substring(0, $i + 1); Name = $Full.Substring($i + 1) }
}

function Disable-Tasks {
    param([string[]]$Full)
    $file = ($script:BakDir + '\tasks.txt')
    foreach ($f in $Full) {
        $t = Split-TaskPath $f
        $task = Get-ScheduledTask -TaskPath $t.Path -TaskName $t.Name -ErrorAction SilentlyContinue
        if ($task -and $task.State -ne 'Disabled') {
            Add-Content -LiteralPath $file -Value ($t.Path + '|' + $t.Name)
            Disable-ScheduledTask -TaskPath $t.Path -TaskName $t.Name -ErrorAction SilentlyContinue | Out-Null
        }
        Update-Ui
    }
}

function Disable-WildTasks {
    $file = ($script:BakDir + '\tasks.txt')
    $patterns = @('NvTm*', 'NvDriverUpdateCheck*', 'NvProfileUpdater*', 'NvNodeLauncher*', 'GoogleUpdate*', 'MicrosoftEdgeUpdate*', 'OneDrive*', 'Adobe*')
    $all = Get-ScheduledTask -ErrorAction SilentlyContinue
    foreach ($t in $all) {
        if ($t.State -eq 'Disabled') { continue }
        $hit = $false
        foreach ($p in $patterns) { if ($t.TaskName -like $p) { $hit = $true } }
        if ($t.TaskPath -like '\Microsoft\Office\*') { $hit = $true }
        if ($hit) {
            Add-Content -LiteralPath $file -Value ($t.TaskPath + '|' + $t.TaskName)
            Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue | Out-Null
            Update-Ui
        }
    }
}

function Enable-BackedUpTasks {
    $file = ($script:BakDir + '\tasks.txt')
    if (-not (Test-Path -LiteralPath $file)) { Write-Log '   no task backup found'; return }
    foreach ($line in (Get-Content -LiteralPath $file)) {
        $p = $line -split '\|', 2
        if ($p.Count -lt 2) { continue }
        Enable-ScheduledTask -TaskPath $p[0] -TaskName $p[1] -ErrorAction SilentlyContinue | Out-Null
    }
}

$script:TasksTelemetry = @(
    '\Microsoft\Windows\Application Experience\Microsoft Compatibility Appraiser',
    '\Microsoft\Windows\Application Experience\ProgramDataUpdater',
    '\Microsoft\Windows\Application Experience\StartupAppTask',
    '\Microsoft\Windows\Customer Experience Improvement Program\Consolidator',
    '\Microsoft\Windows\Customer Experience Improvement Program\KernelCeipTask',
    '\Microsoft\Windows\Customer Experience Improvement Program\UsbCeip',
    '\Microsoft\Windows\DiskDiagnostic\Microsoft-Windows-DiskDiagnosticDataCollector',
    '\Microsoft\Windows\Windows Error Reporting\QueueReporting',
    '\Microsoft\Windows\Feedback\Siuf\DmClient',
    '\Microsoft\Windows\Feedback\Siuf\DmClientOnScenarioDownload',
    '\Microsoft\Windows\Maps\MapsToastTask',
    '\Microsoft\Windows\Maps\MapsUpdateTask',
    '\Microsoft\Windows\Autochk\Proxy',
    '\Microsoft\Windows\NetTrace\GatherNetworkInfo',
    '\Microsoft\Windows\Power Efficiency Diagnostics\AnalyzeSystem'
)

$script:TasksExtra = @(
    '\Microsoft\Windows\Application Experience\PcaPatchDbTask',
    '\Microsoft\Windows\Application Experience\MareBackup',
    '\Microsoft\Windows\Diagnosis\Scheduled',
    '\Microsoft\Windows\DiskFootprint\Diagnostics',
    '\Microsoft\Windows\Shell\FamilySafetyMonitor',
    '\Microsoft\Windows\Shell\FamilySafetyRefreshTask',
    '\Microsoft\Windows\SettingSync\BackgroundUploadTask',
    '\Microsoft\Windows\SettingSync\NetworkStateChangeTask',
    '\Microsoft\Windows\Speech\SpeechModelDownloadTask',
    '\Microsoft\Windows\Work Folders\Work Folders Logon Synchronization',
    '\Microsoft\Windows\Work Folders\Work Folders Maintenance Work',
    '\Microsoft\Windows\ErrorDetails\EnableErrorDetailsUpdate',
    '\Microsoft\Windows\ErrorDetails\ErrorDetailsUpdate',
    '\Microsoft\Windows\Location\Notifications',
    '\Microsoft\Windows\Location\WindowsActionDialog',
    '\Microsoft\Windows\Mobile Broadband Accounts\MNO Metadata Parser',
    '\Microsoft\Windows\RetailDemo\CleanupOfflineContent',
    '\Microsoft\Windows\Windows Media Sharing\UpdateLibrary',
    '\Microsoft\Windows\WDI\ResolutionHost',
    '\Microsoft\Windows\Printing\EduPrintProv',
    '\Microsoft\Windows\Printing\PrinterCleanupTask',
    '\Microsoft\Windows\Flighting\OneSettings\RefreshCache',
    '\Microsoft\Windows\Maintenance\WinSAT',
    '\Microsoft\Windows\MemoryDiagnostic\ProcessMemoryDiagnosticEvents',
    '\Microsoft\Windows\MemoryDiagnostic\RunFullMemoryDiagnostic',
    '\Microsoft\Windows\Sysmain\ResPriStaticDbSync',
    '\Microsoft\Windows\Sysmain\WsSwapAssessmentTask',
    '\Microsoft\Windows\UNP\RunUpdateNotificationMgr',
    '\Microsoft\Windows\SpacePort\SpaceAgentTask',
    '\Microsoft\Windows\SpacePort\SpaceManagerTask',
    '\Microsoft\Windows\PI\Sqm-Tasks',
    '\Microsoft\Windows\Customer Experience Improvement Program\HypervisorFlightingTask'
)

$script:TasksUpdate = @(
    '\Microsoft\Windows\UpdateOrchestrator\Schedule Scan',
    '\Microsoft\Windows\UpdateOrchestrator\USO_UxBroker',
    '\Microsoft\Windows\UpdateOrchestrator\Reboot_AC',
    '\Microsoft\Windows\UpdateOrchestrator\Reboot_Battery',
    '\Microsoft\Windows\WindowsUpdate\Scheduled Start'
)

# ---------------------------------------------------------------------------
#  Service lists
# ---------------------------------------------------------------------------
$script:SvcSafe = @(
    'DiagTrack', 'dmwappushservice', 'diagnosticshub.standardcollector.service', 'WerSvc', 'MapsBroker', 'lfsvc',
    'RetailDemo', 'Fax', 'WMPNetworkSvc', 'RemoteRegistry', 'NvTelemetryContainer', 'wisvc', 'AJRouter',
    'BcastDVRUserService', 'WpcMonSvc', 'lltdsvc'
)

$script:SvcExtra = @(
    'WSearch', 'Spooler', 'PrintNotify', 'PrintWorkflowUserSvc', 'PcaSvc', 'SSDPSRV', 'upnphost', 'fdPHost', 'FDResPub',
    'XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc', 'GamingServices', 'GamingServicesNet', 'DoSvc',
    'DusmSvc', 'DPS', 'WdiServiceHost', 'WdiSystemHost', 'diagsvc', 'TroubleshootingSvc', 'CDPSvc', 'CDPUserSvc',
    'OneSyncSvc', 'PimIndexMaintenanceSvc', 'UnistoreSvc', 'UserDataSvc', 'MessagingService', 'CaptureService',
    'DevicePickerUserSvc', 'NPSMSvc', 'UdkUserSvc', 'LanmanServer', 'p2pimsvc', 'p2psvc', 'PNRPsvc', 'PNRPAutoReg',
    'TermService', 'UmRdpService', 'SessionEnv', 'WinRM', 'Wecsvc', 'TrkWks'
)

$script:SvcHardware = @(
    'bthserv', 'BthAvctpSvc', 'BTAGService', 'BluetoothUserService', 'DevicesFlowUserSvc',
    'WlanSvc', 'wcncsvc', 'WFDSConMgrSvc', 'WbioSrvc', 'TabletInputService',
    'SensorService', 'SensrSvc', 'SensorDataService', 'WwanSvc'
)

# ---------------------------------------------------------------------------
#  Protected services: never switched off, even if one of the lists names them.
#  Windows core, sign-in, sound, network, VPN, security, updates, restore points,
#  the graphics driver, WSL/Hyper-V host, anti-cheat and the game launchers.
# ---------------------------------------------------------------------------
$script:SvcKeep = @(
    'RpcSs', 'RpcEptMapper', 'DcomLaunch', 'LSM', 'BrokerInfrastructure', 'SystemEventsBroker', 'TimeBrokerSvc', 'CoreMessagingRegistrar',
    'EventLog', 'EventSystem', 'Winmgmt', 'PlugPlay', 'Power', 'ProfSvc', 'UserManager', 'Schedule', 'Themes', 'SENS', 'gpsvc', 'Appinfo',
    'CryptSvc', 'KeyIso', 'SamSs', 'StateRepository', 'camsvc', 'StorSvc', 'ShellHWDetection', 'hidserv', 'DeviceInstall', 'DsmSvc',
    'DispBrokerDesktopSvc', 'TextInputManagementService', 'NgcSvc', 'NgcCtnrSvc', 'W32Time', 'VSS', 'swprv', 'TrustedInstaller',
    'FontCache', 'FontCache3.0.0.0', 'seclogon', 'WpnService', 'WpnUserService',
    'Audiosrv', 'AudioEndpointBuilder', 'Dhcp', 'Dnscache', 'nsi', 'NlaSvc', 'netprofm', 'Netman', 'Wcmsvc', 'BFE', 'mpssvc',
    'LanmanWorkstation', 'WinHttpAutoProxySvc', 'iphlpsvc', 'IKEEXT', 'RasMan', 'SstpSvc', 'PolicyAgent',
    'WinDefend', 'WdNisSvc', 'SecurityHealthService', 'wscsvc', 'Sense',
    'wuauserv', 'UsoSvc', 'BITS', 'WaaSMedicSvc',
    'LxssManager', 'WSLService', 'vmcompute', 'vmms', 'hns', 'docker',
    'NVDisplay.ContainerLocalSystem', 'nvlddmkm', 'AMD External Events Utility',
    'EasyAntiCheat*', 'EpicOnlineServices*', 'BEService*', 'FACEIT*', 'vgc', 'vgk', 'Steam*', 'Rockstar*', 'Discord*', 'Roblox*'
)

function Test-SvcProtected {
    param([string]$Name)
    foreach ($k in $script:SvcKeep) { if ($Name -like $k) { return $true } }
    return $false
}

# ---------------------------------------------------------------------------
#  Ultra list: everything else that a gaming PC (Windows, Fortnite, FiveM, Roblox, Discord) does not need
# ---------------------------------------------------------------------------
$script:SvcUltra = @(
    'ALG', 'AppMgmt', 'AppReadiness', 'AppVClient', 'UevAgentService', 'AssignedAccessManagerSvc', 'autotimesvc', 'AxInstSV',
    'CertPropSvc', 'CscService', 'dcsvc', 'DmEnrollmentSvc', 'EntAppSvc', 'fhsvc', 'icssvc', 'KtmRm', 'lmhosts',
    'MixedRealityOpenXRSvc', 'VacSvc', 'spectrum', 'perceptionsimulation', 'SharedRealitySvc',
    'MSDTC', 'MSiSCSI', 'NaturalAuthentication', 'NcaSvc', 'NcdAutoSetup', 'Netlogon', 'NetSetupSvc', 'NetTcpPortSharing',
    'PerfHost', 'PhoneSvc', 'pla', 'PrintDeviceConfigurationService', 'PrintScanBrokerService',
    'RasAuto', 'RemoteAccess', 'RpcLocator', 'SCardSvr', 'ScDeviceEnum', 'SCPolicySvc', 'SEMgrSvc', 'shpamsvc', 'SmsRouter', 'SNMPTRAP',
    'StiSvc', 'WiaRpc', 'svsvc', 'TapiSrv', 'TieringEngineService', 'tzautoupdate', 'WalletService', 'WarpJITSvc', 'wbengine',
    'WebClient', 'WEPHOSTSVC', 'wercplsupport', 'wlpasvc', 'workfolderssvc', 'WManSvc',
    'InstallService', 'WSService', 'LicenseManager', 'ClipSVC', 'McpManagementService'
)

# Hyper-V guest services: only useful inside a virtual machine
$script:SvcUltraGuest = @(
    'HvHost', 'vmickvpexchange', 'vmicguestinterface', 'vmicshutdown', 'vmicheartbeat', 'vmicvmsession', 'vmicrdv', 'vmictimesync', 'vmicvss'
)

function Write-ServicesLeft {
    $file = ($script:Root + '\services_left.txt')
    try {
        $run = @(Get-CimInstance -ClassName Win32_Service -Filter "State='Running'" -ErrorAction Stop | Sort-Object Name)
        $lines = New-Object System.Collections.ArrayList
        [void]$lines.Add('Services that are still running   ' + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
        [void]$lines.Add('Name | Display name | Start mode')
        foreach ($s in $run) { [void]$lines.Add(('{0} | {1} | {2}' -f $s.Name, $s.DisplayName, $s.StartMode)) }
        Set-Content -LiteralPath $file -Value $lines -Encoding UTF8
        Write-Log ('   {0} services are still running - list saved to {1}' -f $run.Count, $file)
    } catch { }
}

function Disable-UltraServices {
    $cs = $null
    try { $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop } catch { }
    if ($cs -and $cs.PartOfDomain) {
        Write-Log '   this PC is joined to a domain - the ultra service list is skipped'
        return
    }
    Disable-Svc $script:SvcUltra
    $isVm = $false
    if ($cs -and (([string]$cs.Manufacturer + ' ' + [string]$cs.Model) -match 'Virtual|VMware|KVM|QEMU|Hyper-V')) { $isVm = $true }
    if ($isVm) { Write-Log '   virtual machine: the Hyper-V guest services stay on' }
    else { Disable-Svc $script:SvcUltraGuest }
    Disable-HardwareServices
    if (-not $script:IsLaptop) {
        $hw = Get-HardwareFlags
        if ((-not $hw.Bluetooth) -and (-not $hw.WiFi)) { Disable-Svc @('RmSvc') }
    }
    Write-ServicesLeft
}

# ---------------------------------------------------------------------------
#  Device detection: PC or laptop, and which hardware is really there
# ---------------------------------------------------------------------------
function Get-DeviceType {
    try {
        $types = @((Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction Stop).ChassisTypes)
    } catch {
        return 'Laptop'
    }
    foreach ($t in $types) {
        if (@(8, 9, 10, 11, 14, 30, 31, 32) -contains [int]$t) { return 'Laptop' }
    }
    return 'PC'
}

function Get-HardwareFlags {
    $f = @{ Bluetooth = $true; WiFi = $true; Bio = $true; Touch = $true }
    try {
        $f.Bluetooth = (@(Get-PnpDevice -Class Bluetooth -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match '^(USB|PCI|ACPI)\\' }).Count -gt 0)
        $f.WiFi      = (@(Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { [string]$_.PhysicalMediaType -match '802\.11' }).Count -gt 0)
        $f.Bio       = (@(Get-PnpDevice -Class Biometric -PresentOnly -ErrorAction SilentlyContinue).Count -gt 0)
        $f.Touch     = (@(Get-PnpDevice -Class HIDClass -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.FriendlyName -match 'touch screen|Digitizer|Pen' }).Count -gt 0)
    } catch { }
    return $f
}

function Test-SystemSsd {
    try {
        $letter = $env:SystemDrive.TrimEnd(':')
        $num = (Get-Partition -DriveLetter $letter -ErrorAction Stop).DiskNumber
        $disk = Get-PhysicalDisk -ErrorAction Stop | Where-Object { [string]$_.DeviceId -eq [string]$num } | Select-Object -First 1
        return ([string]$disk.MediaType -eq 'SSD')
    } catch {
        return $false
    }
}

$script:DevMode  = 'Auto'
$script:IsLaptop = ((Get-DeviceType) -eq 'Laptop')

# ---------------------------------------------------------------------------
#  Power plan: PC = full power always, laptop = full power on AC and balanced on battery
# ---------------------------------------------------------------------------
$script:PlanGuid = '5a0c1d93-2b7e-4f38-9e6a-b1d4c7f20a85'

$script:PlanSkipped = 0

function Set-PlanValue {
    param([string]$Sub, [string]$Setting, [int]$Ac, [int]$Dc)
    $dcv = $Ac
    if ($script:IsLaptop) { $dcv = $Dc }
    & powercfg.exe /setacvalueindex $script:PlanGuid $Sub $Setting $Ac 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { $script:PlanSkipped++; return }
    & powercfg.exe /setdcvalueindex $script:PlanGuid $Sub $Setting $dcv 2>$null | Out-Null
}

function New-ShoyPlan {
    & powercfg.exe /setactive 381b4222-f694-41f0-9685-ff5bb260df2e 2>$null | Out-Null
    & powercfg.exe /delete $script:PlanGuid 2>$null | Out-Null
    & powercfg.exe /duplicatescheme e9a42b02-d5df-448d-aa00-03f14749eb61 $script:PlanGuid 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { & powercfg.exe /duplicatescheme 8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c $script:PlanGuid 2>$null | Out-Null }
    if ($LASTEXITCODE -ne 0) { & powercfg.exe /duplicatescheme 381b4222-f694-41f0-9685-ff5bb260df2e $script:PlanGuid 2>$null | Out-Null }
    & powercfg.exe /query $script:PlanGuid 2>$null | Out-Null
    if ($LASTEXITCODE -ne 0) { Write-Log '   the power plan could not be created on this system'; return }
    & powercfg.exe /changename $script:PlanGuid 'shoy' 'shoy - maximum performance plan for Fortnite' 2>$null | Out-Null

    $script:PlanSkipped = 0
    $cpu = '54533251-82be-4824-96c1-47b60b740d00'
    Set-PlanValue $cpu '893dee8e-2bef-41e0-89c6-b55d0929964c' 100 10
    Set-PlanValue $cpu 'bc5038f7-23e0-4960-96da-33abaf5935ec' 100 100
    Set-PlanValue $cpu 'be337238-0d82-4146-a960-4f3749d470c7' 2 3
    Set-PlanValue $cpu '0cc5b647-c1df-4637-891a-dec35c318583' 100 25
    Set-PlanValue $cpu 'ea062031-0e34-4ff1-9b6d-eb1059334028' 100 100
    Set-PlanValue $cpu '36687f9e-e3a5-4dbf-b1dc-15eb381c6863' 0 30
    Set-PlanValue $cpu '3b04d4fd-1cc7-4f23-ab1c-d1337819c4bb' 0 1
    Set-PlanValue $cpu '94d3a615-a899-4ac5-ae2b-e4d8f634367f' 1 0
    Set-PlanValue '0012ee47-9041-4b5d-9b77-535fba8b1442' '6738e2c4-e8a5-4a42-b16a-e040e769756e' 0 600
    Set-PlanValue '2a737441-1930-4402-8d77-b2bebba308a3' '48e6b7a6-50f5-4782-a5d4-53bb8f07e226' 0 1
    Set-PlanValue '2a737441-1930-4402-8d77-b2bebba308a3' 'd4e98f31-5ffe-4ce1-be31-1b38b384c009' 0 1
    Set-PlanValue '501a4d13-42af-4429-9fd1-a8218c268e20' 'ee12f906-d277-404b-b6da-e5fa1a576df5' 0 1
    Set-PlanValue '19cbb8fa-5279-450e-9fac-8a3d5fedd0c1' '12bbebe6-58d6-4636-95bb-3217ef867c1a' 0 1
    Set-PlanValue '44f3beca-a7c0-460e-9df2-bb8b99e0cba6' '3619c3f2-afb2-4afc-b0e9-e7fef372de36' 2 1
    Set-PlanValue 'e276e160-7cb0-43c6-b20b-73f5dce39954' 'a1662ab2-9d34-4e53-ba8b-2639b9e20857' 3 2
    Set-PlanValue '0d7dbae2-4294-402a-ba8e-26777e8488cd' '309dce9b-bef4-4119-9921-a851fb12f0f4' 1 1
    # Boost policy and the twin settings for the efficiency cores of hybrid CPUs (Intel 12th gen and newer)
    Set-PlanValue $cpu '45bcc044-d885-43e2-8605-ee0ec6e96b59' 100 60
    Set-PlanValue $cpu 'be337239-0d82-4146-a960-4f3749d470c7' 2 3
    Set-PlanValue $cpu '45bcc045-d885-43e2-8605-ee0ec6e96b59' 100 60
    Set-PlanValue $cpu '36687f9e-e3a5-4dbf-b1dc-15eb381c6864' 0 30
    # Laptops with two graphics chips: always use the fast one
    Set-PlanValue '5fb4938d-1ee8-4b0f-9a3c-5036b0ab995c' 'dd848b2a-8a5d-4451-9ae2-39cd41658f6c' 3 1
    # Screen off after 15 minutes (5 on battery) so the plan does not keep the monitor on all night
    Set-PlanValue '7516b95f-f776-4464-8c53-06167f40cc99' '3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e' 900 300
    if ($script:PlanSkipped -gt 0) { Write-Log ('   {0} plan settings do not exist on this PC and were skipped' -f $script:PlanSkipped) }

    & powercfg.exe /setactive $script:PlanGuid 2>$null | Out-Null
    if ($script:IsLaptop) { Write-Log '   laptop profile: full power plugged in, balanced on battery' }
    else { Write-Log '   PC profile: full power all the time' }
}

function Remove-ShoyPlan {
    & powercfg.exe /setactive 381b4222-f694-41f0-9685-ff5bb260df2e 2>$null | Out-Null
    & powercfg.exe /delete $script:PlanGuid 2>$null | Out-Null
}

# ---------------------------------------------------------------------------
#  Fortnite
# ---------------------------------------------------------------------------
function Get-FortniteExe {
    $exeName = 'FortniteClient-Win64-Shipping.exe'
    $dir = $null
    try {
        $f = Join-Path $env:ProgramData 'Epic\UnrealEngineLauncher\LauncherInstalled.dat'
        if (Test-Path -LiteralPath $f) {
            $json = Get-Content -Raw -LiteralPath $f | ConvertFrom-Json
            $entry = $json.InstallationList | Where-Object { $_.AppName -eq 'Fortnite' } | Select-Object -First 1
            if ($entry) { $dir = $entry.InstallLocation }
        }
    } catch { }
    if (-not $dir -and (Test-Path -LiteralPath 'C:\Program Files\Epic Games\Fortnite\FortniteGame')) { $dir = 'C:\Program Files\Epic Games\Fortnite' }
    if ($dir) {
        $p = Join-Path $dir ('FortniteGame\Binaries\Win64\' + $exeName)
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

# ---------------------------------------------------------------------------
#  Apps, startup entries, network
# ---------------------------------------------------------------------------
function Remove-AppPatterns {
    param([string[]]$Patterns)
    $all  = Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue
    $prov = Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue
    foreach ($x in $Patterns) {
        $all  | Where-Object { $_.Name -like $x } | ForEach-Object { Remove-AppxPackage -Package $_.PackageFullName -AllUsers -ErrorAction SilentlyContinue }
        $prov | Where-Object { $_.DisplayName -like $x } | ForEach-Object { Remove-AppxProvisionedPackage -Online -PackageName $_.PackageName -ErrorAction SilentlyContinue | Out-Null }
        Update-Ui
    }
}

function Clear-StartupEntries {
    $hkcuBak = ($script:BakDir + '\run_hkcu.reg')
    $hklmBak = ($script:BakDir + '\run_hklm.reg')
    if (-not (Test-Path -LiteralPath $hkcuBak)) { & reg.exe export 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run' $hkcuBak /y 2>$null | Out-Null }
    if (-not (Test-Path -LiteralPath $hklmBak)) { & reg.exe export 'HKLM\Software\Microsoft\Windows\CurrentVersion\Run' $hklmBak /y 2>$null | Out-Null }
    $run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
    Remove-Reg $run 'OneDrive'
    Remove-Reg $run 'com.squirrel.Teams.Teams'
    Remove-Reg 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' 'SecurityHealth'
    try {
        $names = (Get-Item -LiteralPath $run -ErrorAction Stop).Property
        foreach ($n in $names) {
            if ($n -like 'MicrosoftEdgeAutoLaunch*') { Remove-ItemProperty -LiteralPath $run -Name $n -ErrorAction SilentlyContinue }
        }
    } catch { }
}

function Restore-StartupEntries {
    foreach ($f in @('run_hkcu.reg', 'run_hklm.reg', 'run_wow.reg')) {
        $p = ($script:BakDir + '\' + $f)
        if (Test-Path -LiteralPath $p) { & reg.exe import $p 2>$null | Out-Null }
    }
    $bk = ($script:BakDir + '\startup_folder')
    if (Test-Path -LiteralPath $bk) {
        foreach ($f in @(Get-ChildItem -LiteralPath $bk -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
            $dest = $null
            if ($f.Name -like 'user_*') { $dest = [Environment]::GetFolderPath('Startup') }
            elseif ($f.Name -like 'common_*') { $dest = [Environment]::GetFolderPath('CommonStartup') }
            if ($dest) {
                try { Move-Item -LiteralPath $f.FullName -Destination ($dest + '\' + ($f.Name -replace '^(user|common)_', '')) -Force -ErrorAction Stop } catch { }
            }
        }
    }
}

function Set-BluetoothPowerSaving {
    param([bool]$Allow)
    $ids = @()
    try {
        $ids = @(Get-PnpDevice -Class Bluetooth -PresentOnly -ErrorAction Stop | Where-Object { [string]$_.InstanceId -match '^USB\\' } | ForEach-Object { [string]$_.InstanceId })
    } catch { }
    if ($ids.Count -eq 0) { Write-Log '   no USB Bluetooth radio found'; return }
    $n = 0
    try { $items = @(Get-CimInstance -Namespace 'root\wmi' -ClassName MSPower_DeviceEnable -ErrorAction Stop) } catch { Write-Log '   Bluetooth power info is not available on this PC'; return }
    foreach ($i in $items) {
        $name = [string]$i.InstanceName
        $hit = $false
        foreach ($id in $ids) { if ($name.StartsWith($id, [System.StringComparison]::OrdinalIgnoreCase)) { $hit = $true } }
        if ((-not $hit) -or ([bool]$i.Enable -eq $Allow)) { continue }
        try { $i.Enable = $Allow; Set-CimInstance -InputObject $i -ErrorAction Stop; $n++ } catch { }
    }
    if ($Allow) { Write-Log ('[OK] Bluetooth power saving allowed again ({0} radios)' -f $n) }
    else { Write-Log ('[OK] Bluetooth power saving off ({0} radios)' -f $n) }
}

function Set-CoreParking {
    param([bool]$Off)
    $file = ($script:BakDir + '\coreparking.txt')
    if ($Off) {
        if (-not (Test-Path -LiteralPath $file)) {
            $vals = @('', '')
            try {
                $q = (& powercfg.exe /query SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 2>$null) -join "`n"
                $m = [regex]::Matches($q, '0x([0-9a-fA-F]{8})')
                if ($m.Count -ge 2) {
                    $vals[0] = [string][Convert]::ToInt32($m[$m.Count - 2].Groups[1].Value, 16)
                    $vals[1] = [string][Convert]::ToInt32($m[$m.Count - 1].Groups[1].Value, 16)
                }
            } catch { }
            try { Set-Content -LiteralPath $file -Value $vals } catch { }
        }
        & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100 2>$null | Out-Null
        & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES1 100 2>$null | Out-Null
        if (-not $script:IsLaptop) {
            & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES 100 2>$null | Out-Null
            & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES1 100 2>$null | Out-Null
        }
        & powercfg.exe /setactive SCHEME_CURRENT 2>$null | Out-Null
        Write-Log '[OK] Core parking off: every CPU core stays awake (min cores 100 percent)'
    } else {
        $ac = '10'; $dc = '10'
        try {
            if (Test-Path -LiteralPath $file) {
                $lines = @(Get-Content -LiteralPath $file)
                if (($lines.Count -ge 2) -and ([string]$lines[0]).Trim() -ne '') { $ac = ([string]$lines[0]).Trim(); $dc = ([string]$lines[1]).Trim() }
            }
        } catch { }
        & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES $ac 2>$null | Out-Null
        & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_PROCESSOR CPMINCORES $dc 2>$null | Out-Null
        & powercfg.exe /setactive SCHEME_CURRENT 2>$null | Out-Null
        Write-Log ('[OK] Core parking back to the saved values (AC {0}, DC {1})' -f $ac, $dc)
    }
}

function Set-UsbMsi {
    param([bool]$On)
    $file = ($script:BakDir + '\usb_msi.txt')
    if ($On) {
        $devs = @()
        try { $devs = @(Get-PnpDevice -Class USB -PresentOnly -ErrorAction Stop | Where-Object { ([string]$_.InstanceId -match '^PCI\\') -and ([string]$_.FriendlyName -match 'xHCI|Extensible Host|USB 3') }) } catch { }
        if ($devs.Count -eq 0) { Write-Log '   no PCI USB xHCI host controller found - nothing changed'; return }
        $lines = New-Object System.Collections.ArrayList
        if (Test-Path -LiteralPath $file) { foreach ($l in @(Get-Content -LiteralPath $file)) { [void]$lines.Add([string]$l) } }
        $known = @{}
        foreach ($l in $lines) { $known[($l -split '\|')[0]] = $true }
        foreach ($d in $devs) {
            $id = [string]$d.InstanceId
            $base = 'HKLM:\SYSTEM\CurrentControlSet\Enum\' + $id + '\Device Parameters\Interrupt Management'
            $msi = $base + '\MessageSignalledInterruptProperties'
            $aff = $base + '\Affinity Policy'
            if (-not $known.ContainsKey($id)) {
                $o1 = Get-RegValue $msi 'MSISupported'; $o2 = Get-RegValue $aff 'DevicePriority'
                if ($null -eq $o1) { $o1 = 'none' }
                if ($null -eq $o2) { $o2 = 'none' }
                [void]$lines.Add(('{0}|{1}|{2}' -f $id, $o1, $o2))
            }
            Set-Reg $msi 'MSISupported' 1
            Set-Reg $aff 'DevicePriority' 3
            Write-Log ('[OK] MSI mode + high interrupt priority: ' + [string]$d.FriendlyName)
        }
        try { Set-Content -LiteralPath $file -Value @($lines) } catch { }
        Write-Log '   restart needed. Originals are saved, undo restores them.'
    } else {
        if (-not (Test-Path -LiteralPath $file)) { Write-Log '   nothing saved, nothing to undo'; return }
        foreach ($l in @(Get-Content -LiteralPath $file)) {
            $p = ([string]$l) -split '\|'
            if ($p.Count -lt 3) { continue }
            $base = 'HKLM:\SYSTEM\CurrentControlSet\Enum\' + $p[0] + '\Device Parameters\Interrupt Management'
            $msi = $base + '\MessageSignalledInterruptProperties'
            $aff = $base + '\Affinity Policy'
            if ($p[1] -eq 'none') { Remove-Reg $msi 'MSISupported' } else { Set-Reg $msi 'MSISupported' ([int]$p[1]) }
            if ($p[2] -eq 'none') { Remove-Reg $aff 'DevicePriority' } else { Set-Reg $aff 'DevicePriority' ([int]$p[2]) }
            Write-Log ('[OK] interrupt settings restored: ' + $p[0])
        }
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
    }
}

function Set-Mitigations {
    param([bool]$Off)
    $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'
    $file = ($script:BakDir + '\mitigations.txt')
    if ($Off) {
        if (-not (Test-Path -LiteralPath $file)) {
            $a = Get-RegValue $k 'FeatureSettingsOverride'; $b = Get-RegValue $k 'FeatureSettingsOverrideMask'
            if ($null -eq $a) { $a = 'none' }
            if ($null -eq $b) { $b = 'none' }
            try { Set-Content -LiteralPath $file -Value @([string]$a, [string]$b) } catch { }
        }
        Set-Reg $k 'FeatureSettingsOverride' 3
        Set-Reg $k 'FeatureSettingsOverrideMask' 3
        Write-Log '[OK] Spectre/Meltdown mitigations off (applies after a restart)'
    } else {
        $a = 'none'; $b = 'none'
        try { if (Test-Path -LiteralPath $file) { $l = @(Get-Content -LiteralPath $file); $a = [string]$l[0]; $b = [string]$l[1] } } catch { }
        if ($a -eq 'none') { Remove-Reg $k 'FeatureSettingsOverride' } else { Set-Reg $k 'FeatureSettingsOverride' ([int]$a) }
        if ($b -eq 'none') { Remove-Reg $k 'FeatureSettingsOverrideMask' } else { Set-Reg $k 'FeatureSettingsOverrideMask' ([int]$b) }
        Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue
        Write-Log '[OK] Spectre/Meltdown mitigations back to the Windows default (after a restart)'
    }
}

function Set-WlanTuning {
    param([string]$AdapterName)
    $done = 0
    try { $props = @(Get-NetAdapterAdvancedProperty -Name $AdapterName -ErrorAction Stop) } catch { Write-Log '   Wi-Fi driver exposes no advanced settings'; return }
    foreach ($p in $props) {
        $dn = [string]$p.DisplayName
        $valid = @($p.ValidDisplayValues)
        $want = $null
        if ($dn -match 'Roaming') {
            foreach ($v in $valid) { if ($v -match 'Lowest|^1\.|Minimum|Niedrig') { $want = $v; break } }
        } elseif ($dn -match 'MIMO') {
            foreach ($v in $valid) { if ($v -match 'No SMPS|Disabled|Aus|Kein') { $want = $v; break } }
        } elseif ($dn -match 'Background Scan|Scan When Associated|Hintergrund') {
            foreach ($v in $valid) { if ($v -match 'Disabled|Off|Aus') { $want = $v; break } }
        }
        if ($want) {
            try {
                Set-NetAdapterAdvancedProperty -Name $AdapterName -DisplayName $dn -DisplayValue $want -ErrorAction Stop
                Write-Log ('[OK] Wi-Fi: {0} -> {1}' -f $dn, $want)
                $done++
            } catch { }
        }
    }
    if ($done -eq 0) { Write-Log '   Wi-Fi: this driver does not expose roaming, MIMO or background-scan options' }
}

function Set-NagleOff {
    param([bool]$Off)
    $n = 0
    try {
        foreach ($ad in @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' })) {
            $k = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\' + [string]$ad.InterfaceGuid
            if (-not (Test-Path -LiteralPath $k)) { continue }
            if ($Off) {
                Set-Reg $k 'TcpAckFrequency' 1
                Set-Reg $k 'TCPNoDelay' 1
                Set-Reg $k 'TcpDelAckTicks' 0
            } else {
                Remove-Reg $k 'TcpAckFrequency'; Remove-Reg $k 'TCPNoDelay'; Remove-Reg $k 'TcpDelAckTicks'
            }
            $n++
        }
    } catch { }
    if ($Off) { Write-Log ('[OK] Nagle off (TcpAckFrequency=1, TCPNoDelay=1) on {0} adapters' -f $n) }
    else { Write-Log ('[OK] Nagle settings removed on {0} adapters' -f $n) }
}

function Set-NetworkTuning {
    foreach ($a in @('autotuninglevel=normal', 'rss=enabled', 'ecncapability=disabled', 'timestamps=disabled')) {
        & netsh.exe int tcp set global $a 2>$null | Out-Null
    }
    & netsh.exe int tcp set heuristics disabled 2>$null | Out-Null
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched' 'NonBestEffortLimit' 0
    Write-Log '[OK] QoS: the 20 percent bandwidth reservation is removed'
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'NetworkThrottlingIndex' -1
    Write-Log '[OK] Registry: NetworkThrottlingIndex -> 0xFFFFFFFF'
    Set-NagleOff $true
    try {
        foreach ($ad in (Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
            $media = [string]$ad.PhysicalMediaType
            if ($media -match '802\.11') { Write-Log ('   active adapter: ' + $ad.Name + ' (Wi-Fi)'); Set-WlanTuning $ad.Name }
            elseif ($media -match '802\.3') { Write-Log ('   active adapter: ' + $ad.Name + ' (Ethernet)') }
            if ($media -match '802\.3') {
                foreach ($k in @('*EEE', 'EnableGreenEthernet', 'AdvancedEEE', '*FlowControl', '*LsoV2IPv4', '*LsoV2IPv6', '*InterruptModeration')) {
                    Set-NetAdapterAdvancedProperty -Name $ad.Name -RegistryKeyword $k -RegistryValue 0 -ErrorAction SilentlyContinue
                }
                Set-NetAdapterPowerManagement -Name $ad.Name -AllowComputerToTurnOffDevice Disabled -ErrorAction SilentlyContinue
            } elseif (($media -match '802\.11') -and (-not $script:IsLaptop)) {
                Set-NetAdapterPowerManagement -Name $ad.Name -AllowComputerToTurnOffDevice Disabled -ErrorAction SilentlyContinue
            }
        }
    } catch { }
    if ($script:IsLaptop) { Write-Log '   laptop: Wi-Fi keeps its adapter power saving, only roaming/MIMO options were changed' }
}

function Reset-NetworkTuning {
    & netsh.exe int tcp reset 2>$null | Out-Null
    Set-NagleOff $false
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Psched' 'NonBestEffortLimit'
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'NetworkThrottlingIndex' 10
    try {
        foreach ($ad in (Get-NetAdapter -Physical -ErrorAction SilentlyContinue)) {
            Reset-NetAdapterAdvancedProperty -Name $ad.Name -DisplayName '*' -ErrorAction SilentlyContinue
        }
    } catch { }
}

function Disable-HardwareServices {
    if ($script:IsLaptop) {
        Write-Log '   laptop: Bluetooth, Wi-Fi, sensors and sign-in services stay on'
        return
    }
    $hw = Get-HardwareFlags
    if (-not $hw.Bluetooth) { Write-Log '   no Bluetooth radio found - Bluetooth services off'; Disable-Svc @('bthserv', 'BthAvctpSvc', 'BTAGService', 'BluetoothUserService', 'DevicesFlowUserSvc') }
    if (-not $hw.WiFi)      { Write-Log '   no Wi-Fi adapter found - WLAN services off'; Disable-Svc @('WlanSvc', 'wcncsvc', 'WFDSConMgrSvc') }
    if (-not $hw.Bio)       { Disable-Svc @('WbioSrvc') }
    if (-not $hw.Touch)     { Disable-Svc @('TabletInputService') }
    Disable-Svc @('SensorService', 'SensrSvc', 'SensorDataService', 'WwanSvc')
}

# ---------------------------------------------------------------------------
#  Mouse and keyboard: live apply, USB power saving, layout hotkeys
# ---------------------------------------------------------------------------
function Initialize-Native {
    if ('ShoyNative' -as [type]) { return $true }
    $src = @'
using System;
using System.Runtime.InteropServices;
public static class ShoyNative {
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, int[] pvParam, uint fWinIni);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern bool SystemParametersInfo(uint uiAction, uint uiParam, IntPtr pvParam, uint fWinIni);
    [DllImport("user32.dll")]
    public static extern bool SetDoubleClickTime(uint time);
}
'@
    try {
        Add-Type -TypeDefinition $src -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Set-MouseLive {
    param([int]$Accel, [int]$T1, [int]$T2, [int]$Speed)
    if (-not (Initialize-Native)) { Write-Log '   active after the next sign-in'; return }
    try {
        [void][ShoyNative]::SystemParametersInfo(0x0004, 0, [int[]]@($T1, $T2, $Accel), 3)
        [void][ShoyNative]::SystemParametersInfo(0x0071, 0, [IntPtr]$Speed, 3)
    } catch { }
}

function Set-KeyboardLive {
    param([int]$Speed, [int]$Delay)
    if (-not (Initialize-Native)) { Write-Log '   active after the next sign-in'; return }
    try {
        [void][ShoyNative]::SystemParametersInfo(0x000B, [uint32]$Speed, [IntPtr]::Zero, 3)
        [void][ShoyNative]::SystemParametersInfo(0x0017, [uint32]$Delay, [IntPtr]::Zero, 3)
    } catch { }
}

function Set-HidPowerSaving {
    param([bool]$Allow)
    $n = 0
    try {
        $items = @(Get-CimInstance -Namespace 'root\wmi' -ClassName MSPower_DeviceEnable -ErrorAction Stop)
    } catch {
        Write-Log '   power management info is not available on this PC'
        return
    }
    foreach ($i in $items) {
        $name = [string]$i.InstanceName
        $hit = ($name -match '^HID\\')
        if ((-not $script:IsLaptop) -and ($name -match '^USB\\')) { $hit = $true }
        if (-not $hit) { continue }
        if ([bool]$i.Enable -eq $Allow) { continue }
        try {
            $i.Enable = $Allow
            Set-CimInstance -InputObject $i -ErrorAction Stop
            $n++
        } catch { }
    }
    if ($Allow) { Write-Log ('   USB power saving allowed again on {0} devices' -f $n) }
    else { Write-Log ('   USB power saving switched off on {0} devices' -f $n) }
}

function Set-LayoutHotkeys {
    param([bool]$Off)
    $k = 'HKCU:\Keyboard Layout\Toggle'
    $file = ($script:BakDir + '\kbd_toggle.txt')
    $defaults = @{ 'Hotkey' = '1'; 'Language Hotkey' = '1'; 'Layout Hotkey' = '2' }
    if ($Off) {
        if (-not (Test-Path -LiteralPath $file)) {
            $lines = @()
            foreach ($n in $defaults.Keys) { $lines += ('{0}={1}' -f $n, (Get-RegValue $k $n)) }
            try { Set-Content -LiteralPath $file -Value $lines } catch { }
        }
        foreach ($n in $defaults.Keys) { Set-Reg $k $n '3' 'String' }
    } else {
        $saved = @{}
        if (Test-Path -LiteralPath $file) {
            foreach ($line in (Get-Content -LiteralPath $file)) {
                $p = $line -split '=', 2
                if ($p.Count -eq 2 -and $p[1].Trim() -ne '') { $saved[$p[0]] = $p[1].Trim() }
            }
        }
        foreach ($n in $defaults.Keys) {
            $v = $defaults[$n]
            if ($saved.ContainsKey($n)) { $v = $saved[$n] }
            Set-Reg $k $n $v 'String'
        }
    }
}

# ---------------------------------------------------------------------------
#  NVIDIA helper (nvidia-smi comes with the driver)
# ---------------------------------------------------------------------------
function Get-NvidiaSmi {
    $c = Get-Command 'nvidia-smi.exe' -ErrorAction SilentlyContinue
    if ($c) { return $c.Source }
    foreach ($p in @((Join-Path $env:SystemRoot 'System32\nvidia-smi.exe'), (Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe'))) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    return $null
}

# ---------------------------------------------------------------------------
#  Run a program with a time limit (so a hanging tool can never freeze the window)
# ---------------------------------------------------------------------------
function Invoke-Native {
    param([string]$Exe, [string[]]$ArgList, [int]$TimeoutMs = 6000)
    $res = [pscustomobject]@{ Code = -1; Out = ''; Err = ''; TimedOut = $false }
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $Exe
        $quoted = @()
        foreach ($a in $ArgList) {
            if ($a -match '[\s"]') { $quoted += ('"' + ($a -replace '"', '\"') + '"') } else { $quoted += $a }
        }
        $psi.Arguments = ($quoted -join ' ')
        $psi.UseShellExecute = $false
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $psi.CreateNoWindow = $true
        $p = [System.Diagnostics.Process]::Start($psi)
        $so = $p.StandardOutput.ReadToEndAsync()
        $se = $p.StandardError.ReadToEndAsync()
        if (-not $p.WaitForExit($TimeoutMs)) {
            try { $p.Kill() } catch { }
            $res.TimedOut = $true
            return $res
        }
        $res.Code = $p.ExitCode
        $res.Out = [string]$so.Result
        $res.Err = [string]$se.Result
    } catch { }
    return $res
}

function Get-NvidiaNumber {
    param([string]$Exe, [string]$Field)
    $r = Invoke-Native $Exe @('-i', '0', ('--query-gpu=' + $Field), '--format=csv,noheader,nounits') 5000
    if ($r.Code -ne 0) { return $null }
    $line = ([string]$r.Out -split "`n" | Select-Object -First 1)
    $d = 0.0
    if ([double]::TryParse(([string]$line).Trim(), [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$d)) { return $d }
    return $null
}

function Set-GpuPowerLimit {
    param([string]$Mode)
    if ($script:IsLaptop) { Write-Log '   laptop: skipped, the cooling is not built for a changed limit'; return }
    $smi = Get-NvidiaSmi
    if (-not $smi) { Write-Log '   nvidia-smi not found - this needs an NVIDIA card with the driver installed'; return }
    $max = Get-NvidiaNumber $smi 'power.max_limit'
    $def = Get-NvidiaNumber $smi 'power.default_limit'
    $min = Get-NvidiaNumber $smi 'power.min_limit'
    if (($null -eq $max) -or ($null -eq $def)) { Write-Log '   this card does not allow power limit changes'; return }
    $target = $def
    if ($Mode -eq 'max') { $target = $max }
    if ($Mode -eq 'low') { $target = $def * 0.9 }
    if (($null -ne $min) -and ($target -lt $min)) { $target = $min }
    if ($target -gt $max) { $target = $max }
    $w = [int][Math]::Floor($target)
    $r = Invoke-Native $smi @('-i', '0', '-pl', [string]$w)
    if ($r.Code -eq 0) { Write-Log ('   power limit set to {0} W (until restart; card default is {1} W)' -f $w, [int]$def) }
    else { Write-Log '   nvidia-smi refused the change (needs a supported card and administrator rights)' }
}

function Set-GpuClockLock {
    param([bool]$Lock)
    $smi = Get-NvidiaSmi
    if (-not $smi) { Write-Log '   nvidia-smi not found - this needs an NVIDIA card with the driver installed'; return }
    if (-not $Lock) {
        [void](Invoke-Native $smi @('-i', '0', '-rgc'))
        Write-Log '   GPU clock lock removed'
        return
    }
    if ($script:IsLaptop) { Write-Log '   laptop: skipped, the cooling is not built for it'; return }
    $max = Get-NvidiaNumber $smi 'clocks.max.graphics'
    if ($null -eq $max) { Write-Log '   the maximum clock of this card could not be read'; return }
    $hi = [int]$max
    $lo = [int]([Math]::Round(($max * 0.75) / 15) * 15)
    $r = Invoke-Native $smi @('-i', '0', '-lgc', ('{0},{1}' -f $lo, $hi))
    if ($r.Code -eq 0) { Write-Log ('   GPU clock locked to {0}-{1} MHz (until restart)' -f $lo, $hi) }
    else { Write-Log '   nvidia-smi refused the change (older cards do not support clock locking)' }
}

function Show-GpuStatus {
    $smi = Get-NvidiaSmi
    if (-not $smi) { Write-Log '   nvidia-smi not found - no NVIDIA driver tool on this PC'; return }
    $r = Invoke-Native $smi @('-i', '0', '--query-gpu=name,clocks.current.graphics,clocks.max.graphics,clocks.current.memory,power.draw,power.limit,power.max_limit,temperature.gpu,utilization.gpu,pstate', '--format=csv,noheader') 6000
    if ($r.Code -ne 0) { Write-Log '   nvidia-smi did not answer'; return }
    $f = @(([string]$r.Out).Trim() -split ',' | ForEach-Object { $_.Trim() })
    if ($f.Count -lt 10) { Write-Log ('   ' + ([string]$r.Out).Trim()); return }
    Write-Log ('   {0}' -f $f[0])
    Write-Log ('   clock {0} (max {1}), memory {2}' -f $f[1], $f[2], $f[3])
    Write-Log ('   power {0} of {1} (highest allowed {2})' -f $f[4], $f[5], $f[6])
    Write-Log ('   temperature {0} C, load {1}, state {2}' -f $f[7], $f[8], $f[9])
}

# ---------------------------------------------------------------------------
#  Which mouse and keyboard are connected (for the Specs page)
# ---------------------------------------------------------------------------
$script:UsbVendors = @{
    '046D' = 'Logitech'; '1532' = 'Razer'; '1038' = 'SteelSeries'; '1B1C' = 'Corsair'; '0951' = 'HyperX / Kingston'; '03F0' = 'HP / HyperX'
    '046A' = 'Cherry'; '045E' = 'Microsoft'; '0B05' = 'ASUS'; '1E7D' = 'ROCCAT'; '3367' = 'Endgame Gear'; '05AC' = 'Apple'; '413C' = 'Dell'
    '17EF' = 'Lenovo'; '3434' = 'Keychron'; '04F2' = 'Chicony'; '258A' = 'SINOWEALTH'; '04D9' = 'Holtek'; '093A' = 'PixArt'; '0458' = 'Genius / KYE'
}

function Get-DeviceProp {
    param([string]$InstanceId, [string]$Key)
    try {
        $p = Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName $Key -ErrorAction Stop
        if ($p -and $null -ne $p.Data) { return $p.Data }
    } catch { }
    return $null
}

function Get-InputDevices {
    param([string]$Class)
    $found = New-Object System.Collections.ArrayList
    $seen = @{}
    $devs = @()
    try { $devs = @(Get-PnpDevice -Class $Class -PresentOnly -ErrorAction Stop) } catch { return @() }
    foreach ($d in $devs) {
        $id = [string]$d.InstanceId
        $fn = [string]$d.FriendlyName
        if ($id -match '^(ROOT|SWD|TERMINPUT|VMBUS|HTREE)\\') { continue }
        if ($fn -match 'Remote Desktop|Hyper-V|VMware|VirtualBox|Terminal') { continue }

        $conn = 'other'
        if ($id -match '\{0000(1124|1812)-') { $conn = 'Bluetooth' }
        elseif ($id -match 'VID_[0-9A-F]{4}') { $conn = 'USB' }
        elseif ($id -match '^ACPI\\') { $conn = 'built-in / PS/2' }

        $vid = ''
        $prod = ''
        if ($id -match 'VID_([0-9A-F]{4})&PID_([0-9A-F]{4})') { $vid = $Matches[1]; $prod = $Matches[2] }
        elseif ($id -match 'VID&[0-9A-F]{4}([0-9A-F]{4})_PID&([0-9A-F]{4})') { $vid = $Matches[1]; $prod = $Matches[2] }

        # the same USB device shows up several times (one entry per function): look it up only once
        if ($vid) {
            $early = ('{0}|{1}|{2}' -f $conn, $vid, $prod)
            if ($seen.ContainsKey($early)) { continue }
            $seen[$early] = $true
        }

        # the real product name is reported by the device itself, a few levels up
        $name = ''
        $cur = $id
        for ($i = 0; $i -lt 3; $i++) {
            if (-not $cur) { break }
            $desc = Get-DeviceProp $cur 'DEVPKEY_Device_BusReportedDeviceDesc'
            if ($desc -and -not $name) { $name = ([string]$desc).Trim() }
            $cur = Get-DeviceProp $cur 'DEVPKEY_Device_Parent'
        }
        if (-not $name) { $name = $fn }
        if (-not $name) { $name = 'Unknown device' }

        $vendor = ''
        if ($vid -and $script:UsbVendors.ContainsKey($vid)) { $vendor = $script:UsbVendors[$vid] }

        $key = ('{0}|{1}|{2}|{3}' -f $conn, $vid, $prod, $name)
        if ($seen.ContainsKey($key)) { continue }
        $seen[$key] = $true
        [void]$found.Add([pscustomobject]@{ Name = $name; Conn = $conn; Vendor = $vendor; Vid = $vid; ProductId = $prod })
    }
    return @($found.ToArray())
}

function Format-InputDevice {
    param($D)
    $parts = New-Object System.Collections.ArrayList
    [void]$parts.Add($D.Conn)
    if ($D.Vendor) { [void]$parts.Add($D.Vendor) }
    if ($D.Vid) { [void]$parts.Add(('VID_{0} PID_{1}' -f $D.Vid, $D.ProductId)) }
    return ('{0}   ({1})' -f $D.Name, ($parts -join ', '))
}

function Get-InputSettingsRows {
    $rows = New-Object System.Collections.ArrayList
    $m = 'HKCU:\Control Panel\Mouse'
    $k = 'HKCU:\Control Panel\Keyboard'

    $sens = Get-RegValue $m 'MouseSensitivity'
    if ($sens) { [void]$rows.Add(@('Pointer speed', ('{0} of 20   (10 = neutral 1:1)' -f $sens))) }
    $acc = [string](Get-RegValue $m 'MouseSpeed')
    if ($acc -ne '') {
        $txt = 'On (Enhance pointer precision)'
        if ($acc -eq '0') { $txt = 'Off' }
        [void]$rows.Add(@('Pointer acceleration', $txt))
    }
    $dbl = Get-RegValue $m 'DoubleClickSpeed'
    if ($dbl) { [void]$rows.Add(@('Double-click time', ('{0} ms' -f $dbl))) }
    try {
        Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
        $wheel = 'no'
        if ([System.Windows.Forms.SystemInformation]::MouseWheelPresent) { $wheel = 'yes' }
        [void]$rows.Add(@('Buttons / wheel', ('{0} buttons, wheel: {1}' -f [System.Windows.Forms.SystemInformation]::MouseButtons, $wheel)))
    } catch { }

    $delay = Get-RegValue $k 'KeyboardDelay'
    if ($null -ne $delay -and "$delay" -ne '') {
        [void]$rows.Add(@('Key repeat delay', ('{0} ms   (shortest is 250 ms)' -f ((([int]$delay) + 1) * 250))))
    }
    $speed = Get-RegValue $k 'KeyboardSpeed'
    if ($null -ne $speed -and "$speed" -ne '') {
        [void]$rows.Add(@('Key repeat rate', ('{0:N1} characters per second   (fastest is 30)' -f (2.5 + ([int]$speed) * 27.5 / 31))))
    }
    $lang = [string](Get-RegValue 'HKCU:\Keyboard Layout\Toggle' 'Language Hotkey')
    $map = @{ '1' = 'Alt + Shift'; '2' = 'Ctrl + Shift'; '3' = 'off' }
    if ($map.ContainsKey($lang)) { [void]$rows.Add(@('Layout switch hotkey', $map[$lang])) }

    [void]$rows.Add(@('Note', 'Polling rate (Hz) and DPI cannot be read by Windows. Check them in the software of your mouse.'))
    return ,$rows
}

# ---------------------------------------------------------------------------
#  Overclocking check (read only): what the hardware reports right now
# ---------------------------------------------------------------------------
function Get-OverclockRows {
    $rows = New-Object System.Collections.ArrayList

    # CPU
    $cpu = @(Get-CimSafe 'Win32_Processor') | Select-Object -First 1
    if ($cpu) {
        $name = ([string]$cpu.Name).Trim()
        $base = [double]$cpu.MaxClockSpeed
        $now = $base
        try {
            $perf = Get-CimInstance -ClassName Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -ErrorAction Stop | Select-Object -First 1
            if ($perf -and [double]$perf.ProcessorFrequency -gt 0) { $now = [double]$perf.ProcessorFrequency * [double]$perf.PercentProcessorPerformance / 100 }
        } catch { }
        [void]$rows.Add(@('CPU clock now', ('{0:N2} GHz   (base {1:N2} GHz, boost only shows under load)' -f ($now / 1000), ($base / 1000))))
        $oc = 'unknown'
        if ($name -match 'Intel') {
            if ($name -match '\b\d{3,5}[A-Z]*K[A-Z]*\b') { $oc = 'multiplier unlocked (K model): in the BIOS' }
            else { $oc = 'multiplier locked (non-K model): only memory can be tuned' }
        } elseif ($name -match 'Ryzen') {
            $oc = 'unlocked: PBO / Curve Optimizer in the BIOS'
        }
        if ($script:IsLaptop) { $oc = $oc + '   (laptop: not recommended, little cooling)' }
        [void]$rows.Add(@('CPU overclocking', $oc))
    }

    # Memory: XMP / EXPO
    $mods = @(Get-CimSafe 'Win32_PhysicalMemory')
    if ($mods.Count -gt 0) {
        $rated = 0
        $cfg = 0
        foreach ($mm in $mods) {
            if ([int]$mm.Speed -gt $rated) { $rated = [int]$mm.Speed }
            if ([int]$mm.ConfiguredClockSpeed -gt $cfg) { $cfg = [int]$mm.ConfiguredClockSpeed }
        }
        if ($rated -gt 0 -and $cfg -gt 0) {
            if ($cfg -lt ($rated * 0.95)) {
                [void]$rows.Add(@('Memory speed', ('running at {0} MT/s, the modules report {1} MT/s. XMP / EXPO is probably off - switch it on in the BIOS.' -f $cfg, $rated)))
            } else {
                [void]$rows.Add(@('Memory speed', ('running at {0} MT/s (rated {1} MT/s) - looks fine' -f $cfg, $rated)))
            }
        }
    }

    # NVIDIA graphics card
    $smi = Get-NvidiaSmi
    if ($smi) {
        try {
            $q = Invoke-Native $smi @('-i', '0', '--query-gpu=name,clocks.current.graphics,clocks.max.graphics,clocks.current.memory,clocks.max.memory,power.draw,power.limit,power.max_limit,temperature.gpu,pstate', '--format=csv,noheader') 6000
            $line = ([string]$q.Out -split "`n" | Select-Object -First 1)
            $f = @(([string]$line) -split ',' | ForEach-Object { $_.Trim() })
            if ($f.Count -ge 10) {
                for ($i = 0; $i -lt $f.Count; $i++) { if ($f[$i] -like '`[*') { $f[$i] = 'n/a' } }
                [void]$rows.Add(@('NVIDIA card', $f[0]))
                [void]$rows.Add(@('GPU clock', ('{0} now, maximum {1}' -f $f[1], $f[2])))
                [void]$rows.Add(@('Memory clock', ('{0} now, maximum {1}' -f $f[3], $f[4])))
                [void]$rows.Add(@('Power', ('{0} now, limit {1}, highest allowed {2}' -f $f[5], $f[6], $f[7])))
                [void]$rows.Add(@('Temperature', ('{0} C, state {1}' -f $f[8], $f[9])))
            }
        } catch { }
    } else {
        [void]$rows.Add(@('Graphics card', 'no nvidia-smi found. AMD: Adrenalin > Performance > Tuning. Intel Arc: Arc Control.'))
    }

    [void]$rows.Add(@('Important', 'Windows cannot change multiplier or voltage. Do that in the BIOS (XMP / EXPO, PBO, Turbo). Overclocking can cause crashes and may void the warranty.'))
    return ,$rows
}

# ---------------------------------------------------------------------------
#  Graphics card registry helpers, DirectX per-user settings, game executables
# ---------------------------------------------------------------------------
function Get-GpuClassKeys {
    param([string]$Pattern)
    $base = 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}'
    $keys = @()
    try {
        foreach ($k in @(Get-ChildItem -LiteralPath $base -ErrorAction Stop)) {
            if ($k.PSChildName -notmatch '^\d{4}$') { continue }
            $desc = [string](Get-RegValue $k.PSPath 'DriverDesc')
            if ($desc -match $Pattern) { $keys += $k.PSPath }
        }
    } catch { }
    return $keys
}

function Set-DxGlobalSetting {
    param([string]$Name, [string]$Value)
    $k = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
    $cur = [string](Get-RegValue $k 'DirectXUserGlobalSettings')
    $parts = @()
    foreach ($p in ($cur -split ';')) {
        if (($p.Trim() -ne '') -and ($p -notmatch ('^' + [regex]::Escape($Name) + '='))) { $parts += $p.Trim() }
    }
    if ($Value -ne '') { $parts += ($Name + '=' + $Value) }
    Set-Reg $k 'DirectXUserGlobalSettings' (($parts -join ';') + ';') 'String'
}

function Get-GameExes {
    $list = @()
    $la = $env:LOCALAPPDATA
    foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path $la 'Roblox\Versions') -Directory -ErrorAction SilentlyContinue)) {
        $e = Join-Path $d.FullName 'RobloxPlayerBeta.exe'
        if (Test-Path -LiteralPath $e) { $list += $e }
    }
    $fm = Join-Path $la 'FiveM\FiveM.exe'
    if (Test-Path -LiteralPath $fm) { $list += $fm }
    foreach ($dir in @((Join-Path $la 'FiveM\FiveM.app'), (Join-Path $la 'FiveM\FiveM.app\data\cache\subprocess'))) {
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*GTAProcess*.exe' -File -ErrorAction SilentlyContinue)) { $list += $f.FullName }
    }
    foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path $la 'Discord') -Directory -Filter 'app-*' -ErrorAction SilentlyContinue)) {
        $e = Join-Path $d.FullName 'Discord.exe'
        if (Test-Path -LiteralPath $e) { $list += $e }
    }
    return @($list)
}

# ---------------------------------------------------------------------------
#  Tweak list
# ---------------------------------------------------------------------------
$script:Tweaks = New-Object System.Collections.ArrayList

function Add-Tweak {
    param(
        [string]$Id,
        [string]$Group,
        [string]$Name,
        [string]$Desc,
        [scriptblock]$Apply,
        [scriptblock]$Undo,
        [string[]]$Sets = @(),
        [switch]$Caution
    )
    [void]$script:Tweaks.Add([pscustomobject]@{
        Id      = $Id
        Group   = $Group
        Name    = $Name
        Desc    = $Desc
        Apply   = $Apply
        Undo    = $Undo
        Sets    = $Sets
        Caution = [bool]$Caution
    })
}

$script:CdmNames = @(
    'SubscribedContent-338388Enabled', 'SubscribedContent-338389Enabled', 'SubscribedContent-353694Enabled',
    'SubscribedContent-353696Enabled', 'SubscribedContent-338393Enabled', 'SilentInstalledAppsEnabled',
    'SystemPaneSuggestionsEnabled', 'OemPreInstalledAppsEnabled', 'PreInstalledAppsEnabled',
    'ContentDeliveryAllowed', 'SoftLandingEnabled', 'RotatingLockScreenOverlayEnabled'
)

# ===========================================================================
#  Essential
# ===========================================================================
Add-Tweak -Id 'input' -Group 'Mouse and keyboard' -Name 'Input lag preset: 1:1 mouse, small input buffers' -Desc 'No pointer acceleration, a flat 1:1 pointer curve (MarkC style, exact at 100 percent display scaling), pointer speed 6 of 11 and smaller mouse and keyboard driver queues (24 instead of 100). The mouse part is active right away, the buffers after a restart.' -Sets 'Gaming', 'Max' -Apply {
    $m = 'HKCU:\Control Panel\Mouse'
    Set-Reg $m 'MouseSpeed' '0' 'String'
    Set-Reg $m 'MouseThreshold1' '0' 'String'
    Set-Reg $m 'MouseThreshold2' '0' 'String'
    Set-Reg $m 'MouseSensitivity' '10' 'String'
    Set-Reg $m 'SnapToDefaultButton' '0' 'String'
    $x = [byte[]](0,0,0,0,0,0,0,0, 0xC0,0xCC,0x0C,0,0,0,0,0, 0x80,0x99,0x19,0,0,0,0,0, 0x40,0x66,0x26,0,0,0,0,0, 0x00,0x33,0x33,0,0,0,0,0)
    $y = [byte[]](0,0,0,0,0,0,0,0, 0,0,0x38,0,0,0,0,0, 0,0,0x70,0,0,0,0,0, 0,0,0xA8,0,0,0,0,0, 0,0,0xE0,0,0,0,0,0)
    Set-Reg $m 'SmoothMouseXCurve' $x 'Binary'
    Set-Reg $m 'SmoothMouseYCurve' $y 'Binary'
    Write-Log '[OK] Registry: SmoothMouseXCurve / SmoothMouseYCurve -> linear 1:1'
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\mouclass\Parameters' 'MouseDataQueueSize' 24
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\kbdclass\Parameters' 'KeyboardDataQueueSize' 24
    Write-Log '[OK] Registry: MouseDataQueueSize / KeyboardDataQueueSize -> 24'
    Set-MouseLive 0 0 0 10
} -Undo {
    $m = 'HKCU:\Control Panel\Mouse'
    Set-Reg $m 'MouseSpeed' '1' 'String'
    Set-Reg $m 'MouseThreshold1' '6' 'String'
    Set-Reg $m 'MouseThreshold2' '10' 'String'
    Set-Reg $m 'MouseSensitivity' '10' 'String'
    $x = [byte[]](0,0,0,0,0,0,0,0, 0x15,0x6e,0,0,0,0,0,0, 0,0x40,0x01,0,0,0,0,0, 0x29,0xdc,0x03,0,0,0,0,0, 0,0,0x28,0,0,0,0,0)
    $y = [byte[]](0,0,0,0,0,0,0,0, 0xfd,0x11,0x01,0,0,0,0,0, 0,0x24,0x04,0,0,0,0,0, 0,0xfc,0x12,0,0,0,0,0, 0,0xc0,0xbb,0x01,0,0,0,0)
    Set-Reg $m 'SmoothMouseXCurve' $x 'Binary'
    Set-Reg $m 'SmoothMouseYCurve' $y 'Binary'
    Remove-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\mouclass\Parameters' 'MouseDataQueueSize'
    Remove-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\kbdclass\Parameters' 'KeyboardDataQueueSize'
    Set-MouseLive 1 6 10 10
}

Add-Tweak -Id 'usbpower' -Group 'Mouse and keyboard' -Name 'No USB / Bluetooth power saving (mouse, keyboard, controller)' -Desc 'USB selective suspend off on the active power plan, Windows may no longer power down USB and input devices, and Bluetooth radios stay awake. The first click or button press after a pause is never delayed. Costs a little battery on laptops.' -Sets 'Gaming', 'Max' -Apply {
    & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_USB USBSELECTSUSPEND 0 2>$null | Out-Null
    & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_USB USBSELECTSUSPEND 0 2>$null | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT 2>$null | Out-Null
    Write-Log '[OK] Power plan: USB selective suspend off'
    Set-HidPowerSaving $false
    Set-BluetoothPowerSaving $false
} -Undo {
    & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_USB USBSELECTSUSPEND 1 2>$null | Out-Null
    & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_USB USBSELECTSUSPEND 1 2>$null | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT 2>$null | Out-Null
    Set-HidPowerSaving $true
    Set-BluetoothPowerSaving $true
}

Add-Tweak -Id 'msiusb' -Group 'Mouse and keyboard' -Name 'USB controllers: MSI mode + high interrupt priority' -Desc 'Turns on Message Signaled Interrupts and sets the interrupt priority to High for the USB xHCI host controllers. Can lower input latency, on some boards it causes USB dropouts. Originals are saved and restored by Undo. Restart needed. Not part of any preset.' -Caution -Apply {
    Set-UsbMsi $true
} -Undo {
    Set-UsbMsi $false
}

Add-Tweak -Id 'coreparking' -Group 'Fortnite and gaming' -Name 'CPU core parking off' -Desc 'Keeps every CPU core awake while you play (minimum cores 100 percent), so no core has to wake up from deep sleep when a game needs it. Uses a bit more power at idle.' -Sets 'Gaming', 'Max' -Apply {
    Set-CoreParking $true
} -Undo {
    Set-CoreParking $false
}

Add-Tweak -Id 'timer' -Group 'Fortnite and gaming' -Name 'Timer and scheduler (0.5 ms timer)' -Desc 'Dynamic tick off (PC only), no forced HPET timer and every program that asks for a fast timer counts again (Windows 10 2004+). shoy itself holds the 0.5 ms timer while it is open when you turn it on in Settings or use Game Boost.' -Sets 'Gaming', 'Max' -Apply {
    if (-not $script:IsLaptop) { & bcdedit.exe /set disabledynamictick yes 2>$null | Out-Null }
    & bcdedit.exe /deletevalue useplatformclock 2>$null | Out-Null
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel' 'GlobalTimerResolutionRequests' 1
    Write-Log '[OK] Registry: GlobalTimerResolutionRequests -> 1'
} -Undo {
    & bcdedit.exe /deletevalue disabledynamictick 2>$null | Out-Null
    Remove-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel' 'GlobalTimerResolutionRequests'
}

Add-Tweak -Id 'sysmain' -Group 'Advanced' -Name 'SysMain (Superfetch) and Prefetch off' -Desc 'Stops the SysMain service and Windows Prefetch. Saves RAM bandwidth and background disk reads. Programs may open a little slower on a hard drive, so this is mostly for SSDs.' -Sets 'Max' -Apply {
    Disable-Svc @('SysMain')
    $pf = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters'
    Set-Reg $pf 'EnablePrefetcher' 0
    Set-Reg $pf 'EnableSuperfetch' 0
    Write-Log '[OK] SysMain stopped, Prefetch/Superfetch -> 0'
} -Undo {
    Restore-Svc @('SysMain')
    $pf = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters'
    Set-Reg $pf 'EnablePrefetcher' 3
    Set-Reg $pf 'EnableSuperfetch' 3
}

Add-Tweak -Id 'mitigations' -Group 'Overclock and boost' -Name 'Spectre / Meltdown mitigations off' -Desc 'Switches off the CPU security patches for Spectre and Meltdown. Can give a few percent more single-core speed in CPU-limited games. Your PC is then less protected against attacks that run code on it. Restart needed. Not part of any preset, leave it on if you browse or install unknown software on this PC.' -Caution -Apply {
    Set-Mitigations $true
} -Undo {
    Set-Mitigations $false
}

Add-Tweak -Id 'pcieaspm' -Group 'Advanced' -Name 'PCIe Link State Power Management off' -Desc 'Disables Windows PCIe link-state power saving on the active power plan. May increase idle power and heat; laptop users should leave this off unless plugged in. Restart or reselect the plan if the setting does not take effect.' -Caution -Apply {
    $out = & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PCIEXPRESS ASPM 0 2>&1
    if ($LASTEXITCODE -ne 0) { Write-Log ('   powercfg could not set the PCIe AC policy: ' + ($out -join ' ')) }
    $out = & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_PCIEXPRESS ASPM 0 2>&1
    if ($LASTEXITCODE -ne 0) { Write-Log '   DC setting was not changed; check whether this device exposes it.' }
    & powercfg.exe /setactive SCHEME_CURRENT | Out-Null
} -Undo {
    & powercfg.exe /setacvalueindex SCHEME_CURRENT SUB_PCIEXPRESS ASPM 1 | Out-Null
    & powercfg.exe /setdcvalueindex SCHEME_CURRENT SUB_PCIEXPRESS ASPM 1 | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT | Out-Null
}

Add-Tweak -Id 'restore' -Group 'Essential' -Name 'Create restore point' -Desc 'Saves a Windows restore point called shoy before anything is changed.' -Sets 'Standard', 'Gaming', 'Max', 'Minimal' -Apply {
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore'
    Set-Reg $key 'SystemRestorePointCreationFrequency' 0
    try { Enable-ComputerRestore -Drive ($env:SystemDrive + '\') -ErrorAction SilentlyContinue } catch { }
    try {
        Checkpoint-Computer -Description 'shoy' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
        Write-Log '   restore point created'
    } catch {
        Write-Log '   restore point skipped - System Protection is off'
    }
    Remove-Reg $key 'SystemRestorePointCreationFrequency'
}

Add-Tweak -Id 'temp' -Group 'Essential' -Name 'Delete temporary files' -Desc 'Empties the user and Windows temp folders.' -Sets 'Standard', 'Max' -Apply {
    foreach ($d in @($env:TEMP, (Join-Path $env:SystemRoot 'Temp'))) {
        if (Test-Path -LiteralPath $d) {
            Get-ChildItem -LiteralPath $d -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
        }
        Update-Ui
    }
    Write-Log '   temp folders emptied'
}

Add-Tweak -Id 'telemetry' -Group 'Essential' -Name 'Disable telemetry' -Desc 'Turns off Windows data collection, the advertising ID, feedback prompts and the DiagTrack service.' -Sets 'Standard', 'Gaming', 'Max', 'Minimal' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry' 0
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' 'AllowTelemetry' 0
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'DoNotShowFeedbackNotifications' 1
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 0
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' 'DisabledByGroupPolicy' 1
    Set-Reg 'HKCU:\Software\Microsoft\Siuf\Rules' 'NumberOfSIUFInPeriod' 0
    Disable-Svc @('DiagTrack', 'dmwappushservice')
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'AllowTelemetry'
    Remove-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\DataCollection' 'AllowTelemetry'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DataCollection' 'DoNotShowFeedbackNotifications'
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\AdvertisingInfo' 'Enabled' 1
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AdvertisingInfo' 'DisabledByGroupPolicy'
    Restore-Svc @('DiagTrack', 'dmwappushservice')
}

Add-Tweak -Id 'activity' -Group 'Essential' -Name 'Disable activity history' -Desc 'Stops Windows from recording and uploading what you do on this PC.' -Sets 'Standard', 'Max', 'Minimal' -Apply {
    $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
    Set-Reg $k 'EnableActivityFeed' 0
    Set-Reg $k 'PublishUserActivities' 0
    Set-Reg $k 'UploadUserActivities' 0
} -Undo {
    $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System'
    Remove-Reg $k 'EnableActivityFeed'
    Remove-Reg $k 'PublishUserActivities'
    Remove-Reg $k 'UploadUserActivities'
}

Add-Tweak -Id 'gamedvr' -Group 'Essential' -Name 'Disable Game DVR and Game Bar' -Desc 'Stops background recording and the Game Bar overlay, which cost frames.' -Sets 'Standard', 'Gaming', 'Max', 'Minimal' -Apply {
    Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'HistoricalCaptureEnabled' 0
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR' 0
    Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'UseNexusForGameBarEnabled' 0
    Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'ShowStartupPanel' 0
} -Undo {
    Set-Reg 'HKCU:\System\GameConfigStore' 'GameDVR_Enabled' 1
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled' 1
    Remove-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'HistoricalCaptureEnabled'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\GameDVR' 'AllowGameDVR'
    Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'UseNexusForGameBarEnabled' 1
    Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'ShowStartupPanel' 1
}

Add-Tweak -Id 'location' -Group 'Essential' -Name 'Disable location tracking' -Desc 'Denies location access system wide and stops the location service.' -Sets 'Standard', 'Max' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location' 'Value' 'Deny' 'String'
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\lfsvc\Service\Configuration' 'Status' 0
} -Undo {
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\location' 'Value' 'Allow' 'String'
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\lfsvc\Service\Configuration' 'Status' 1
}

Add-Tweak -Id 'storage' -Group 'Essential' -Name 'Disable Storage Sense' -Desc 'Stops Windows from cleaning files in the background.' -Sets 'Standard', 'Max' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy' '01' 0
} -Undo {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\StorageSense\Parameters\StoragePolicy' '01' 1
}

Add-Tweak -Id 'endtask' -Group 'Essential' -Name 'End task with right click' -Desc 'Adds End Task to the taskbar right click menu (Windows 11).' -Sets 'Standard', 'Max' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings' 'TaskbarEndTask' 1
} -Undo {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced\TaskbarDeveloperSettings' 'TaskbarEndTask' 0
}

Add-Tweak -Id 'consumer' -Group 'Essential' -Name 'Disable suggested apps and ads' -Desc 'Stops Windows from installing suggested apps and showing tips and ads in Start and Settings.' -Sets 'Standard', 'Gaming', 'Max', 'Minimal' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures' 1
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    foreach ($n in $script:CdmNames) { Set-Reg $cdm $n 0 }
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\CloudContent' 'DisableWindowsConsumerFeatures'
    $cdm = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
    foreach ($n in $script:CdmNames) { Set-Reg $cdm $n 1 }
}

Add-Tweak -Id 'wer' -Group 'Essential' -Name 'Disable error reporting' -Desc 'Stops Windows Error Reporting from collecting and sending crash data.' -Sets 'Standard', 'Max' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' 'Disabled' 1
    Disable-Svc @('WerSvc')
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\Windows Error Reporting' 'Disabled'
    Restore-Svc @('WerSvc')
}

# ===========================================================================
#  Fortnite and gaming
# ===========================================================================
Add-Tweak -Id 'gamemode' -Group 'Fortnite and gaming' -Name 'Game Mode on' -Desc 'Lets Windows give the running game priority and hold back updates and driver installs.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AllowAutoGameMode' 1
    Set-Reg 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled' 1
} -Undo {
    Write-Log '   Game Mode stays on - that is the Windows default'
}

Add-Tweak -Id 'fso' -Group 'Fortnite and gaming' -Name 'Fullscreen optimizations off' -Desc 'Uses classic exclusive fullscreen for games, which lowers input delay.' -Sets 'Gaming', 'Max' -Apply {
    $k = 'HKCU:\System\GameConfigStore'
    Set-Reg $k 'GameDVR_FSEBehaviorMode' 2
    Set-Reg $k 'GameDVR_HonorUserFSEBehaviorMode' 1
    Set-Reg $k 'GameDVR_DXGIHonorFSEWindowsCompatible' 1
    Set-Reg $k 'GameDVR_EFSEFeatureFlags' 0
} -Undo {
    $k = 'HKCU:\System\GameConfigStore'
    Set-Reg $k 'GameDVR_FSEBehaviorMode' 0
    Remove-Reg $k 'GameDVR_HonorUserFSEBehaviorMode'
    Remove-Reg $k 'GameDVR_DXGIHonorFSEWindowsCompatible'
    Remove-Reg $k 'GameDVR_EFSEFeatureFlags'
}

Add-Tweak -Id 'fortnite' -Group 'Fortnite and gaming' -Name 'Fortnite process tweaks' -Desc 'High CPU and disk priority for Fortnite, fullscreen optimizations off and the fast graphics card for it.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    $exeName = 'FortniteClient-Win64-Shipping.exe'
    $ifeo = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\' + $exeName + '\PerfOptions'
    Set-Reg $ifeo 'CpuPriorityClass' 3
    Set-Reg $ifeo 'IoPriority' 3
    $exe = Get-FortniteExe
    if ($exe) {
        Set-Reg 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers' $exe '~ DISABLEDXMAXIMIZEDWINDOWEDMODE HIGHDPIAWARE' 'String'
        Set-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $exe 'GpuPreference=2;' 'String'
        Write-Log ('   Fortnite found: ' + $exe)
    } else {
        Write-Log '   Fortnite install not found - priority tweak only'
    }
} -Undo {
    $exeName = 'FortniteClient-Win64-Shipping.exe'
    Remove-RegKey ('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\' + $exeName)
    $exe = Get-FortniteExe
    if ($exe) {
        Remove-Reg 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\AppCompatFlags\Layers' $exe
        Remove-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $exe
    }
}

Add-Tweak -Id 'mmcss' -Group 'Fortnite and gaming' -Name 'Game scheduling profile (priority 0x26)' -Desc 'Win32PrioritySeparation 0x26 (short, variable, high foreground boost), higher CPU and GPU priority for games and no network throttling.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    $sp = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    Set-Reg $sp 'SystemResponsiveness' 0
    Set-Reg $sp 'NetworkThrottlingIndex' -1
    Set-Reg ($sp + '\Tasks\Games') 'GPU Priority' 8
    Set-Reg ($sp + '\Tasks\Games') 'Priority' 6
    Set-Reg ($sp + '\Tasks\Games') 'Scheduling Category' 'High' 'String'
    Set-Reg ($sp + '\Tasks\Games') 'SFIO Priority' 'High' 'String'
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' 'Win32PrioritySeparation' 38
} -Undo {
    $sp = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    Set-Reg $sp 'SystemResponsiveness' 20
    Set-Reg $sp 'NetworkThrottlingIndex' 10
    Set-Reg ($sp + '\Tasks\Games') 'GPU Priority' 2
    Set-Reg ($sp + '\Tasks\Games') 'Priority' 2
    Set-Reg ($sp + '\Tasks\Games') 'Scheduling Category' 'Medium' 'String'
    Set-Reg ($sp + '\Tasks\Games') 'SFIO Priority' 'Normal' 'String'
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' 'Win32PrioritySeparation' 2
}

Add-Tweak -Id 'network' -Group 'Fortnite and gaming' -Name 'Network and ping tuning (LAN and Wi-Fi)' -Desc 'Finds the active adapter by itself. Both: Nagle off, no network throttling, no 20 percent QoS reservation. LAN: EEE, Green Ethernet, flow control and interrupt moderation off. Wi-Fi: lowest roaming, MIMO always on, background scan off where the driver offers it. The connection may drop for a moment.' -Sets 'Gaming', 'Max' -Apply {
    Set-NetworkTuning
} -Undo {
    Reset-NetworkTuning
}

Add-Tweak -Id 'rscoff' -Group 'Network' -Name 'Receive Segment Coalescing off' -Desc 'Windows stops merging small incoming packets into big ones. Packets reach the game a little sooner, at the cost of slightly more CPU use. Helps most on fast connections.' -Sets 'Gaming', 'Max' -Apply {
    try { Set-NetOffloadGlobalSetting -ReceiveSegmentCoalescing Disabled -ErrorAction Stop } catch { }
    try { foreach ($a in @(Get-NetAdapter -Physical -ErrorAction Stop)) { try { Disable-NetAdapterRsc -Name $a.Name -ErrorAction Stop } catch { } } } catch { }
} -Undo {
    try { Set-NetOffloadGlobalSetting -ReceiveSegmentCoalescing Enabled -ErrorAction Stop } catch { }
    try { foreach ($a in @(Get-NetAdapter -Physical -ErrorAction Stop)) { try { Enable-NetAdapterRsc -Name $a.Name -ErrorAction Stop } catch { } } } catch { }
}

Add-Tweak -Id 'nicpower' -Group 'Network' -Name 'Network card never sleeps' -Desc 'Windows may not switch the network card off to save power. No wake-up delay after a quiet moment, no dropped link in the middle of a match.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    try { foreach ($a in @(Get-NetAdapter -Physical -ErrorAction Stop)) { try { Set-NetAdapterPowerManagement -Name $a.Name -AllowComputerToTurnOffDevice Disabled -ErrorAction Stop } catch { } } } catch { }
} -Undo {
    try { foreach ($a in @(Get-NetAdapter -Physical -ErrorAction Stop)) { try { Set-NetAdapterPowerManagement -Name $a.Name -AllowComputerToTurnOffDevice Enabled -ErrorAction Stop } catch { } } } catch { }
}

Add-Tweak -Id 'wifipower' -Group 'Network' -Name 'Wi-Fi power saving off' -Desc 'Sets the Wi-Fi adapter of the current power plan to maximum performance. On most plans this is already the default while plugged in, it matters after a power saver plan or a vendor tool changed it.' -Sets 'Gaming', 'Max' -Apply {
    & powercfg.exe /setacvalueindex SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 12bbebe6-58d6-4636-95bb-3217ef867c1a 0 2>$null | Out-Null
    if (-not $script:IsLaptop) { & powercfg.exe /setdcvalueindex SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 12bbebe6-58d6-4636-95bb-3217ef867c1a 0 2>$null | Out-Null }
    & powercfg.exe /setactive SCHEME_CURRENT 2>$null | Out-Null
} -Undo {
    & powercfg.exe /setdcvalueindex SCHEME_CURRENT 19cbb8fa-5279-450e-9fac-8a3d5fedd0c1 12bbebe6-58d6-4636-95bb-3217ef867c1a 2 2>$null | Out-Null
    & powercfg.exe /setactive SCHEME_CURRENT 2>$null | Out-Null
}

Add-Tweak -Id 'dobw' -Group 'Network' -Name 'Windows Update uses little bandwidth' -Desc 'Updates may only use 10% of your line in the background and 20% in the foreground. No more ping spikes when Windows downloads in the middle of a game.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DOPercentageMaxBackgroundBandwidth' 10
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DOPercentageMaxForegroundBandwidth' 20
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DOPercentageMaxBackgroundBandwidth'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DOPercentageMaxForegroundBandwidth'
}

Add-Tweak -Id 'llmnr' -Group 'Network' -Name 'No LLMNR name broadcasts' -Desc 'Windows stops asking the whole network for names it cannot find. Less background chatter and no wait when a lookup fails. Devices on your home network may then need to be opened by IP address instead of name.' -Sets 'Gaming', 'Max' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' 'EnableMulticast' 0
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\DNSClient' 'EnableMulticast'
}

Add-Tweak -Id 'dnsneg' -Group 'Network' -Name 'DNS: failed lookups are not remembered' -Desc 'A failed name lookup is not cached any more, so a game server that was unreachable for a moment works again at once instead of after 15 minutes.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' 'MaxNegativeCacheTtl' 0
} -Undo {
    Remove-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\Dnscache\Parameters' 'MaxNegativeCacheTtl'
}

Add-Tweak -Id 'faststart' -Group 'Fortnite and gaming' -Name 'Fast startup off' -Desc 'Full shutdowns, so drivers and games start from a clean state.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 0
} -Undo {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled' 1
}

Add-Tweak -Id 'sticky' -Group 'Fortnite and gaming' -Name 'Sticky keys popup off' -Desc 'Pressing Shift five times no longer minimizes the game.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '506' 'String'
    Set-Reg 'HKCU:\Control Panel\Accessibility\Keyboard Response' 'Flags' '122' 'String'
    Set-Reg 'HKCU:\Control Panel\Accessibility\ToggleKeys' 'Flags' '58' 'String'
} -Undo {
    Set-Reg 'HKCU:\Control Panel\Accessibility\StickyKeys' 'Flags' '510' 'String'
    Set-Reg 'HKCU:\Control Panel\Accessibility\Keyboard Response' 'Flags' '126' 'String'
    Set-Reg 'HKCU:\Control Panel\Accessibility\ToggleKeys' 'Flags' '62' 'String'
}

Add-Tweak -Id 'plan' -Group 'Fortnite and gaming' -Name 'shoy power plan' -Desc 'Your own plan built from Ultimate Performance. PC: full power always. Laptop: full power plugged in, balanced on battery.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    New-ShoyPlan
} -Undo {
    Remove-ShoyPlan
}

Add-Tweak -Id 'gameapps' -Group 'Fortnite and gaming' -Name 'FiveM, Roblox and Discord: fast graphics card' -Desc 'Sets the high-performance graphics card for FiveM (including its GTA process), Roblox and Discord. Only matters on a PC or laptop with two graphics chips. Programs that are not installed are skipped. Uses the same setting as Windows Settings > Graphics.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    $n = 0
    foreach ($e in @(Get-GameExes)) {
        Set-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $e 'GpuPreference=2;' 'String'
        $n++
    }
    if ($n -gt 0) { Write-Log ('   {0} programs set to the fast graphics card' -f $n) } else { Write-Log '   FiveM, Roblox and Discord were not found - start each of them once and run this again' }
} -Undo {
    foreach ($e in @(Get-GameExes)) { Remove-Reg 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' $e }
}

Add-Tweak -Id 'ducking' -Group 'Fortnite and gaming' -Name 'Audio: no volume ducking (Discord)' -Desc 'Windows no longer turns the game volume down while Discord or another voice chat is active.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\Multimedia\Audio' 'UserDuckingPreference' 3
} -Undo {
    Remove-Reg 'HKCU:\Software\Microsoft\Multimedia\Audio' 'UserDuckingPreference'
}

# ===========================================================================
#  Graphics card
# ===========================================================================
Add-Tweak -Id 'nvtelemetry' -Group 'Graphics card' -Name 'NVIDIA telemetry off' -Desc 'Turns off the data the NVIDIA driver collects and its scheduled telemetry and update-check tasks. The driver and the control panel keep working.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\NVIDIA Corporation\NvControlPanel2\Client' 'OptInOrOutPreference' 0
    $fts = 'HKLM:\SOFTWARE\NVIDIA Corporation\Global\FTS'
    Set-Reg $fts 'EnableRID44231' 0
    Set-Reg $fts 'EnableRID64640' 0
    Set-Reg $fts 'EnableRID66610' 0
    $n = 0
    foreach ($t in @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { ($_.TaskName -like 'NvTm*') -or ($_.TaskName -like 'NvDriverUpdateCheck*') })) {
        try { Disable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction Stop | Out-Null; $n++ } catch { }
    }
    Write-Log ('   {0} NVIDIA telemetry tasks disabled' -f $n)
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\NVIDIA Corporation\NvControlPanel2\Client' 'OptInOrOutPreference'
    $fts = 'HKLM:\SOFTWARE\NVIDIA Corporation\Global\FTS'
    Remove-Reg $fts 'EnableRID44231'
    Remove-Reg $fts 'EnableRID64640'
    Remove-Reg $fts 'EnableRID66610'
    foreach ($t in @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { ($_.TaskName -like 'NvTm*') -or ($_.TaskName -like 'NvDriverUpdateCheck*') })) {
        try { Enable-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -ErrorAction Stop | Out-Null } catch { }
    }
}

Add-Tweak -Id 'gpuperf' -Group 'Graphics card' -Name 'NVIDIA: prefer maximum performance (registry)' -Desc 'Keeps the card out of its low power states, like Power management mode > Prefer maximum performance in the NVIDIA Control Panel. Higher idle power and heat. Some new drivers ignore this registry way, so set it in the control panel too. Desktop PC only.' -Caution -Apply {
    if ($script:IsLaptop) { Write-Log '   laptop: skipped, it would cost battery life and heat'; return }
    $keys = @(Get-GpuClassKeys 'NVIDIA|GeForce')
    if ($keys.Count -eq 0) { Write-Log '   no NVIDIA card found'; return }
    foreach ($k in $keys) {
        Set-Reg $k 'PerfLevelSrc' 8738
        Set-Reg $k 'PowerMizerEnable' 1
        Set-Reg $k 'PowerMizerLevel' 1
        Set-Reg $k 'PowerMizerLevelAC' 1
    }
    Write-Log '   active after a restart'
} -Undo {
    foreach ($k in @(Get-GpuClassKeys 'NVIDIA|GeForce')) {
        Remove-Reg $k 'PerfLevelSrc'
        Remove-Reg $k 'PowerMizerEnable'
        Remove-Reg $k 'PowerMizerLevel'
        Remove-Reg $k 'PowerMizerLevelAC'
    }
}

Add-Tweak -Id 'amdulps' -Group 'Graphics card' -Name 'AMD: Ultra Low Power State off' -Desc 'Stops the Radeon card from dropping into its deepest sleep state, which can cause black screens and stutter after idle. Desktop PC only. Active after a restart.' -Sets 'Max' -Apply {
    if ($script:IsLaptop) { Write-Log '   laptop: skipped'; return }
    $keys = @(Get-GpuClassKeys 'AMD|Radeon|ATI')
    if ($keys.Count -eq 0) { Write-Log '   no AMD card found'; return }
    foreach ($k in $keys) { Set-Reg $k 'EnableUlps' 0; Set-Reg $k 'EnableUlps_NA' '0' 'String' }
} -Undo {
    foreach ($k in @(Get-GpuClassKeys 'AMD|Radeon|ATI')) { Set-Reg $k 'EnableUlps' 1; Set-Reg $k 'EnableUlps_NA' '1' 'String' }
}

Add-Tweak -Id 'hags' -Group 'Graphics card' -Name 'Hardware-accelerated GPU scheduling on' -Desc 'Lets the graphics card manage its own memory queue. Needed for DLSS frame generation. Helps some games, hurts a few. Needs a restart and a card from the GTX 10 / RX 5000 series or newer.' -Apply {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode' 2
} -Undo {
    Remove-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode'
}

Add-Tweak -Id 'windowedopt' -Group 'Graphics card' -Name 'Optimizations for windowed games on' -Desc 'Windows uses the faster flip presentation for games in windowed or borderless mode (Settings > Graphics). Lower latency in borderless fullscreen.' -Sets 'Gaming', 'Max' -Apply {
    Set-DxGlobalSetting 'SwapEffectUpgradeEnable' '1'
} -Undo {
    Set-DxGlobalSetting 'SwapEffectUpgradeEnable' ''
}

Add-Tweak -Id 'tdr' -Group 'Graphics card' -Name 'Graphics driver timeout 10 seconds' -Desc 'Gives the graphics driver 10 instead of 2 seconds before Windows resets it. Fewer "display driver stopped responding" crashes, also after overclocking.' -Sets 'Gaming', 'Max' -Apply {
    $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'
    Set-Reg $k 'TdrDelay' 10
    Set-Reg $k 'TdrDdiDelay' 10
} -Undo {
    $k = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'
    Remove-Reg $k 'TdrDelay'
    Remove-Reg $k 'TdrDdiDelay'
}

Add-Tweak -Id 'mpo' -Group 'Graphics card' -Name 'Multiplane Overlay off' -Desc 'Fixes flickering, black flashes and stutter that some NVIDIA and AMD drivers cause with overlays (Discord, browsers). Active after a restart.' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm' 'OverlayTestMode' 5
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Microsoft\Windows\Dwm' 'OverlayTestMode'
}

# ===========================================================================
#  Mouse and keyboard
# ===========================================================================
Add-Tweak -Id 'kbdrate' -Group 'Mouse and keyboard' -Name 'Keyboard: shortest repeat delay, fastest repeat' -Desc 'Key repeat starts after the shortest delay (250 ms) and runs at the fastest rate. Active right away. Can make typing feel jumpy.' -Sets 'Max' -Apply {
    $k = 'HKCU:\Control Panel\Keyboard'
    Set-Reg $k 'KeyboardDelay' '0' 'String'
    Set-Reg $k 'KeyboardSpeed' '31' 'String'
    Set-KeyboardLive 31 0
} -Undo {
    $k = 'HKCU:\Control Panel\Keyboard'
    Set-Reg $k 'KeyboardDelay' '1' 'String'
    Set-Reg $k 'KeyboardSpeed' '31' 'String'
    Set-KeyboardLive 31 1
}

Add-Tweak -Id 'kbdhotkey' -Group 'Mouse and keyboard' -Name 'Keyboard: no layout switch hotkey' -Desc 'Alt+Shift and Ctrl+Shift no longer switch the keyboard layout or language, so they cannot do it in the middle of a game. Takes effect after you sign in again. The old values are saved.' -Sets 'Max' -Apply {
    Set-LayoutHotkeys $true
} -Undo {
    Set-LayoutHotkeys $false
}

# ===========================================================================
#  Advanced
# ===========================================================================
Add-Tweak -Id 'svcsafe' -Group 'Advanced' -Name 'Services - safe list' -Desc 'Turns off telemetry, maps, location, fax and demo services. SysMain and Prefetch go off only on an SSD. Originals are saved.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Disable-Svc $script:SvcSafe
    if (Test-SystemSsd) {
        Write-Log '   SSD detected: SysMain and Prefetch off, TRIM on'
        Disable-Svc @('SysMain')
        $pf = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters'
        Set-Reg $pf 'EnablePrefetcher' 0
        Set-Reg $pf 'EnableSuperfetch' 0
        & fsutil.exe behavior set DisableDeleteNotify 0 2>$null | Out-Null
    } else {
        Write-Log '   the system drive is not an SSD - SysMain and Prefetch stay on'
    }
} -Undo {
    Restore-Svc ($script:SvcSafe + @('SysMain'))
    $pf = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management\PrefetchParameters'
    Set-Reg $pf 'EnablePrefetcher' 3
    Set-Reg $pf 'EnableSuperfetch' 3
}

Add-Tweak -Id 'svcextra' -Group 'Advanced' -Name 'Services - everything Windows does not need' -Desc 'Search indexing, printing, UPnP, Xbox, sync, diagnostics, remote access and more. Hardware you do not have is switched off too. Originals are saved.' -Sets 'Max' -Caution -Apply {
    Disable-Svc $script:SvcExtra
    Disable-HardwareServices
} -Undo {
    Restore-Svc ($script:SvcExtra + $script:SvcHardware)
}

Add-Tweak -Id 'svcultra' -Group 'Advanced' -Name 'Services - ultra (only what Windows, Fortnite, FiveM, Roblox and Discord need)' -Desc 'Switches off every further service that is not needed to boot, sign in, for sound, network, the graphics driver or the four games and Discord: Store, backup, smart card, enterprise, Hyper-V guest and more. Core services, VPN, Defender, Windows Update, restore points and anti-cheat or launcher services are never touched. Microsoft Store apps stop working (Roblox from roblox.com is fine). A list of what is still running is saved to C:\shoy\services_left.txt. Originals are saved.' -Sets 'Max' -Caution -Apply {
    Disable-UltraServices
} -Undo {
    Restore-Svc ($script:SvcUltra + $script:SvcUltraGuest + $script:SvcHardware + @('RmSvc'))
}

Add-Tweak -Id 'ntfsatime' -Group 'Advanced' -Name 'NTFS: no last-access timestamps, no 8.3 names' -Desc 'Windows stops writing a time stamp to the disk every time a file is read. Less disk traffic, nothing visible changes.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    & fsutil.exe behavior set disablelastaccess 1 2>$null | Out-Null
    & fsutil.exe behavior set disable8dot3 1 2>$null | Out-Null
    Write-Log '[OK] NTFS: DisableLastAccess=1, 8dot3NameCreation off'
} -Undo {
    & fsutil.exe behavior set disablelastaccess 2 2>$null | Out-Null
    & fsutil.exe behavior set disable8dot3 2 2>$null | Out-Null
}

Add-Tweak -Id 'ndu' -Group 'Advanced' -Name 'Network Data Usage monitor off' -Desc 'Switches off the Windows driver that counts network traffic per app. It is known to eat memory over time. The data usage page in Settings shows nothing afterwards. Needs a restart.' -Sets 'Max' -Apply {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\Ndu' 'Start' 4
} -Undo {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\Ndu' 'Start' 2
}

Add-Tweak -Id 'tasks' -Group 'Advanced' -Name 'Scheduled tasks - telemetry' -Desc 'Turns off the data collection and diagnostic tasks Windows runs in the background.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Disable-Tasks $script:TasksTelemetry
} -Undo {
    Enable-BackedUpTasks
}

Add-Tweak -Id 'taskswild' -Group 'Advanced' -Name 'Scheduled tasks - everything else' -Desc 'More diagnostics tasks plus the updater tasks of NVIDIA, Google, Edge, Adobe, OneDrive and Office.' -Sets 'Max' -Caution -Apply {
    Disable-Tasks $script:TasksExtra
    Disable-WildTasks
} -Undo {
    Enable-BackedUpTasks
}

Add-Tweak -Id 'startup' -Group 'Advanced' -Name 'Clean startup entries' -Desc 'Removes OneDrive, Teams, Edge, Security tray, Spotify, Skype, Adobe, Java, CCleaner and browser autostart entries from Windows startup. A backup is saved.' -Sets 'Max' -Caution -Apply {
    Clear-StartupEntries
    Clear-StartupMore
} -Undo {
    Restore-StartupEntries
}

Add-Tweak -Id 'svchost' -Group 'Advanced' -Name 'Fewer processes - svchost grouping' -Desc 'Lets services share svchost processes again. Takes about 50 processes off the list after a restart.' -Sets 'Max' -Caution -Apply {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control' 'SvcHostSplitThresholdInKB' -1
} -Undo {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control' 'SvcHostSplitThresholdInKB' 3670016
}

Add-Tweak -Id 'rmapps' -Group 'Advanced' -Name 'Remove background apps' -Desc 'Removes Widgets, Teams, Phone Link, Copilot, Cortana and similar apps. They can be reinstalled from the Microsoft Store.' -Sets 'Max' -Caution -Apply {
    Remove-AppPatterns @('*WebExperience*', '*MSTeams*', '*MicrosoftTeams*', '*YourPhone*', '*Copilot*', '*549981C3F5F10*', '*BingSearch*', '*OutlookForWindows*', '*QuickAssist*', '*DevHome*', '*MixedReality*', '*PowerAutomate*', '*Clipchamp*')
}

Add-Tweak -Id 'bloat' -Group 'Advanced' -Name 'Remove preinstalled apps' -Desc 'Removes News, Weather, Get Help, Tips, Feedback Hub, Office hub, People, Maps, Groove, Movies, Skype, Solitaire and Mail.' -Sets 'Max' -Caution -Apply {
    Remove-AppPatterns @('*BingNews*', '*BingWeather*', '*GetHelp*', '*Getstarted*', '*FeedbackHub*', '*OfficeHub*', '*Microsoft.People*', '*WindowsMaps*', '*ZuneMusic*', '*ZuneVideo*', '*SkypeApp*', '*3DBuilder*', '*Print3D*', '*MicrosoftSolitaireCollection*', '*WindowsCommunicationsApps*')
}

Add-Tweak -Id 'bgapps' -Group 'Advanced' -Name 'Disable background apps' -Desc 'Apps from the Microsoft Store can no longer run in the background.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground' 2
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 1
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' 'LetAppsRunInBackground'
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications' 'GlobalUserDisabled' 0
}

Add-Tweak -Id 'copilot' -Group 'Advanced' -Name 'Disable Copilot and Recall' -Desc 'Turns off Windows Copilot and the Recall data analysis through policy.' -Sets 'Standard', 'Max' -Apply {
    Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot' 1
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis' 1
} -Undo {
    Remove-Reg 'HKCU:\Software\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsCopilot' 'TurnOffWindowsCopilot'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsAI' 'DisableAIDataAnalysis'
}

Add-Tweak -Id 'widgets' -Group 'Advanced' -Name 'Disable Widgets and News' -Desc 'Removes the Widgets board and the news feed, and the web processes behind them.' -Sets 'Standard', 'Max' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests' 0
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarDa' 0
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh' 'AllowNewsAndInterests'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Feeds' 'EnableFeeds'
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'TaskbarDa' 1
}

Add-Tweak -Id 'edge' -Group 'Advanced' -Name 'Quiet Edge' -Desc 'Edge no longer starts early or runs in the background, and the shopping and sidebar extras are off.' -Sets 'Max' -Apply {
    $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    Set-Reg $k 'StartupBoostEnabled' 0
    Set-Reg $k 'BackgroundModeEnabled' 0
    Set-Reg $k 'HubsSidebarEnabled' 0
    Set-Reg $k 'EdgeShoppingAssistantEnabled' 0
    Set-Reg $k 'ShowRecommendationsEnabled' 0
} -Undo {
    $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Edge'
    foreach ($n in @('StartupBoostEnabled', 'BackgroundModeEnabled', 'HubsSidebarEnabled', 'EdgeShoppingAssistantEnabled', 'ShowRecommendationsEnabled')) { Remove-Reg $k $n }
}

Add-Tweak -Id 'browserprocs' -Group 'Advanced' -Name 'Fewer browser processes (Chrome, Edge)' -Desc 'Chrome: no background mode, no startup boost and no separate process for every site. Edge: no separate process per site. Close the browser completely afterwards. Site isolation is a security feature, so this trades a little protection for fewer processes.' -Sets 'Max' -Caution -Apply {
    $chrome = 'HKLM:\SOFTWARE\Policies\Google\Chrome'
    Set-Reg $chrome 'BackgroundModeEnabled' 0
    Set-Reg $chrome 'StartupBoostEnabled' 0
    Set-Reg $chrome 'SitePerProcess' 0
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'SitePerProcess' 0
    Write-Log '   close Chrome and Edge completely (also in the tray) so the change takes effect'
} -Undo {
    $chrome = 'HKLM:\SOFTWARE\Policies\Google\Chrome'
    Remove-Reg $chrome 'BackgroundModeEnabled'
    Remove-Reg $chrome 'StartupBoostEnabled'
    Remove-Reg $chrome 'SitePerProcess'
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' 'SitePerProcess'
}

Add-Tweak -Id 'onedrive' -Group 'Advanced' -Name 'Disable OneDrive sync' -Desc 'Stops OneDrive from syncing and from starting with Windows. Your files stay where they are.' -Sets 'Max' -Caution -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC' 1
    Remove-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' 'OneDrive'
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\OneDrive' 'DisableFileSyncNGSC'
}

Add-Tweak -Id 'hibernate' -Group 'Advanced' -Name 'Disable hibernation (PC only)' -Desc 'Frees several GB of disk space. A laptop keeps hibernation, so this does nothing there.' -Sets 'Max' -Apply {
    if ($script:IsLaptop) { Write-Log '   laptop: hibernation stays on' }
    else { & powercfg.exe /hibernate off 2>$null | Out-Null }
} -Undo {
    & powercfg.exe /hibernate on 2>$null | Out-Null
}

Add-Tweak -Id 'toasts' -Group 'Advanced' -Name 'Turn off all notifications' -Desc 'No more pop-ups from Windows or apps while you play.' -Sets 'Max' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications' 'ToastEnabled' 0
} -Undo {
    Remove-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PushNotifications' 'ToastEnabled'
}

Add-Tweak -Id 'visualfx' -Group 'Advanced' -Name 'Visual effects for performance' -Desc 'Turns off animations, shadows and transparency. Text stays smooth. Takes effect after you sign in again.' -Sets 'Gaming', 'Max' -Apply {
    Set-Reg 'HKCU:\Control Panel\Desktop' 'UserPreferencesMask' ([byte[]](0x90, 0x12, 0x03, 0x80, 0x10, 0x00, 0x00, 0x00)) 'Binary'
    Set-Reg 'HKCU:\Control Panel\Desktop' 'FontSmoothing' '2' 'String'
    Set-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '0' 'String'
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 3
    $adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    Set-Reg $adv 'TaskbarAnimations' 0
    Set-Reg $adv 'ListviewAlphaSelect' 0
    Set-Reg $adv 'ListviewShadow' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\DWM' 'EnableAeroPeek' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\DWM' 'AlwaysHibernateThumbnails' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 0
} -Undo {
    Set-Reg 'HKCU:\Control Panel\Desktop' 'UserPreferencesMask' ([byte[]](0x9E, 0x1E, 0x07, 0x80, 0x12, 0x00, 0x00, 0x00)) 'Binary'
    Set-Reg 'HKCU:\Control Panel\Desktop\WindowMetrics' 'MinAnimate' '1' 'String'
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\VisualEffects' 'VisualFXSetting' 0
    $adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
    Set-Reg $adv 'TaskbarAnimations' 1
    Set-Reg $adv 'ListviewAlphaSelect' 1
    Set-Reg $adv 'ListviewShadow' 1
    Set-Reg 'HKCU:\Software\Microsoft\Windows\DWM' 'EnableAeroPeek' 1
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize' 'EnableTransparency' 1
}

Add-Tweak -Id 'memint' -Group 'Advanced' -Name 'Memory Integrity off' -Desc 'A few percent more FPS, but less protection against kernel malware. Not part of any preset - turn it on only if you want it.' -Caution -Apply {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled' 0
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard' 'EnableVirtualizationBasedSecurity' 0
} -Undo {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled' 1
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard' 'EnableVirtualizationBasedSecurity' 1
}

# ===========================================================================
#  Overclock and boost (experimental, never part of a preset)
# ===========================================================================
Add-Tweak -Id 'gpupl' -Group 'Overclock and boost' -Name 'NVIDIA: raise the power limit to the maximum' -Desc 'Sets the power limit of the graphics card to the highest value the card allows (nvidia-smi), which gives the boost clock more room. Not a real overclock, it stays inside the limits of the card. Resets at restart. Desktop PC with an NVIDIA card only. More steps (90 percent, default) are in Config > Graphics card.' -Caution -Apply {
    Set-GpuPowerLimit 'max'
} -Undo {
    Set-GpuPowerLimit 'default'
}

Add-Tweak -Id 'gpulock' -Group 'Overclock and boost' -Name 'NVIDIA: keep a high minimum GPU clock' -Desc 'Locks the GPU clock range to 75-100% of its maximum, so the clock does not dip between scenes. Costs more idle power and heat. Needs a GeForce RTX or newer. Resets at restart. Desktop PC only.' -Caution -Apply {
    Set-GpuClockLock $true
} -Undo {
    Set-GpuClockLock $false
}

Add-Tweak -Id 'pwrthrottle' -Group 'Overclock and boost' -Name 'Windows power throttling off (PC)' -Desc 'Windows can slow down threads of background apps to save power. Off means every thread keeps its full speed. Desktop PC only.' -Apply {
    if ($script:IsLaptop) { Write-Log '   laptop: skipped, it would cost battery life'; return }
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff' 1
} -Undo {
    Remove-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff'
}

# ===========================================================================
#  Preferences
# ===========================================================================
Add-Tweak -Id 'dark' -Group 'Preferences' -Name 'Dark theme' -Desc 'Dark mode for Windows and apps.' -Apply {
    $k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    Set-Reg $k 'AppsUseLightTheme' 0
    Set-Reg $k 'SystemUsesLightTheme' 0
} -Undo {
    $k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
    Set-Reg $k 'AppsUseLightTheme' 1
    Set-Reg $k 'SystemUsesLightTheme' 1
}

Add-Tweak -Id 'fileext' -Group 'Preferences' -Name 'Show file extensions' -Desc 'Shows .exe, .txt and so on in Explorer.' -Sets 'Standard' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt' 0
} -Undo {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'HideFileExt' 1
}

Add-Tweak -Id 'hidden' -Group 'Preferences' -Name 'Show hidden files' -Desc 'Shows hidden files and folders in Explorer.' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Hidden' 1
} -Undo {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'Hidden' 2
}

Add-Tweak -Id 'numlock' -Group 'Preferences' -Name 'Num Lock on at startup' -Desc 'Turns Num Lock on when Windows starts.' -Sets 'Standard' -Apply {
    Set-Reg 'HKCU:\Control Panel\Keyboard' 'InitialKeyboardIndicators' '2' 'String'
    Set-Reg 'Registry::HKEY_USERS\.DEFAULT\Control Panel\Keyboard' 'InitialKeyboardIndicators' '2' 'String'
} -Undo {
    Set-Reg 'HKCU:\Control Panel\Keyboard' 'InitialKeyboardIndicators' '0' 'String'
    Set-Reg 'Registry::HKEY_USERS\.DEFAULT\Control Panel\Keyboard' 'InitialKeyboardIndicators' '0' 'String'
}

Add-Tweak -Id 'taskview' -Group 'Preferences' -Name 'Hide Task View button' -Desc 'Removes the Task View button from the taskbar.' -Sets 'Max' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowTaskViewButton' 0
} -Undo {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced' 'ShowTaskViewButton' 1
}

Add-Tweak -Id 'searchbox' -Group 'Preferences' -Name 'Hide taskbar search box' -Desc 'Removes the search box from the taskbar.' -Sets 'Max' -Apply {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'SearchboxTaskbarMode' 0
} -Undo {
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'SearchboxTaskbarMode' 1
}

Add-Tweak -Id 'classicmenu' -Group 'Preferences' -Name 'Classic right click menu' -Desc 'Shows the full right click menu in Windows 11 without Show more options. Restarts Explorer.' -Apply {
    $k = 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'
    if (-not (Test-Path -LiteralPath $k)) { New-Item -Path $k -Force | Out-Null }
    Set-ItemProperty -LiteralPath $k -Name '(default)' -Value '' -ErrorAction SilentlyContinue
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
} -Undo {
    Remove-RegKey 'HKCU:\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}'
    Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
}

Add-Tweak -Id 'bsod' -Group 'Preferences' -Name 'Detailed blue screen' -Desc 'Shows the technical details on a blue screen.' -Apply {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' 'DisplayParameters' 1
} -Undo {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\CrashControl' 'DisplayParameters' 0
}

# ---------------------------------------------------------------------------
#  Window (XAML)
# ---------------------------------------------------------------------------
# ---------------------------------------------------------------------------
#  More startup clean-up (updaters and launchers that nobody needs at logon)
# ---------------------------------------------------------------------------
$script:StartupJunk = @(
    'OneDrive*', 'Teams*', 'com.squirrel.*', 'Spotify*', 'Skype*', 'iTunesHelper*', 'AdobeAAMUpdater*', 'Adobe*Updater*', 'AcroTray*',
    'Adobe Acrobat*', 'SunJavaUpdateSched', 'JavaUpdate*', 'CCleaner*', 'GoogleChromeAutoLaunch*', 'BraveSoftware*', 'OperaAutoLaunch*',
    'MicrosoftEdgeAutoLaunch*', 'Cortana*', 'YourPhone*', 'Phone Link*'
)
$script:RunKeysAll = @(
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run',
    'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run',
    'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'
)

function Backup-RunKeys {
    foreach ($pair in @(
        @('HKCU\Software\Microsoft\Windows\CurrentVersion\Run', 'run_hkcu.reg'),
        @('HKLM\Software\Microsoft\Windows\CurrentVersion\Run', 'run_hklm.reg'),
        @('HKLM\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Run', 'run_wow.reg'))) {
        $regKey = [string]$pair[0]
        $file = ($script:BakDir + '\' + [string]$pair[1])
        if (-not (Test-Path -LiteralPath $file)) { & reg.exe export $regKey $file /y 2>$null | Out-Null }
    }
}

function Clear-StartupMore {
    Backup-RunKeys
    $n = 0
    foreach ($key in $script:RunKeysAll) {
        try {
            $item = Get-Item -LiteralPath $key -ErrorAction Stop
            foreach ($v in @($item.Property)) {
                foreach ($p in $script:StartupJunk) {
                    if ($v -like $p) {
                        Remove-ItemProperty -LiteralPath $key -Name $v -ErrorAction SilentlyContinue
                        Write-Log ('   startup entry removed: ' + $v)
                        $n++
                        break
                    }
                }
            }
        } catch { }
    }
    $bk = ($script:BakDir + '\startup_folder')
    foreach ($fo in @(@('user', [Environment]::GetFolderPath('Startup')), @('common', [Environment]::GetFolderPath('CommonStartup')))) {
        $dir = [string]$fo[1]
        if ((-not $dir) -or (-not (Test-Path -LiteralPath $dir))) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $dir -Filter '*.lnk' -ErrorAction SilentlyContinue)) {
            foreach ($p in $script:StartupJunk) {
                if ($f.BaseName -like $p) {
                    try {
                        if (-not (Test-Path -LiteralPath $bk)) { New-Item -ItemType Directory -Path $bk -Force | Out-Null }
                        Move-Item -LiteralPath $f.FullName -Destination ($bk + '\' + [string]$fo[0] + '_' + $f.Name) -Force -ErrorAction Stop
                        Write-Log ('   startup shortcut moved to the backup: ' + $f.Name)
                        $n++
                    } catch { }
                    break
                }
            }
        }
    }
    Write-Log ('   {0} more startup entries removed' -f $n)
}

$script:SvcVendor = @(
    'edgeupdate', 'edgeupdatem', 'MicrosoftEdgeElevationService', 'gupdate', 'gupdatem', 'GoogleChromeElevationService',
    'AdobeARMservice', 'AdobeUpdateService', 'AGSService', 'AGMService',
    'AarSvc', 'cbdhsvc', 'webthreatdefsvc', 'SharedAccess', 'wmiApSrv', 'ssh-agent', 'sshd'
)

Add-Tweak -Id 'svcvendor' -Group 'Advanced' -Name 'Services - updaters and rarely used helpers' -Desc 'Update services of Edge, Chrome and Adobe, plus voice assistant, internet sharing, WMI adapter and SSH. Clipboard history (Win+V) stops working. Originals are saved.' -Sets 'Max' -Caution -Apply {
    Disable-Svc $script:SvcVendor
} -Undo {
    Restore-Svc $script:SvcVendor
}

Add-Tweak -Id 'searchlean' -Group 'Advanced' -Name 'Quiet Windows Search' -Desc 'No web results, no Cortana, no cloud search and no search highlights. The search box stays, it just does less in the background.' -Sets 'Max' -Apply {
    $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'
    Set-Reg $k 'AllowCortana' 0
    Set-Reg $k 'DisableWebSearch' 1
    Set-Reg $k 'ConnectedSearchUseWeb' 0
    Set-Reg $k 'AllowCloudSearch' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsDynamicSearchBoxEnabled' 0
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 0
    Set-Reg 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions' 1
} -Undo {
    $k = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'
    foreach ($n in @('AllowCortana', 'DisableWebSearch', 'ConnectedSearchUseWeb', 'AllowCloudSearch')) { Remove-Reg $k $n }
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\SearchSettings' 'IsDynamicSearchBoxEnabled' 1
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'BingSearchEnabled' 1
    Remove-Reg 'HKCU:\Software\Policies\Microsoft\Windows\Explorer' 'DisableSearchBoxSuggestions'
}

# ---------------------------------------------------------------------------
#  Game folders (Steam, Epic, FiveM, Roblox) - used by the Defender exclusion tweak
# ---------------------------------------------------------------------------
function Get-GameFolders {
    $dirs = New-Object System.Collections.ArrayList
    try {
        $steam = [string](Get-RegValue 'HKCU:\Software\Valve\Steam' 'SteamPath')
        if ($steam) {
            $steam = $steam.Replace('/', '\')
            $libs = New-Object System.Collections.ArrayList
            [void]$libs.Add($steam)
            $vdf = Join-Path $steam 'steamapps\libraryfolders.vdf'
            if (Test-Path -LiteralPath $vdf) {
                foreach ($m in [regex]::Matches((Get-Content -Raw -LiteralPath $vdf), '"path"\s+"([^"]+)"')) { [void]$libs.Add($m.Groups[1].Value.Replace('\\', '\')) }
            }
            foreach ($l in @($libs | Select-Object -Unique)) {
                $c = Join-Path $l 'steamapps\common'
                if (Test-Path -LiteralPath $c) { [void]$dirs.Add($c) }
            }
        }
    } catch { }
    try {
        $f = Join-Path $env:ProgramData 'Epic\UnrealEngineLauncher\LauncherInstalled.dat'
        if (Test-Path -LiteralPath $f) {
            $json = Get-Content -Raw -LiteralPath $f | ConvertFrom-Json
            foreach ($e in @($json.InstallationList)) {
                if ($e.InstallLocation -and (Test-Path -LiteralPath $e.InstallLocation)) { [void]$dirs.Add([string]$e.InstallLocation) }
            }
        }
    } catch { }
    foreach ($p in @((Join-Path $env:LOCALAPPDATA 'FiveM'), (Join-Path $env:LOCALAPPDATA 'Roblox'))) {
        if (Test-Path -LiteralPath $p) { [void]$dirs.Add($p) }
    }
    return @($dirs | Select-Object -Unique)
}

Add-Tweak -Id 'vrr' -Group 'Graphics card' -Name 'Variable refresh rate in windowed games' -Desc 'G-Sync and FreeSync also work in windowed and borderless games (Settings > Graphics > Variable refresh rate). Only does something with a variable refresh rate monitor.' -Sets 'Gaming', 'Max' -Apply {
    Set-DxGlobalSetting 'VRROptimizeEnable' '1'
} -Undo {
    Set-DxGlobalSetting 'VRROptimizeEnable' ''
}

Add-Tweak -Id 'defcpu' -Group 'Advanced' -Name 'Defender: gentle scans (low CPU)' -Desc 'Windows Security keeps protecting you. Its scans just run at low priority, use at most 10% CPU on average and wait until the PC is idle. Fewer stutters caused by a scan that starts in the middle of a game.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    $bak = ($script:BakDir + '\defender_scan.txt')
    try {
        $p = Get-MpPreference -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $bak)) {
            Set-Content -LiteralPath $bak -Value ('{0}|{1}|{2}' -f [int]$p.ScanAvgCPULoadFactor, [bool]$p.EnableLowCpuPriority, [bool]$p.ScanOnlyIfIdleEnabled)
        }
        Set-MpPreference -ScanAvgCPULoadFactor 10 -EnableLowCpuPriority $true -ScanOnlyIfIdleEnabled $true -ErrorAction Stop
        Write-Log '[OK] Defender scans now run gently (low priority, 10% CPU, only when idle)'
    } catch { Write-Log '   Windows Security is not available (another virus scanner?) - nothing changed' }
} -Undo {
    $bak = ($script:BakDir + '\defender_scan.txt')
    $cpu = 50; $low = $false; $idle = $true
    if (Test-Path -LiteralPath $bak) {
        try {
            $v = ([string](Get-Content -LiteralPath $bak -Raw)).Trim() -split '\|'
            $cpu = [int]$v[0]; $low = [System.Convert]::ToBoolean($v[1]); $idle = [System.Convert]::ToBoolean($v[2])
        } catch { }
        Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
    }
    try { Set-MpPreference -ScanAvgCPULoadFactor $cpu -EnableLowCpuPriority $low -ScanOnlyIfIdleEnabled $idle -ErrorAction Stop } catch { }
}

Add-Tweak -Id 'dodl' -Group 'Advanced' -Name 'Windows Update: no upload to other PCs' -Desc 'Delivery Optimization stops sharing downloaded updates with other PCs over your internet connection. Less background traffic and fewer ping spikes. Updates still install normally.' -Sets 'Standard', 'Gaming', 'Max' -Apply {
    Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode' 0
} -Undo {
    Remove-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\DeliveryOptimization' 'DODownloadMode'
}

Add-Tweak -Id 'pagingexec' -Group 'Advanced' -Name 'Keep the Windows kernel in RAM (16 GB or more)' -Desc 'Windows stops moving kernel and driver code to the page file. Slightly steadier frame times when you have plenty of RAM. Only applied with 16 GB or more, otherwise it does nothing.' -Sets 'Max' -Caution -Apply {
    $gb = 0.0
    try { $gb = [double][ShoyPerf]::Mem()[0] } catch { }
    if ($gb -lt 15.5) { Write-Log ('   only {0:N0} GB of RAM - left as it is' -f $gb); return }
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'DisablePagingExecutive' 1
} -Undo {
    Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management' 'DisablePagingExecutive' 0
}

Add-Tweak -Id 'defexcl' -Group 'Graphics card' -Name 'Defender: skip scanning game folders' -Desc 'Windows Security stops scanning your Steam, Epic, FiveM and Roblox folders in real time. Games load faster and stutter less. A virus hidden inside a game folder would not be found, so use it only with games from trusted stores. Not part of any preset.' -Caution -Apply {
    $list = @(Get-GameFolders)
    if ($list.Count -eq 0) { Write-Log '   no game folders found'; return }
    $bak = ($script:BakDir + '\defender_exclusions.txt')
    foreach ($d in $list) {
        try {
            $already = @((Get-MpPreference -ErrorAction Stop).ExclusionPath) -contains $d
            if (-not $already) {
                Add-MpPreference -ExclusionPath $d -ErrorAction Stop
                Add-Content -LiteralPath $bak -Value $d
                Write-Log ('   excluded: ' + $d)
            }
        } catch { Write-Log '   Windows Security is not available (another virus scanner?) - nothing changed'; break }
    }
} -Undo {
    $bak = ($script:BakDir + '\defender_exclusions.txt')
    if (Test-Path -LiteralPath $bak) {
        foreach ($d in @(Get-Content -LiteralPath $bak)) {
            if ($d) { try { Remove-MpPreference -ExclusionPath $d -ErrorAction Stop } catch { } }
        }
        Remove-Item -LiteralPath $bak -Force -ErrorAction SilentlyContinue
    }
}

# ---------------------------------------------------------------------------
#  Lean preset (process diet): everything that lowers the process count
# ---------------------------------------------------------------------------
$script:LeanIds = @(
    'restore', 'telemetry', 'activity', 'gamedvr', 'consumer', 'wer', 'nvtelemetry',
    'svcsafe', 'svcextra', 'svcultra', 'ndu', 'tasks', 'taskswild', 'startup', 'svchost',
    'rmapps', 'bgapps', 'copilot', 'widgets', 'edge', 'browserprocs', 'onedrive', 'toasts', 'svcvendor', 'searchlean'
)
foreach ($twLean in $script:Tweaks) {
    if ($script:LeanIds -contains $twLean.Id) { $twLean.Sets = @($twLean.Sets) + 'Lean' }
}

# Helper programs that are safe to end while Windows runs. They start again only if you start them.
$script:BloatProcs = @(
    'OneDrive', 'OneDriveStandaloneUpdater', 'Teams', 'ms-teams', 'msteams', 'Widgets', 'WidgetService',
    'PhoneExperienceHost', 'YourPhone', 'GameBar', 'GameBarFTServer', 'GameBarPresenceWriter', 'XboxPcApp', 'XboxPcAppFT',
    'Cortana', 'MicrosoftEdgeUpdate', 'GoogleUpdate', 'GoogleCrashHandler', 'GoogleCrashHandler64',
    'AdobeARM', 'AdobeIPCBroker', 'AdobeNotificationClient', 'jusched', 'HPSupportAssistant', 'SupportAssistAgent', 'DellUpdate',
    'AdobeCollabSync', 'CCXProcess', 'CoreSync', 'Creative Cloud Helper', 'jucheck', 'Skype', 'SkypeApp', 'SkypeBackgroundHost', 'iTunesHelper',
    'CompatTelRunner', 'DeviceCensus', 'WerFault', 'SearchProtocolHost', 'SearchFilterHost', 'PresentationFontCache',
    'OfficeBackgroundTaskHandler', 'HxOutlook', 'HxTsr', 'SpotifyWebHelper', 'SpotifyMigrator',
    'NVIDIA Share', 'NVIDIA Web Helper', 'nvsphelper64', 'NVIDIA Overlay', 'RAVBg64', 'RAVCpl64', 'RtkAudUService64', 'SecurityHealthSystray'
)

$xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        xmlns:shell="clr-namespace:System.Windows.Shell;assembly=PresentationFramework"
        Title="shoy" Width="1120" Height="720" MinWidth="980" MinHeight="600"
        WindowStartupLocation="CenterScreen" WindowStyle="None" AllowsTransparency="__TRANSP__" Background="__WINBG__"
        ResizeMode="__RESIZE__" FontFamily="Segoe UI Variable Text, Segoe UI" FontSize="13"
        UseLayoutRounding="True" SnapsToDevicePixels="True" TextOptions.TextFormattingMode="Display" TextOptions.TextRenderingMode="ClearType">
  __CHROME__
  <Window.Resources>
    <SolidColorBrush x:Key="Bg" Color="#0A0714"/>
    <SolidColorBrush x:Key="Panel" Color="#D9130E22"/>
    <SolidColorBrush x:Key="Panel2" Color="#D90E0A1A"/>
    <SolidColorBrush x:Key="PanelHi" Color="#1C1433"/>
    <SolidColorBrush x:Key="Line" Color="#1AFFFFFF"/>
    <SolidColorBrush x:Key="Line2" Color="#42A66BFF"/>
    <SolidColorBrush x:Key="Acc" Color="#6E00FF"/>
    <SolidColorBrush x:Key="Acc2" Color="#A855FF"/>
    <SolidColorBrush x:Key="Acc3" Color="#C9A3F5"/>
    <SolidColorBrush x:Key="NavActive" Color="#336E00FF"/>
    <SolidColorBrush x:Key="Veil" Color="#85060913"/>
    <SolidColorBrush x:Key="AccText" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="Txt" Color="#FFFFFF"/>
    <SolidColorBrush x:Key="Txt2" Color="#ADE9E5F7"/>
    <SolidColorBrush x:Key="Txt3" Color="#75D8D2EE"/>

    <CubicEase x:Key="EaseOut" EasingMode="EaseOut"/>
    <CubicEase x:Key="EaseInOut" EasingMode="EaseInOut"/>
    <BackEase x:Key="EaseBack" EasingMode="EaseOut" Amplitude="0.45"/>

    <!-- ===== Window buttons ===== -->
    <Style x:Key="WinBtn" TargetType="Button">
      <Setter Property="Width" Value="40"/>
      <Setter Property="Height" Value="30"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="{DynamicResource Txt2}"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Border x:Name="Hv" Background="{DynamicResource PanelHi}" CornerRadius="8" Opacity="0"/>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Foreground" Value="{DynamicResource Txt}"/>
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Hv" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.14"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Hv" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <Style x:Key="WinClose" TargetType="Button">
      <Setter Property="Width" Value="40"/>
      <Setter Property="Height" Value="30"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Foreground" Value="{DynamicResource Txt2}"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid>
              <Border x:Name="Hv" Background="#E5C42B1C" CornerRadius="8" Opacity="0"/>
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Foreground" Value="#FFFFFF"/>
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Hv" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.14"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Hv" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Primary button: sheen, glow on hover, press squeeze ===== -->
    <Style x:Key="Primary" TargetType="Button">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Padding" Value="16,8"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Background" Value="{DynamicResource Acc}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Acc2}"/>
      <Setter Property="Foreground" Value="{DynamicResource AccText}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid x:Name="Root" RenderTransformOrigin="0.5,0.5">
              <Grid.RenderTransform>
                <ScaleTransform x:Name="Sc" ScaleX="1" ScaleY="1"/>
              </Grid.RenderTransform>
              <Border x:Name="Glow" Background="{DynamicResource Acc2}" CornerRadius="10" Opacity="0" Margin="3,7,3,-3" IsHitTestVisible="False">
                <Border.Effect>
                  <BlurEffect Radius="16"/>
                </Border.Effect>
              </Border>
              <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="10" Padding="{TemplateBinding Padding}">
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <Border x:Name="Sheen" CornerRadius="10" IsHitTestVisible="False">
                <Border.Background>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                    <GradientStop Color="#2EFFFFFF" Offset="0"/>
                    <GradientStop Color="#00FFFFFF" Offset="0.6"/>
                  </LinearGradientBrush>
                </Border.Background>
              </Border>
              <Border x:Name="Hv" Background="#FFFFFF" CornerRadius="10" Opacity="0" IsHitTestVisible="False"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Hv" Storyboard.TargetProperty="Opacity" To="0.12" Duration="0:0:0.14"/>
                      <DoubleAnimation Storyboard.TargetName="Glow" Storyboard.TargetProperty="Opacity" To="0.6" Duration="0:0:0.22"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Hv" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.22"/>
                      <DoubleAnimation Storyboard.TargetName="Glow" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.28"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleX" To="0.96" Duration="0:0:0.07"/>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleY" To="0.94" Duration="0:0:0.07"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.28" EasingFunction="{StaticResource EaseBack}"/>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.28" EasingFunction="{StaticResource EaseBack}"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Root" Property="Opacity" Value="0.38"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Ghost button: accent outline fades in on hover ===== -->
    <Style x:Key="Ghost" TargetType="Button">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Padding" Value="16,8"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Background" Value="{DynamicResource Panel2}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Line2}"/>
      <Setter Property="Foreground" Value="{DynamicResource Txt}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid x:Name="Root" RenderTransformOrigin="0.5,0.5">
              <Grid.RenderTransform>
                <ScaleTransform x:Name="Sc" ScaleX="1" ScaleY="1"/>
              </Grid.RenderTransform>
              <Border x:Name="Glow" Background="{DynamicResource Acc2}" CornerRadius="10" Opacity="0" Margin="3,7,3,-3" IsHitTestVisible="False">
                <Border.Effect>
                  <BlurEffect Radius="14"/>
                </Border.Effect>
              </Border>
              <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="10" Padding="{TemplateBinding Padding}">
                <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
              </Border>
              <Border x:Name="Sheen" CornerRadius="10" IsHitTestVisible="False">
                <Border.Background>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                    <GradientStop Color="#1CFFFFFF" Offset="0"/>
                    <GradientStop Color="#00FFFFFF" Offset="0.6"/>
                  </LinearGradientBrush>
                </Border.Background>
              </Border>
              <Border x:Name="Ring" BorderBrush="{DynamicResource Acc2}" BorderThickness="1" CornerRadius="10" Opacity="0" IsHitTestVisible="False"/>
              <Border x:Name="Hv" Background="{DynamicResource Acc2}" CornerRadius="10" Opacity="0" IsHitTestVisible="False"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Ring" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.16"/>
                      <DoubleAnimation Storyboard.TargetName="Hv" Storyboard.TargetProperty="Opacity" To="0.14" Duration="0:0:0.16"/>
                      <DoubleAnimation Storyboard.TargetName="Glow" Storyboard.TargetProperty="Opacity" To="0.34" Duration="0:0:0.22"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Ring" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.24"/>
                      <DoubleAnimation Storyboard.TargetName="Hv" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.24"/>
                      <DoubleAnimation Storyboard.TargetName="Glow" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.28"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleX" To="0.96" Duration="0:0:0.07"/>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleY" To="0.94" Duration="0:0:0.07"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.28" EasingFunction="{StaticResource EaseBack}"/>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.28" EasingFunction="{StaticResource EaseBack}"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Root" Property="Opacity" Value="0.38"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Colour swatch ===== -->
    <Style x:Key="Swatch" TargetType="Button">
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="BorderThickness" Value="2"/>
      <Setter Property="BorderBrush" Value="Transparent"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Grid x:Name="Root" RenderTransformOrigin="0.5,0.5">
              <Grid.RenderTransform>
                <ScaleTransform x:Name="Sc" ScaleX="1" ScaleY="1"/>
              </Grid.RenderTransform>
              <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="{TemplateBinding BorderThickness}" CornerRadius="22"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleX" To="1.12" Duration="0:0:0.2" EasingFunction="{StaticResource EaseBack}"/>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleY" To="1.12" Duration="0:0:0.2" EasingFunction="{StaticResource EaseBack}"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.2" EasingFunction="{StaticResource EaseOut}"/>
                      <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.2" EasingFunction="{StaticResource EaseOut}"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Root" Property="Opacity" Value="0.8"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Sidebar navigation ===== -->
    <Style x:Key="Nav" TargetType="RadioButton">
      <Setter Property="Foreground" Value="{DynamicResource Txt2}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FontSize" Value="14"/>
      <Setter Property="FontWeight" Value="SemiBold"/>
      <Setter Property="Margin" Value="0,0,0,4"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="RadioButton">
            <Grid>
              <Border x:Name="HoverBg" Background="{DynamicResource PanelHi}" CornerRadius="10" Opacity="0"/>
              <Border x:Name="ActiveBg" Background="{DynamicResource NavActive}" CornerRadius="10" Opacity="0"/>
              <Border x:Name="ActiveRing" BorderBrush="{DynamicResource Line2}" BorderThickness="1" CornerRadius="10" Opacity="0"/>
              <Border x:Name="Bar" Width="3" Height="18" CornerRadius="2" HorizontalAlignment="Left" VerticalAlignment="Center" Margin="2,0,0,0" Background="{DynamicResource Acc2}" RenderTransformOrigin="0.5,0.5">
                <Border.RenderTransform>
                  <ScaleTransform x:Name="BarS" ScaleX="1" ScaleY="0"/>
                </Border.RenderTransform>
              </Border>
              <ContentPresenter VerticalAlignment="Center" Margin="16,10,14,10">
                <ContentPresenter.RenderTransform>
                  <TranslateTransform x:Name="ContentT" X="0"/>
                </ContentPresenter.RenderTransform>
              </ContentPresenter>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter Property="Foreground" Value="{DynamicResource Txt}"/>
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="HoverBg" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.14"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="HoverBg" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.22"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Setter Property="Foreground" Value="{DynamicResource Txt}"/>
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="BarS" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.34" EasingFunction="{StaticResource EaseBack}"/>
                      <DoubleAnimation Storyboard.TargetName="ContentT" Storyboard.TargetProperty="X" To="5" Duration="0:0:0.24" EasingFunction="{StaticResource EaseOut}"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="BarS" Storyboard.TargetProperty="ScaleY" To="0" Duration="0:0:0.16"/>
                      <DoubleAnimation Storyboard.TargetName="ContentT" Storyboard.TargetProperty="X" To="0" Duration="0:0:0.2" EasingFunction="{StaticResource EaseOut}"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Switch card (CheckBox): lean template, 6 elements ===== -->
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{DynamicResource Txt}"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Margin" Value="0,0,0,8"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="CheckBox">
            <Grid>
              <Border x:Name="Card" Background="{DynamicResource Panel}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="14"/>
              <Border CornerRadius="14" IsHitTestVisible="False">
                <Border.Background>
                  <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                    <GradientStop Color="#12FFFFFF" Offset="0"/>
                    <GradientStop Color="#00FFFFFF" Offset="0.55"/>
                  </LinearGradientBrush>
                </Border.Background>
              </Border>
              <Border x:Name="Hover" BorderBrush="{DynamicResource Line2}" BorderThickness="1" CornerRadius="14" Opacity="0" IsHitTestVisible="False"/>
              <Border x:Name="On" Background="{DynamicResource NavActive}" BorderBrush="{DynamicResource Acc}" BorderThickness="1" CornerRadius="14" Opacity="0" IsHitTestVisible="False"/>
              <Border x:Name="OnBar" Width="3" CornerRadius="2" HorizontalAlignment="Left" Margin="1,12,0,12" Background="{DynamicResource Acc2}" Opacity="0" IsHitTestVisible="False"/>
              <Grid Margin="16,12">
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <ContentPresenter VerticalAlignment="Center"/>
                <Grid Grid.Column="1" Width="44" Height="24" Margin="16,0,0,0" VerticalAlignment="Center">
                  <Border x:Name="Track" Background="{DynamicResource PanelHi}" BorderBrush="{DynamicResource Line2}" BorderThickness="1" CornerRadius="12"/>
                  <Border x:Name="TrackOn" Background="{DynamicResource Acc}" BorderBrush="{DynamicResource Acc2}" BorderThickness="1" CornerRadius="12" Opacity="0"/>
                  <Border x:Name="Thumb" Width="16" Height="16" CornerRadius="8" Background="#FFFFFF" Opacity="0.62" HorizontalAlignment="Left" Margin="4,0,0,0">
                    <Border.RenderTransform>
                      <TranslateTransform x:Name="ThumbT" X="0"/>
                    </Border.RenderTransform>
                  </Border>
                </Grid>
              </Grid>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Hover" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.14"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Hover" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsChecked" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="ThumbT" Storyboard.TargetProperty="X" To="20" Duration="0:0:0.28" EasingFunction="{StaticResource EaseBack}"/>
                      <DoubleAnimation Storyboard.TargetName="Thumb" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.18"/>
                      <DoubleAnimation Storyboard.TargetName="TrackOn" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.2"/>
                      <DoubleAnimation Storyboard.TargetName="On" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.22"/>
                      <DoubleAnimation Storyboard.TargetName="OnBar" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.22"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="ThumbT" Storyboard.TargetProperty="X" To="0" Duration="0:0:0.2" EasingFunction="{StaticResource EaseOut}"/>
                      <DoubleAnimation Storyboard.TargetName="Thumb" Storyboard.TargetProperty="Opacity" To="0.62" Duration="0:0:0.18"/>
                      <DoubleAnimation Storyboard.TargetName="TrackOn" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.18"/>
                      <DoubleAnimation Storyboard.TargetName="On" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2"/>
                      <DoubleAnimation Storyboard.TargetName="OnBar" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.2"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter Property="Opacity" Value="0.5"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Text box with focus ring and hint text (Tag) ===== -->
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{DynamicResource Panel2}"/>
      <Setter Property="Foreground" Value="{DynamicResource Txt}"/>
      <Setter Property="CaretBrush" Value="{DynamicResource Acc2}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Line}"/>
      <Setter Property="SelectionBrush" Value="{DynamicResource Acc}"/>
      <Setter Property="Padding" Value="10,6"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="TextBox">
            <Grid>
              <Border x:Name="Bd" Background="{TemplateBinding Background}" BorderBrush="{TemplateBinding BorderBrush}" BorderThickness="1" CornerRadius="9"/>
              <Border x:Name="Focus" BorderBrush="{DynamicResource Acc2}" BorderThickness="1.5" CornerRadius="9" Opacity="0" IsHitTestVisible="False"/>
              <ScrollViewer x:Name="PART_ContentHost" Margin="{TemplateBinding Padding}"/>
              <TextBlock x:Name="Hint" Text="{TemplateBinding Tag}" Margin="{TemplateBinding Padding}" Padding="2,0,0,0" HorizontalAlignment="Left" VerticalAlignment="Top" Foreground="{DynamicResource Txt3}" IsHitTestVisible="False" Visibility="Collapsed"/>
            </Grid>
            <ControlTemplate.Triggers>
              <Trigger Property="Text" Value="">
                <Setter TargetName="Hint" Property="Visibility" Value="Visible"/>
              </Trigger>
              <Trigger Property="IsKeyboardFocused" Value="True">
                <Trigger.EnterActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Focus" Storyboard.TargetProperty="Opacity" To="1" Duration="0:0:0.16"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.EnterActions>
                <Trigger.ExitActions>
                  <BeginStoryboard>
                    <Storyboard>
                      <DoubleAnimation Storyboard.TargetName="Focus" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.24"/>
                    </Storyboard>
                  </BeginStoryboard>
                </Trigger.ExitActions>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Progress bar with sheen ===== -->
    <Style TargetType="ProgressBar">
      <Setter Property="Height" Value="8"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ProgressBar">
            <Grid>
              <Border Background="{DynamicResource PanelHi}" CornerRadius="4"/>
              <Border x:Name="PART_Track"/>
              <Border x:Name="PART_Indicator" HorizontalAlignment="Left" Background="{DynamicResource Acc}" CornerRadius="4">
                <Border CornerRadius="4">
                  <Border.Background>
                    <LinearGradientBrush StartPoint="0,0" EndPoint="0,1">
                      <GradientStop Color="#52FFFFFF" Offset="0"/>
                      <GradientStop Color="#00FFFFFF" Offset="1"/>
                    </LinearGradientBrush>
                  </Border.Background>
                </Border>
              </Border>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Slider ===== -->
    <Style TargetType="Slider">
      <Setter Property="Height" Value="24"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="FocusVisualStyle" Value="{x:Null}"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Slider">
            <Grid Background="Transparent" Height="24">
              <Border Height="4" CornerRadius="2" Background="{DynamicResource PanelHi}" VerticalAlignment="Center"/>
              <Track x:Name="PART_Track">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="Slider.DecreaseLarge" Focusable="False" IsTabStop="False">
                    <RepeatButton.Template>
                      <ControlTemplate TargetType="RepeatButton">
                        <Grid Background="Transparent" Height="24">
                          <Border Height="4" CornerRadius="2" Background="{DynamicResource Acc}" VerticalAlignment="Center"/>
                        </Grid>
                      </ControlTemplate>
                    </RepeatButton.Template>
                  </RepeatButton>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="Slider.IncreaseLarge" Focusable="False" IsTabStop="False">
                    <RepeatButton.Template>
                      <ControlTemplate TargetType="RepeatButton">
                        <Grid Background="Transparent" Height="24"/>
                      </ControlTemplate>
                    </RepeatButton.Template>
                  </RepeatButton>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb Width="18" Height="18" Focusable="False">
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Grid RenderTransformOrigin="0.5,0.5" Background="Transparent">
                          <Grid.RenderTransform>
                            <ScaleTransform x:Name="Sc" ScaleX="1" ScaleY="1"/>
                          </Grid.RenderTransform>
                          <Ellipse x:Name="Halo" Fill="{DynamicResource Acc2}" Opacity="0" Margin="-5"/>
                          <Ellipse Fill="#FFFFFF" Stroke="{DynamicResource Acc2}" StrokeThickness="2.5"/>
                        </Grid>
                        <ControlTemplate.Triggers>
                          <Trigger Property="IsMouseOver" Value="True">
                            <Trigger.EnterActions>
                              <BeginStoryboard>
                                <Storyboard>
                                  <DoubleAnimation Storyboard.TargetName="Halo" Storyboard.TargetProperty="Opacity" To="0.28" Duration="0:0:0.16"/>
                                  <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleX" To="1.12" Duration="0:0:0.18" EasingFunction="{StaticResource EaseBack}"/>
                                  <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleY" To="1.12" Duration="0:0:0.18" EasingFunction="{StaticResource EaseBack}"/>
                                </Storyboard>
                              </BeginStoryboard>
                            </Trigger.EnterActions>
                            <Trigger.ExitActions>
                              <BeginStoryboard>
                                <Storyboard>
                                  <DoubleAnimation Storyboard.TargetName="Halo" Storyboard.TargetProperty="Opacity" To="0" Duration="0:0:0.22"/>
                                  <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleX" To="1" Duration="0:0:0.2"/>
                                  <DoubleAnimation Storyboard.TargetName="Sc" Storyboard.TargetProperty="ScaleY" To="1" Duration="0:0:0.2"/>
                                </Storyboard>
                              </BeginStoryboard>
                            </Trigger.ExitActions>
                          </Trigger>
                          <Trigger Property="IsDragging" Value="True">
                            <Setter TargetName="Halo" Property="Opacity" Value="0.42"/>
                          </Trigger>
                        </ControlTemplate.Triggers>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Scroll bar ===== -->
    <Style TargetType="ScrollBar">
      <Setter Property="Width" Value="8"/>
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ScrollBar">
            <Grid Background="Transparent">
              <Track x:Name="PART_Track" IsDirectionReversed="True">
                <Track.DecreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageUpCommand" Opacity="0" Focusable="False" IsTabStop="False"/>
                </Track.DecreaseRepeatButton>
                <Track.IncreaseRepeatButton>
                  <RepeatButton Command="ScrollBar.PageDownCommand" Opacity="0" Focusable="False" IsTabStop="False"/>
                </Track.IncreaseRepeatButton>
                <Track.Thumb>
                  <Thumb>
                    <Thumb.Template>
                      <ControlTemplate TargetType="Thumb">
                        <Border x:Name="Tb" Background="{DynamicResource Line2}" CornerRadius="4" Margin="1,0,1,0"/>
                        <ControlTemplate.Triggers>
                          <Trigger Property="IsMouseOver" Value="True">
                            <Setter TargetName="Tb" Property="Background" Value="{DynamicResource Acc2}"/>
                          </Trigger>
                          <Trigger Property="IsDragging" Value="True">
                            <Setter TargetName="Tb" Property="Background" Value="{DynamicResource Acc}"/>
                          </Trigger>
                        </ControlTemplate.Triggers>
                      </ControlTemplate>
                    </Thumb.Template>
                  </Thumb>
                </Track.Thumb>
              </Track>
            </Grid>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Tooltip (fixed dark colours, popup does not always see window resources) ===== -->
    <Style TargetType="ToolTip">
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ToolTip">
            <Border Background="{DynamicResource Panel}" BorderBrush="{DynamicResource Line2}" BorderThickness="1" CornerRadius="8" Padding="10,6">
              <ContentPresenter TextElement.Foreground="#FFFFFFFF" TextElement.FontSize="12"/>
            </Border>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>

    <!-- ===== Card (hover highlights the border) ===== -->
    <Style x:Key="Card" TargetType="Border">
      <Setter Property="Background" Value="{DynamicResource Panel}"/>
      <Setter Property="BorderBrush" Value="{DynamicResource Line}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="CornerRadius" Value="16"/>
      <Style.Triggers>
        <Trigger Property="IsMouseOver" Value="True">
          <Setter Property="BorderBrush" Value="{DynamicResource Line2}"/>
        </Trigger>
      </Style.Triggers>
    </Style>
  </Window.Resources>

  <Border x:Name="RootBorder" Background="Transparent" BorderBrush="{DynamicResource Line2}" BorderThickness="1" CornerRadius="__RROOT__">
    <Grid>
      <Image x:Name="Wallpaper" Stretch="UniformToFill" Opacity="0.62" IsHitTestVisible="False"/>
      <Border Background="{DynamicResource Veil}" IsHitTestVisible="False"/>
      <Rectangle x:Name="GlowA" RadiusX="11" RadiusY="11" IsHitTestVisible="False"/>
      <Rectangle x:Name="GlowB" RadiusX="11" RadiusY="11" IsHitTestVisible="False"/>
      <Grid x:Name="MainGrid">
        <Grid.RowDefinitions>
          <RowDefinition Height="48"/>
          <RowDefinition Height="*"/>
          <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>
        <Grid.ColumnDefinitions>
          <ColumnDefinition Width="228"/>
          <ColumnDefinition Width="*"/>
        </Grid.ColumnDefinitions>

        <Border x:Name="TitleBar" Grid.Row="0" Grid.ColumnSpan="2" Background="Transparent">
          <Grid>
            <StackPanel Orientation="Horizontal" VerticalAlignment="Center" Margin="18,0,0,0">
              <TextBlock FontSize="24" FontWeight="Black" FontStyle="Italic" Foreground="{DynamicResource Txt}" VerticalAlignment="Center" Margin="0,0,0,0"><Run Text="shoy"/></TextBlock>
              <Border Width="14" Height="3" CornerRadius="2" Background="{DynamicResource Acc}" VerticalAlignment="Bottom" Margin="6,0,0,13"/>
            </StackPanel>
            <TextBlock x:Name="TitleCrumb" HorizontalAlignment="Center" VerticalAlignment="Center" FontSize="12" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}" IsHitTestVisible="False"/>
            <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center" Margin="0,0,10,0">
              <Button x:Name="BtnLog" Style="{StaticResource WinBtn}" Width="52" Margin="0,0,4,0" ToolTip="Show or hide the log"><TextBlock Text="Log" FontSize="12" FontWeight="SemiBold"/></Button>
              <Button x:Name="BtnMin" Style="{StaticResource WinBtn}" Margin="0,0,4,0">
                <Path Data="M0,0 H11" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.5" Margin="0,8,0,0"/>
              </Button>
              <Button x:Name="BtnClose" Style="{StaticResource WinClose}">
                <Path Data="M0,0 L10,10 M10,0 L0,10" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=Button}}" StrokeThickness="1.5"/>
              </Button>
            </StackPanel>
          </Grid>
        </Border>

        <Border x:Name="BusyBar" Grid.Row="0" Grid.ColumnSpan="2" Height="2" VerticalAlignment="Bottom" Margin="18,0,18,0" CornerRadius="1" ClipToBounds="True" Background="{DynamicResource Line}" Visibility="Collapsed" IsHitTestVisible="False">
          <Border x:Name="BusyRun" Width="240" HorizontalAlignment="Left" CornerRadius="1" Background="{DynamicResource Acc2}">
            <Border.OpacityMask>
              <LinearGradientBrush StartPoint="0,0" EndPoint="1,0">
                <GradientStop Color="#00000000" Offset="0"/>
                <GradientStop Color="#FF000000" Offset="0.5"/>
                <GradientStop Color="#00000000" Offset="1"/>
              </LinearGradientBrush>
            </Border.OpacityMask>
          </Border>
        </Border>

        <Border Grid.Row="1" Grid.Column="0" Background="{DynamicResource Panel2}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="14" Margin="12,0,0,12" Padding="12">
          <Grid>
            <Grid.RowDefinitions>
              <RowDefinition Height="*"/>
              <RowDefinition Height="Auto"/>
            </Grid.RowDefinitions>
            <ScrollViewer Grid.Row="0" Margin="0,6,0,0" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <Grid x:Name="NavGrid">
              <Border x:Name="NavSlider" Height="40" VerticalAlignment="Top" CornerRadius="10" IsHitTestVisible="False" Opacity="0" Background="{DynamicResource NavActive}" BorderBrush="{DynamicResource Line2}" BorderThickness="1">
                <Border.RenderTransform>
                  <TranslateTransform Y="0"/>
                </Border.RenderTransform>
              </Border>
              <StackPanel>
              <TextBlock Text="WORKSPACE" FontSize="10" FontWeight="Bold" Foreground="{DynamicResource Txt3}" Margin="14,2,0,6"/>
              <RadioButton x:Name="NavDash" Tag="Dash" GroupName="nav" Style="{StaticResource Nav}" IsChecked="True">
                              <StackPanel Orientation="Horizontal">
                                <Path Data="M3,3 H10 V10 H3 Z M14,3 H21 V10 H14 Z M3,14 H10 V21 H3 Z M14,14 H21 V21 H14 Z" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                <TextBlock Text="Dashboard" Margin="12,0,0,0" VerticalAlignment="Center"/>
                              </StackPanel>
                            </RadioButton>
              <RadioButton x:Name="NavInput" Tag="Input" GroupName="nav" Style="{StaticResource Nav}">
                              <StackPanel Orientation="Horizontal">
                                <Path Data="M12,3 C8.5,3 6.5,5.5 6.5,9 V15 C6.5,18.5 8.5,21 12,21 C15.5,21 17.5,18.5 17.5,15 V9 C17.5,5.5 15.5,3 12,3 Z M12,3 V9" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                <TextBlock Text="Input" Margin="12,0,0,0" VerticalAlignment="Center"/>
                              </StackPanel>
                            </RadioButton>
              <RadioButton x:Name="NavProcs" Tag="Procs" GroupName="nav" Style="{StaticResource Nav}">
                              <StackPanel Orientation="Horizontal">
                                <Path Data="M2,12 H6 L9,4 L13,20 L16,12 H22" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                <TextBlock Text="Processes" Margin="12,0,0,0" VerticalAlignment="Center"/>
                              </StackPanel>
                            </RadioButton>
              <RadioButton x:Name="NavSettings" Tag="Settings" GroupName="nav" Style="{StaticResource Nav}">
                              <StackPanel Orientation="Horizontal">
                                <Path Data="M12,9 A3,3 0 1 0 12.01,9 M12,2 V5 M12,19 V22 M2,12 H5 M19,12 H22 M5,5 L7,7 M17,17 L19,19 M19,5 L17,7 M7,17 L5,19" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                <TextBlock Text="Settings" Margin="12,0,0,0" VerticalAlignment="Center"/>
                              </StackPanel>
                            </RadioButton>
              <Border x:Name="NavMoreHead" Background="Transparent" Cursor="Hand" Margin="0,12,0,4" Padding="14,6,12,6" CornerRadius="8">
                <DockPanel>
                  <TextBlock x:Name="NavMoreArrow" DockPanel.Dock="Right" Text="&#x25B8;" FontSize="12" Foreground="{DynamicResource Txt3}" VerticalAlignment="Center"/>
                  <TextBlock Text="MORE TOOLS" FontSize="10" FontWeight="Bold" Foreground="{DynamicResource Txt3}" VerticalAlignment="Center"/>
                </DockPanel>
              </Border>
              <StackPanel x:Name="NavMore" Visibility="Collapsed">
                <RadioButton x:Name="NavCheck" Tag="Check" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M5,12.5 L10,17.5 L19,7" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.9" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="Checkup" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
                <RadioButton x:Name="NavSpecs" Tag="Specs" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M6,6 H18 V18 H6 Z M9,2 V6 M15,2 V6 M9,18 V22 M15,18 V22 M2,9 H6 M2,15 H6 M18,9 H22 M18,15 H22" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="Specs" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
                <RadioButton x:Name="NavTweaks" Tag="Tweaks" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M4,6 H20 M4,12 H20 M4,18 H20 M9,3 V9 M15,9 V15 M7,15 V21" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="Tweaks" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
                <RadioButton x:Name="NavTuning" Tag="Tuning" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M3.5,16 A9,9 0 1 1 20.5,16 M12,14 L16.5,9 M6.5,16 H4.5 M19.5,16 H17.5" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="Tuning" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
                <RadioButton x:Name="NavDebloat" Tag="Debloat" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M4,7 H20 M9,7 V4 H15 V7 M6,7 L7,20 H17 L18,7 M10,11 V16 M14,11 V16" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="Debloat" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
                <RadioButton x:Name="NavConfig" Tag="Config" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M3,8 H21 V20 H3 Z M8,8 V5 H16 V8 M3,13 H21" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="Config" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
                <RadioButton x:Name="NavUpdates" Tag="Updates" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M21,12 A9,9 0 1 1 18,5.3 M21,3 V8 H16" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="Updates" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
                <RadioButton x:Name="NavSystem" Tag="System" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M3,4 H21 V16 H3 Z M8,20 H16 M12,16 V20" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" StrokeStartLineCap="Round" StrokeEndLineCap="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="System" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
                <RadioButton x:Name="NavStorage" Tag="Storage" GroupName="nav" Style="{StaticResource Nav}" FontSize="13" Margin="0,0,0,2">
                                <StackPanel Orientation="Horizontal">
                                  <Path Data="M3,5 H21 V19 H3 Z M3,10 H21 M7,15 H9 M12,15 H14" Stroke="{Binding Foreground, RelativeSource={RelativeSource AncestorType=RadioButton}}" StrokeThickness="1.7" StrokeLineJoin="Round" Stretch="Uniform" Width="18" Height="18"/>
                                  <TextBlock Text="Storage" Margin="12,0,0,0" VerticalAlignment="Center"/>
                                </StackPanel>
                              </RadioButton>
              </StackPanel>
              </StackPanel>
            </Grid>
            </ScrollViewer>
            <Border Grid.Row="1" Background="{DynamicResource Panel}" BorderBrush="{DynamicResource Line2}" BorderThickness="1" CornerRadius="12" Padding="14">
              <StackPanel>
                <TextBlock x:Name="SideProcs" Text=" " FontSize="12.5" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/>
                <TextBlock x:Name="SideBoost" Text=" " FontSize="11" Foreground="{DynamicResource Txt3}" Margin="0,2,0,10"/>
                <Border Height="1" Background="{DynamicResource Line}" Margin="0,0,0,10"/>
                <TextBlock Text="Join our Discord" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
                <TextBlock Text="Tips, updates and support" FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,10"/>
                <Button x:Name="BtnDiscord" Content="Join" Style="{StaticResource Primary}" Padding="10,7"/>
                <TextBlock x:Name="TxtVersion" FontSize="11" Foreground="{DynamicResource Txt3}" Margin="0,10,0,0" HorizontalAlignment="Center"/>
              </StackPanel>
            </Border>
          </Grid>
        </Border>

        <Grid Grid.Row="1" Grid.Column="1" Margin="14,0,16,12">
          <ScrollViewer x:Name="PageDash" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0">
            <TextBlock Text="Dashboard" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Live overview of this PC. Everything shoy changes can be undone." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <Grid Margin="0,0,0,20">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="1.2*"/>
                <ColumnDefinition Width="1*"/>
              </Grid.ColumnDefinitions>
              <Border Grid.Column="0" Style="{StaticResource Card}" Padding="22,18" Margin="0,0,12,0">
                <Grid>
                  <Ellipse Width="250" Height="250" HorizontalAlignment="Right" VerticalAlignment="Top" Margin="0,-80,-50,0" Fill="{DynamicResource Acc}" Opacity="0.34" IsHitTestVisible="False">
                    <Ellipse.OpacityMask>
                      <RadialGradientBrush>
                        <GradientStop Color="#FF000000" Offset="0"/>
                        <GradientStop Color="#00000000" Offset="1"/>
                      </RadialGradientBrush>
                    </Ellipse.OpacityMask>
                  </Ellipse>
                  <StackPanel>
                    <DockPanel>
                      <Border x:Name="ChipProc" DockPanel.Dock="Right" CornerRadius="9" Padding="10,2,10,3" Background="#2622C55E">
                        <TextBlock x:Name="TxtProcState" Text="..." FontSize="11" FontWeight="SemiBold" Foreground="#4ADE80"/>
                      </Border>
                      <StackPanel Orientation="Horizontal">
                        <Ellipse Width="6" Height="6" Fill="{DynamicResource Acc2}" Margin="0,0,7,0"/>
                        <TextBlock Text="PROFILES  ·  PROCESS GOAL 80" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/>
                      </StackPanel>
                    </DockPanel>
                    <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
                      <TextBlock x:Name="StatProc" Text="-" FontSize="60" FontWeight="ExtraBold" Foreground="{DynamicResource Txt}"/>
                      <TextBlock Text="processes" FontSize="15" Foreground="{DynamicResource Txt3}" VerticalAlignment="Bottom" Margin="10,0,0,14"/>
                    </StackPanel>
                    <TextBlock x:Name="SubProc" Text=" " FontSize="12" Foreground="{DynamicResource Txt2}"/>
                    <Grid Margin="0,14,0,0" Height="10">
                      <ProgressBar x:Name="BarProc" Minimum="0" Maximum="250" Value="0" Height="10"/>
                      <Grid IsHitTestVisible="False">
                        <Grid.ColumnDefinitions>
                          <ColumnDefinition Width="80*"/>
                          <ColumnDefinition Width="2"/>
                          <ColumnDefinition Width="168*"/>
                        </Grid.ColumnDefinitions>
                        <Border Grid.Column="1" Background="{DynamicResource Txt}" Opacity="0.85" Margin="0,-3"/>
                      </Grid>
                    </Grid>
                    <WrapPanel Margin="0,16,0,0">
                      <Button x:Name="BtnLean" Content="Competitive (~80)" Style="{StaticResource Primary}" Padding="16,9" Margin="0,0,8,8" ToolTip="Ultra-Low: about 80 processes. Snapshot and restore point first."/>
                      <Button x:Name="BtnProfBalanced" Content="Balanced (~120)" Style="{StaticResource Ghost}" Padding="14,9" Margin="0,0,8,8" ToolTip="Full everyday use, about 110-130 processes"/>
                      <Button x:Name="BtnProfLaptop" Content="Laptop (AC)" Style="{StaticResource Ghost}" Padding="14,9" Margin="0,0,8,8" ToolTip="For gaming laptops on the charger, keeps power and thermal limits"/>
                      <Button x:Name="BtnProfRestore" Content="Full restore" Style="{StaticResource Ghost}" Padding="14,9" Margin="0,0,8,8" ToolTip="One click back to the saved starting state"/>
                      <Button x:Name="BtnLeanProcs" Content="Gap analysis" Style="{StaticResource Ghost}" Padding="14,9" Margin="0,0,8,8"/>
                    </WrapPanel>
                    <TextBlock x:Name="TxtLeanLast" Text="Goal: about 80 processes. Pick a profile, then restart once for the full effect. A snapshot is saved first." FontSize="11.5" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,12,0,0"/>
                    <Border Margin="0,12,0,0" Padding="14,10" CornerRadius="12" Background="#14F87171" BorderBrush="#40F87171" BorderThickness="1">
                      <StackPanel>
                        <TextBlock x:Name="DeadTitle" Text="AFTER COMPETITIVE THIS STOPS OR IS PAUSED" FontSize="10.5" FontWeight="Bold" Foreground="#F87171"/>
                        <TextBlock x:Name="DeadText" Text="" FontSize="11.5" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,5,0,0"/>
                      </StackPanel>
                    </Border>
                  </StackPanel>
                </Grid>
              </Border>
              <Border Grid.Column="1" Style="{StaticResource Card}" Padding="18,16">
                <StackPanel>
                  <StackPanel Orientation="Horizontal">
                    <Ellipse Width="6" Height="6" Fill="{DynamicResource Acc2}" Margin="0,0,7,0"/>
                    <TextBlock Text="LIVE" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/>
                  </StackPanel>
                  <Grid x:Name="SparkHost" Height="54" Margin="0,10,0,8" ClipToBounds="True">
                    <Polygon x:Name="CpuArea" Fill="{DynamicResource Acc}" Opacity="0.24"/>
                    <Polyline x:Name="CpuLine" Stroke="{DynamicResource Acc2}" StrokeThickness="1.8" StrokeLineJoin="Round"/>
                  </Grid>
                  <UniformGrid Columns="3" Margin="0,4,0,0">
              <StackPanel HorizontalAlignment="Center">
                <Grid Width="92" Height="92">
                  <Ellipse Margin="4" Stroke="{DynamicResource PanelHi}" StrokeThickness="8"/>
                  <Path x:Name="RingCpu" Stroke="{DynamicResource Acc2}" StrokeThickness="8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                  <TextBlock x:Name="StatCpu" Text="-" FontSize="19" FontWeight="Bold" Foreground="{DynamicResource Txt}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
                <TextBlock Text="CPU" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt2}" HorizontalAlignment="Center" Margin="0,6,0,0"/>
                <TextBlock x:Name="SubCpu" Text=" " FontSize="10.5" Foreground="{DynamicResource Txt3}" HorizontalAlignment="Center" MaxWidth="118" TextTrimming="CharacterEllipsis"/>
              </StackPanel>
              <StackPanel HorizontalAlignment="Center">
                <Grid Width="92" Height="92">
                  <Ellipse Margin="4" Stroke="{DynamicResource PanelHi}" StrokeThickness="8"/>
                  <Path x:Name="RingRam" Stroke="{DynamicResource Acc2}" StrokeThickness="8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                  <TextBlock x:Name="StatRam" Text="-" FontSize="19" FontWeight="Bold" Foreground="{DynamicResource Txt}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
                <TextBlock Text="MEMORY" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt2}" HorizontalAlignment="Center" Margin="0,6,0,0"/>
                <TextBlock x:Name="SubRam" Text=" " FontSize="10.5" Foreground="{DynamicResource Txt3}" HorizontalAlignment="Center" MaxWidth="118" TextTrimming="CharacterEllipsis"/>
              </StackPanel>
              <StackPanel HorizontalAlignment="Center">
                <Grid Width="92" Height="92">
                  <Ellipse Margin="4" Stroke="{DynamicResource PanelHi}" StrokeThickness="8"/>
                  <Path x:Name="RingDisk" Stroke="{DynamicResource Acc2}" StrokeThickness="8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                  <TextBlock x:Name="StatDisk" Text="-" FontSize="19" FontWeight="Bold" Foreground="{DynamicResource Txt}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
                <TextBlock Text="DRIVE" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt2}" HorizontalAlignment="Center" Margin="0,6,0,0"/>
                <TextBlock x:Name="SubDisk" Text=" " FontSize="10.5" Foreground="{DynamicResource Txt3}" HorizontalAlignment="Center" MaxWidth="118" TextTrimming="CharacterEllipsis"/>
              </StackPanel>
                  </UniformGrid>
                </StackPanel>
              </Border>
            </Grid>
            <Border x:Name="CardDelta" Style="{StaticResource Card}" Padding="22,18" Margin="0,0,0,20" Visibility="Collapsed">
              <StackPanel>
                <DockPanel>
                  <Border DockPanel.Dock="Right" CornerRadius="9" Padding="10,2,10,3" Background="#2622C55E" VerticalAlignment="Center">
                    <TextBlock x:Name="TxtDeltaChip" Text="" FontSize="11" FontWeight="SemiBold" Foreground="#4ADE80"/>
                  </Border>
                  <TextBlock x:Name="TxtDeltaTitle" Text="BEFORE AND AFTER" FontSize="11" FontWeight="Bold" Foreground="{DynamicResource Acc3}" VerticalAlignment="Center"/>
                </DockPanel>
                <UniformGrid Columns="4" Margin="0,12,0,0">
                  <StackPanel Margin="0,0,12,0">
                    <TextBlock Text="PROCESSES" FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/>
                    <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
                      <TextBlock x:Name="DeltaProcNow" Text="-" FontSize="32" FontWeight="ExtraBold" Foreground="{DynamicResource Txt}"/>
                      <TextBlock x:Name="DeltaProcDiff" Text="" FontSize="14" FontWeight="Bold" VerticalAlignment="Bottom" Margin="8,0,0,5"/>
                    </StackPanel>
                    <TextBlock x:Name="DeltaProcWas" Text="" FontSize="11.5" Foreground="{DynamicResource Txt3}"/>
                  </StackPanel>
                  <StackPanel Margin="0,0,12,0">
                    <TextBlock Text="THREADS" FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/>
                    <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
                      <TextBlock x:Name="DeltaThrNow" Text="-" FontSize="32" FontWeight="ExtraBold" Foreground="{DynamicResource Txt}"/>
                      <TextBlock x:Name="DeltaThrDiff" Text="" FontSize="14" FontWeight="Bold" VerticalAlignment="Bottom" Margin="8,0,0,5"/>
                    </StackPanel>
                    <TextBlock x:Name="DeltaThrWas" Text="" FontSize="11.5" Foreground="{DynamicResource Txt3}"/>
                  </StackPanel>
                  <StackPanel Margin="0,0,12,0">
                    <TextBlock Text="HANDLES" FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/>
                    <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
                      <TextBlock x:Name="DeltaHndNow" Text="-" FontSize="32" FontWeight="ExtraBold" Foreground="{DynamicResource Txt}"/>
                      <TextBlock x:Name="DeltaHndDiff" Text="" FontSize="14" FontWeight="Bold" VerticalAlignment="Bottom" Margin="8,0,0,5"/>
                    </StackPanel>
                    <TextBlock x:Name="DeltaHndWas" Text="" FontSize="11.5" Foreground="{DynamicResource Txt3}"/>
                  </StackPanel>
                  <StackPanel Margin="0,0,12,0">
                    <TextBlock Text="RAM IN USE" FontSize="10.5" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/>
                    <StackPanel Orientation="Horizontal" Margin="0,4,0,0">
                      <TextBlock x:Name="DeltaRamNow" Text="-" FontSize="32" FontWeight="ExtraBold" Foreground="{DynamicResource Txt}"/>
                      <TextBlock x:Name="DeltaRamDiff" Text="" FontSize="14" FontWeight="Bold" VerticalAlignment="Bottom" Margin="8,0,0,5"/>
                    </StackPanel>
                    <TextBlock x:Name="DeltaRamWas" Text="" FontSize="11.5" Foreground="{DynamicResource Txt3}"/>
                  </StackPanel>
                </UniformGrid>
                <Border Height="8" CornerRadius="4" Background="{DynamicResource Panel2}" Margin="0,14,0,0" ClipToBounds="True">
                  <Border x:Name="DeltaBarAfter" CornerRadius="4" Background="{DynamicResource Acc2}" HorizontalAlignment="Stretch" RenderTransformOrigin="0,0.5">
                    <Border.RenderTransform>
                      <ScaleTransform ScaleX="1"/>
                    </Border.RenderTransform>
                  </Border>
                </Border>
                <TextBlock x:Name="TxtDeltaNote" Text="" FontSize="11.5" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,10,0,0"/>
              </StackPanel>
            </Border>
            <Grid Margin="0,0,0,20">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="1.2*"/>
                <ColumnDefinition Width="1*"/>
              </Grid.ColumnDefinitions>
              <Border Grid.Column="0" Style="{StaticResource Card}" Padding="22,16" Margin="0,0,12,0">
                <StackPanel>
                  <DockPanel>
                    <Border x:Name="ChipBoost" DockPanel.Dock="Right" CornerRadius="9" Padding="10,2,10,3" Background="#26FFFFFF">
                      <TextBlock x:Name="TxtBoostState" Text="OFF" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt2}"/>
                    </Border>
                    <StackPanel Orientation="Horizontal"><Grid Width="14" Height="14" Margin="-4,0,3,0"><Ellipse x:Name="BoostRing" Fill="{DynamicResource Acc2}" Opacity="0" RenderTransformOrigin="0.5,0.5"/><Ellipse Width="6" Height="6" Fill="{DynamicResource Acc2}"/></Grid><TextBlock Text="GAME BOOST" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/></StackPanel>
                  </DockPanel>
                  <TextBlock Text="While it is on: your game gets high priority, the timer runs at 0.5 ms, helper programs are ended and Windows Update pauses." FontSize="12.5" Foreground="{DynamicResource Txt2}" TextWrapping="Wrap" Margin="0,10,0,0"/>
                  <Button x:Name="BtnBoost" Content="Turn on" Style="{StaticResource Primary}" Padding="20,10" MinWidth="130" HorizontalAlignment="Left" Margin="0,14,0,0"/>
                  <TextBlock x:Name="TxtBoostInfo" Text="Turn it on, then start your game. shoy finds the game by itself." FontSize="11.5" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,10,0,0"/>
                </StackPanel>
              </Border>
              <Border Grid.Column="1" Style="{StaticResource Card}" Padding="22,16">
                <StackPanel>
                  <StackPanel Orientation="Horizontal"><Ellipse Width="6" Height="6" Fill="{DynamicResource Acc2}" Margin="0,0,7,0"/><TextBlock Text="CHECKUP" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/></StackPanel>
                  <StackPanel Orientation="Horizontal" Margin="0,8,0,0">
                    <TextBlock x:Name="StatScoreMini" Text="--" FontSize="42" FontWeight="ExtraBold" Foreground="{DynamicResource Txt}"/>
                    <TextBlock Text="%" FontSize="16" Foreground="{DynamicResource Txt3}" VerticalAlignment="Bottom" Margin="4,0,0,9"/>
                  </StackPanel>
                  <TextBlock x:Name="SubScoreMini" Text="Not checked yet" FontSize="12" Foreground="{DynamicResource Txt2}" TextWrapping="Wrap"/>
                  <Button x:Name="BtnCheckOpen" Content="Open checkup" Style="{StaticResource Ghost}" Padding="16,9" HorizontalAlignment="Left" Margin="0,12,0,0"/>
                </StackPanel>
              </Border>
            </Grid>
            <Border Style="{StaticResource Card}" Padding="22,16" Margin="0,0,0,20">
              <StackPanel>
                <StackPanel Orientation="Horizontal"><Ellipse Width="6" Height="6" Fill="{DynamicResource Acc2}" Margin="0,0,7,0"/><TextBlock Text="YOUR PC, LIVE" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/></StackPanel>
                <Viewbox Stretch="Uniform" MaxHeight="220" Margin="0,8,0,0">
                  <Canvas Width="640" Height="220">
                  <Rectangle Canvas.Left="6" Canvas.Top="6" Width="628" Height="208" RadiusX="16" RadiusY="16" Stroke="{DynamicResource Line2}" StrokeThickness="1.5" Fill="{DynamicResource Panel2}"/>
                  <Path x:Name="PcTraceA" Data="M154,85 H180" Stroke="{DynamicResource Acc2}" StrokeThickness="2" StrokeDashArray="3 4" Opacity="0.75"/>
                  <Path x:Name="PcTraceB" Data="M105,134 V164 H258" Stroke="{DynamicResource Acc2}" StrokeThickness="2" StrokeDashArray="3 4" Opacity="0.75"/>
                  <Path x:Name="PcTraceC" Data="M232,85 H258 V52 H262" Stroke="{DynamicResource Acc2}" StrokeThickness="2" StrokeDashArray="3 4" Opacity="0.75"/>
                  <Rectangle x:Name="PcCpuGlow" Canvas.Left="56" Canvas.Top="36" Width="98" Height="98" RadiusX="12" RadiusY="12" Fill="{DynamicResource Acc}" Opacity="0"/>
                  <Rectangle Canvas.Left="56" Canvas.Top="36" Width="98" Height="98" RadiusX="12" RadiusY="12" Stroke="{DynamicResource Acc2}" StrokeThickness="2"/>
                  <Rectangle Canvas.Left="80" Canvas.Top="60" Width="50" Height="50" RadiusX="6" RadiusY="6" Stroke="{DynamicResource Acc2}" StrokeThickness="1.5"/>
                  <TextBlock x:Name="PcCpuTxt" Canvas.Left="56" Canvas.Top="142" Text="CPU" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource Txt2}"/>
                  <TextBlock x:Name="PcNetTxt" Canvas.Left="56" Canvas.Top="184" Text="NETWORK" FontSize="12" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/>
                  <Rectangle Canvas.Left="182" Canvas.Top="30" Width="22" Height="110" RadiusX="4" RadiusY="4" Stroke="{DynamicResource Acc2}" StrokeThickness="1.5"/>
                  <Rectangle x:Name="PcRamA" Canvas.Left="184" Canvas.Top="32" Width="18" Height="106" RadiusX="3" RadiusY="3" Fill="{DynamicResource Acc}" Opacity="0.85" RenderTransformOrigin="0.5,1"/>
                  <Rectangle Canvas.Left="212" Canvas.Top="30" Width="22" Height="110" RadiusX="4" RadiusY="4" Stroke="{DynamicResource Acc2}" StrokeThickness="1.5"/>
                  <Rectangle x:Name="PcRamB" Canvas.Left="214" Canvas.Top="32" Width="18" Height="106" RadiusX="3" RadiusY="3" Fill="{DynamicResource Acc}" Opacity="0.85" RenderTransformOrigin="0.5,1"/>
                  <TextBlock x:Name="PcRamTxt" Canvas.Left="182" Canvas.Top="142" Text="RAM" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource Txt2}"/>
                  <Rectangle Canvas.Left="268" Canvas.Top="36" Width="96" Height="30" RadiusX="6" RadiusY="6" Stroke="{DynamicResource Acc2}" StrokeThickness="1.5"/>
                  <Rectangle x:Name="PcDiskBar" Canvas.Left="272" Canvas.Top="40" Width="88" Height="22" RadiusX="4" RadiusY="4" Fill="{DynamicResource Acc}" Opacity="0.75" RenderTransformOrigin="0,0.5"/>
                  <TextBlock x:Name="PcDiskTxt" Canvas.Left="268" Canvas.Top="72" Text="DRIVE" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource Txt2}"/>
                  <Rectangle x:Name="PcGpuGlow" Canvas.Left="262" Canvas.Top="124" Width="360" Height="76" RadiusX="10" RadiusY="10" Fill="{DynamicResource Acc}" Opacity="0"/>
                  <Rectangle Canvas.Left="262" Canvas.Top="124" Width="360" Height="76" RadiusX="10" RadiusY="10" Stroke="{DynamicResource Acc2}" StrokeThickness="2"/>
                  <Canvas x:Name="PcFanA" Canvas.Left="284" Canvas.Top="138" Width="48" Height="48" RenderTransformOrigin="0.5,0.5">
                    <Ellipse Width="48" Height="48" Stroke="{DynamicResource Acc2}" StrokeThickness="1.5"/>
                    <Path Data="M24.0,24.0 C31.728,3.024000000000001 43.872,3.024000000000001 44.976,16.272 C35.04,16.272 28.416,20.688 24.0,24.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="0.0" CenterX="24.0" CenterY="24.0"/></Path.RenderTransform>
                    </Path>
                    <Path Data="M24.0,24.0 C31.728,3.024000000000001 43.872,3.024000000000001 44.976,16.272 C35.04,16.272 28.416,20.688 24.0,24.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="120.0" CenterX="24.0" CenterY="24.0"/></Path.RenderTransform>
                    </Path>
                    <Path Data="M24.0,24.0 C31.728,3.024000000000001 43.872,3.024000000000001 44.976,16.272 C35.04,16.272 28.416,20.688 24.0,24.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="240.0" CenterX="24.0" CenterY="24.0"/></Path.RenderTransform>
                    </Path>
                    <Ellipse Canvas.Left="19.2" Canvas.Top="19.2" Width="9.600000000000001" Height="9.600000000000001" Fill="{DynamicResource Acc2}"/>
                  </Canvas>
                  <Canvas x:Name="PcFanB" Canvas.Left="354" Canvas.Top="138" Width="48" Height="48" RenderTransformOrigin="0.5,0.5">
                    <Ellipse Width="48" Height="48" Stroke="{DynamicResource Acc2}" StrokeThickness="1.5"/>
                    <Path Data="M24.0,24.0 C31.728,3.024000000000001 43.872,3.024000000000001 44.976,16.272 C35.04,16.272 28.416,20.688 24.0,24.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="0.0" CenterX="24.0" CenterY="24.0"/></Path.RenderTransform>
                    </Path>
                    <Path Data="M24.0,24.0 C31.728,3.024000000000001 43.872,3.024000000000001 44.976,16.272 C35.04,16.272 28.416,20.688 24.0,24.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="120.0" CenterX="24.0" CenterY="24.0"/></Path.RenderTransform>
                    </Path>
                    <Path Data="M24.0,24.0 C31.728,3.024000000000001 43.872,3.024000000000001 44.976,16.272 C35.04,16.272 28.416,20.688 24.0,24.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="240.0" CenterX="24.0" CenterY="24.0"/></Path.RenderTransform>
                    </Path>
                    <Ellipse Canvas.Left="19.2" Canvas.Top="19.2" Width="9.600000000000001" Height="9.600000000000001" Fill="{DynamicResource Acc2}"/>
                  </Canvas>
                  <TextBlock Canvas.Left="436" Canvas.Top="146" Text="GPU" FontSize="15" FontWeight="Bold" Foreground="{DynamicResource Txt2}"/>
                  <TextBlock x:Name="PcGpuTxt" Canvas.Left="436" Canvas.Top="168" Text="GPU" FontSize="11" Foreground="{DynamicResource Txt3}"/>
                  <Canvas x:Name="PcFanC" Canvas.Left="520" Canvas.Top="24" Width="84" Height="84" RenderTransformOrigin="0.5,0.5">
                    <Ellipse Width="84" Height="84" Stroke="{DynamicResource Acc2}" StrokeThickness="1.5"/>
                    <Path Data="M42.0,42.0 C55.524,5.292000000000002 76.77600000000001,5.292000000000002 78.708,28.476 C61.32,28.476 49.728,36.204 42.0,42.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="0.0" CenterX="42.0" CenterY="42.0"/></Path.RenderTransform>
                    </Path>
                    <Path Data="M42.0,42.0 C55.524,5.292000000000002 76.77600000000001,5.292000000000002 78.708,28.476 C61.32,28.476 49.728,36.204 42.0,42.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="90.0" CenterX="42.0" CenterY="42.0"/></Path.RenderTransform>
                    </Path>
                    <Path Data="M42.0,42.0 C55.524,5.292000000000002 76.77600000000001,5.292000000000002 78.708,28.476 C61.32,28.476 49.728,36.204 42.0,42.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="180.0" CenterX="42.0" CenterY="42.0"/></Path.RenderTransform>
                    </Path>
                    <Path Data="M42.0,42.0 C55.524,5.292000000000002 76.77600000000001,5.292000000000002 78.708,28.476 C61.32,28.476 49.728,36.204 42.0,42.0 Z" Fill="{DynamicResource Acc2}" Opacity="0.55">
                      <Path.RenderTransform><RotateTransform Angle="270.0" CenterX="42.0" CenterY="42.0"/></Path.RenderTransform>
                    </Path>
                    <Ellipse Canvas.Left="33.6" Canvas.Top="33.6" Width="16.8" Height="16.8" Fill="{DynamicResource Acc2}"/>
                  </Canvas>
                  <TextBlock Canvas.Left="520" Canvas.Top="112" Text="CASE FAN" FontSize="11" FontWeight="SemiBold" Foreground="{DynamicResource Txt3}"/>
                  </Canvas>
                </Viewbox>
              </StackPanel>
            </Border>
            <TextBlock Text="Quick start" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <TextBlock Text="Pick a preset, review it on the Tweaks page and press Run. Every preset starts with a restore point." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,0"/>
            <UniformGrid Columns="4" Margin="0,12,0,18">
              <Border Style="{StaticResource Card}" Padding="16,14" Margin="0,0,10,0">
                <StackPanel>
                  <DockPanel><Border DockPanel.Dock="Right" Background="{DynamicResource NavActive}" CornerRadius="8" Padding="7,1" VerticalAlignment="Center"><TextBlock Text="SAFE" FontSize="10" FontWeight="Bold" Foreground="{DynamicResource Acc3}"/></Border><TextBlock Text="Standard" FontSize="15" FontWeight="Bold" Foreground="{DynamicResource Txt}"/></DockPanel>
                  <TextBlock Text="Safe tweaks that most people want." FontSize="12" TextWrapping="Wrap" Height="50" Foreground="{DynamicResource Txt2}" Margin="0,4,0,10"/>
                  <Button x:Name="BtnDashStandard" Tag="Standard" Content="Select" Style="{StaticResource Ghost}" Padding="10,6"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource Card}" Padding="16,14" Margin="0,0,10,0">
                <StackPanel>
                  <DockPanel><Border DockPanel.Dock="Right" Background="{DynamicResource NavActive}" CornerRadius="8" Padding="7,1" VerticalAlignment="Center"><TextBlock Text="FPS" FontSize="10" FontWeight="Bold" Foreground="{DynamicResource Acc3}"/></Border><TextBlock Text="Gaming" FontSize="15" FontWeight="Bold" Foreground="{DynamicResource Txt}"/></DockPanel>
                  <TextBlock Text="Frame rate, input delay and the power plan." FontSize="12" TextWrapping="Wrap" Height="50" Foreground="{DynamicResource Txt2}" Margin="0,4,0,10"/>
                  <Button x:Name="BtnDashGaming" Tag="Gaming" Content="Select" Style="{StaticResource Ghost}" Padding="10,6"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource Card}" Padding="16,14" Margin="0,0,10,0">
                <StackPanel>
                  <DockPanel><Border DockPanel.Dock="Right" Background="{DynamicResource NavActive}" CornerRadius="8" Padding="7,1" VerticalAlignment="Center"><TextBlock Text="STRONG" FontSize="10" FontWeight="Bold" Foreground="{DynamicResource Acc3}"/></Border><TextBlock Text="Max" FontSize="15" FontWeight="Bold" Foreground="{DynamicResource Txt}"/></DockPanel>
                  <TextBlock Text="Everything Windows does not need. Goal: about 90 processes." FontSize="12" TextWrapping="Wrap" Height="50" Foreground="{DynamicResource Txt2}" Margin="0,4,0,10"/>
                  <Button x:Name="BtnDashMax" Tag="Max" Content="Select" Style="{StaticResource Ghost}" Padding="10,6"/>
                </StackPanel>
              </Border>
              <Border Style="{StaticResource Card}" Padding="16,14" Margin="0">
                <StackPanel>
                  <DockPanel><Border DockPanel.Dock="Right" Background="{DynamicResource NavActive}" CornerRadius="8" Padding="7,1" VerticalAlignment="Center"><TextBlock Text="LIGHT" FontSize="10" FontWeight="Bold" Foreground="{DynamicResource Acc3}"/></Border><TextBlock Text="Minimal" FontSize="15" FontWeight="Bold" Foreground="{DynamicResource Txt}"/></DockPanel>
                  <TextBlock Text="Only privacy and the restore point." FontSize="12" TextWrapping="Wrap" Height="50" Foreground="{DynamicResource Txt2}" Margin="0,4,0,10"/>
                  <Button x:Name="BtnDashMinimal" Tag="Minimal" Content="Select" Style="{StaticResource Ghost}" Padding="10,6"/>
                </StackPanel>
              </Border>
            </UniformGrid>
            <Border Background="{DynamicResource Panel}" BorderBrush="{DynamicResource Line2}" BorderThickness="1" CornerRadius="14" Padding="18,14">
              <StackPanel>
                <StackPanel Orientation="Horizontal">
                  <Border Background="{DynamicResource NavActive}" CornerRadius="10" Padding="10,3" Margin="0,0,8,0"><TextBlock x:Name="ChipDevice" Text="PC" FontSize="12" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/></Border>
                  <Border Background="{DynamicResource NavActive}" CornerRadius="10" Padding="10,3"><TextBlock Text="Administrator" FontSize="12" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/></Border>
                </StackPanel>
                <TextBlock Text="Everything shoy turns off is saved in C:\shoy\backup. Use the System page to restore services, tasks and startup entries, or Undo on the Tweaks page." Foreground="{DynamicResource Txt2}" TextWrapping="Wrap" Margin="0,10,0,0"/>
              </StackPanel>
            </Border>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageSpecs" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0">
            <TextBlock Text="Specs" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Hardware and system information of this PC." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <StackPanel Orientation="Horizontal" Margin="0,0,0,16">
              <Button x:Name="BtnSpecsRefresh" Content="Refresh" Style="{StaticResource Ghost}" Margin="0,0,8,0"/>
              <Button x:Name="BtnSpecsCopy" Content="Copy specs" Style="{StaticResource Ghost}"/>
            </StackPanel>
            <StackPanel x:Name="SpecsHost"/>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageInput" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0">
            <TextBlock Text="Input" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Input Lab · device inventory, mouse calibration, keyboard response tests and XInput controller diagnostics. Settings are reversible; no hidden polling or forced driver changes." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <StackPanel x:Name="InputDevHost"/>
            <StackPanel x:Name="InputHost"/>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageTuning" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0">
            <TextBlock Text="Tuning" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="CPU, RAM and graphics card: max FPS profile, vendor tools and step-by-step overclocking for Intel, AMD and NVIDIA." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <StackPanel x:Name="TuneHost"/>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageCheck" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0">
            <TextBlock Text="Checkup" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Shows what is really set on this PC right now, not what you clicked. Fix every yellow or red line with one click." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16" TextWrapping="Wrap"/>
            <Border Style="{StaticResource Card}" Padding="22,18" Margin="0,0,0,16">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="Auto"/>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <Grid Width="92" Height="92" Margin="0,0,22,0">
                  <Ellipse Margin="4" Stroke="{DynamicResource PanelHi}" StrokeThickness="8"/>
                  <Path x:Name="RingScore" Stroke="{DynamicResource Acc2}" StrokeThickness="8" StrokeStartLineCap="Round" StrokeEndLineCap="Round"/>
                  <TextBlock x:Name="StatScore" Text="-" FontSize="21" FontWeight="Bold" Foreground="{DynamicResource Txt}" HorizontalAlignment="Center" VerticalAlignment="Center"/>
                </Grid>
                <StackPanel Grid.Column="1" VerticalAlignment="Center">
                  <TextBlock x:Name="TxtScoreTitle" Text="Game readiness" FontSize="20" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
                  <TextBlock x:Name="TxtScoreSub" Text="Checking ..." FontSize="12.5" Foreground="{DynamicResource Txt2}" TextWrapping="Wrap" Margin="0,3,0,0"/>
                </StackPanel>
                <WrapPanel Grid.Column="2" VerticalAlignment="Center" HorizontalAlignment="Right">
                  <Button x:Name="BtnCkScan" Content="Check again" Style="{StaticResource Ghost}" Margin="0,0,8,0"/>
                  <Button x:Name="BtnCkFix" Content="Fix everything" Style="{StaticResource Primary}" Padding="18,9" ToolTip="Applies every missing tweak that is not marked caution. A restore point comes with the Essential tweaks"/>
                </WrapPanel>
              </Grid>
            </Border>
            <StackPanel x:Name="CheckHost"/>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageProcs" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0">
            <TextBlock Text="Processes" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Everything that runs on your PC right now. Tick what you do not need and end it. Windows itself is protected and not listed." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16" TextWrapping="Wrap"/>
            <Border Style="{StaticResource Card}" Padding="22,18" Margin="0,0,0,14">
              <StackPanel>
                <TextBlock Text="Live tracker and gap analysis" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
                <TextBlock x:Name="TxtProcCount" FontSize="20" FontWeight="SemiBold" Foreground="{DynamicResource Txt}" Margin="0,8,0,8"/>
                <ProgressBar x:Name="ProcBar" Minimum="0" Maximum="250" Value="0" Margin="0,0,0,12"/>
                <TextBox x:Name="TxtProcList" IsReadOnly="True" FontFamily="Consolas" FontSize="12" Height="300" HorizontalScrollBarVisibility="Auto" TextWrapping="NoWrap" VerticalScrollBarVisibility="Auto" Foreground="{DynamicResource Acc3}"/>
                <WrapPanel Margin="0,10,0,0">
                  <Button x:Name="BtnRefresh" Content="Refresh" Style="{StaticResource Ghost}" Margin="0,0,8,0"/>
                  <Button x:Name="BtnTaskMgr" Content="Open Task Manager" Style="{StaticResource Ghost}"/>
                </WrapPanel>
              </StackPanel>
            </Border>
            <Border Style="{StaticResource Card}" Padding="22,18" Margin="0,0,0,18">
              <StackPanel>
                <TextBlock Text="Before / after report" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
                <TextBlock Text="Take a snapshot before you tweak and one after. Each snapshot counts processes, threads and free RAM and runs a 10 second timing test (timer jitter and the 1 percent low of a synthetic frame loop). It is a measurement of this PC, not a game FPS counter." FontSize="12" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,3,0,10"/>
                <WrapPanel>
                  <Button x:Name="BtnRepBefore" Content="1. Save 'before' snapshot" Style="{StaticResource Primary}" Margin="0,0,8,8"/>
                  <Button x:Name="BtnRepAfter" Content="2. Save 'after' and compare" Style="{StaticResource Primary}" Margin="0,0,8,8"/>
                  <Button x:Name="BtnRepCopy" Content="Copy report" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
                  <Button x:Name="BtnRepExport" Content="Export report to logs" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
                </WrapPanel>
                <TextBox x:Name="TxtReport" IsReadOnly="True" FontFamily="Consolas" FontSize="12" Height="230" VerticalScrollBarVisibility="Auto" Foreground="{DynamicResource Txt}" TextWrapping="NoWrap" HorizontalScrollBarVisibility="Auto"/>
              </StackPanel>
            </Border>
            <Border Style="{StaticResource Card}" Padding="22,16" Margin="0,0,0,14">
              <StackPanel>
                <TextBlock Text="What shoy can not measure or change" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
                <TextBlock Text="Measured live: processes, threads, handles and RAM in use. A script cannot read input latency in microseconds, exact DPC and interrupt time (that needs ETW or a tool like LatencyMon) or raise the polling rate of a controller (that needs a kernel driver). These are limits, not missing switches. Treat every number here as an indicator, not as proof of lower latency." FontSize="12" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,6,0,0"/>
              </StackPanel>
            </Border>
            <WrapPanel Margin="0,0,0,10">
              <Button x:Name="BtnPrScan" Content="Scan again" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
              <Button x:Name="BtnPrHelpers" Content="Select helpers" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
              <Button x:Name="BtnPrBg" Content="Select all background" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
              <Button x:Name="BtnPrNone" Content="Select none" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
              <Button x:Name="BtnPrEnd" Content="End selected now" Style="{StaticResource Primary}" Margin="8,0,8,8" ToolTip="Ends the ticked programs. They can start again the next time Windows or you start them"/>
              <Button x:Name="BtnPrOff" Content="End and keep off" Style="{StaticResource Primary}" Margin="0,0,12,8" ToolTip="Ends them and also turns off their service, startup entry and scheduled task. Saved, restore on the System page"/>
              <Button x:Name="BtnPrSvcOff" Content="Turn off ticked services" Style="{StaticResource Ghost}" Margin="0,0,12,8" ToolTip="Turns the ticked Windows and driver services off for good. Saved, restore on the System page"/>
              <TextBlock x:Name="TxtPrCount" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="{DynamicResource Acc3}" FontWeight="SemiBold"/>
            </WrapPanel>
            <StackPanel x:Name="ProcHost"/>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageDebloat" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0">
            <TextBlock Text="Debloat" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Finds the apps on this PC that you probably do not need and removes the ones you pick." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <WrapPanel Margin="0,0,0,12">
              <Button x:Name="BtnDbRecommended" Content="Select recommended" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
              <Button x:Name="BtnDbAll" Content="Select all" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
              <Button x:Name="BtnDbNone" Content="Select none" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
              <Button x:Name="BtnDbScan" Content="Scan again" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
              <Button x:Name="BtnDbRemove" Content="Remove selected apps" Style="{StaticResource Primary}" Margin="8,0,12,8"/>
              <TextBlock x:Name="TxtDbCount" VerticalAlignment="Center" Margin="0,0,0,8" Foreground="{DynamicResource Acc3}" FontWeight="SemiBold"/>
            </WrapPanel>
            <StackPanel x:Name="DebloatHost"/>
          </StackPanel>
        </ScrollViewer>
        <Grid x:Name="PageTweaks" Visibility="Collapsed">
          <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="*"/>
            <RowDefinition Height="Auto"/>
          </Grid.RowDefinitions>
          <StackPanel Grid.Row="0">
            <TextBlock Text="Tweaks" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Switch on what you want, then press Run. Undo reverts the selected tweaks." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <DockPanel Margin="0,0,0,12" LastChildFill="False">
              <TextBox x:Name="SearchBox" DockPanel.Dock="Right" Width="230" Height="34" VerticalContentAlignment="Center" Tag="Search tweaks..." ToolTip="Search tweaks"/>
              <Button x:Name="BtnPStandard" Content="Standard" Style="{StaticResource Ghost}" Padding="14,7" Margin="0,0,8,0" ToolTip="Safe tweaks most people want"/>
              <Button x:Name="BtnPGaming" Content="Gaming" Style="{StaticResource Ghost}" Padding="14,7" Margin="0,0,8,0" ToolTip="Frame rate and input delay"/>
              <Button x:Name="BtnPMax" Content="Max" Style="{StaticResource Ghost}" Padding="14,7" Margin="0,0,8,0" ToolTip="Everything Windows does not need"/>
              <Button x:Name="BtnPMinimal" Content="Minimal" Style="{StaticResource Ghost}" Padding="14,7" Margin="0,0,8,0" ToolTip="Only privacy and the restore point"/>
              <Button x:Name="BtnPLean" Content="Lean" Style="{StaticResource Ghost}" Padding="14,7" Margin="0,0,8,0" ToolTip="Fewest possible processes. Strong, a restore point comes first"/>
              <Button x:Name="BtnPClear" Content="Clear" Style="{StaticResource Ghost}" Padding="14,7"/>
            </DockPanel>
          </StackPanel>
          <ScrollViewer Grid.Row="1" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
            <StackPanel x:Name="TweakHost" Margin="0,0,10,0"/>
          </ScrollViewer>
          <DockPanel Grid.Row="2" Margin="0,12,0,0" LastChildFill="False">
            <Button x:Name="BtnRun" Content="Run selected tweaks" Style="{StaticResource Primary}" DockPanel.Dock="Right" Margin="10,0,0,0"/>
            <Button x:Name="BtnUndo" Content="Undo selected tweaks" Style="{StaticResource Ghost}" DockPanel.Dock="Right"/>
            <Border x:Name="PillSelected" Background="{DynamicResource NavActive}" BorderBrush="{DynamicResource Line2}" BorderThickness="1" CornerRadius="12" Padding="12,4" VerticalAlignment="Center" RenderTransformOrigin="0.5,0.5"><TextBlock x:Name="TxtSelected" Text="0 selected" Foreground="{DynamicResource Txt}" FontWeight="SemiBold" FontSize="12"/></Border>
          </DockPanel>
        </Grid>
        <ScrollViewer x:Name="PageConfig" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0">
            <TextBlock Text="Config" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Windows features, fixes, clean-up, graphics card, DNS and classic control panels." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <TextBlock Text="Windows features" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <WrapPanel x:Name="FeatureHost" Margin="0,12,0,4"/>
            <Button x:Name="BtnInstallFeatures" Content="Install selected features" Style="{StaticResource Primary}" HorizontalAlignment="Left" Margin="0,4,0,26"/>
            <TextBlock Text="Fixes" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <WrapPanel x:Name="FixHost" Margin="0,12,0,16"/>
            <TextBlock Text="Clean up" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <TextBlock Text="Close the program first. Caches are built again automatically." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,0"/>
            <WrapPanel x:Name="CleanHost" Margin="0,12,0,16"/>
            <TextBlock Text="Graphics card" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <TextBlock Text="NVIDIA power and clock settings made here are gone after a restart. Desktop PCs only." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,0"/>
            <WrapPanel x:Name="GpuHost" Margin="0,12,0,16"/>
            <TextBlock Text="DNS" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <TextBlock Text="Sets the DNS server on every connected adapter." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,0"/>
            <WrapPanel x:Name="DnsHost" Margin="0,12,0,16"/>
            <TextBlock Text="Classic Windows panels" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <WrapPanel x:Name="PanelHost" Margin="0,12,0,10"/>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageUpdates" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0" MaxWidth="900" HorizontalAlignment="Left">
            <TextBlock Text="Windows Update" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Pick how Windows updates itself. The choice is applied right away." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <Border Style="{StaticResource Card}" Padding="18" Margin="0,0,0,12">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel>
                  <TextBlock Text="Default" FontSize="14" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/>
                  <TextBlock Text="Back to the way Windows ships. Updates install on their own." Foreground="{DynamicResource Txt2}" TextWrapping="Wrap" Margin="0,4,0,0"/>
                </StackPanel>
                <Button x:Name="BtnUpdDefault" Grid.Column="1" Content="Use default" Style="{StaticResource Ghost}" VerticalAlignment="Center" Margin="16,0,0,0"/>
              </Grid>
            </Border>
            <Border Background="{DynamicResource Panel}" BorderBrush="{DynamicResource Acc}" BorderThickness="1" CornerRadius="14" Padding="18" Margin="0,0,0,12">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel>
                  <TextBlock Text="Security only  (recommended)" FontSize="14" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/>
                  <TextBlock Text="Security fixes install after 4 days, big feature updates wait a year and drivers are not replaced by Windows Update. No surprise changes in the middle of the season." Foreground="{DynamicResource Txt2}" TextWrapping="Wrap" Margin="0,4,0,0"/>
                </StackPanel>
                <Button x:Name="BtnUpdSecurity" Grid.Column="1" Content="Use this" Style="{StaticResource Primary}" VerticalAlignment="Center" Margin="16,0,0,0"/>
              </Grid>
            </Border>
            <Border Style="{StaticResource Card}" Padding="18" Margin="0,0,0,12">
              <Grid>
                <Grid.ColumnDefinitions>
                  <ColumnDefinition Width="*"/>
                  <ColumnDefinition Width="Auto"/>
                </Grid.ColumnDefinitions>
                <StackPanel>
                  <TextBlock Text="Turn updates off" FontSize="14" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/>
                  <TextBlock Text="Windows never updates on its own and the update services stay off. You get no security fixes unless you update by hand, so use this with care." Foreground="{DynamicResource Txt2}" TextWrapping="Wrap" Margin="0,4,0,0"/>
                </StackPanel>
                <Button x:Name="BtnUpdDisable" Grid.Column="1" Content="Turn off" Style="{StaticResource Ghost}" VerticalAlignment="Center" Margin="16,0,0,0"/>
              </Grid>
            </Border>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageSystem" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0" MaxWidth="900" HorizontalAlignment="Left">
            <TextBlock Text="System" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Device type and recovery." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <TextBlock Text="This device" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <TextBlock x:Name="TxtDevice" FontSize="22" FontWeight="SemiBold" Foreground="{DynamicResource Txt}" Margin="0,8,0,4"/>
            <TextBlock Text="shoy fits the power plan, network tuning and service list to the device. Switch it here if the detection is wrong." FontSize="12" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap"/>
            <StackPanel Orientation="Horizontal" Margin="0,12,0,26">
              <Button x:Name="BtnDevAuto" Content="Auto" Style="{StaticResource Primary}" Margin="0,0,8,0"/>
              <Button x:Name="BtnDevPC" Content="PC" Style="{StaticResource Ghost}" Margin="0,0,8,0"/>
              <Button x:Name="BtnDevLaptop" Content="Laptop" Style="{StaticResource Ghost}"/>
            </StackPanel>
            <Border Style="{StaticResource Card}" Padding="22,18" Margin="0,8,0,20">
              <StackPanel>
                <TextBlock Text="Recovery" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
                <TextBlock Text="Restore changes made by shoy. Existing backups are used where available." FontSize="12" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,2,0,10"/>
                <WrapPanel>
                  <Button x:Name="BtnRestoreAll" Content="Restore services, tasks and startup" Style="{StaticResource Ghost}" Margin="0,0,10,10"/>
                  <Button x:Name="BtnSysRestore" Content="Open System Restore" Style="{StaticResource Ghost}" Margin="0,0,10,10"/>
                  <Button x:Name="BtnOpenBackup" Content="Open backup folder" Style="{StaticResource Ghost}" Margin="0,0,10,10"/>
                </WrapPanel>
              </StackPanel>
            </Border>

          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageStorage" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0" MaxWidth="1000" HorizontalAlignment="Left">
            <TextBlock Text="Storage" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Drive usage and installed applications. Uninstall uses each app's registered Windows uninstaller." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,18"/>
            <TextBlock Text="Drives" FontSize="17" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <StackPanel x:Name="StorageDriveHost" Margin="0,8,0,22"/>
            <Grid Margin="0,0,0,8">
              <Grid.ColumnDefinitions><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
              <StackPanel>
                <TextBlock Text="Installed applications" FontSize="17" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
                <TextBlock x:Name="TxtStorageSummary" Text="Not scanned yet" FontSize="11" Foreground="{DynamicResource Txt3}" Margin="0,3,0,0"/>
              </StackPanel>
              <StackPanel Grid.Column="1" Orientation="Horizontal" VerticalAlignment="Center">
                <Button x:Name="BtnOpenApps" Content="Windows app settings" Style="{StaticResource Ghost}" Margin="0,0,8,0" VerticalAlignment="Center"/>
                <Button x:Name="BtnStorageScan" Content="Rescan" Style="{StaticResource Primary}" VerticalAlignment="Center"/>
              </StackPanel>
            </Grid>
            <TextBox x:Name="TxtStorageFilter" Height="34" Padding="9,5" FontSize="12" Foreground="{DynamicResource Txt}" Background="{DynamicResource Panel2}" BorderBrush="{DynamicResource Line}" Margin="0,0,0,8" ToolTip="Filter installed applications"/>
            <StackPanel Orientation="Horizontal" Margin="0,0,0,8">
              <TextBlock Text="Sort:" Foreground="{DynamicResource Txt3}" VerticalAlignment="Center" Margin="0,0,8,0"/>
              <ComboBox x:Name="CmbStorageSort" Width="180" SelectedIndex="0"><ComboBoxItem Content="Largest first"/><ComboBoxItem Content="Smallest first"/><ComboBoxItem Content="Name A–Z"/></ComboBox>
              <TextBlock Text="Sizes are Windows estimates and may be unavailable for some apps." Foreground="{DynamicResource Txt3}" FontSize="10" VerticalAlignment="Center" Margin="12,0,0,0"/>
            </StackPanel>
            <StackPanel x:Name="StorageAppsHost"/>
          </StackPanel>
        </ScrollViewer>
        <ScrollViewer x:Name="PageSettings" Visibility="Collapsed" VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Disabled">
          <StackPanel Margin="0,0,10,0" MaxWidth="900" HorizontalAlignment="Left">
            <TextBlock Text="Settings" FontSize="26" FontWeight="Bold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Look of the window. Saved automatically." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,16"/>
            <TextBlock Visibility="Collapsed" Text="Wallpaper" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <CheckBox Visibility="Collapsed" x:Name="ChkWallpaper" Margin="0,0,0,10">
              <StackPanel>
                <TextBlock Text="Show the wallpaper image" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/>
                <TextBlock Text="Off = a clean background where the accent color stands out most. Pure Black always hides the image." FontSize="12" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,2,0,0"/>
              </StackPanel>
            </CheckBox>
            <TextBlock Text="Choose an image file from your PC. It is applied inside shoy and remembered for next launch." Visibility="Collapsed" FontSize="12" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,3,0,8"/>
            <WrapPanel Margin="0,0,0,22" Visibility="Collapsed">
              <Button x:Name="BtnWallCustom" Content="Choose image file..." Style="{StaticResource Primary}" Margin="0,0,8,8"/>
              <Button x:Name="BtnWallDefault" Content="Reset wallpaper" Style="{StaticResource Ghost}" Margin="0,0,8,8"/>
            </WrapPanel>
            <TextBlock Text="Color scheme" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <WrapPanel x:Name="ThemeHost" Margin="0,12,0,14"/>
            <TextBlock Text="Any color you like" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Pick the accent color from the color wheel or type a hex code, for example #FFFFFF (white), #808080 (gray) or #000000 (black)." FontSize="12" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,2,0,8"/>
            <WrapPanel Margin="0,0,0,14">
              <Button x:Name="BtnAccentPick" Content="Pick color..." Style="{StaticResource Primary}" Margin="0,0,8,6"/>
              <TextBox x:Name="TxtAccentHex" Width="110" Text="#7000FF" VerticalAlignment="Center" Margin="0,0,8,6"/>
              <Button x:Name="BtnAccentApply" Content="Apply code" Style="{StaticResource Ghost}" Margin="0,0,8,6"/>
            </WrapPanel>
            <TextBlock Text="Background" FontSize="13" FontWeight="SemiBold" Foreground="{DynamicResource Txt}"/>
            <TextBlock Text="Dark, pure black, gray or light. Works with every accent color." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,8"/>
            <WrapPanel x:Name="ModeHost" Margin="0,0,0,26"/>
            <TextBlock Text="Animations" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <CheckBox x:Name="ChkAnim" Margin="0,12,0,26">
              <StackPanel>
                <TextBlock Text="Page transitions, start-up intro and animated background" FontWeight="SemiBold" TextWrapping="Wrap"/>
                <TextBlock Text="Turn this off on slow PCs. Switches and buttons keep their short hover animations." FontSize="12" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,2,0,0"/>
              </StackPanel>
            </CheckBox>
            <TextBlock Text="Game Boost" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <CheckBox x:Name="ChkAutoBoost" Margin="0,12,0,8">
              <StackPanel>
                <TextBlock Text="Turn Game Boost on when shoy starts" FontWeight="SemiBold" TextWrapping="Wrap"/>
                <TextBlock Text="Leave shoy open (or minimised) while you play and every game it knows gets high priority." FontSize="12" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,2,0,0"/>
              </StackPanel>
            </CheckBox>
            <TextBlock Text="Shortcuts: Ctrl+1 to Ctrl+9 switch pages (Dashboard, Checkup, Specs, Input, Tweaks, Tuning, Debloat, Processes, Config). Ctrl+B turns Game Boost on or off." FontSize="12" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,0,0,26"/>
            <TextBlock Text="Live helpers" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <CheckBox x:Name="ChkTimer" Tag="timer" Margin="0,12,0,8">
              <StackPanel>
                <TextBlock Text="Hold a 0.5 ms system timer while shoy is open" FontWeight="SemiBold" TextWrapping="Wrap"/>
                <TextBlock Text="Windows normally ticks every 15.6 ms. A faster timer makes frame pacing and waits more precise. Costs a little power." FontSize="12" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,2,0,0"/>
              </StackPanel>
            </CheckBox>
            <CheckBox x:Name="ChkStandby" Tag="standby" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock Text="Clean the standby RAM list when free RAM drops below 1 GB" FontWeight="SemiBold" TextWrapping="Wrap"/>
                <TextBlock Text="Checked every 10 seconds, at most once every 30 seconds. Cached files are dropped and Windows refills the cache later." FontSize="12" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,2,0,0"/>
              </StackPanel>
            </CheckBox>
            <CheckBox x:Name="ChkSmartBg" Tag="smartbg" Margin="0,0,0,8">
              <StackPanel>
                <TextBlock Text="Smart background debloat (Chrome, Edge, Spotify)" FontWeight="SemiBold" TextWrapping="Wrap"/>
                <TextBlock Text="When one of them has been out of focus for 30 seconds, shoy lowers its priority, turns on efficiency mode (EcoQoS) and trims its RAM. It goes back to normal when you return to it. Discord is left alone on purpose, its voice thread cannot be told apart from outside." FontSize="12" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,2,0,0"/>
              </StackPanel>
            </CheckBox>
            <CheckBox x:Name="ChkAggr" Tag="aggr" Margin="0,0,0,26">
              <StackPanel>
                <TextBlock Text="Aggressive Game Boost (closes helper programs while a game runs)" FontWeight="SemiBold" TextWrapping="Wrap"/>
                <TextBlock Text="Works together with Game Boost on the Dashboard. Closes browsers, launcher web helpers, RGB software, cloud sync and updaters. Windows, drivers, anti-cheat, the game and Discord are protected." FontSize="12" TextWrapping="Wrap" Foreground="{DynamicResource Txt2}" Margin="0,2,0,0"/>
              </StackPanel>
            </CheckBox>
            <TextBlock Text="Window transparency" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <TextBlock Text="Makes the window see-through. 100 percent is solid and fastest. Any other value is applied the next time you start shoy (see-through windows are slower)." FontSize="12" Foreground="{DynamicResource Txt3}" Margin="0,2,0,0"/>
            <WrapPanel x:Name="OpacityHost" Margin="0,12,0,26"/>
            <TextBlock Text="Shortcut and icon" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <TextBlock Text="Creates a shoy icon on the desktop and in the Start menu. It starts as administrator without a black window. For the Start screen: right click it in the Start menu and choose Pin to Start." FontSize="12" Foreground="{DynamicResource Txt3}" TextWrapping="Wrap" Margin="0,2,0,0"/>
            <Button x:Name="BtnShortcut" Content="Create shortcuts" Style="{StaticResource Primary}" HorizontalAlignment="Left" Margin="0,12,0,26"/>
            <TextBlock Text="About" FontSize="15" FontWeight="SemiBold" Foreground="{DynamicResource Acc3}"/>
            <TextBlock x:Name="TxtAbout" Foreground="{DynamicResource Txt2}" TextWrapping="Wrap" Margin="0,8,0,0"/>
          </StackPanel>
        </ScrollViewer>
        </Grid>

        <Border x:Name="Toast" Grid.Row="1" Grid.Column="1" HorizontalAlignment="Right" VerticalAlignment="Bottom" Margin="0,0,30,26" MaxWidth="440" Opacity="0" IsHitTestVisible="False" Background="{DynamicResource PanelHi}" BorderBrush="{DynamicResource Acc}" BorderThickness="1" CornerRadius="11" Padding="14,10">
          <StackPanel Orientation="Horizontal">
            <Ellipse Width="8" Height="8" Fill="{DynamicResource Acc2}" VerticalAlignment="Center" Margin="0,0,10,0"/>
            <TextBlock x:Name="ToastText" Foreground="{DynamicResource Txt}" FontWeight="SemiBold" TextWrapping="Wrap"/>
          </StackPanel>
        </Border>

        <Border x:Name="LogPanel" Grid.Row="2" Grid.ColumnSpan="2" Height="130" Background="{DynamicResource Panel2}" BorderBrush="{DynamicResource Line}" BorderThickness="1" CornerRadius="12" Margin="12,0,12,12" Padding="12,8,12,10">
          <Grid>
            <Grid.RowDefinitions>
              <RowDefinition Height="Auto"/>
              <RowDefinition Height="*"/>
            </Grid.RowDefinitions>
            <DockPanel Margin="0,0,0,6">
              <Button x:Name="BtnClearLog" Content="Clear" Style="{StaticResource Ghost}" DockPanel.Dock="Right" Padding="10,2" FontSize="11"/>
              <TextBlock Text="Log" Foreground="{DynamicResource Txt3}" FontSize="12" VerticalAlignment="Center"/>
            </DockPanel>
            <TextBox x:Name="LogBox" Grid.Row="1" IsReadOnly="True" FontFamily="Consolas" FontSize="12" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto" Foreground="{DynamicResource Acc3}" Padding="8,4"/>
          </Grid>
        </Border>
      </Grid>
      <Border x:Name="Splash" Background="{DynamicResource Bg}" CornerRadius="__RSPLASH__" Margin="1">
        <Grid>
          <TextBlock x:Name="StreamL" FontFamily="Consolas" FontSize="11" LineHeight="15" Foreground="{DynamicResource Acc2}" Opacity="0.28" HorizontalAlignment="Left" VerticalAlignment="Stretch" Margin="26,18,0,18" IsHitTestVisible="False"/>
          <TextBlock x:Name="StreamR" FontFamily="Consolas" FontSize="11" LineHeight="15" Foreground="#E11D48" Opacity="0.28" HorizontalAlignment="Right" VerticalAlignment="Stretch" Margin="0,18,26,18" IsHitTestVisible="False"/>
          <StackPanel x:Name="SplashStack" HorizontalAlignment="Center" VerticalAlignment="Center">
            <StackPanel.RenderTransform>
              <TranslateTransform X="0"/>
            </StackPanel.RenderTransform>
            <Viewbox Width="230" Height="230" HorizontalAlignment="Center">
          <Grid x:Name="SplashLogo" Width="150" Height="150" HorizontalAlignment="Center" Opacity="0" RenderTransformOrigin="0.5,0.5">
            <Ellipse x:Name="EyeWave1" Stroke="#E11D48" StrokeThickness="2.5" Margin="12" Opacity="0" RenderTransformOrigin="0.5,0.5">
              <Ellipse.RenderTransform>
                <ScaleTransform ScaleX="1" ScaleY="1"/>
              </Ellipse.RenderTransform>
            </Ellipse>
            <Ellipse x:Name="EyeWave2" Stroke="#22D3EE" StrokeThickness="2.5" Margin="12" Opacity="0" RenderTransformOrigin="0.5,0.5">
              <Ellipse.RenderTransform>
                <ScaleTransform ScaleX="1" ScaleY="1"/>
              </Ellipse.RenderTransform>
            </Ellipse>
            <Ellipse x:Name="EyeWave3" Stroke="#E11D48" StrokeThickness="2.5" Margin="12" Opacity="0" RenderTransformOrigin="0.5,0.5">
              <Ellipse.RenderTransform>
                <ScaleTransform ScaleX="1" ScaleY="1"/>
              </Ellipse.RenderTransform>
            </Ellipse>
            <Ellipse x:Name="EyeGlow" Fill="#E11D48" Opacity="0.45" Margin="20">
              <Ellipse.Effect>
                <BlurEffect Radius="34"/>
              </Ellipse.Effect>
            </Ellipse>
            <Ellipse x:Name="EyeRing" Stroke="{DynamicResource Acc2}" StrokeThickness="2" StrokeDashArray="5 4" Margin="2" RenderTransformOrigin="0.5,0.5">
              <Ellipse.RenderTransform>
                <RotateTransform Angle="0"/>
              </Ellipse.RenderTransform>
            </Ellipse>
            <Ellipse Margin="13" Stroke="#33FFFFFF" StrokeThickness="1"/>
            <Ellipse Margin="19" Stroke="#14000A" StrokeThickness="3">
              <Ellipse.Fill>
                <RadialGradientBrush>
                  <GradientStop Color="#FF4D6D" Offset="0"/>
                  <GradientStop Color="#D01236" Offset="0.55"/>
                  <GradientStop Color="#6B0A1F" Offset="1"/>
                </RadialGradientBrush>
              </Ellipse.Fill>
            </Ellipse>
            <Canvas x:Name="EyeBlades" Width="150" Height="150" RenderTransformOrigin="0.5,0.5">
              <Canvas.RenderTransform>
                <RotateTransform Angle="0"/>
              </Canvas.RenderTransform>
              <Ellipse Canvas.Left="45" Canvas.Top="45" Width="60" Height="60" Stroke="#0A0A10" StrokeThickness="2"/>
              <Path Data="M75,26 L87,52 L75,61 L63,52 Z" Fill="#0A0A10"/>
              <Path Data="M75,26 L87,52 L75,61 L63,52 Z" Fill="#0A0A10">
                <Path.RenderTransform>
                  <RotateTransform Angle="120" CenterX="75" CenterY="75"/>
                </Path.RenderTransform>
              </Path>
              <Path Data="M75,26 L87,52 L75,61 L63,52 Z" Fill="#0A0A10">
                <Path.RenderTransform>
                  <RotateTransform Angle="240" CenterX="75" CenterY="75"/>
                </Path.RenderTransform>
              </Path>
            </Canvas>
            <Ellipse Width="24" Height="24" Fill="#0A0A10" Stroke="#22D3EE" StrokeThickness="1.5"/>
            <Rectangle x:Name="EyeScan" Height="2" VerticalAlignment="Top" Margin="24,0,24,0" Fill="#22D3EE" Opacity="0.9">
              <Rectangle.RenderTransform>
                <TranslateTransform Y="24"/>
              </Rectangle.RenderTransform>
              <Rectangle.Effect>
                <BlurEffect Radius="1.5"/>
              </Rectangle.Effect>
            </Rectangle>
          </Grid>
            </Viewbox>
          <TextBlock x:Name="SplashTitle" Text="" FontSize="38" FontWeight="Black" FontStyle="Italic" Foreground="{DynamicResource Txt}" HorizontalAlignment="Center" Margin="0,16,0,0" MinHeight="40"/>
          <TextBlock x:Name="SplashSub" Text="scanning your system ..." FontSize="12" Foreground="{DynamicResource Txt3}" HorizontalAlignment="Center" Margin="0,2,0,0" Opacity="0"/>
          <StackPanel x:Name="SplashLog" HorizontalAlignment="Center" Margin="0,14,0,0" MinHeight="150" Width="460"/>
          <Border Width="190" Height="3" CornerRadius="2" Background="{DynamicResource PanelHi}" ClipToBounds="True" Margin="0,14,0,0">
            <Border x:Name="SplashBar" Width="70" CornerRadius="2" Background="{DynamicResource Acc2}" HorizontalAlignment="Left"/>
          </Border>
          </StackPanel>
          <Border x:Name="SplashFlash" Background="#FFFFFF" Opacity="0" IsHitTestVisible="False"/>
        </Grid>
      </Border>
    </Grid>
  </Border>
</Window>
'@

$script:SettingsFile = ($script:Root + '\settings.json')
$script:Settings     = @{ theme = 'purple'; accent = '#7000FF'; mode = 'dark'; opacity = 100; anim = $true; autoboost = $false; timer = $false; standby = $false; smartbg = $false; aggr = $false; navmore = $false; wallpaper = $true }
$script:Themes       = [ordered]@{ purple = 266; violet = 288; blue = 214; ice = 190; teal = 172; emerald = 152; lime = 92; amber = 38; orange = 20; crimson = 350; pink = 316 }
$script:Neutrals     = [ordered]@{ black = @('#FFFFFF', 'black'); graphite = @('#B4B4B4', 'gray'); white = @('#1A1A1A', 'light'); silver = @('#D0D0D0', 'dark') }
$script:Page         = 'Dash'
$script:CpuName      = ''

function Show-Fatal {
    param([string]$Text)
    try { Add-Content -LiteralPath ($script:Root + '\error.log') -Value ('[{0}] {1}' -f (Get-Date), $Text) } catch { }
    try { [void][System.Windows.MessageBox]::Show($Text, 'shoy', 'OK', 'Error') } catch { }
}

$script:PerfSrc = @'
using System;
using System.Runtime.InteropServices;
public static class ShoyPerf {
    [DllImport("kernel32.dll")] static extern bool GetSystemTimes(out long idle, out long kernel, out long user);
    [StructLayout(LayoutKind.Sequential)]
    struct MEMSTAT {
        public uint dwLength; public uint dwMemoryLoad;
        public ulong ullTotalPhys; public ulong ullAvailPhys;
        public ulong ullTotalPageFile; public ulong ullAvailPageFile;
        public ulong ullTotalVirtual; public ulong ullAvailVirtual; public ulong ullAvailExtendedVirtual;
    }
    [DllImport("kernel32.dll")] static extern bool GlobalMemoryStatusEx(ref MEMSTAT m);
    [DllImport("psapi.dll")] static extern bool EnumProcesses(uint[] pids, uint cb, out uint needed);
    [DllImport("dwmapi.dll")] static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int val, int size);
    static long pi, pk, pu;
    static bool has;
    public static int Cpu() {
        long i, k, u;
        if (!GetSystemTimes(out i, out k, out u)) return 0;
        int r = 0;
        if (has) {
            long di = i - pi, dk = k - pk, du = u - pu, tot = dk + du;
            if (tot > 0) r = (int)(100L * (tot - di) / tot);
        }
        pi = i; pk = k; pu = u; has = true;
        if (r < 0) r = 0;
        if (r > 100) r = 100;
        return r;
    }
    public static double[] Mem() {
        MEMSTAT m = new MEMSTAT();
        m.dwLength = (uint)Marshal.SizeOf(typeof(MEMSTAT));
        if (!GlobalMemoryStatusEx(ref m)) return new double[] { 0, 0, 0 };
        double total = m.ullTotalPhys / 1073741824.0;
        double used = (m.ullTotalPhys - m.ullAvailPhys) / 1073741824.0;
        return new double[] { total, used, 100.0 * used / total };
    }
    public static int ProcCount() {
        uint[] a = new uint[8192];
        uint need;
        if (!EnumProcesses(a, (uint)(a.Length * 4), out need)) return 0;
        return (int)(need / 4);
    }
    public static void Round(IntPtr h) { int v = 2; DwmSetWindowAttribute(h, 33, ref v, 4); }
    public static void NoBorder(IntPtr h) { int v = unchecked((int)0xFFFFFFFE); DwmSetWindowAttribute(h, 34, ref v, 4); }
}
'@

# Fast native readings (no WMI, no Get-Process): they keep the window smooth.
$script:PerfOk = $false
try {
    if (-not ('ShoyPerf' -as [type])) { Add-Type -TypeDefinition $script:PerfSrc -ErrorAction Stop }
    [void][ShoyPerf]::Cpu()
    $script:PerfOk = $true
} catch { }

$script:SysSrc = @'
using System;
using System.Runtime.InteropServices;
public static class ShoySys {
    [DllImport("ntdll.dll")] static extern int NtQueryTimerResolution(out uint min, out uint max, out uint cur);
    [DllImport("ntdll.dll")] static extern int NtSetTimerResolution(uint desired, bool set, out uint cur);
    [DllImport("kernel32.dll")] static extern bool SetProcessWorkingSetSize(IntPtr proc, IntPtr min, IntPtr max);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    public static void TrimSelf() { SetProcessWorkingSetSize(GetCurrentProcess(), (IntPtr)(-1), (IntPtr)(-1)); }
    static uint want;
    public static double[] Timer() {
        uint mn, mx, cu;
        if (NtQueryTimerResolution(out mn, out mx, out cu) != 0) return new double[] { 0, 0, 0 };
        return new double[] { mn / 10000.0, mx / 10000.0, cu / 10000.0 };
    }
    public static double SetTimer(double ms) {
        uint cu;
        want = (uint)(ms * 10000.0);
        NtSetTimerResolution(want, true, out cu);
        return cu / 10000.0;
    }
    public static void ReleaseTimer() {
        uint cu;
        if (want != 0) { NtSetTimerResolution(want, false, out cu); want = 0; }
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct DEVMODE {
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmDeviceName;
        public short dmSpecVersion; public short dmDriverVersion; public short dmSize; public short dmDriverExtra;
        public int dmFields;
        public int dmPositionX; public int dmPositionY; public int dmDisplayOrientation; public int dmDisplayFixedOutput;
        public short dmColor; public short dmDuplex; public short dmYResolution; public short dmTTOption; public short dmCollate;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string dmFormName;
        public short dmLogPixels;
        public int dmBitsPerPel; public int dmPelsWidth; public int dmPelsHeight; public int dmDisplayFlags; public int dmDisplayFrequency;
        public int dmICMMethod; public int dmICMIntent; public int dmMediaType; public int dmDitherType;
        public int dmReserved1; public int dmReserved2; public int dmPanningWidth; public int dmPanningHeight;
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern bool EnumDisplaySettingsW(string dev, int mode, ref DEVMODE dm);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int ChangeDisplaySettingsW(ref DEVMODE dm, int flags);
    static DEVMODE NewDm() {
        DEVMODE d = new DEVMODE();
        d.dmSize = (short)Marshal.SizeOf(typeof(DEVMODE));
        return d;
    }
    // { current Hz, highest Hz at the current size, width, height }
    public static int[] Display() {
        DEVMODE cur = NewDm();
        if (!EnumDisplaySettingsW(null, -1, ref cur)) return new int[] { 0, 0, 0, 0 };
        int max = cur.dmDisplayFrequency;
        for (int i = 0; i < 600; i++) {
            DEVMODE m = NewDm();
            if (!EnumDisplaySettingsW(null, i, ref m)) break;
            if (m.dmPelsWidth == cur.dmPelsWidth && m.dmPelsHeight == cur.dmPelsHeight && m.dmBitsPerPel == cur.dmBitsPerPel && m.dmDisplayFrequency > max) max = m.dmDisplayFrequency;
        }
        return new int[] { cur.dmDisplayFrequency, max, cur.dmPelsWidth, cur.dmPelsHeight };
    }
    // returns the new Hz, the old Hz if nothing to do, or -1 if Windows refused
    public static int SetMaxRefresh() {
        DEVMODE cur = NewDm();
        if (!EnumDisplaySettingsW(null, -1, ref cur)) return -1;
        DEVMODE best = cur;
        int max = cur.dmDisplayFrequency;
        for (int i = 0; i < 600; i++) {
            DEVMODE m = NewDm();
            if (!EnumDisplaySettingsW(null, i, ref m)) break;
            if (m.dmPelsWidth == cur.dmPelsWidth && m.dmPelsHeight == cur.dmPelsHeight && m.dmBitsPerPel == cur.dmBitsPerPel && m.dmDisplayFrequency > max) { max = m.dmDisplayFrequency; best = m; }
        }
        if (max <= cur.dmDisplayFrequency) return cur.dmDisplayFrequency;
        if (ChangeDisplaySettingsW(ref best, 1) != 0) return -1;
        return max;
    }
}
'@

# Timer resolution and screen refresh rate (kept apart from the fast stats on purpose)
$script:SysOk = $false
$script:SysTried = $false
function Test-SysOk {
    if (-not $script:SysTried) {
        $script:SysTried = $true
        try {
            if (-not ('ShoySys' -as [type])) { Add-Type -TypeDefinition $script:SysSrc -ErrorAction Stop }
            $script:SysOk = $true
        } catch { }
    }
    return $script:SysOk
}

# Xbox-compatible controller (XInput) for the controller test on the Input page, compiled on first use
$script:PadSrc = @'
using System;
using System.Runtime.InteropServices;
public static class ShoyPad {
    [StructLayout(LayoutKind.Sequential)]
    struct GAMEPAD {
        public ushort wButtons; public byte bLeftTrigger; public byte bRightTrigger;
        public short sThumbLX; public short sThumbLY; public short sThumbRX; public short sThumbRY;
    }
    [StructLayout(LayoutKind.Sequential)]
    struct STATE { public uint dwPacketNumber; public GAMEPAD Gamepad; }
    [DllImport("xinput1_4.dll", EntryPoint = "XInputGetState")] static extern uint GetState14(uint idx, out STATE s);
    [DllImport("xinput9_1_0.dll", EntryPoint = "XInputGetState")] static extern uint GetState910(uint idx, out STATE s);
    static int mode = 0;
    // { connected(1/0/-1 no xinput), buttons, left trigger, right trigger, lx, ly, rx, ry, packet }
    public static int[] Get(int index) {
        STATE s;
        uint r = 0;
        if (mode == 0) {
            try { r = GetState14(0, out s); mode = 1; }
            catch (Exception) {
                try { r = GetState910(0, out s); mode = 2; }
                catch (Exception) { mode = -1; }
            }
        }
        if (mode < 0) return new int[] { -1, 0, 0, 0, 0, 0, 0, 0, 0 };
        if (mode == 1) r = GetState14((uint)index, out s); else r = GetState910((uint)index, out s);
        if (r != 0) return new int[] { 0, 0, 0, 0, 0, 0, 0, 0, 0 };
        return new int[] { 1, s.Gamepad.wButtons, s.Gamepad.bLeftTrigger, s.Gamepad.bRightTrigger,
            s.Gamepad.sThumbLX, s.Gamepad.sThumbLY, s.Gamepad.sThumbRX, s.Gamepad.sThumbRY, (int)s.dwPacketNumber };
    }
}
'@
$script:PadOk = $false
$script:PadTried = $false
function Test-PadOk {
    if (-not $script:PadTried) {
        $script:PadTried = $true
        try {
            if (-not ('ShoyPad' -as [type])) { Add-Type -TypeDefinition $script:PadSrc -ErrorAction Stop }
            $script:PadOk = $true
        } catch { }
    }
    return $script:PadOk
}

# A see-through window (AllowsTransparency) is drawn by the CPU and is slow. It is only used when the
# transparency setting is below 100 percent. Otherwise the window is solid and drawn by the graphics card.
$script:Layered = $false
try {
    $sf = ($script:Root + '\settings.json')
    if (Test-Path -LiteralPath $sf) {
        $sj = Get-Content -LiteralPath $sf -Raw | ConvertFrom-Json
        if ($sj.opacity -and ([int]$sj.opacity -lt 100)) { $script:Layered = $true }
    }
} catch { }

function Get-XamlText {
    param([bool]$Layered)
    $t = $xaml
    if ($Layered) {
        $t = $t.Replace('__TRANSP__', 'True').Replace('__WINBG__', 'Transparent').Replace('__RESIZE__', 'CanResizeWithGrip').Replace('__CHROME__', '').Replace('__RROOT__', '12').Replace('__RSPLASH__', '11')
    } else {
        $chrome = '<shell:WindowChrome.WindowChrome><shell:WindowChrome CaptionHeight="0" ResizeBorderThickness="7" GlassFrameThickness="0" CornerRadius="0" UseAeroCaptionButtons="False"/></shell:WindowChrome.WindowChrome>'
        $t = $t.Replace('__TRANSP__', 'False').Replace('__WINBG__', '{DynamicResource Bg}').Replace('__RESIZE__', 'CanResize').Replace('__CHROME__', $chrome).Replace('__RROOT__', '0').Replace('__RSPLASH__', '0')
    }
    return $t
}

$script:Window = $null
$modes = @()
if (-not $script:Layered) { $modes += $false }
$modes += $true
$loadError = ''
foreach ($m in $modes) {
    try {
        [xml]$xamlDoc = (Get-XamlText $m)
        $xmlReader = New-Object System.Xml.XmlNodeReader $xamlDoc
        $script:Window = [System.Windows.Markup.XamlReader]::Load($xmlReader)
        $script:Layered = $m
        break
    } catch {
        $loadError = $_.Exception.Message
        $script:Window = $null
    }
}
if (-not $script:Window) {
    Show-Fatal ('The window could not be built:' + "`r`n" + $loadError)
    return
}
try {
    $wallpaperFile = Join-Path (Split-Path -Parent $script:SelfPath) 'shoy_background.jpg'
    if ($false) {
        $bitmap = New-Object System.Windows.Media.Imaging.BitmapImage
        $bitmap.BeginInit()
        $bitmap.DecodePixelWidth = 1600
        $bitmap.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bitmap.UriSource = New-Object System.Uri($wallpaperFile)
        $bitmap.EndInit()
        $bitmap.Freeze()
        $script:Window.FindName('Wallpaper').Source = $bitmap
    }
} catch { }
try {
    $savedWall = Join-Path $script:Root 'wallpaper.path'
    if ($false) {
        $customWall = (Get-Content -LiteralPath $savedWall -Raw -ErrorAction Stop).Trim()
        if ($customWall -and (Test-Path -LiteralPath $customWall)) {
            $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
            $bmp.BeginInit(); $bmp.DecodePixelWidth = 1600; $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
            $bmp.UriSource = New-Object System.Uri((Resolve-Path -LiteralPath $customWall).Path)
            $bmp.EndInit(); $bmp.Freeze()
            $script:Window.FindName('Wallpaper').Source = $bmp
        }
    }
} catch { }
try {
    $icoFile = Join-Path (Split-Path -Parent $script:SelfPath) 'shoy.ico'
    if (Test-Path -LiteralPath $icoFile) { $script:Window.Icon = [System.Windows.Media.Imaging.BitmapFrame]::Create((New-Object System.Uri($icoFile))) }
} catch { }
try {
    $wa = [System.Windows.SystemParameters]::WorkArea
    if ($script:Window.Height -gt ($wa.Height - 16)) { $script:Window.Height = [Math]::Max(600, $wa.Height - 16) }
    if ($script:Window.Width -gt ($wa.Width - 16)) { $script:Window.Width = [Math]::Max(980, $wa.Width - 16) }
} catch { }

# ---------------------------------------------------------------------------
#  UI helpers and theme
# ---------------------------------------------------------------------------
function Get-Ui {
    param([string]$Name)
    return $script:Window.FindName($Name)
}

$script:BC = New-Object System.Windows.Media.BrushConverter
function New-Brush {
    param([string]$Hex)
    return $script:BC.ConvertFromString($Hex)
}

function ConvertFrom-Hsl {
    param([double]$H, [double]$S, [double]$L, [double]$A = 1.0)
    $H = (($H % 360) + 360) % 360
    $c = (1 - [Math]::Abs(2 * $L - 1)) * $S
    $x = $c * (1 - [Math]::Abs((($H / 60) % 2) - 1))
    $m = $L - $c / 2
    $r = 0.0; $g = 0.0; $b = 0.0
    $sector = [int][Math]::Floor($H / 60)
    if     ($sector -eq 0) { $r = $c; $g = $x }
    elseif ($sector -eq 1) { $r = $x; $g = $c }
    elseif ($sector -eq 2) { $g = $c; $b = $x }
    elseif ($sector -eq 3) { $g = $x; $b = $c }
    elseif ($sector -eq 4) { $r = $x; $b = $c }
    else                   { $r = $c; $b = $x }
    $to = { param($v) [byte][Math]::Max(0, [Math]::Min(255, [Math]::Round(($v + $m) * 255))) }
    return [System.Windows.Media.Color]::FromArgb([byte][Math]::Round($A * 255), (& $to $r), (& $to $g), (& $to $b))
}

function New-HslBrush {
    param([double]$H, [double]$S, [double]$L, [double]$A = 1.0)
    $brush = New-Object System.Windows.Media.SolidColorBrush (ConvertFrom-Hsl $H $S $L $A)
    $brush.Freeze()
    return $brush
}

function Set-ThemeBrush {
    param([string]$Key, $Brush)
    $res = $script:Window.Resources
    if ($res.Contains($Key)) { $res.Remove($Key) }
    $res.Add($Key, [System.Windows.Media.Brush]$Brush)
}

function ConvertTo-Hsl {
    param([System.Windows.Media.Color]$C)
    $r = $C.R / 255.0; $g = $C.G / 255.0; $b = $C.B / 255.0
    $mx = [Math]::Max($r, [Math]::Max($g, $b)); $mn = [Math]::Min($r, [Math]::Min($g, $b))
    $l = ($mx + $mn) / 2.0
    $d = $mx - $mn
    $h = 0.0; $s = 0.0
    if ($d -gt 0.00001) {
        $s = $d / [Math]::Max(0.0001, (1.0 - [Math]::Abs(2.0 * $l - 1.0)))
        if ($mx -eq $r) { $h = 60.0 * ((($g - $b) / $d) % 6.0) }
        elseif ($mx -eq $g) { $h = 60.0 * ((($b - $r) / $d) + 2.0) }
        else { $h = 60.0 * ((($r - $g) / $d) + 4.0) }
        if ($h -lt 0) { $h += 360.0 }
    }
    return @{ H = $h; S = [Math]::Min(1.0, $s); L = $l }
}

function ConvertTo-HexColor {
    param([System.Windows.Media.Color]$C)
    return ('#{0:X2}{1:X2}{2:X2}' -f $C.R, $C.G, $C.B)
}

function Set-ThemeColors {
    $c = $null
    try { $c = [System.Windows.Media.ColorConverter]::ConvertFromString([string]$script:Settings.accent) } catch { }
    if ($null -eq $c) { $script:Settings.accent = '#7000FF'; $c = [System.Windows.Media.ColorConverter]::ConvertFromString('#7000FF') }
    $hsl = ConvertTo-Hsl $c
    $h = [double]$hsl.H; $s = [double]$hsl.S; $l = [double]$hsl.L
    $mode = [string]$script:Settings.mode
    $nh = $h - 16
    $bs = [Math]::Min(0.45, $s * 0.45)
    $light = ($mode -eq 'light')
    if ($mode -eq 'black')    { $bgL = 0.0;   $pL = 0.035; $p2L = 0.02; $hiL = 0.09; $bs = $bs * 0.5; $glowA = 0.14 }
    elseif ($mode -eq 'gray') { $bgL = 0.20;  $pL = 0.26;  $p2L = 0.22; $hiL = 0.32; $bs = $bs * 0.6; $glowA = 0.12 }
    elseif ($light)           { $bgL = 0.955; $pL = 0.99;  $p2L = 0.93; $hiL = 0.87; $bs = $bs * 0.5; $glowA = 0.10 }
    else                      { $bgL = 0.045; $pL = 0.085; $p2L = 0.06; $hiL = 0.14; $glowA = 0.26 }

    Set-ThemeBrush 'Bg' (New-HslBrush $nh $bs $bgL)
    Set-ThemeBrush 'Panel' (New-HslBrush $nh $bs $pL 0.92)
    Set-ThemeBrush 'Panel2' (New-HslBrush $nh $bs $p2L 0.90)
    Set-ThemeBrush 'PanelHi' (New-HslBrush $nh $bs $hiL)
    if ($light) {
        Set-ThemeBrush 'Line' (New-HslBrush 0 0 0 0.12)
        Set-ThemeBrush 'Txt' (New-HslBrush 240 0.10 0.09)
        Set-ThemeBrush 'Txt2' (New-HslBrush 240 0.12 0.18 0.78)
        Set-ThemeBrush 'Txt3' (New-HslBrush 240 0.10 0.30 0.66)
        Set-ThemeBrush 'Veil' (New-HslBrush 0 0 1.0 0.70)
        $la = [Math]::Min($l, 0.45)
        $accC  = ConvertFrom-Hsl $h $s $la
        $acc2C = ConvertFrom-Hsl $h $s ([Math]::Max(0.0, $la - 0.06))
        $acc3C = ConvertFrom-Hsl $h $s ([Math]::Min($la, 0.30))
        $navA = 0.16
    } else {
        Set-ThemeBrush 'Line' (New-HslBrush 0 0 1.0 0.10)
        Set-ThemeBrush 'Txt' (New-HslBrush 0 0 1.0)
        Set-ThemeBrush 'Txt2' (New-HslBrush 0 0 1.0 0.72)
        Set-ThemeBrush 'Txt3' (New-HslBrush 0 0 1.0 0.50)
        if ($mode -eq 'gray') { Set-ThemeBrush 'Veil' (New-HslBrush 0 0 0 0.12) } elseif ($mode -eq 'black') { Set-ThemeBrush 'Veil' (New-HslBrush 0 0 0 0.62) } else { Set-ThemeBrush 'Veil' (New-HslBrush 0 0 0 0.52) }
        $la = [Math]::Max($l, 0.32)
        $accC  = ConvertFrom-Hsl $h $s $la
        $acc2C = ConvertFrom-Hsl $h $s ([Math]::Min(0.92, [Math]::Max($la + 0.15, 0.55)))
        $acc3C = ConvertFrom-Hsl $h ($s * 0.85) 0.80
        $navA = 0.20
    }
    foreach ($pair in @(@('Acc', $accC), @('Acc2', $acc2C), @('Acc3', $acc3C))) {
        $b = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]$pair[1])
        $b.Freeze()
        Set-ThemeBrush ([string]$pair[0]) $b
    }
    $lineC = $accC
    $b = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(70, $lineC.R, $lineC.G, $lineC.B)); $b.Freeze(); Set-ThemeBrush 'Line2' $b
    $b = New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb([byte][Math]::Round($navA * 255), $accC.R, $accC.G, $accC.B)); $b.Freeze(); Set-ThemeBrush 'NavActive' $b
    $lum = (0.2126 * $accC.R + 0.7152 * $accC.G + 0.0722 * $accC.B) / 255.0
    if ($lum -gt 0.6) { Set-ThemeBrush 'AccText' (New-HslBrush 0 0 0.07) } else { Set-ThemeBrush 'AccText' (New-HslBrush 0 0 1.0) }

    foreach ($pair in @(@('GlowA', 0.92, 0.0), @('GlowB', 0.05, 1.0))) {
        $rect = Get-Ui $pair[0]
        if ($rect) {
            $rb = New-Object System.Windows.Media.RadialGradientBrush
            $rb.Center = New-Object System.Windows.Point($pair[1], $pair[2])
            $rb.GradientOrigin = $rb.Center
            $rb.RadiusX = 0.65
            $rb.RadiusY = 0.85
            [void]$rb.GradientStops.Add((New-Object System.Windows.Media.GradientStop (ConvertFrom-Hsl $h $s 0.5 $glowA), 0.0))
            [void]$rb.GradientStops.Add((New-Object System.Windows.Media.GradientStop (ConvertFrom-Hsl $h $s 0.5 0.0), 1.0))
            $rect.Fill = $rb
        }
    }
    foreach ($sw in $script:Swatches) {
        if ([string]$sw.Tag -eq [string]$script:Settings.theme) { $sw.BorderBrush = New-Brush '#FFFFFF' } else { $sw.BorderBrush = New-Brush '#00000000' }
    }
    foreach ($mb in $script:ModeButtons) {
        if ([string]$mb.Tag -eq $mode) { $mb.Style = $script:Window.FindResource('Primary') } else { $mb.Style = $script:Window.FindResource('Ghost') }
    }
    try { (Get-Ui 'TxtAccentHex').Text = [string]$script:Settings.accent } catch { }
    Update-WallpaperLook
}

function Set-Theme {
    param([string]$Name)
    if ($script:Themes.Contains($Name)) {
        $c = ConvertFrom-Hsl ([double]$script:Themes[$Name]) 1.0 0.5
        $script:Settings.accent = (ConvertTo-HexColor $c)
        $script:Settings.theme = $Name
    } elseif ($script:Neutrals.Contains($Name)) {
        $script:Settings.accent = [string]$script:Neutrals[$Name][0]
        $script:Settings.mode = [string]$script:Neutrals[$Name][1]
        $script:Settings.theme = $Name
    } else {
        $script:Settings.theme = 'custom'
    }
    Set-ThemeColors
}

function Set-AccentHex {
    param([string]$Hex)
    $h = ([string]$Hex).Trim()
    if ($h -notmatch '^#?[0-9a-fA-F]{6}$') { Show-Toast 'Use a color code like #FFFFFF'; return }
    if (-not $h.StartsWith('#')) { $h = '#' + $h }
    $script:Settings.accent = $h.ToUpper()
    $script:Settings.theme = 'custom'
    Set-ThemeColors
    Save-Settings
    Start-ThemeFade
}

function Set-ThemeMode {
    param([string]$Mode)
    if (@('dark', 'black', 'gray', 'light') -notcontains $Mode) { return }
    $script:Settings.mode = $Mode
    Set-ThemeColors
    Save-Settings
    Start-ThemeFade
}

function Invoke-ShoyColorDialog {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.ColorDialog
        $dlg.FullOpen = $true
        try { $cc = [System.Windows.Media.ColorConverter]::ConvertFromString([string]$script:Settings.accent); $dlg.Color = [System.Drawing.Color]::FromArgb($cc.R, $cc.G, $cc.B) } catch { }
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
            Set-AccentHex ('#{0:X2}{1:X2}{2:X2}' -f $dlg.Color.R, $dlg.Color.G, $dlg.Color.B)
        }
    } catch { Write-Log ('Color picker unavailable: ' + $_.Exception.Message) }
}

function Set-WindowCorners {
    if ($script:Layered -or (-not $script:PerfOk)) { return }
    try {
        $h = (New-Object System.Windows.Interop.WindowInteropHelper($script:Window)).Handle
        [ShoyPerf]::Round($h)
        [ShoyPerf]::NoBorder($h)
    } catch { }
}

function Set-WindowOpacity {
    param([int]$Percent)
    $p = [Math]::Max(30, [Math]::Min(100, $Percent))
    $changed = ($p -ne [int]$script:Settings.opacity)
    $script:Settings.opacity = $p
    if ($script:Layered) {
        $script:Window.Opacity = ($p / 100.0)
    } elseif ($changed -and ($p -lt 100) -and $script:IntroDone) {
        Show-Toast 'Transparency is applied the next time you start shoy'
    }
    foreach ($b in $script:OpacityButtons) {
        if ([int]$b.Tag -eq $p) { $b.Style = $script:Window.FindResource('Primary') } else { $b.Style = $script:Window.FindResource('Ghost') }
    }
}

function Read-Settings {
    try {
        if (Test-Path -LiteralPath $script:SettingsFile) {
            $j = Get-Content -LiteralPath $script:SettingsFile -Raw | ConvertFrom-Json
            if ($j.theme) { $script:Settings.theme = [string]$j.theme }
            if ($j.accent -and ([string]$j.accent -match '^#[0-9a-fA-F]{6}$')) { $script:Settings.accent = [string]$j.accent }
            elseif ($j.theme -and $script:Themes.Contains([string]$j.theme)) { $script:Settings.accent = (ConvertTo-HexColor (ConvertFrom-Hsl ([double]$script:Themes[[string]$j.theme]) 1.0 0.5)) }
            if ($j.mode -and (@('dark', 'black', 'gray', 'light') -contains [string]$j.mode)) { $script:Settings.mode = [string]$j.mode }
            foreach ($fk in @('timer', 'standby', 'smartbg', 'aggr')) { if ($null -ne $j.$fk) { $script:Settings[$fk] = [bool]$j.$fk } }
            if ($j.opacity) { $script:Settings.opacity = [Math]::Max(30, [Math]::Min(100, [int]$j.opacity)) }
            if ($null -ne $j.anim) { $script:Settings.anim = [bool]$j.anim }
            if ($null -ne $j.autoboost) { $script:Settings.autoboost = [bool]$j.autoboost }
            if ($null -ne $j.navmore) { $script:Settings.navmore = [bool]$j.navmore }
            if ($null -ne $j.wallpaper) { $script:Settings.wallpaper = [bool]$j.wallpaper }
        }
    } catch { }
}

function Save-Settings {
    try {
        $o = [pscustomobject]@{ theme = $script:Settings.theme; accent = $script:Settings.accent; mode = $script:Settings.mode; opacity = $script:Settings.opacity; anim = [bool]$script:Settings.anim; autoboost = [bool]$script:Settings.autoboost; navmore = [bool]$script:Settings.navmore; wallpaper = [bool]$script:Settings.wallpaper; timer = [bool]$script:Settings.timer; standby = [bool]$script:Settings.standby; smartbg = [bool]$script:Settings.smartbg; aggr = [bool]$script:Settings.aggr }
        ($o | ConvertTo-Json) | Set-Content -LiteralPath $script:SettingsFile -Encoding UTF8
    } catch { }
}


# ---------------------------------------------------------------------------
#  Animation helpers
# ---------------------------------------------------------------------------
$script:IntroDone   = $false
$script:PageDir     = 1
$script:IntroStage  = 0
$script:LastCount   = -1
$script:PillScale   = $null

function New-Anim {
    param([double]$To, [int]$Ms = 250, $From = $null, [int]$DelayMs = 0, [bool]$Back = $false)
    $a = New-Object System.Windows.Media.Animation.DoubleAnimation
    $a.To = $To
    if ($null -ne $From) { $a.From = [double]$From }
    $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds($Ms))
    if ($DelayMs -gt 0) { $a.BeginTime = [TimeSpan]::FromMilliseconds($DelayMs) }
    if ($Back) {
        $ease = New-Object System.Windows.Media.Animation.BackEase
        $ease.Amplitude = 0.4
    } else {
        $ease = New-Object System.Windows.Media.Animation.CubicEase
    }
    $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseOut
    $a.EasingFunction = $ease
    return $a
}

function Get-OwnTranslate {
    param($El)
    $tt = $El.RenderTransform -as [System.Windows.Media.TranslateTransform]
    if ((-not $tt) -or $tt.IsFrozen) {
        $tt = New-Object System.Windows.Media.TranslateTransform
        $El.RenderTransform = $tt
    }
    return $tt
}

# fade and slide one element in (used for page content and spec cards)
function Start-ItemEnter {
    param($El, [int]$DelayMs = 0, [int]$Dir = 1)
    if (-not $script:Settings.anim) { return }
    try {
        $tt = Get-OwnTranslate $El
        $El.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
        $El.Opacity = 0.0
        $tt.Y = 16.0 * $Dir
        $El.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 1 340 $null $DelayMs))
        $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-Anim 0 420 $null $DelayMs))
    } catch { }
}

function Start-PageEnter {
    param([string]$Name)
    if (-not $script:Settings.anim) { return }
    try {
        $map = @{ Dash = 'PageDash'; Tweaks = 'PageTweaks'; Config = 'PageConfig'; Updates = 'PageUpdates'; System = 'PageSystem'; Storage = 'PageStorage'; Settings = 'PageSettings'; Specs = 'PageSpecs'; Input = 'PageInput'; Tuning = 'PageTuning'; Debloat = 'PageDebloat'; Procs = 'PageProcs'; Check = 'PageCheck' }
        $el = Get-Ui $map[$Name]
        if (-not $el) { return }
        $targets = @()
        if (($el -is [System.Windows.Controls.ScrollViewer]) -and ($el.Content -is [System.Windows.Controls.Panel])) { $targets = @($el.Content.Children) }
        elseif ($el -is [System.Windows.Controls.Panel]) { $targets = @($el.Children) }
        else { $targets = @($el) }
        $i = 0
        foreach ($c in $targets) {
            if ($i -ge 10) { break }
            if ($c -is [System.Windows.Controls.ScrollViewer]) { $i++; continue }
            Start-ItemEnter $c ($i * 50) $script:PageDir
            $i++
        }
    } catch { }
}

function Set-BarValue {
    param($Bar, [double]$Value)
    if (-not $Bar) { return }
    try {
        if ($script:Settings.anim) {
            $Bar.BeginAnimation([System.Windows.Controls.Primitives.RangeBase]::ValueProperty, (New-Anim $Value 650))
        } else {
            $Bar.BeginAnimation([System.Windows.Controls.Primitives.RangeBase]::ValueProperty, $null)
            $Bar.Value = $Value
        }
    } catch { $Bar.Value = $Value }
}

function Start-Pop {
    if (-not $script:Settings.anim) { return }
    try {
        if (-not $script:PillScale) {
            $pill = Get-Ui 'PillSelected'
            $script:PillScale = New-Object System.Windows.Media.ScaleTransform(1, 1)
            $pill.RenderTransform = $script:PillScale
        }
        $script:PillScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-Anim 1 260 1.16 0 $true))
        $script:PillScale.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-Anim 1 260 1.16 0 $true))
    } catch { }
}

function Start-ThemeFade {
    if (-not $script:Settings.anim) { return }
    try {
        $g = Get-Ui 'MainGrid'
        $g.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $g.Opacity = 0.4
        $g.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 1 420))
    } catch { }
}

# ---------------------------------------------------------------------------
#  More animation helpers
# ---------------------------------------------------------------------------
$script:CountTarget = @{}
$script:CountCur    = @{}
$script:CountSuffix = @{}
$script:RingTarget  = @{}
$script:RingCur     = @{}
$script:CpuHist     = New-Object System.Collections.ArrayList
$script:CountTimer  = $null
$script:RingCol     = @{}

function Get-OwnScale {
    param($El)
    $sc = $El.RenderTransform -as [System.Windows.Media.ScaleTransform]
    if ((-not $sc) -or $sc.IsFrozen) {
        $sc = New-Object System.Windows.Media.ScaleTransform(1, 1)
        $El.RenderTransform = $sc
    }
    return $sc
}

# numbers that count up to their value
function Set-CountText {
    param([string]$Name, [double]$To, [string]$Suffix = '')
    $el = Get-Ui $Name
    if (-not $el) { return }
    if (-not $script:Settings.anim) { $el.Text = ('{0}{1}' -f [int][Math]::Round($To), $Suffix); return }
    if (-not $script:CountCur.ContainsKey($Name)) { $script:CountCur[$Name] = 0.0 }
    $script:CountTarget[$Name] = $To
    $script:CountSuffix[$Name] = $Suffix
    if (-not $script:CountTimer) {
        $script:CountTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:CountTimer.Interval = [TimeSpan]::FromMilliseconds(30)
        $script:CountTimer.Add_Tick({
            $moving = $false
            foreach ($k in @($script:CountTarget.Keys)) {
                $cur = [double]$script:CountCur[$k]
                $tg = [double]$script:CountTarget[$k]
                if ($cur -eq $tg) { continue }
                $diff = $tg - $cur
                if ([Math]::Abs($diff) -lt 0.6) { $cur = $tg } else { $cur = $cur + $diff * 0.25; $moving = $true }
                $script:CountCur[$k] = $cur
                try { (Get-Ui $k).Text = ('{0}{1}' -f [int][Math]::Round($cur), $script:CountSuffix[$k]) } catch { }
            }
            if (-not $moving) { $script:CountTimer.Stop() }
        })
    }
    if (-not $script:CountTimer.IsEnabled) { $script:CountTimer.Start() }
}

# rings turn amber and red when the value is high
function Set-RingColor {
    param([string]$Name, [double]$Pct)
    $c = 'Acc2'
    if ($Pct -ge 90) { $c = '#F87171' } elseif ($Pct -ge 75) { $c = '#FBBF24' }
    if ($script:RingCol[$Name] -eq $c) { return }
    $script:RingCol[$Name] = $c
    try {
        $p = Get-Ui $Name
        if ($c -eq 'Acc2') { $p.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'Acc2') }
        else { $p.Stroke = New-Brush $c }
    } catch { }
}

# pulsing placeholder bars while a page is being scanned
function Add-LoadingBars {
    param($Stack)
    if (-not $Stack) { return }
    $i = 0
    foreach ($w in @(0.95, 0.75, 0.5)) {
        $b = New-Object System.Windows.Controls.Border
        $b.Height = 12
        $b.Width = 460.0 * $w
        $b.CornerRadius = New-Object System.Windows.CornerRadius(6)
        $b.HorizontalAlignment = 'Left'
        $b.Margin = New-Object System.Windows.Thickness(0, 8, 0, 0)
        $b.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'PanelHi')
        [void]$Stack.Children.Add($b)
        if ($script:Settings.anim) {
            $a = New-Object System.Windows.Media.Animation.DoubleAnimation
            $a.From = 0.3
            $a.To = 1.0
            $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(700))
            $a.AutoReverse = $true
            $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $a.BeginTime = [TimeSpan]::FromMilliseconds($i * 170)
            $b.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
        }
        $i++
    }
}

# pulse ring next to the Game Boost heading
function Set-BoostPulse {
    param([bool]$On)
    try {
        $ring = Get-Ui 'BoostRing'
        if (-not $ring) { return }
        $sc = Get-OwnScale $ring
        if ($On -and $script:Settings.anim) {
            $dur = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(1400))
            foreach ($prop in @([System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty)) {
                $a = New-Object System.Windows.Media.Animation.DoubleAnimation
                $a.From = 0.5
                $a.To = 2.4
                $a.Duration = $dur
                $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
                $sc.BeginAnimation($prop, $a)
            }
            $o = New-Object System.Windows.Media.Animation.DoubleAnimation
            $o.From = 0.75
            $o.To = 0.0
            $o.Duration = $dur
            $o.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $ring.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $o)
        } else {
            $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null)
            $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, $null)
            $ring.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
            $ring.Opacity = 0.0
        }
    } catch { }
}


# slow breathing of the two background glows (15 fps, almost free)
function Start-Ambient {
    return   # the breathing background was removed in 1.6: it forced the whole window to repaint all the time
    if (-not $script:Settings.anim) { return }
    try {
        foreach ($pair in @(@('GlowA', 0.62, 7000), @('GlowB', 0.58, 9500))) {
            $r = Get-Ui $pair[0]
            if (-not $r) { continue }
            $a = New-Object System.Windows.Media.Animation.DoubleAnimation
            $a.From = 1.0
            $a.To = [double]$pair[1]
            $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds([int]$pair[2]))
            $a.AutoReverse = $true
            $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $ease = New-Object System.Windows.Media.Animation.SineEase
            $ease.EasingMode = [System.Windows.Media.Animation.EasingMode]::EaseInOut
            $a.EasingFunction = $ease
            try { [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, 15) } catch { }
            $r.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $a)
        }
    } catch { }
}

function Stop-Ambient {
    foreach ($n in @('GlowA', 'GlowB')) {
        try {
            $r = Get-Ui $n
            $r.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
            $r.Opacity = 1.0
        } catch { }
    }
}

function Set-Animations {
    param([bool]$On)
    $script:Settings.anim = $On
    if ($On) { Start-Ambient } else { Stop-Ambient }
}

function Start-BusyBar {
    try {
        $bb = Get-Ui 'BusyBar'
        $run = Get-Ui 'BusyRun'
        if ((-not $bb) -or (-not $run)) { return }
        $bb.Visibility = 'Visible'
        $w = [double]$bb.ActualWidth
        if ($w -lt 300) { $w = 900 }
        $tt = Get-OwnTranslate $run
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation
        $a.From = -240.0
        $a.To = $w
        $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(1150))
        $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $a)
    } catch { }
}

function Stop-BusyBar {
    try { if ($script:LogBox) { $script:LogBox.ScrollToEnd() } } catch { }
    try {
        $bb = Get-Ui 'BusyBar'
        $run = Get-Ui 'BusyRun'
        if ($run) { (Get-OwnTranslate $run).BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null) }
        if ($bb) { $bb.Visibility = 'Collapsed' }
    } catch { }
}

# small message at the bottom right
function Show-Toast {
    param([string]$Text)
    try {
        $t = Get-Ui 'Toast'
        if (-not $t) { return }
        (Get-Ui 'ToastText').Text = $Text
        $tt = Get-OwnTranslate $t
        $t.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
        if ($script:Settings.anim) {
            $t.Opacity = 0.0
            $tt.Y = 14.0
            $t.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 1 240))
            $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-Anim 0 340 $null 0 $true))
        } else {
            $t.Opacity = 1.0
        }
        if ($script:ToastTimer) { $script:ToastTimer.Stop(); $script:ToastTimer.Start() }
    } catch { }
}

function Hide-Toast {
    try {
        $t = Get-Ui 'Toast'
        if (-not $t) { return }
        if ($script:Settings.anim) {
            $t.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 320))
        } else {
            $t.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
            $t.Opacity = 0.0
        }
    } catch { }
}

# start-up intro: logo pops in, splash fades out, dashboard slides in
function Add-IntroLine {
    param([string]$Label, [string]$Value, [string]$Tag = '')
    $log = Get-Ui 'SplashLog'
    if (-not $log) { return }
    $tb = New-Object System.Windows.Controls.TextBlock
    $tb.FontFamily = New-Object System.Windows.Media.FontFamily('Consolas')
    $tb.FontSize = 12
    $tb.Margin = New-Object System.Windows.Thickness(0, 0, 0, 3)
    $r0 = New-Object System.Windows.Documents.Run
    $r0.Text = [string][char]0x203A + ' '
    $r0.Foreground = $script:Window.FindResource('Acc2')
    $r1 = New-Object System.Windows.Documents.Run
    $r1.Text = ($Label.PadRight(9))
    $r1.Foreground = $script:Window.FindResource('Txt3')
    $r2 = New-Object System.Windows.Documents.Run
    $v = $Value
    if ($v.Length -gt 52) { $v = $v.Substring(0, 51) + '...' }
    $r2.Text = $v
    $r2.Foreground = $script:Window.FindResource('Txt')
    [void]$tb.Inlines.Add($r0)
    [void]$tb.Inlines.Add($r1)
    [void]$tb.Inlines.Add($r2)
    if ($Tag) {
        $r3 = New-Object System.Windows.Documents.Run
        $r3.Text = '  [' + $Tag + ']'
        $r3.Foreground = $script:Window.FindResource('Acc2')
        [void]$tb.Inlines.Add($r3)
    }
    $tb.Opacity = 0
    [void]$log.Children.Add($tb)
    $tb.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 1 220))
}

function Get-IntroFacts {
    $os = 'Windows'
    $cpu = ''
    $ram = ''
    try {
        $cv = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        $name = [string]$cv.ProductName
        if (([int]$cv.CurrentBuild -ge 22000) -and ($name -like 'Windows 10*')) { $name = $name -replace 'Windows 10', 'Windows 11' }
        $os = ('{0} {1}  build {2}' -f $name, $cv.DisplayVersion, $cv.CurrentBuild)
    } catch { }
    try { $cpu = ([string](Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -ErrorAction Stop).ProcessorNameString).Trim() -replace '\s+', ' ' } catch { }
    try { $ram = ('{0:N0} GB' -f [double][ShoyPerf]::Mem()[0]) } catch { }
    $facts = @(@('system', $os, ''))
    if ($cpu) { $facts += , @('cpu', $cpu, '') }
    try { $facts += , @('threads', ('{0} logical processors' -f [Environment]::ProcessorCount), '') } catch { }
    if ($ram) { $facts += , @('memory', $ram, '') }
    try {
        $ms = [double][Environment]::TickCount
        if ($ms -lt 0) { $ms += 4294967296.0 }
        $facts += , @('uptime', ('{0:N1} hours since the last restart' -f ($ms / 3600000.0)), '')
    } catch { }
    $adm = 'no, some tweaks will not apply'
    if ($script:IsAdmin) { $adm = 'yes' }
    $facts += , @('admin', $adm, '')
    return $facts
}

function Get-IntroDeviceLines {
    $lines = @()
    if ($script:GpuNames) { $lines += , @('gpu', [string]$script:GpuNames, '') }
    foreach ($t in @('mouse', 'keyboard')) {
        $list = @($script:Devices | Where-Object { $_.Type -eq $t })
        if ($list.Count -eq 0) { $lines += , @($t, 'none detected', ''); continue }
        $d = $list[0]
        $nm = [string]$d.Model
        if (-not $nm) { $nm = 'name not reported' }
        if ($d.Vendor -and (-not $d.Chip) -and ($nm -notlike ('*' + $d.Vendor + '*'))) { $nm = $d.Vendor + ' ' + $nm }
        if ($list.Count -gt 1) { $nm += ('  +{0} more' -f ($list.Count - 1)) }
        $lines += , @($t, $nm, [string]$d.Quality)
    }
    return $lines
}

function Get-IntroStream {
    param([int]$Lines)
    $sb = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $Lines; $i++) {
        for ($j = 0; $j -lt 3; $j++) { [void]$sb.Append(('{0:X2} ' -f $script:IntroRnd.Next(0, 256))) }
        [void]$sb.Append("`r`n")
    }
    return $sb.ToString()
}

# flash and a short shake when the title lands
function Start-IntroImpact {
    try {
        $f = Get-Ui 'SplashFlash'
        if ($f) { $f.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 650 0.7)) }
        $st = Get-Ui 'SplashStack'
        $tt = $st.RenderTransform -as [System.Windows.Media.TranslateTransform]
        if ($tt) {
            $sa = New-Object System.Windows.Media.Animation.DoubleAnimation
            $sa.From = 0.0
            $sa.To = 9.0
            $sa.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(40))
            $sa.AutoReverse = $true
            $sa.RepeatBehavior = New-Object System.Windows.Media.Animation.RepeatBehavior -ArgumentList 8.0
            $sa.FillBehavior = [System.Windows.Media.Animation.FillBehavior]::Stop
            $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $sa)
        }
    } catch { }
}

function Start-Intro {
    $sp = Get-Ui 'Splash'
    if (-not $sp) { $script:IntroDone = $true; return }
    if (-not $script:Settings.anim) {
        $sp.Visibility = 'Collapsed'
        $script:IntroDone = $true
        return
    }
    $script:IntroSkip = $false
    $script:IntroPhase = 'scan'
    $script:IntroSw = [System.Diagnostics.Stopwatch]::StartNew()
    $script:IntroLines = @()
    try { $script:IntroLines = @(Get-IntroFacts) } catch { }
    $script:IntroShown = 0
    $script:IntroNextAt = 0.55
    $script:IntroDevAdded = $false
    $script:IntroPhaseAt = 0.0
    $script:IntroText = 'shoy optimizations'
    $script:IntroSpin = $false
    $script:IntroTick = 0
    $script:IntroImpact = $false
    $script:IntroRnd = New-Object System.Random
    $script:IntroSubs = @('scanning your system ...', 'reading the registry ...', 'indexing input devices ...', 'measuring timer resolution ...', 'calibrating latency ...')
    try { $sp.Add_MouseLeftButtonDown({ $script:IntroSkip = $true }) } catch { }
    $script:IntroTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:IntroTimer.Interval = [TimeSpan]::FromMilliseconds(50)
    $script:IntroTimer.Add_Tick({
        try {
            $t = $script:IntroSw.Elapsed.TotalSeconds
            $script:IntroTick++
            if (($script:IntroTick % 3) -eq 0) {
                try { (Get-Ui 'StreamL').Text = (Get-IntroStream 38); (Get-Ui 'StreamR').Text = (Get-IntroStream 38) } catch { }
            }
            if ((($script:IntroTick % 14) -eq 0) -and ($script:IntroPhase -eq 'scan')) {
                try { (Get-Ui 'SplashSub').Text = [string]$script:IntroSubs[[int]($script:IntroRnd.Next(0, $script:IntroSubs.Count))] } catch { }
            }
            if ($script:IntroSkip -and (@('scan', 'type', 'hold') -contains $script:IntroPhase)) {
                try { (Get-Ui 'SplashTitle').Text = $script:IntroText } catch { }
                $script:IntroPhase = 'fade'
            }
            if ($script:IntroPhase -eq 'scan') {
                [void](Receive-DeviceScan)
                if (($script:IntroShown -lt $script:IntroLines.Count) -and ($t -ge $script:IntroNextAt)) {
                    $ln = $script:IntroLines[$script:IntroShown]
                    Add-IntroLine ([string]$ln[0]) ([string]$ln[1]) ([string]$ln[2])
                    $script:IntroShown++
                    $script:IntroNextAt = $t + 0.3
                }
                if ((-not $script:IntroDevAdded) -and ($null -ne $script:Devices) -and ($t -gt 1.5)) {
                    $script:IntroLines = @($script:IntroLines) + @(Get-IntroDeviceLines)
                    $script:IntroDevAdded = $true
                } elseif ((-not $script:IntroDevAdded) -and ($t -gt 5.5)) {
                    $script:IntroLines = @($script:IntroLines) + , @('input', 'device scan continues in the background', '')
                    $script:IntroDevAdded = $true
                }
                if ($script:IntroDevAdded -and ($script:IntroShown -ge $script:IntroLines.Count) -and ($t -ge ($script:IntroNextAt + 0.25))) {
                    $script:IntroPhase = 'type'
                    $script:IntroPhaseAt = $t
                    try { (Get-Ui 'SplashSub').Text = 'applying your profile ...' } catch { }
                    Start-IntroImpact
                }
                if (($t -gt 9.0) -and ($script:IntroPhase -eq 'scan')) { $script:IntroPhase = 'type'; $script:IntroPhaseAt = $t }
                if ((-not $script:IntroSpin) -and ($t -gt 2.0)) {
                    $script:IntroSpin = $true
                    $rt = (Get-Ui 'EyeBlades').RenderTransform -as [System.Windows.Media.RotateTransform]
                    if ($rt) {
                        $a = New-Object System.Windows.Media.Animation.DoubleAnimation
                        $a.From = 0.0
                        $a.To = 360.0
                        $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromSeconds(5))
                        $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
                        $rt.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $a)
                    }
                }
            } elseif ($script:IntroPhase -eq 'type') {
                $n = [int](($t - $script:IntroPhaseAt) / 0.05)
                if ($n -ge $script:IntroText.Length) {
                    (Get-Ui 'SplashTitle').Text = $script:IntroText
                    $script:IntroPhase = 'hold'
                    $script:IntroPhaseAt = $t
                    Start-IntroImpact
                } else {
                    $glyph = [string][char](33 + $script:IntroRnd.Next(0, 90))
                    (Get-Ui 'SplashTitle').Text = ($script:IntroText.Substring(0, [Math]::Max(0, $n)) + $glyph)
                }
            } elseif ($script:IntroPhase -eq 'hold') {
                if (($t - $script:IntroPhaseAt) -gt 0.9) { $script:IntroPhase = 'fade' }
            } elseif ($script:IntroPhase -eq 'fade') {
                $script:IntroDone = $true
                (Get-Ui 'Splash').BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 420))
                Start-PageEnter 'Dash'
                Start-Ambient
                $script:IntroPhase = 'cleanup'
                $script:IntroPhaseAt = $t
            } elseif ($script:IntroPhase -eq 'cleanup') {
                if (($t - $script:IntroPhaseAt) -gt 0.5) {
                    $script:IntroTimer.Stop()
                    $s2 = Get-Ui 'Splash'
                    $s2.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
                    $s2.Visibility = 'Collapsed'
                    try { (Get-Ui 'EyeBlades').RenderTransform.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $null) } catch { }
                    try { (Get-Ui 'EyeRing').RenderTransform.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $null) } catch { }
                    try { (Get-Ui 'EyeScan').RenderTransform.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null) } catch { }
                    try { foreach ($wn in @('EyeWave1', 'EyeWave2', 'EyeWave3')) { $w = Get-Ui $wn; $w.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null) } } catch { }
                    try { (Get-Ui 'EyeGlow').BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null) } catch { }
                    try { [System.GC]::Collect(); if ($script:SysOk -eq $true) { [ShoySys]::TrimSelf() } } catch { }
                    try { (Get-OwnTranslate (Get-Ui 'SplashBar')).BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $null) } catch { }
                }
            }
        } catch {
            try { $script:IntroTimer.Stop(); (Get-Ui 'Splash').Visibility = 'Collapsed'; $script:IntroDone = $true } catch { }
        }
    })
    $script:IntroTimer.Start()
    try {
        $logo = Get-Ui 'SplashLogo'
        $sc = New-Object System.Windows.Media.ScaleTransform(0.6, 0.6)
        $logo.RenderTransform = $sc
        $logo.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 1 380))
        $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-Anim 1 800 0.6 0 $true))
        $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-Anim 1 800 0.6 0 $true))
        (Get-Ui 'SplashSub').BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 1 420 $null 300))
        $blades = (Get-Ui 'EyeBlades').RenderTransform -as [System.Windows.Media.RotateTransform]
        if ($blades) { $blades.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, (New-Anim 0 2000 -1440)) }
        $wi = 0
        foreach ($wn in @('EyeWave1', 'EyeWave2', 'EyeWave3')) {
            $w = Get-Ui $wn
            if (-not $w) { continue }
            $wsc = $w.RenderTransform -as [System.Windows.Media.ScaleTransform]
            foreach ($prop in @([System.Windows.Media.ScaleTransform]::ScaleXProperty, [System.Windows.Media.ScaleTransform]::ScaleYProperty)) {
                $wa = New-Object System.Windows.Media.Animation.DoubleAnimation
                $wa.From = 0.75
                $wa.To = 2.6
                $wa.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(2400))
                $wa.BeginTime = [TimeSpan]::FromMilliseconds(500 + $wi * 800)
                $wa.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
                $wsc.BeginAnimation($prop, $wa)
            }
            $wo = New-Object System.Windows.Media.Animation.DoubleAnimation
            $wo.From = 0.85
            $wo.To = 0.0
            $wo.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(2400))
            $wo.BeginTime = [TimeSpan]::FromMilliseconds(500 + $wi * 800)
            $wo.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $w.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $wo)
            $wi++
        }
        $gl = Get-Ui 'EyeGlow'
        if ($gl) {
            $ga = New-Object System.Windows.Media.Animation.DoubleAnimation
            $ga.From = 0.35
            $ga.To = 0.95
            $ga.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(700))
            $ga.AutoReverse = $true
            $ga.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $gl.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $ga)
        }
        $ring = (Get-Ui 'EyeRing').RenderTransform -as [System.Windows.Media.RotateTransform]
        if ($ring) {
            $ra = New-Object System.Windows.Media.Animation.DoubleAnimation
            $ra.From = 360.0
            $ra.To = 0.0
            $ra.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromSeconds(9))
            $ra.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $ring.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $ra)
        }
        $scan = (Get-Ui 'EyeScan').RenderTransform -as [System.Windows.Media.TranslateTransform]
        if ($scan) {
            $sa = New-Object System.Windows.Media.Animation.DoubleAnimation
            $sa.From = 24.0
            $sa.To = 124.0
            $sa.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(1100))
            $sa.AutoReverse = $true
            $sa.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            $scan.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $sa)
        }
        $bar = Get-OwnTranslate (Get-Ui 'SplashBar')
        $a2 = New-Object System.Windows.Media.Animation.DoubleAnimation
        $a2.From = -70.0
        $a2.To = 190.0
        $a2.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(900))
        $a2.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        $bar.BeginAnimation([System.Windows.Media.TranslateTransform]::XProperty, $a2)
    } catch { }
}

$script:LogBox       = Get-Ui 'LogBox'
$script:TxtSelected  = Get-Ui 'TxtSelected'
$script:TxtFooter    = Get-Ui 'TxtVersion'
$script:Boxes        = @{}
$script:TweakById    = @{}
$script:GroupUi      = New-Object System.Collections.ArrayList
$script:FeatureBoxes = New-Object System.Collections.ArrayList
$script:Swatches       = New-Object System.Collections.ArrayList
$script:ModeButtons     = New-Object System.Collections.ArrayList
$script:OpacityButtons = New-Object System.Collections.ArrayList

function Update-SelectedCount {
    if ($script:Bulk) { return }
    $n = 0
    foreach ($id in $script:Boxes.Keys) { if ($script:Boxes[$id].IsChecked) { $n++ } }
    if ($script:TxtSelected) { $script:TxtSelected.Text = ('{0} selected' -f $n) }
    if ($n -ne $script:LastCount) {
        $script:LastCount = $n
        Start-Pop
    }
}

function Set-BusyUi {
    param([bool]$On)
    foreach ($n in @('BtnRun', 'BtnUndo', 'BtnPStandard', 'BtnPGaming', 'BtnPMax', 'BtnPMinimal', 'BtnPClear', 'BtnInstallFeatures', 'BtnUpdDefault', 'BtnUpdSecurity', 'BtnUpdDisable', 'BtnRestoreAll')) {
        $c = Get-Ui $n
        if ($c) { $c.IsEnabled = (-not $On) }
    }
    if ($On) { Start-BusyBar } else { Stop-BusyBar }
}

function Set-Preset {
    param([string]$Name)
    $script:Bulk = $true
    try {
        foreach ($tw in $script:Tweaks) {
            $on = $false
            if ($Name -ne 'Clear') { $on = ($tw.Sets -contains $Name) }
            $script:Boxes[$tw.Id].IsChecked = $on
        }
    } finally {
        $script:Bulk = $false
    }
    Update-SelectedCount
    try { Update-DeviceTweakRules } catch { }
    if ($Name -eq 'Clear') {
        Write-Log 'Selection cleared.'
        Show-Toast 'Selection cleared'
    } else {
        Write-Log ('Preset selected: ' + $Name)
        Show-Toast ('{0} preset: {1} tweaks selected' -f $Name, $script:LastCount)
    }
}

function Invoke-Selected {
    param([string]$Mode)
    if ($script:Busy) { return }
    $selected = @($script:Tweaks | Where-Object { $script:Boxes[$_.Id].IsChecked })
    if ($selected.Count -eq 0) { Write-Log 'Nothing selected - pick a preset or tick some tweaks first.'; return }
    $script:Busy = $true
    Set-BusyUi $true
    $sess = $null
    try { $sess = New-BgSession } catch { $sess = $null }
    try {
        $i = 0
        foreach ($tw in $selected) {
            $i++
            Write-Log ('[{0}/{1}] {2}: {3}' -f $i, $selected.Count, $Mode, $tw.Name)
            try {
                if ($Mode -eq 'Apply') {
                    Invoke-BgTweak $tw.Apply $sess
                } elseif ($tw.Undo) {
                    Invoke-BgTweak $tw.Undo $sess
                } else {
                    Write-Log '   no automatic undo for this one - use System Restore'
                }
            } catch {
                Write-Log ('   error: ' + $_.Exception.Message)
            }
            Update-Ui
        }
        Write-Log 'Finished. Restart your PC so every change takes effect.'
        Show-Toast 'Finished - restart your PC so every change takes effect'
    } finally {
        Close-BgSession $sess
        $script:Busy = $false
        Set-BusyUi $false
    }
}

# ---------------------------------------------------------------------------
#  Tweaks page: one card with a switch per tweak
# ---------------------------------------------------------------------------
$script:RebootIds  = @('mmcss', 'input', 'timer', 'svchost', 'msiusb', 'mitigations', 'hags', 'mpo', 'memint', 'faststart', 'tdr', 'ntfsatime', 'sysmain', 'hibernate', 'vrr', 'svcultra', 'pagingexec')
# one honest sentence per risky tweak: what can go wrong (shown in red under the description)
$script:ExtremeWhy = @{
    input       = 'The mouse and keyboard driver queues shrink from 100 to 24 entries. A busy USB hub or very fast macro keys can drop input events. If the mouse feels wrong, undo it and restart.'
    network     = 'Changes network adapter driver settings (Nagle, interrupt moderation, EEE, flow control, Wi-Fi roaming). The connection drops for a moment and some adapters get more packet loss, not less. Check your ping afterwards.'
    timer       = 'Turns dynamic tick off and changes how timers count for the whole system. Idle power and heat go up a little, and on some PCs it adds jitter instead of removing it. Needs a restart.'
    coreparking = 'Every CPU core stays awake: more idle power and heat. On a laptop it drains the battery faster.'
    pwrthrottle = 'Background threads also run at full speed: more heat and power. Desktop PC only.'
    sysmain     = 'Stops Superfetch and Prefetch. Programs start slower on a hard drive.'
    tdr         = 'A real graphics driver hang now freezes the screen for 10 seconds before Windows recovers.'
    mpo         = 'Turns off Multiplane Overlay. Some video playback uses more GPU power. Needs a restart.'
    hibernate   = 'Removes hibernation. The PC can only sleep or shut down. Desktop PC only.'
    svcultra    = 'Switches off a large number of services at once (printing, biometrics, Xbox and Store background, search). Things you use rarely can stop working until you undo it or use Full restore.'
    svcextra    = 'Switches off every service Windows does not strictly need. Some comfort functions stop working until you undo it.'
    svcvendor   = 'Switches off vendor updaters and helper services. Control panels of your graphics card, audio or RGB software may stop reacting.'
    taskswild   = 'Switches off scheduled tasks beyond telemetry. Maintenance jobs of Windows and apps may stop running.'
    rmapps      = 'Removes background apps. Only a Store reinstall brings them back.'
    bloat       = 'Removes preinstalled apps. Only a Store reinstall brings them back.'
    memint      = 'Turns Memory Integrity (VBS) off: a few percent more FPS, but a weaker defense against kernel malware.'
    gpupl       = 'Raises the graphics card power limit: more heat, noise and wear. Watch the temperatures.'
    gpulock     = 'Locks a high GPU clock: constant heat and power draw, even at idle.'
    msiusb      = 'Changes the USB controller interrupts. A wrong setting can make USB devices disconnect. Undo it and restart if that happens.'
    mitigations = 'Switches the Spectre and Meltdown protections off. Faster in some CPU-bound games, but the PC is less protected.'
}
$script:ExtremeIds = @($script:ExtremeWhy.Keys)

function Get-TweakBadges {
    param($Tw)
    $b = New-Object System.Collections.ArrayList
    if ($Tw.Caution -or ($script:ExtremeIds -contains $Tw.Id)) { [void]$b.Add(@('EXTREME', '#F87171')) }
    elseif (($Tw.Group -in @('Fortnite and gaming', 'Graphics card', 'Mouse and keyboard')) -or ($Tw.Sets -contains 'Max') -or ($Tw.Sets -contains 'Gaming')) { [void]$b.Add(@('PERFORMANCE', '#60A5FA')) }
    else { [void]$b.Add(@('SAFE', '#4ADE80')) }
    if ($script:RebootIds -contains $Tw.Id) { [void]$b.Add(@('REBOOT', '#FBBF24')) }
    return $b
}

function Build-TweakUi {
    $hostPanel = Get-Ui 'TweakHost'
    $groups = @(
        @{ Name = 'Essential';           Note = 'Safe changes most people want.' },
        @{ Name = 'Fortnite and gaming'; Note = 'Frame rate, input delay and the shoy power plan.' },
        @{ Name = 'Graphics card';       Note = 'NVIDIA, AMD and Windows graphics settings. Buttons for the power limit and shader caches are on the Config page.' },
        @{ Name = 'Network';             Note = 'Steadier ping and less background traffic. Measure ping, jitter and loss in the Checkup before and after.' },
        @{ Name = 'Mouse and keyboard';  Note = 'Mouse acceleration, pointer speed, keyboard repeat, layout hotkeys and USB power policy. Review device-specific settings before applying a preset.' },
        @{ Name = 'Advanced';            Note = 'Strong tweaks. Some of them remove features, so read the description first.' },
        @{ Name = 'Overclock and boost'; Note = 'Experimental and never part of a preset. Real overclocking (multiplier, voltage, XMP / EXPO) is done in the BIOS, see Specs > Overclocking check.' },
        @{ Name = 'Preferences';         Note = 'Look and feel.' }
    )
    foreach ($g in $groups) {
        $items = @($script:Tweaks | Where-Object { $_.Group -eq $g.Name })
        if ($items.Count -eq 0) { continue }

        $section = New-Object System.Windows.Controls.StackPanel
        $section.Margin = New-Object System.Windows.Thickness(0, 0, 0, 14)

        $head = New-Object System.Windows.Controls.StackPanel
        $head.Orientation = 'Horizontal'
        $accBar = New-Object System.Windows.Controls.Border
        $accBar.Width = 3
        $accBar.Height = 16
        $accBar.CornerRadius = New-Object System.Windows.CornerRadius(2)
        $accBar.Margin = New-Object System.Windows.Thickness(0, 0, 9, 0)
        $accBar.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Acc2')
        [void]$head.Children.Add($accBar)
        $title = New-Object System.Windows.Controls.TextBlock
        $title.Text = $g.Name
        $title.FontSize = 15
        $title.FontWeight = [System.Windows.FontWeights]::SemiBold
        $title.VerticalAlignment = 'Center'
        $title.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Acc3')
        [void]$head.Children.Add($title)
        $chip = New-Object System.Windows.Controls.Border
        $chip.CornerRadius = New-Object System.Windows.CornerRadius(8)
        $chip.Padding = New-Object System.Windows.Thickness(7, 1, 7, 1)
        $chip.Margin = New-Object System.Windows.Thickness(10, 0, 0, 0)
        $chip.VerticalAlignment = 'Center'
        $chip.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'NavActive')
        $chipText = New-Object System.Windows.Controls.TextBlock
        $chipText.Text = [string]$items.Count
        $chipText.FontSize = 11
        $chipText.FontWeight = [System.Windows.FontWeights]::SemiBold
        $chipText.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
        $chip.Child = $chipText
        [void]$head.Children.Add($chip)
        [void]$section.Children.Add($head)

        $note = New-Object System.Windows.Controls.TextBlock
        $note.Text = $g.Note
        $note.FontSize = 12
        $note.Margin = New-Object System.Windows.Thickness(0, 2, 0, 10)
        $note.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt3')
        [void]$section.Children.Add($note)

        $ids = New-Object System.Collections.ArrayList
        foreach ($tw in $items) {
            $cb = New-Object System.Windows.Controls.CheckBox
            $cb.Tag = $tw.Id

            $stack = New-Object System.Windows.Controls.StackPanel
            $t1 = New-Object System.Windows.Controls.TextBlock
            $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
            $t1.TextWrapping = 'Wrap'
            $r1 = New-Object System.Windows.Documents.Run
            $r1.Text = $tw.Name
            $t1.Inlines.Add($r1)
            foreach ($bd in @(Get-TweakBadges $tw)) {
                $pill = New-Object System.Windows.Controls.Border
                $pill.CornerRadius = New-Object System.Windows.CornerRadius(5)
                $pill.Padding = New-Object System.Windows.Thickness(6, 0, 6, 1)
                $pill.Margin = New-Object System.Windows.Thickness(8, 0, 0, 0)
                $pill.Background = New-Brush ('#33' + ([string]$bd[1]).TrimStart('#'))
                $pt = New-Object System.Windows.Controls.TextBlock
                $pt.Text = ('[' + [string]$bd[0] + ']')
                $pt.FontSize = 10.5
                $pt.FontWeight = [System.Windows.FontWeights]::SemiBold
                $pt.Foreground = New-Brush ([string]$bd[1])
                $pill.Child = $pt
                $t1.Inlines.Add((New-Object System.Windows.Documents.InlineUIContainer($pill)))
            }
            $t2 = New-Object System.Windows.Controls.TextBlock
            $t2.Text = $tw.Desc
            $t2.FontSize = 12
            $t2.TextWrapping = 'Wrap'
            $t2.Margin = New-Object System.Windows.Thickness(0, 2, 0, 0)
            $t2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
            [void]$stack.Children.Add($t1)
            [void]$stack.Children.Add($t2)
            $why = ''
            if ($script:ExtremeWhy.ContainsKey([string]$tw.Id)) { $why = [string]$script:ExtremeWhy[[string]$tw.Id] }
            if ($why) {
                $t3 = New-Object System.Windows.Controls.TextBlock
                $t3.Text = ('Risk: ' + $why)
                $t3.FontSize = 11.5
                $t3.TextWrapping = 'Wrap'
                $t3.Margin = New-Object System.Windows.Thickness(0, 3, 0, 0)
                $t3.Foreground = New-Brush '#F87171'
                [void]$stack.Children.Add($t3)
            }
            $cb.Content = $stack
            $cb.ToolTip = ([string]$tw.Desc + $(if ($why) { "`r`nRisk: " + $why } else { '' }) + "`r`nUndo: " + $(if ($tw.Undo) { 'automatic' } else { 'via restore point' }))
            $cb.Add_Checked({ Update-SelectedCount })
            $cb.Add_Unchecked({ Update-SelectedCount })
            [void]$section.Children.Add($cb)

            $script:Boxes[$tw.Id] = $cb
            $script:TweakById[$tw.Id] = $tw
            [void]$ids.Add($tw.Id)
        }
        [void]$hostPanel.Children.Add($section)
        [void]$script:GroupUi.Add(@{ Section = $section; Ids = $ids })
    }
}

# ---------------------------------------------------------------------------
#  Clean-up and graphics card buttons (Config page)
# ---------------------------------------------------------------------------
function Clear-Folder {
    param([string]$Path, [string]$Label)
    if (-not (Test-Path -LiteralPath $Path)) { Write-Log ('   ' + $Label + ': nothing there'); return }
    $bytes = [double]0
    foreach ($f in @(Get-ChildItem -LiteralPath $Path -Recurse -Force -File -ErrorAction SilentlyContinue)) { $bytes += [double]$f.Length }
    foreach ($i in @(Get-ChildItem -LiteralPath $Path -Force -ErrorAction SilentlyContinue)) {
        Remove-Item -LiteralPath $i.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
    Write-Log ('   {0}: cleaned (up to {1:N0} MB, files in use stay)' -f $Label, ($bytes / 1MB))
}

function Initialize-MemTool {
    if ('ShoyMem' -as [type]) { return $true }
    $src = @'
using System;
using System.Runtime.InteropServices;
public static class ShoyMem {
    [StructLayout(LayoutKind.Sequential, Pack = 1)]
    struct TokPriv { public int Count; public long Luid; public int Attr; }
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool OpenProcessToken(IntPtr h, int acc, ref IntPtr tok);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool LookupPrivilegeValue(string host, string name, ref long luid);
    [DllImport("advapi32.dll", SetLastError = true)]
    static extern bool AdjustTokenPrivileges(IntPtr tok, bool disall, ref TokPriv newst, int len, IntPtr prev, IntPtr relen);
    [DllImport("kernel32.dll")]
    static extern IntPtr GetCurrentProcess();
    [DllImport("ntdll.dll")]
    static extern uint NtSetSystemInformation(int cls, IntPtr info, int len);
    public static string PurgeStandby() {
        IntPtr tok = IntPtr.Zero;
        if (!OpenProcessToken(GetCurrentProcess(), 0x28, ref tok)) return "could not open the process token";
        TokPriv tp = new TokPriv();
        tp.Count = 1;
        tp.Attr = 2;
        if (!LookupPrivilegeValue(null, "SeProfileSingleProcessPrivilege", ref tp.Luid)) return "privilege not found";
        AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
        IntPtr p = Marshal.AllocHGlobal(4);
        Marshal.WriteInt32(p, 4);
        uint r = NtSetSystemInformation(80, p, 4);
        Marshal.FreeHGlobal(p);
        if (r == 0) return "ok";
        return "status 0x" + r.ToString("X");
    }
}
'@
    try {
        Add-Type -TypeDefinition $src -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function Invoke-ToolCore {
    param([string]$Action)
        switch ($Action) {
            'shader' {
                Write-Log 'Clearing graphics shader caches (NVIDIA, AMD, DirectX) ...'
                Clear-Folder (Join-Path $env:LOCALAPPDATA 'NVIDIA\DXCache') 'NVIDIA DX cache'
                Clear-Folder (Join-Path $env:LOCALAPPDATA 'NVIDIA\GLCache') 'NVIDIA GL cache'
                Clear-Folder (Join-Path $env:ProgramData 'NVIDIA Corporation\NV_Cache') 'NVIDIA NV_Cache'
                Clear-Folder (Join-Path $env:LOCALAPPDATA 'AMD\DxCache') 'AMD DX cache'
                Clear-Folder (Join-Path $env:LOCALAPPDATA 'D3DSCache') 'DirectX shader cache'
                Write-Log 'Done. The first start of each game compiles the shaders again, so it can stutter once.'
            }
            'discord' {
                Write-Log 'Clearing the Discord cache - close Discord first ...'
                foreach ($n in @('Cache', 'Code Cache', 'GPUCache')) { Clear-Folder (Join-Path $env:APPDATA ('discord\' + $n)) ('Discord ' + $n) }
            }
            'roblox' {
                Write-Log 'Clearing the Roblox cache - close Roblox first ...'
                Clear-Folder (Join-Path $env:TEMP 'Roblox') 'Roblox temp'
                Clear-Folder (Join-Path $env:LOCALAPPDATA 'Roblox\logs') 'Roblox logs'
            }
            'fivem' {
                Write-Log 'Clearing the FiveM cache - close FiveM first ...'
                $d = Join-Path $env:LOCALAPPDATA 'FiveM\FiveM.app\data'
                foreach ($n in @('server-cache', 'server-cache-priv', 'cache\browser', 'cache\db')) { Clear-Folder (Join-Path $d $n) ('FiveM ' + $n) }
                Write-Log '   the big game files in cache\game stay, so nothing has to be downloaded again.'
            }
            'epic' {
                Write-Log 'Clearing the Epic Games Launcher web cache - close the launcher first ...'
                $s = Join-Path $env:LOCALAPPDATA 'EpicGamesLauncher\Saved'
                foreach ($w in @(Get-ChildItem -LiteralPath $s -Directory -Filter 'webcache*' -ErrorAction SilentlyContinue)) { Clear-Folder $w.FullName ('Epic ' + $w.Name) }
            }
            'standby' {
                Write-Log 'Clearing the standby memory list ...'
                if (-not (Initialize-MemTool)) { Write-Log '   this could not be prepared on this PC'; break }
                $r = [ShoyMem]::PurgeStandby()
                if ($r -eq 'ok') { Write-Log '   done - cached RAM is free again (Windows fills it up again over time)' }
                else { Write-Log ('   failed: ' + $r) }
            }
            'trim' {
                Write-Log 'Sending TRIM to your SSDs ...'
                foreach ($v in @(Get-Volume -ErrorAction SilentlyContinue | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' })) {
                    try { Optimize-Volume -DriveLetter $v.DriveLetter -ReTrim -ErrorAction Stop | Out-Null; Write-Log ('   ' + $v.DriveLetter + ': done') } catch { Write-Log ('   ' + $v.DriveLetter + ': skipped') }
                    Update-Ui
                }
            }
            'dns' {
                & ipconfig.exe /flushdns 2>$null | Out-Null
                Write-Log 'DNS cache flushed.'
            }
            'gpustatus' { Write-Log 'Graphics card status:'; Show-GpuStatus }
            'plmax' { Write-Log 'NVIDIA power limit: maximum'; Set-GpuPowerLimit 'max' }
            'pllow' { Write-Log 'NVIDIA power limit: 90 percent (cooler and quieter)'; Set-GpuPowerLimit 'low' }
            'pldef' { Write-Log 'NVIDIA power limit: card default'; Set-GpuPowerLimit 'default' }
            'clklock' { Write-Log 'NVIDIA clock lock: high minimum clock'; Set-GpuClockLock $true }
            'clkfree' { Write-Log 'NVIDIA clock lock: off'; Set-GpuClockLock $false }
            'nvcp' {
                $p = Join-Path $env:ProgramFiles 'NVIDIA Corporation\Control Panel Client\nvcplui.exe'
                try {
                    if (Test-Path -LiteralPath $p) { Start-Process -FilePath $p }
                    else { Start-Process -FilePath 'explorer.exe' -ArgumentList 'shell:AppsFolder\NVIDIACorp.NVIDIAControlPanel_56jybvy8sckqj!NVIDIACorp.NVIDIAControlPanel' }
                    Write-Log 'Opening the NVIDIA Control Panel ...'
                } catch { Write-Log 'The NVIDIA Control Panel could not be opened.' }
            }
            'wingfx' {
                try { Start-Process 'ms-settings:display-advancedgraphics'; Write-Log 'Opening the Windows graphics settings ...' } catch { }
            }
        }
}

function Invoke-Tool {
    param([string]$Action)
    if ($script:Busy) { return }
    $script:Busy = $true
    Start-BusyBar
    try { [void](Invoke-BgFn 'Invoke-ToolCore' @($Action)) }
    catch { Write-Log ('Error: ' + $_.Exception.Message) }
    finally { $script:Busy = $false; Stop-BusyBar }
}

function New-ConfigButton {
    param([string]$Text, [string]$Tag, [scriptblock]$OnClick)
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $Text
    $b.Style = $script:Window.FindResource('Ghost')
    $b.Margin = New-Object System.Windows.Thickness(0, 0, 10, 10)
    $b.Tag = $Tag
    $b.Add_Click($OnClick)
    return $b
}

function Invoke-FixCore {
    param([string]$Action)
        switch ($Action) {
            'wu' {
                Write-Log 'Resetting Windows Update components ...'
                foreach ($s in @('wuauserv', 'bits', 'cryptsvc', 'msiserver')) { Stop-Service -Name $s -Force -ErrorAction SilentlyContinue }
                $stamp = Get-Date -Format 'yyyyMMddHHmmss'
                foreach ($d in @((Join-Path $env:SystemRoot 'SoftwareDistribution'), (Join-Path $env:SystemRoot 'System32\catroot2'))) {
                    if (Test-Path -LiteralPath $d) {
                        Rename-Item -LiteralPath $d -NewName ((Split-Path $d -Leaf) + '.old.' + $stamp) -ErrorAction SilentlyContinue
                    }
                }
                foreach ($s in @('cryptsvc', 'bits', 'wuauserv', 'msiserver')) { Start-Service -Name $s -ErrorAction SilentlyContinue }
                Write-Log 'Windows Update components reset.'
            }
            'net' {
                Write-Log 'Resetting the network stack ...'
                & netsh.exe winsock reset 2>$null | Out-Null
                & netsh.exe int ip reset 2>$null | Out-Null
                & ipconfig.exe /flushdns 2>$null | Out-Null
                Write-Log 'Network stack reset. Restart your PC to finish.'
            }
            'sfc' {
                Write-Log 'Opening a window that checks and repairs system files ...'
                Start-Process -FilePath 'powershell.exe' -ArgumentList @('-NoProfile', '-Command', 'sfc /scannow; DISM /Online /Cleanup-Image /RestoreHealth; pause')
            }
            'explorer' {
                Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
                Write-Log 'Explorer restarted.'
            }
        }
}

function Invoke-Fix {
    param([string]$Action)
    if ($script:Busy) { return }
    $script:Busy = $true
    Start-BusyBar
    try { [void](Invoke-BgFn 'Invoke-FixCore' @($Action)) }
    catch { Write-Log ('Error: ' + $_.Exception.Message) }
    finally { $script:Busy = $false; Stop-BusyBar }
}

function Invoke-Dns {
    param([string]$Servers)
    if ($script:Busy) { return }
    $script:Busy = $true
    Start-BusyBar
    try { [void](Invoke-BgFn 'Invoke-DnsCore' @($Servers)) }
    catch { Write-Log ('Error: ' + $_.Exception.Message) }
    finally { $script:Busy = $false; Stop-BusyBar }
}

function Invoke-DnsCore {
    param([string]$Servers)
    $list = @()
    if ($Servers) { $list = @($Servers -split ',') }
    foreach ($ad in (Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq 'Up' })) {
        if ($list.Count -gt 0) {
            Set-DnsClientServerAddress -InterfaceIndex $ad.ifIndex -ServerAddresses $list -ErrorAction SilentlyContinue
        } else {
            Set-DnsClientServerAddress -InterfaceIndex $ad.ifIndex -ResetServerAddresses -ErrorAction SilentlyContinue
        }
    }
    & ipconfig.exe /flushdns 2>$null | Out-Null
    if ($list.Count -gt 0) { Write-Log ('DNS set to ' + ($list -join ', ')) } else { Write-Log 'DNS set to automatic (DHCP).' }
}

function Install-FeaturesCore {
    param([string[]]$ids)
    foreach ($id in $ids) {
        Write-Log ('Installing ' + $id + ' - this can take a few minutes ...')
        try {
            Enable-WindowsOptionalFeature -Online -FeatureName $id -All -NoRestart -ErrorAction Stop | Out-Null
            Write-Log '   done'
        } catch {
            Write-Log ('   failed: ' + $_.Exception.Message)
        }
    }
}

function Install-SelectedFeatures {
    if ($script:Busy) { return }
    $ids = @()
    foreach ($c in $script:FeatureBoxes) { if ($c.IsChecked) { $ids += [string]$c.Tag } }
    if ($ids.Count -eq 0) { Write-Log 'No feature selected.'; return }
    $script:Busy = $true
    Set-BusyUi $true
    try {
        [void](Invoke-BgFn 'Install-FeaturesCore' @(,[string[]]$ids))
    } catch {
        Write-Log ('   failed: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Set-BusyUi $false
    }
}

function Build-ConfigUi {
    $featureHost = Get-Ui 'FeatureHost'
    $features = @(
        @{ Id = 'NetFx3';                        Name = '.NET Framework 3.5';    Desc = 'Needed by older games and programs.' },
        @{ Id = 'DirectPlay';                    Name = 'DirectPlay';            Desc = 'Needed by some old games.' },
        @{ Id = 'MediaPlayback';                 Name = 'Legacy media features'; Desc = 'Windows Media Player and old codecs.' },
        @{ Id = 'TelnetClient';                  Name = 'Telnet client';         Desc = 'Command line network tool.' },
        @{ Id = 'Containers-DisposableClientVM'; Name = 'Windows Sandbox';       Desc = 'A throw-away desktop for testing files. Needs virtualization.' }
    )
    foreach ($f in $features) {
        $cb = New-Object System.Windows.Controls.CheckBox
        $cb.Width = 300
        $cb.Margin = New-Object System.Windows.Thickness(0, 0, 26, 0)
        $cb.Tag = $f.Id
        $stack = New-Object System.Windows.Controls.StackPanel
        $t1 = New-Object System.Windows.Controls.TextBlock
        $t1.Text = $f.Name
        $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
        $t2 = New-Object System.Windows.Controls.TextBlock
        $t2.Text = $f.Desc
        $t2.FontSize = 12
        $t2.TextWrapping = 'Wrap'
        $t2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
        [void]$stack.Children.Add($t1)
        [void]$stack.Children.Add($t2)
        $cb.Content = $stack
        [void]$featureHost.Children.Add($cb)
        [void]$script:FeatureBoxes.Add($cb)
    }

    $fixHost = Get-Ui 'FixHost'
    [void]$fixHost.Children.Add((New-ConfigButton 'Reset Windows Update' 'wu' { Invoke-Fix ([string]$args[0].Tag) }))
    [void]$fixHost.Children.Add((New-ConfigButton 'Reset network stack' 'net' { Invoke-Fix ([string]$args[0].Tag) }))
    [void]$fixHost.Children.Add((New-ConfigButton 'Check and repair system files' 'sfc' { Invoke-Fix ([string]$args[0].Tag) }))
    [void]$fixHost.Children.Add((New-ConfigButton 'Restart Explorer' 'explorer' { Invoke-Fix ([string]$args[0].Tag) }))

    $cleanHost = Get-Ui 'CleanHost'
    foreach ($b in @(
            @('Clear shader caches', 'shader'), @('Clear standby RAM', 'standby'), @('Trim SSDs', 'trim'), @('Flush DNS cache', 'dns'),
            @('Clear Discord cache', 'discord'), @('Clear Roblox cache', 'roblox'), @('Clear FiveM cache', 'fivem'), @('Clear Epic Launcher cache', 'epic'))) {
        [void]$cleanHost.Children.Add((New-ConfigButton ([string]$b[0]) ([string]$b[1]) { Invoke-Tool ([string]$args[0].Tag) }))
    }

    $gpuHost = Get-Ui 'GpuHost'
    foreach ($b in @(
            @('Show GPU status', 'gpustatus'), @('Power limit: card default', 'pldef'), @('Power limit: 90%', 'pllow'), @('Power limit: maximum', 'plmax'),
            @('Clock: keep high', 'clklock'), @('Clock: free again', 'clkfree'), @('NVIDIA Control Panel', 'nvcp'), @('Windows graphics settings', 'wingfx'))) {
        [void]$gpuHost.Children.Add((New-ConfigButton ([string]$b[0]) ([string]$b[1]) { Invoke-Tool ([string]$args[0].Tag) }))
    }

    $dnsHost = Get-Ui 'DnsHost'
    [void]$dnsHost.Children.Add((New-ConfigButton 'Automatic (DHCP)' '' { Invoke-Dns ([string]$args[0].Tag) }))
    [void]$dnsHost.Children.Add((New-ConfigButton 'Cloudflare 1.1.1.1' '1.1.1.1,1.0.0.1' { Invoke-Dns ([string]$args[0].Tag) }))
    [void]$dnsHost.Children.Add((New-ConfigButton 'Google 8.8.8.8' '8.8.8.8,8.8.4.4' { Invoke-Dns ([string]$args[0].Tag) }))
    [void]$dnsHost.Children.Add((New-ConfigButton 'Quad9 9.9.9.9' '9.9.9.9,149.112.112.112' { Invoke-Dns ([string]$args[0].Tag) }))
    [void]$dnsHost.Children.Add((New-ConfigButton 'AdGuard' '94.140.14.14,94.140.15.15' { Invoke-Dns ([string]$args[0].Tag) }))

    $panelHost = Get-Ui 'PanelHost'
    $panels = @(
        @('Control Panel', 'control.exe'), @('Computer Management', 'compmgmt.msc'), @('Device Manager', 'devmgmt.msc'),
        @('Disk Management', 'diskmgmt.msc'), @('Services', 'services.msc'), @('Task Scheduler', 'taskschd.msc'),
        @('Network Connections', 'ncpa.cpl'), @('Power Options', 'powercfg.cpl'), @('Sound', 'mmsys.cpl'),
        @('System Properties', 'sysdm.cpl'), @('Programs and Features', 'appwiz.cpl'), @('Registry Editor', 'regedit.exe'),
        @('Resource Monitor', 'resmon.exe')
    )
    foreach ($p in $panels) {
        [void]$panelHost.Children.Add((New-ConfigButton $p[0] $p[1] { Start-Process -FilePath ([string]$args[0].Tag) }))
    }
}

function Restore-AllCore {
    Restore-Svc
    Enable-BackedUpTasks
    Restore-StartupEntries
}

function Set-UpdatesCore {
    param([string]$Mode)
        $wu = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate'
        $au = $wu + '\AU'
        if ($Mode -eq 'Disable') {
            Set-Reg $au 'NoAutoUpdate' 1
            Disable-Svc @('wuauserv', 'UsoSvc', 'DoSvc')
            Disable-Tasks $script:TasksUpdate
            Write-Log 'Windows Update is off. Remember to update by hand from time to time.'
        } else {
            Remove-Reg $au 'NoAutoUpdate'
            Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\wuauserv' 'Start' 3
            Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\UsoSvc' 'Start' 2
            Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Services\DoSvc' 'Start' 2
            foreach ($t in $script:TasksUpdate) {
                $x = Split-TaskPath $t
                Enable-ScheduledTask -TaskPath $x.Path -TaskName $x.Name -ErrorAction SilentlyContinue | Out-Null
            }
            if ($Mode -eq 'Security') {
                Set-Reg $wu 'DeferFeatureUpdates' 1
                Set-Reg $wu 'DeferFeatureUpdatesPeriodInDays' 365
                Set-Reg $wu 'DeferQualityUpdates' 1
                Set-Reg $wu 'DeferQualityUpdatesPeriodInDays' 4
                Set-Reg $wu 'ExcludeWUDriversInQualityUpdate' 1
                Write-Log 'Security updates install after 4 days, feature updates wait a year, drivers are left alone.'
            } else {
                Remove-RegKey $wu
                Write-Log 'Windows Update is back to the Windows default.'
            }
            try { Start-Service -Name wuauserv -ErrorAction SilentlyContinue } catch { }
        }
}

function Set-Updates {
    param([string]$Mode)
    if ($script:Busy) { return }
    $script:Busy = $true
    Set-BusyUi $true
    try {
        [void](Invoke-BgFn 'Set-UpdatesCore' @($Mode))
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Set-BusyUi $false
    }
}

# ---------------------------------------------------------------------------
#  Device, processes, dashboard
# ---------------------------------------------------------------------------
function Update-Footer {
    $type = 'PC'
    if ($script:IsLaptop) { $type = 'Laptop' }
    if ($script:TxtFooter) { $script:TxtFooter.Text = ('shoy {0}' -f $script:Version) }
    $chip = Get-Ui 'ChipDevice'
    if ($chip) { $chip.Text = $type }
}

function Update-DeviceUi {
    $type = 'PC'
    if ($script:IsLaptop) { $type = 'Laptop' }
    $how = 'found automatically'
    if ($script:DevMode -ne 'Auto') { $how = 'set by you' }
    (Get-Ui 'TxtDevice').Text = ('{0}   ({1})' -f $type, $how)
    foreach ($pair in @(@('BtnDevAuto', 'Auto'), @('BtnDevPC', 'PC'), @('BtnDevLaptop', 'Laptop'))) {
        $b = Get-Ui $pair[0]
        if ($script:DevMode -eq $pair[1]) { $b.Style = $script:Window.FindResource('Primary') }
        else { $b.Style = $script:Window.FindResource('Ghost') }
    }
    Update-Footer
}

function Set-DeviceMode {
    param([string]$Mode)
    $script:DevMode = $Mode
    if ($Mode -eq 'PC') { $script:IsLaptop = $false }
    elseif ($Mode -eq 'Laptop') { $script:IsLaptop = $true }
    else { $script:IsLaptop = ((Get-DeviceType) -eq 'Laptop') }
    Update-DeviceUi
    Write-Log ('Device mode: ' + $Mode)
}

function Get-ProcCount {
    if ($script:PerfOk) {
        try { return [int][ShoyPerf]::ProcCount() } catch { }
    }
    return @(Get-Process -ErrorAction SilentlyContinue).Count
}

# draws the arc of one ring gauge (centre 46,46 radius 38, starts at the top, runs clockwise)
function Update-Ring {
    param([string]$Name, [double]$Pct)
    $p = Get-Ui $Name
    if (-not $p) { return }
    if ($Pct -lt 0.6) { $p.Data = $null; return }
    $inv = [System.Globalization.CultureInfo]::InvariantCulture
    $a = ([Math]::Min($Pct, 99.9) / 100.0) * 2.0 * [Math]::PI
    $x = 46.0 + 38.0 * [Math]::Sin($a)
    $y = 46.0 - 38.0 * [Math]::Cos($a)
    $large = 0
    if ($a -gt [Math]::PI) { $large = 1 }
    $d = ('M 46,8 A 38,38 0 {0} 1 {1},{2}' -f $large, $x.ToString('0.##', $inv), $y.ToString('0.##', $inv))
    $p.Data = [System.Windows.Media.Geometry]::Parse($d)
}

function Set-Ring {
    param([string]$Name, [double]$Pct)
    if ($null -eq $script:RingTarget) { $script:RingTarget = @{} }
    if ($null -eq $script:RingCur) { $script:RingCur = @{} }
    $script:RingTarget[$Name] = [Math]::Max(0.0, [Math]::Min(100.0, $Pct))
    if (-not $script:Settings.anim) {
        $script:RingCur[$Name] = $script:RingTarget[$Name]
        Update-Ring $Name $script:RingTarget[$Name]
        return
    }
    if (-not $script:RingTimer) {
        $script:RingTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:RingTimer.Interval = [TimeSpan]::FromMilliseconds(30)
        $script:RingTimer.Add_Tick({
            $moving = $false
            foreach ($k in @($script:RingTarget.Keys)) {
                $cur = 0.0
                if ($script:RingCur.ContainsKey($k)) { $cur = [double]$script:RingCur[$k] }
                $tg = [double]$script:RingTarget[$k]
                if ($cur -eq $tg) { continue }
                $diff = $tg - $cur
                if ([Math]::Abs($diff) -lt 0.4) { $cur = $tg } else { $cur = $cur + $diff * 0.26; $moving = $true }
                $script:RingCur[$k] = $cur
                Update-Ring $k $cur
            }
            if (-not $moving) { $script:RingTimer.Stop() }
        })
    }
    if (-not $script:RingTimer.IsEnabled) { $script:RingTimer.Start() }
}

# CPU history line under the LIVE heading
function Update-Spark {
    try {
        $hostEl = Get-Ui 'SparkHost'
        $w = [double]$hostEl.ActualWidth
        $h = [double]$hostEl.ActualHeight
        if (($w -lt 20) -or ($h -lt 10) -or ($script:CpuHist.Count -lt 2)) { return }
        $n = $script:CpuHist.Count
        $step = $w / 39.0
        $pts = New-Object System.Windows.Media.PointCollection
        $poly = New-Object System.Windows.Media.PointCollection
        $x0 = $w - ($n - 1) * $step
        [void]$poly.Add((New-Object System.Windows.Point($x0, $h)))
        for ($i = 0; $i -lt $n; $i++) {
            $y = $h - 3.0 - ([double]$script:CpuHist[$i] / 100.0) * ($h - 8.0)
            $pt = New-Object System.Windows.Point(($x0 + $i * $step), $y)
            [void]$pts.Add($pt)
            [void]$poly.Add($pt)
        }
        [void]$poly.Add((New-Object System.Windows.Point($w, $h)))
        (Get-Ui 'CpuLine').Points = $pts
        (Get-Ui 'CpuArea').Points = $poly
    } catch { }
}

function Update-ProcState {
    param([int]$Count)
    $chip = Get-Ui 'ChipProc'
    $txt = Get-Ui 'TxtProcState'
    $label = 'Heavy'
    $bg = '#26EF4444'; $fg = '#F87171'
    if ($Count -le ($script:ProcessTarget + 5)) { $label = 'NASA level'; $bg = '#2622C55E'; $fg = '#4ADE80' }
    elseif ($Count -le ($script:ProcessTarget + 35)) { $label = 'Lean'; $bg = '#2622C55E'; $fg = '#4ADE80' }
    elseif ($Count -le 140) { $label = 'Normal'; $bg = '#26F59E0B'; $fg = '#FBBF24' }
    $txt.Text = $label
    $txt.Foreground = New-Brush $fg
    $chip.Background = New-Brush $bg
}

function Update-SideStatus {
    try {
        (Get-Ui 'SideProcs').Text = ('{0} processes' -f (Get-ProcCount))
        if ($script:BoostOn) { (Get-Ui 'SideBoost').Text = 'Game Boost is on' }
        else { (Get-Ui 'SideBoost').Text = ('Goal: about {0}' -f $script:ProcessTarget) }
    } catch { }
}

function Update-Stats {
    if ($script:Busy) { return }
    if ($script:BoostOn -and $script:GameRunning) { return }
    if ($script:Window.WindowState -eq [System.Windows.WindowState]::Minimized) { return }
    Update-SideStatus
    if ($script:Page -ne 'Dash') { return }
    $script:StatTick++
    try {
        $load = 0
        if ($script:PerfOk) { $load = [int][ShoyPerf]::Cpu() }
        else {
            $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop
            $load = [int][Math]::Round([double](($cpu | Measure-Object -Property LoadPercentage -Average).Average))
        }
        if (-not $script:CpuName) {
            try { $script:CpuName = (([string](Get-ItemProperty -LiteralPath 'HKLM:\HARDWARE\DESCRIPTION\System\CentralProcessor\0' -ErrorAction Stop).ProcessorNameString) -replace '\s+', ' ').Trim() } catch { $script:CpuName = 'CPU' }
        }
        (Get-Ui 'StatCpu').Text = ('{0}%' -f $load)
        (Get-Ui 'SubCpu').Text = $script:CpuName
        Set-Ring 'RingCpu' $load
        Set-RingColor 'RingCpu' $load
        $script:StatCpuV = $load
        [void]$script:CpuHist.Add($load)
        while ($script:CpuHist.Count -gt 40) { $script:CpuHist.RemoveAt(0) }
        Update-Spark
    } catch { }
    try {
        $total = 0.0; $used = 0.0; $pct = 0.0
        if ($script:PerfOk) {
            $m = [ShoyPerf]::Mem()
            $total = $m[0]; $used = $m[1]; $pct = $m[2]
        } else {
            $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
            $total = [double]$os.TotalVisibleMemorySize / 1MB
            $used = $total - ([double]$os.FreePhysicalMemory / 1MB)
            if ($total -gt 0) { $pct = 100.0 * $used / $total }
        }
        (Get-Ui 'StatRam').Text = ('{0}%' -f [int][Math]::Round($pct))
        (Get-Ui 'SubRam').Text = ('{0:N1} / {1:N1} GB' -f $used, $total)
        Set-Ring 'RingRam' $pct
        Set-RingColor 'RingRam' $pct
        $script:StatRamV = $pct
    } catch { }
    if (($script:StatTick % 5) -eq 1) {
        try {
            $d = New-Object System.IO.DriveInfo ($env:SystemDrive)
            $totalGb = [double]$d.TotalSize / 1GB
            $freeGb = [double]$d.AvailableFreeSpace / 1GB
            $pct = 100.0 * ($totalGb - $freeGb) / $totalGb
            (Get-Ui 'StatDisk').Text = ('{0}%' -f [int][Math]::Round($pct))
            (Get-Ui 'SubDisk').Text = ('{0:N0} GB free' -f $freeGb)
            Set-Ring 'RingDisk' $pct
            Set-RingColor 'RingDisk' $pct
            $script:StatDiskV = $pct
        } catch { }
    }
    try { Update-PcModel $script:StatCpuV $script:StatRamV $script:StatDiskV } catch { }
    try {
        $n = Get-ProcCount
        Set-CountText 'StatProc' $n
        Set-BarValue (Get-Ui 'BarProc') ([Math]::Min($n, 250))
        $left = $n - $script:ProcessTarget
        if ($left -gt 0) { (Get-Ui 'SubProc').Text = ('goal: about {0}  -  {1} to go' -f $script:ProcessTarget, $left) }
        else { (Get-Ui 'SubProc').Text = ('goal: about {0}  -  reached' -f $script:ProcessTarget) }
        if (-not $script:ProcBase) { $script:ProcBase = @{ Procs = $n; Threads = 0; Time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') } }
        (Get-Ui 'SubProc').Text = ('start {0} -> now {1} ({2:+0;-0;0})   ' -f $script:ProcBase.Procs, $n, ($n - [int]$script:ProcBase.Procs)) + (Get-Ui 'SubProc').Text
        Update-ProcState $n
        if (($script:StatTick % 3) -eq 1) { $script:SvcPending = Get-SvchostPending }
        if ($script:SvcPending -and $script:SvcPending.Pending) {
            (Get-Ui 'SubProc').Text = (Get-Ui 'SubProc').Text + ('  -  restart pending: about {0} processes will merge' -f ([Math]::Max(0, $script:SvcPending.N - 10)))
        }
    } catch { }
}


# ---------------------------------------------------------------------------
#  Specs page
# ---------------------------------------------------------------------------
$script:SpecsLoaded = $false
$script:SpecsText   = $null

$script:CimCache = @{}
function Get-CimSafe {
    param([string]$Class)
    if ($script:CimCache -and $script:CimCache.ContainsKey($Class)) { return @($script:CimCache[$Class]) }
    try { return @(Get-CimInstance -ClassName $Class -ErrorAction Stop) } catch { return @() }
}

function Get-SpecsBulk {
    $h = @{}
    foreach ($c in @('Win32_BIOS', 'Win32_BaseBoard', 'Win32_Battery', 'Win32_ComputerSystem', 'Win32_DiskDrive', 'Win32_LogicalDisk', 'Win32_OperatingSystem', 'Win32_PhysicalMemory', 'Win32_Processor', 'Win32_VideoController')) {
        try { $h[$c] = @(Get-CimInstance -ClassName $c -ErrorAction Stop) } catch { $h[$c] = @() }
    }
    try { $h['PhysicalDisk'] = @(Get-PhysicalDisk -ErrorAction Stop) } catch { $h['PhysicalDisk'] = @() }
    try { $h['NetAdapter'] = @(Get-NetAdapter -Physical -ErrorAction Stop | Where-Object { $_.Status -eq 'Up' }) } catch { $h['NetAdapter'] = @() }
    return $h
}

function Add-SpecCard {
    param([string]$Title, $Rows)
    $hostPanel = Get-Ui 'SpecsHost'
    [void]$script:SpecsText.AppendLine($Title.ToUpper())

    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = New-Object System.Windows.CornerRadius(16)
    $card.Padding = New-Object System.Windows.Thickness(18, 14, 18, 8)
    $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 12)
    $card.Style = $script:Window.FindResource('Card')

    $stack = New-Object System.Windows.Controls.StackPanel
    $h = New-Object System.Windows.Controls.TextBlock
    $h.Text = $Title
    $h.FontSize = 15
    $h.FontWeight = [System.Windows.FontWeights]::SemiBold
    $h.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
    $h.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Acc3')
    [void]$stack.Children.Add($h)

    foreach ($r in $Rows) {
        $g = New-Object System.Windows.Controls.Grid
        $g.Margin = New-Object System.Windows.Thickness(0, 0, 0, 7)
        $c1 = New-Object System.Windows.Controls.ColumnDefinition
        $c1.Width = New-Object System.Windows.GridLength(170)
        $c2 = New-Object System.Windows.Controls.ColumnDefinition
        $c2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
        [void]$g.ColumnDefinitions.Add($c1)
        [void]$g.ColumnDefinitions.Add($c2)

        $l = New-Object System.Windows.Controls.TextBlock
        $l.Text = [string]$r[0]
        $l.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt3')
        $v = New-Object System.Windows.Controls.TextBlock
        $v.Text = [string]$r[1]
        $v.TextWrapping = 'Wrap'
        $v.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt')
        [System.Windows.Controls.Grid]::SetColumn($v, 1)
        [void]$g.Children.Add($l)
        [void]$g.Children.Add($v)
        [void]$stack.Children.Add($g)
        [void]$script:SpecsText.AppendLine(('  {0,-18} {1}' -f $r[0], $r[1]))
    }
    [void]$script:SpecsText.AppendLine('')
    $card.Child = $stack
    [void]$hostPanel.Children.Add($card)
    Start-ItemEnter $card ([Math]::Min(360, ($hostPanel.Children.Count - 1) * 45))
}

# ---------------------------------------------------------------------------
#  Background scan for the Specs page: mouse, keyboard, overclocking check.
#  It runs in its own runspace, so a slow device query can never freeze the window.
# ---------------------------------------------------------------------------
$script:ScanPs     = $null
$script:ScanRs     = $null
$script:ScanHandle = $null
$script:ScanStart  = $null
$script:ScanTimer  = $null
$script:ScanId     = 0

function Get-FunctionSource {
    param([string[]]$Names)
    $sb = New-Object System.Text.StringBuilder
    foreach ($n in $Names) {
        $c = Get-Command $n -CommandType Function -ErrorAction SilentlyContinue
        if ($c) {
            [void]$sb.AppendLine('function ' + $n + ' {')
            [void]$sb.AppendLine([string]$c.Definition)
            [void]$sb.AppendLine('}')
        }
    }
    return $sb.ToString()
}

function Get-SpecScanScript {
    $lap = '$false'
    if ($script:IsLaptop) { $lap = '$true' }
    $vend = @()
    foreach ($k in $script:UsbVendors.Keys) { $vend += ("'" + $k + "' = '" + ([string]$script:UsbVendors[$k]).Replace("'", '') + "'") }
    $head = ('$script:IsLaptop = ' + $lap + "`r`n" + '$script:UsbVendors = @{ ' + ($vend -join '; ') + " }`r`n")
    $funcs = Get-FunctionSource @('Get-RegValue', 'Get-CimSafe', 'Invoke-Native', 'Get-NvidiaSmi', 'Get-NvidiaNumber', 'Get-DeviceProp', 'Get-InputDevices', 'Format-InputDevice', 'Get-InputSettingsRows', 'Get-OverclockRows')
    $tail = @'
$out = [ordered]@{ Mouse = @(); Keyboard = @(); Input = @(); OC = @(); Errors = @() }
try { $out.Mouse = @(Get-InputDevices 'Mouse' | ForEach-Object { Format-InputDevice $_ }) } catch { $out.Errors += ('mouse: ' + $_.Exception.Message) }
try { $out.Keyboard = @(Get-InputDevices 'Keyboard' | ForEach-Object { Format-InputDevice $_ }) } catch { $out.Errors += ('keyboard: ' + $_.Exception.Message) }
try { $r = Get-InputSettingsRows; $out.Input = @($r.ToArray()) } catch { $out.Errors += ('input: ' + $_.Exception.Message) }
try { $r = Get-OverclockRows; $out.OC = @($r.ToArray()) } catch { $out.Errors += ('overclock: ' + $_.Exception.Message) }
[pscustomobject]$out
'@
    return ($head + $funcs + $tail)
}

function Show-SpecScan {
    param($Res, [string]$Err)
    $r = $null
    try { $r = @($Res | Where-Object { $_ -and $_.PSObject.Properties['Mouse'] }) | Select-Object -Last 1 } catch { }
    if (-not $r) {
        Write-Log ('Device scan did not finish. ' + $Err)
        try { Add-Content -LiteralPath ($script:Root + '\error.log') -Value ('[{0}] specs scan: {1}' -f (Get-Date), $Err) } catch { }
        return
    }
    foreach ($e in @($r.Errors)) {
        if ($e) {
            Write-Log ('   scan note: ' + $e)
            try { Add-Content -LiteralPath ($script:Root + '\error.log') -Value ('[{0}] specs scan: {1}' -f (Get-Date), $e) } catch { }
        }
    }
    $script:LastScan = $r
    try { Update-InputDevices } catch { }
    if ($script:ScanTarget -eq 'Input') { return }
    foreach ($kind in @('Mouse', 'Keyboard')) {
        $rows = New-Object System.Collections.ArrayList
        $i = 0
        foreach ($line in @($r.$kind)) {
            if (-not $line) { continue }
            $i++
            [void]$rows.Add(@(($kind + ' ' + $i), [string]$line))
        }
        if ($rows.Count -eq 0) { [void]$rows.Add(@($kind, 'none found')) }
        Add-SpecCard $kind $rows
    }
    if (@($r.Input).Count -gt 0) { Add-SpecCard 'Input settings' @($r.Input) }
    if (@($r.OC).Count -gt 0) { Add-SpecCard 'Overclocking check' @($r.OC) }
    Write-Log 'Mouse, keyboard and overclocking check loaded.'
}

function Complete-SpecScan {
    try {
        if (-not $script:ScanHandle) { if ($script:ScanTimer) { $script:ScanTimer.Stop() }; return }
        $late = (((Get-Date) - $script:ScanStart).TotalSeconds -gt 90)
        if ((-not $script:ScanHandle.IsCompleted) -and (-not $late)) { return }
        $script:ScanTimer.Stop()
        $res = $null
        $err = ''
        if ($script:ScanHandle.IsCompleted) {
            try { $res = @($script:ScanPs.EndInvoke($script:ScanHandle)) } catch { $err = $_.Exception.Message }
        } else {
            $err = 'it took longer than 90 seconds'
            try { [void]$script:ScanPs.BeginStop($null, $null) } catch { }
        }
        $script:ScanHandle = $null
        try { $script:ScanPs.Dispose() } catch { }
        try { $script:ScanRs.Dispose() } catch { }
        Show-SpecScan $res $err
    } catch {
        try { $script:ScanTimer.Stop() } catch { }
        try { Write-Log ('Device scan error: ' + $_.Exception.Message) } catch { }
    }
}

function Start-SpecScan {
    param([string]$Target = 'Specs')
    try {
        $script:ScanTarget = $Target
        $script:ScanId++
        if ($script:ScanHandle) {
            try { [void]$script:ScanPs.BeginStop($null, $null) } catch { }
            $script:ScanHandle = $null
        }
        $script:ScanRs = [runspacefactory]::CreateRunspace()
        $script:ScanRs.ApartmentState = 'MTA'
        $script:ScanRs.Open()
        $script:ScanPs = [powershell]::Create()
        $script:ScanPs.Runspace = $script:ScanRs
        [void]$script:ScanPs.AddScript((Get-SpecScanScript))
        $script:ScanStart = Get-Date
        $script:ScanHandle = $script:ScanPs.BeginInvoke()
        if (-not $script:ScanTimer) {
            $script:ScanTimer = New-Object System.Windows.Threading.DispatcherTimer
            $script:ScanTimer.Interval = [TimeSpan]::FromMilliseconds(300)
            $script:ScanTimer.Add_Tick({ Complete-SpecScan })
        }
        $script:ScanTimer.Start()
    } catch {
        Write-Log ('Could not start the device scan: ' + $_.Exception.Message)
    }
}

function Update-Specs {
    if ($script:Busy) { return }
    $script:Busy = $true
    try {
        (Get-Ui 'SpecsHost').Children.Clear()
        $script:SpecsText = New-Object System.Text.StringBuilder
        [void]$script:SpecsText.AppendLine('shoy specs')
        [void]$script:SpecsText.AppendLine('')
        Write-Log 'Reading hardware information ...'
        Update-Ui
        try { $sb = @(Invoke-BgFn 'Get-SpecsBulk'); if ($sb.Count -gt 0) { $script:CimCache = $sb[$sb.Count - 1] } } catch { $script:CimCache = @{} }

        # --- System ---
        $os    = @(Get-CimSafe 'Win32_OperatingSystem')    | Select-Object -First 1
        $cs    = @(Get-CimSafe 'Win32_ComputerSystem')     | Select-Object -First 1
        $bb    = @(Get-CimSafe 'Win32_BaseBoard')          | Select-Object -First 1
        $bios  = @(Get-CimSafe 'Win32_BIOS')               | Select-Object -First 1
        $rows = New-Object System.Collections.ArrayList
        $type = 'PC'
        if ($script:IsLaptop) { $type = 'Laptop' }
        [void]$rows.Add(@('Device type', $type))
        if ($cs) { [void]$rows.Add(@('Manufacturer / model', ('{0} {1}' -f $cs.Manufacturer, $cs.Model).Trim())) }
        if ($bb) { [void]$rows.Add(@('Mainboard', ('{0} {1}' -f $bb.Manufacturer, $bb.Product).Trim())) }
        if ($bios) { [void]$rows.Add(@('BIOS', [string]$bios.SMBIOSBIOSVersion)) }
        if ($os) {
            [void]$rows.Add(@('Windows', ('{0}  (build {1})' -f $os.Caption, $os.BuildNumber)))
            [void]$rows.Add(@('Architecture', [string]$os.OSArchitecture))
            try {
                $up = (Get-Date) - $os.LastBootUpTime
                [void]$rows.Add(@('Uptime', ('{0} d {1} h {2} min' -f $up.Days, $up.Hours, $up.Minutes)))
            } catch { }
        }
        Add-SpecCard 'System' $rows

        # --- Processor ---
        $rows = New-Object System.Collections.ArrayList
        foreach ($cpu in (Get-CimSafe 'Win32_Processor')) {
            [void]$rows.Add(@('Processor', ([string]$cpu.Name).Trim()))
            [void]$rows.Add(@('Cores / threads', ('{0} / {1}' -f $cpu.NumberOfCores, $cpu.NumberOfLogicalProcessors)))
            [void]$rows.Add(@('Base clock', ('{0:N2} GHz' -f ([double]$cpu.MaxClockSpeed / 1000))))
            if ($cpu.L3CacheSize) { [void]$rows.Add(@('L3 cache', ('{0:N0} MB' -f ([double]$cpu.L3CacheSize / 1024)))) }
        }
        if ($rows.Count -gt 0) { Add-SpecCard 'Processor' $rows }

        # --- Graphics ---
        $n = 0
        foreach ($gpu in (Get-CimSafe 'Win32_VideoController')) {
            $n++
            $rows = New-Object System.Collections.ArrayList
            [void]$rows.Add(@('Graphics card', [string]$gpu.Name))
            if ($gpu.DriverVersion) { [void]$rows.Add(@('Driver', [string]$gpu.DriverVersion)) }
            if ($gpu.AdapterRAM -and [double]$gpu.AdapterRAM -gt 0) {
                $gb = [double]$gpu.AdapterRAM / 1GB
                if ($gb -ge 3.99) { [void]$rows.Add(@('Video memory', '4 GB or more (Windows reports at most 4 GB here)')) }
                else { [void]$rows.Add(@('Video memory', ('{0:N1} GB' -f $gb))) }
            }
            if ($gpu.CurrentHorizontalResolution) {
                [void]$rows.Add(@('Resolution', ('{0} x {1} @ {2} Hz' -f $gpu.CurrentHorizontalResolution, $gpu.CurrentVerticalResolution, $gpu.CurrentRefreshRate)))
            }
            Add-SpecCard ('Graphics ' + $n) $rows
        }

        # --- Memory ---
        $rows = New-Object System.Collections.ArrayList
        if ($cs) { [void]$rows.Add(@('Installed', ('{0:N1} GB' -f ([double]$cs.TotalPhysicalMemory / 1GB)))) }
        $ddr = @{ 20 = 'DDR'; 21 = 'DDR2'; 24 = 'DDR3'; 26 = 'DDR4'; 34 = 'DDR5' }
        $i = 0
        foreach ($m in (Get-CimSafe 'Win32_PhysicalMemory')) {
            $i++
            $speed = $m.ConfiguredClockSpeed
            if (-not $speed) { $speed = $m.Speed }
            $kind = $ddr[[int]$m.SMBIOSMemoryType]
            if (-not $kind) { $kind = 'RAM' }
            [void]$rows.Add(@(('Module ' + $i), ('{0:N0} GB {1}-{2}  {3}' -f ([double]$m.Capacity / 1GB), $kind, $speed, ([string]$m.Manufacturer).Trim())))
        }
        if ($rows.Count -gt 0) { Add-SpecCard 'Memory' $rows }

        # --- Storage ---
        $rows = New-Object System.Collections.ArrayList
        $found = $false
        try {
            foreach ($d in @($script:CimCache['PhysicalDisk'])) {
                $found = $true
                [void]$rows.Add(@('Disk', ('{0}   ({1}, {2}, {3:N0} GB)' -f $d.FriendlyName, $d.MediaType, $d.BusType, ([double]$d.Size / 1GB))))
            }
        } catch { }
        if (-not $found) {
            foreach ($d in (Get-CimSafe 'Win32_DiskDrive')) {
                [void]$rows.Add(@('Disk', ('{0}   ({1:N0} GB)' -f $d.Model, ([double]$d.Size / 1GB))))
            }
        }
        foreach ($v in (Get-CimSafe 'Win32_LogicalDisk')) {
            if ([int]$v.DriveType -ne 3 -or -not $v.Size) { continue }
            [void]$rows.Add(@(([string]$v.DeviceID), ('{0:N0} GB free of {1:N0} GB  ({2})' -f ([double]$v.FreeSpace / 1GB), ([double]$v.Size / 1GB), $v.FileSystem)))
        }
        if ($rows.Count -gt 0) { Add-SpecCard 'Storage' $rows }

        # --- Network ---
        $rows = New-Object System.Collections.ArrayList
        try {
            foreach ($ad in @($script:CimCache['NetAdapter'])) {
                [void]$rows.Add(@([string]$ad.Name, ('{0}   ({1})' -f $ad.InterfaceDescription, $ad.LinkSpeed)))
            }
        } catch { }
        if ($rows.Count -gt 0) { Add-SpecCard 'Network' $rows }

        # --- Mouse, keyboard, overclocking check: loaded in the background ---
        Write-Log 'Reading mouse, keyboard and graphics card in the background ...'
        Start-SpecScan

        # --- Battery (nur Laptops) ---
        $rows = New-Object System.Collections.ArrayList
        foreach ($bat in (Get-CimSafe 'Win32_Battery')) {
            [void]$rows.Add(@('Charge', ('{0}%' -f $bat.EstimatedChargeRemaining)))
            if ($bat.Name) { [void]$rows.Add(@('Battery', [string]$bat.Name)) }
        }
        if ($rows.Count -gt 0) { Add-SpecCard 'Battery' $rows }

        $script:SpecsLoaded = $true
        $script:CimCache = @{}
        Write-Log 'Hardware information loaded.'
    } catch {
        Write-Log ('Specs error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
    }
}

# ---------------------------------------------------------------------------
#  Input page: mouse and keyboard model, sliders, live tests
# ---------------------------------------------------------------------------
$script:InCtl        = @{}
$script:InputBuilt   = $false
$script:KeyTiles     = @{}
$script:KeyLit       = @{}
$script:MouseParts   = @{}
$script:KeysDown     = @{}
$script:KeysMax      = 0
$script:KeyTest      = $false
$script:InputLoading = $false
$script:InputTimer   = $null
$script:RawOn        = $false
$script:LastScan     = $null
$script:ScanTarget   = 'Specs'

function Initialize-RawTool {
    if ('ShoyRaw' -as [type]) { return $true }
    $src = @'
using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Windows.Interop;

public static class ShoyRaw {
    [StructLayout(LayoutKind.Sequential)]
    struct RAWINPUTDEVICE { public ushort UsagePage; public ushort Usage; public uint Flags; public IntPtr Target; }
    [DllImport("user32.dll", SetLastError = true)]
    static extern bool RegisterRawInputDevices(RAWINPUTDEVICE[] devices, uint count, uint size);
    [DllImport("user32.dll")]
    static extern uint GetRawInputData(IntPtr raw, uint command, IntPtr data, ref uint size, uint headerSize);

    static HwndSourceHook hook;
    static HwndSource source;
    static bool active;
    static long[] ticks = new long[16384];
    static int head;
    static int total;
    static int peak;

    public static bool Start(IntPtr hwnd) {
        try {
            if (source == null) {
                source = HwndSource.FromHwnd(hwnd);
                if (source == null) return false;
                hook = new HwndSourceHook(WndProc);
                source.AddHook(hook);
            }
            RAWINPUTDEVICE[] d = new RAWINPUTDEVICE[1];
            d[0].UsagePage = 1;
            d[0].Usage = 2;
            d[0].Flags = 0x100;
            d[0].Target = hwnd;
            if (!RegisterRawInputDevices(d, 1, (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICE)))) return false;
            active = true;
            head = 0;
            total = 0;
            peak = 0;
            return true;
        } catch (Exception) {
            return false;
        }
    }

    public static void Stop() {
        active = false;
        try {
            RAWINPUTDEVICE[] d = new RAWINPUTDEVICE[1];
            d[0].UsagePage = 1;
            d[0].Usage = 2;
            d[0].Flags = 0x1;
            d[0].Target = IntPtr.Zero;
            RegisterRawInputDevices(d, 1, (uint)Marshal.SizeOf(typeof(RAWINPUTDEVICE)));
        } catch (Exception) { }
    }

    static IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled) {
        if (msg == 0x00FF && active) {
            try {
                uint size = 0;
                uint hdr = (uint)(8 + 2 * IntPtr.Size);
                GetRawInputData(lParam, 0x10000003, IntPtr.Zero, ref size, hdr);
                if (size > 0 && size < 1024) {
                    IntPtr buf = Marshal.AllocHGlobal((int)size);
                    try {
                        if (GetRawInputData(lParam, 0x10000003, buf, ref size, hdr) == size) {
                            int type = Marshal.ReadInt32(buf, 0);
                            if (type == 0) {
                                int x = Marshal.ReadInt32(buf, (int)hdr + 12);
                                int y = Marshal.ReadInt32(buf, (int)hdr + 16);
                                if (x != 0 || y != 0) {
                                    ticks[head] = Stopwatch.GetTimestamp();
                                    head = (head + 1) % ticks.Length;
                                    total++;
                                }
                            }
                        }
                    } finally {
                        Marshal.FreeHGlobal(buf);
                    }
                }
            } catch (Exception) { }
        }
        return IntPtr.Zero;
    }

    // movement reports per second, measured over the last quarter second
    public static int Rate() {
        long limit = Stopwatch.GetTimestamp() - (Stopwatch.Frequency / 4);
        int n = 0;
        int count = Math.Min(total, ticks.Length);
        for (int i = 1; i <= count; i++) {
            int idx = (head - i + ticks.Length) % ticks.Length;
            if (ticks[idx] >= limit) n++; else break;
        }
        int rate = n * 4;
        if (rate > peak) peak = rate;
        return rate;
    }

    public static int Peak() { return peak; }
    public static void ResetPeak() { peak = 0; }
}
'@
    try {
        $refs = @([System.Windows.Interop.HwndSource].Assembly.Location, [System.Windows.DependencyObject].Assembly.Location)
        Add-Type -TypeDefinition $src -ReferencedAssemblies $refs -ErrorAction Stop
        return $true
    } catch {
        Write-Log ('   the polling test could not be prepared: ' + $_.Exception.Message)
        return $false
    }
}

function Set-Spi {
    param([uint32]$Action, [uint32]$Param, [int]$Ptr)
    if (-not (Initialize-Native)) { return }
    try { [void][ShoyNative]::SystemParametersInfo($Action, $Param, [IntPtr]$Ptr, 3) } catch { }
}

function Set-PointerAccel {
    param([bool]$On)
    $m = 'HKCU:\Control Panel\Mouse'
    $speed = 10
    $d = 0
    if ([int]::TryParse([string](Get-RegValue $m 'MouseSensitivity'), [ref]$d)) { $speed = $d }
    if ($On) {
        Set-Reg $m 'MouseSpeed' '1' 'String'
        Set-Reg $m 'MouseThreshold1' '6' 'String'
        Set-Reg $m 'MouseThreshold2' '10' 'String'
        Set-MouseLive 1 6 10 $speed
    } else {
        Set-Reg $m 'MouseSpeed' '0' 'String'
        Set-Reg $m 'MouseThreshold1' '0' 'String'
        Set-Reg $m 'MouseThreshold2' '0' 'String'
        Set-MouseLive 0 0 0 $speed
    }
}

function Update-InputValueText {
    param([string]$Key, [int]$V)
    $t = $script:InCtl[$Key + 'Val']
    if (-not $t) { return }
    switch ($Key) {
        'speed'  { $t.Text = ('{0} of 20   (10 = neutral)' -f $V) }
        'dbl'    { $t.Text = ('{0} ms' -f $V) }
        'scroll' { $t.Text = ('{0} lines' -f $V) }
        'kdelay' { $t.Text = ('{0} ms' -f (($V + 1) * 250)) }
        'krate'  { $t.Text = ('{0:N1} per second' -f (2.5 + $V * 27.5 / 31)) }
    }
}

function Set-InputSlider {
    param([string]$Key, [double]$Value)
    try {
        $v = [int][Math]::Round($Value)
        Update-InputValueText $Key $v
        if ($script:InputLoading) { return }
        $m = 'HKCU:\Control Panel\Mouse'
        $k = 'HKCU:\Control Panel\Keyboard'
        switch ($Key) {
            'speed'  { Set-Reg $m 'MouseSensitivity' ([string]$v) 'String'; Set-Spi 0x0071 0 $v }
            'dbl'    {
                Set-Reg $m 'DoubleClickSpeed' ([string]$v) 'String'
                if (Initialize-Native) { try { [void][ShoyNative]::SetDoubleClickTime([uint32]$v) } catch { } }
            }
            'scroll' { Set-Reg 'HKCU:\Control Panel\Desktop' 'WheelScrollLines' ([string]$v) 'String'; Set-Spi 0x0069 $v 0 }
            'kdelay' {
                Set-Reg $k 'KeyboardDelay' ([string]$v) 'String'
                $r = $script:InCtl['krate']
                if ($r) { Set-KeyboardLive ([int]$r.Value) $v }
            }
            'krate'  {
                Set-Reg $k 'KeyboardSpeed' ([string]$v) 'String'
                $dl = $script:InCtl['kdelay']
                if ($dl) { Set-KeyboardLive $v ([int]$dl.Value) }
            }
        }
    } catch { }
}

function Update-InputPage {
    $script:InputLoading = $true
    try {
        $m = 'HKCU:\Control Panel\Mouse'
        $k = 'HKCU:\Control Panel\Keyboard'
        $pairs = @(
            @('speed', (Get-RegValue $m 'MouseSensitivity'), 10),
            @('dbl', (Get-RegValue $m 'DoubleClickSpeed'), 500),
            @('scroll', (Get-RegValue 'HKCU:\Control Panel\Desktop' 'WheelScrollLines'), 3),
            @('kdelay', (Get-RegValue $k 'KeyboardDelay'), 1),
            @('krate', (Get-RegValue $k 'KeyboardSpeed'), 31)
        )
        foreach ($p in $pairs) {
            $val = [int]$p[2]
            $d = 0
            if ([int]::TryParse([string]$p[1], [ref]$d)) { $val = $d }
            $sl = $script:InCtl[[string]$p[0]]
            if ($sl) {
                if ($val -lt $sl.Minimum) { $val = [int]$sl.Minimum }
                if ($val -gt $sl.Maximum) { $val = [int]$sl.Maximum }
                $sl.Value = [double]$val
                Update-InputValueText ([string]$p[0]) $val
            }
        }
        $b = $script:InCtl['accelBtn']
        if ($b) {
            if ([string](Get-RegValue $m 'MouseSpeed') -eq '0') { $b.Content = 'Pointer acceleration: OFF (click to turn on)' }
            else { $b.Content = 'Pointer acceleration: ON (click to turn off)' }
        }
    } catch { } finally { $script:InputLoading = $false }
}

function Update-InputDevices {
    $r = $script:LastScan
    if (-not $r) { return }
    $m = $script:InCtl['mouseText']
    $k = $script:InCtl['kbText']
    if ($m) {
        $lines = @(@($r.Mouse) | Where-Object { $_ })
        if ($lines.Count -eq 0) { $m.Text = 'No mouse found' } else { $m.Text = ($lines -join "`n") }
    }
    if ($k) {
        $lines = @(@($r.Keyboard) | Where-Object { $_ })
        if ($lines.Count -eq 0) { $k.Text = 'No keyboard found' } else { $k.Text = ($lines -join "`n") }
    }
}

function Invoke-TweakIds {
    param([string[]]$Ids, [bool]$Apply)
    if ($script:Busy) { return }
    foreach ($id in $Ids) {
        $tw = @($script:Tweaks | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
        if (-not $tw) { continue }
        try {
            if ($Apply) { Write-Log ('Apply: ' + $tw.Name); & $tw.Apply }
            elseif ($tw.Undo) { Write-Log ('Undo: ' + $tw.Name); & $tw.Undo }
        } catch { Write-Log ('   error: ' + $_.Exception.Message) }
        Update-Ui
    }
    Write-Log 'Done. Sign out and in again (or restart) so every part is active.'
}

function Reset-KeyModel {
    $script:KeysDown = @{}
    $script:KeysMax = 0
    foreach ($n in @($script:KeyTiles.Keys)) { Set-KeyTile ([string]$n) $false $true }
    $t = $script:InCtl['keyStat']
    if ($t) {
        if ($script:KeyTest) { $t.Text = 'Key test is on: press keys, hold several at once.' }
        else { $t.Text = 'Key test is off. Click "Start key test", then press keys.' }
    }
}

function Set-KeyTile {
    param([string]$Name, [bool]$Down, [bool]$Instant = $false)
    $lit = $script:KeyLit[$Name]
    if (-not $lit) { return }
    $lit.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
    if ($Down) { $lit.Opacity = 1.0; return }
    if ($Instant -or (-not $script:Settings.anim)) { $lit.Opacity = 0.0; return }
    if ($lit.Opacity -gt 0.01) { $lit.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 340)) }
}

function Receive-InputKey {
    param($E, [bool]$Down)
    try {
        if (($script:Page -ne 'Input') -or (-not $script:KeyTest)) { return }
        $name = [string]$E.Key
        if ($name -eq 'System') { $name = [string]$E.SystemKey }
        if ($name -eq 'ImeProcessed') { $name = [string]$E.ImeProcessedKey }
        $E.Handled = $true
        if ($Down) { $script:KeysDown[$name] = $true } else { $script:KeysDown.Remove($name) }
        Set-KeyTile $name $Down
        $n = $script:KeysDown.Count
        if ($n -gt $script:KeysMax) { $script:KeysMax = $n }
        $t = $script:InCtl['keyStat']
        if ($t) { $t.Text = ('Held now: {0}    most at once: {1}    last key: {2}' -f $n, $script:KeysMax, $name) }
    } catch { }
}

function Set-MouseModel {
    param([string]$Button, [bool]$Down)
    $p = $script:MouseParts[$Button]
    if (-not $p) { return }
    if ($Down) { $p.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, 'Acc') }
    else { $p.Fill = [System.Windows.Media.Brushes]::Transparent }
}

function Set-MouseLast {
    param([string]$Text)
    $t = $script:InCtl['mouseLast']
    if ($t) { $t.Text = $Text }
}

function Start-InputLive {
    $script:RawOn = $false
    if (Initialize-RawTool) {
        try {
            $h = (New-Object System.Windows.Interop.WindowInteropHelper($script:Window)).Handle
            if ([ShoyRaw]::Start($h)) { $script:RawOn = $true }
        } catch { }
    }
    $t = $script:InCtl['pollVal']
    if ((-not $script:RawOn) -and $t) { $t.Text = 'not available' }
    if (-not $script:InputTimer) {
        $script:InputTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:InputTimer.Interval = [TimeSpan]::FromMilliseconds(200)
        $script:InputTimer.Add_Tick({ Update-InputLive })
    }
    $script:InputTimer.Start()
    try { Start-PadLive } catch { }
}

function Stop-InputLive {
    try { if ($script:InputTimer) { $script:InputTimer.Stop() } } catch { }
    try { Stop-PadLive } catch { }
    try { if ('ShoyRaw' -as [type]) { [ShoyRaw]::Stop() } } catch { }
    $script:RawOn = $false
    $script:KeyTest = $false
    try {
        Reset-KeyModel
        $b = $script:InCtl['keytestBtn']
        if ($b) { $b.Content = 'Start key test' }
    } catch { }
}

function Update-InputLive {
    try {
        if (-not $script:RawOn) { return }
        $r = [ShoyRaw]::Rate()
        $pk = [ShoyRaw]::Peak()
        $t = $script:InCtl['pollVal']
        if ($t) { $t.Text = ('{0} Hz' -f $r) }
        $p = $script:InCtl['pollPeak']
        if ($p) { $p.Text = ('Peak: {0} Hz' -f $pk) }
    } catch { }
}

function Enter-InputPage {
    try { Update-InputPage } catch { }
    try { Start-InputLive } catch { }
    try {
        if ($script:LastScan) { Update-InputDevices }
        elseif (-not $script:ScanHandle) { Start-SpecScan 'Input' }
    } catch { }
}

# ---------------------------------------------------------------------------
#  Controller test (Xbox-compatible pads, XInput)
# ---------------------------------------------------------------------------
$script:PadParts   = @{}
$script:PadTimer   = $null
$script:PadMask    = 0
$script:PadIdx     = -9
$script:PadDrift   = @{ L = 0.0; R = 0.0 }
$script:PadLastPk  = -1
$script:PadPkCount = 0
$script:PadWatch   = $null
$script:PadRate    = 0
$script:PadTick    = 0
$script:PadMap     = @(
    @('Up', 1), @('Down', 2), @('Left', 4), @('Right', 8), @('Start', 16), @('Back', 32), @('LS', 64), @('RS', 128),
    @('LB', 256), @('RB', 512), @('A', 4096), @('B', 8192), @('X', 16384), @('Y', 32768)
)

function New-PadShape {
    param([string]$Kind, [double]$X, [double]$Y, [double]$W, [double]$H, [string]$Stroke = 'Acc2')
    if ($Kind -eq 'ellipse') { $e = New-Object System.Windows.Shapes.Ellipse }
    else {
        $e = New-Object System.Windows.Shapes.Rectangle
        $e.RadiusX = 4
        $e.RadiusY = 4
    }
    $e.Width = $W
    $e.Height = $H
    $e.StrokeThickness = 1.5
    $e.Fill = [System.Windows.Media.Brushes]::Transparent
    $e.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, $Stroke)
    [System.Windows.Controls.Canvas]::SetLeft($e, $X - $W / 2)
    [System.Windows.Controls.Canvas]::SetTop($e, $Y - $H / 2)
    return $e
}

function New-PadLabel {
    param([string]$Text, [double]$X, [double]$Y)
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $Text
    $t.FontSize = 9
    $t.FontWeight = [System.Windows.FontWeights]::Bold
    $t.IsHitTestVisible = $false
    $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt3')
    [System.Windows.Controls.Canvas]::SetLeft($t, $X - 3.2 * $Text.Length)
    [System.Windows.Controls.Canvas]::SetTop($t, $Y - 7)
    return $t
}

function New-PadModel {
    $c = New-Object System.Windows.Controls.Canvas
    $c.Width = 360
    $c.Height = 230
    $c.HorizontalAlignment = 'Center'
    $c.Margin = New-Object System.Windows.Thickness(0, 12, 0, 12)
    $c.Background = [System.Windows.Media.Brushes]::Transparent
    $script:PadParts = @{}
    $body = New-ModelPath 'M70,40 C40,40 20,70 14,120 C8,170 14,200 36,200 C56,200 66,180 86,160 L274,160 C294,180 304,200 324,200 C346,200 352,170 346,120 C340,70 320,40 290,40 Z' 'Acc2' 2
    [void]$c.Children.Add($body)

    # triggers (fill grows with the pull) and bumpers
    foreach ($t in @(@('LT', 85), @('RT', 275))) {
        $outline = New-PadShape 'rect' ([double]$t[1]) 12 70 10 'Line2'
        $fill = New-PadShape 'rect' ([double]$t[1]) 12 70 10
        $fill.StrokeThickness = 0
        $fill.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, 'Acc')
        $fill.RenderTransformOrigin = New-Object System.Windows.Point(0, 0.5)
        $sc = New-Object System.Windows.Media.ScaleTransform(0, 1)
        $fill.RenderTransform = $sc
        [void]$c.Children.Add($outline)
        [void]$c.Children.Add($fill)
        $script:PadParts[([string]$t[0] + 'T')] = $sc
    }
    foreach ($b in @(@('LB', 85), @('RB', 275))) {
        $sh = New-PadShape 'rect' ([double]$b[1]) 31 74 12
        [void]$c.Children.Add($sh)
        $script:PadParts[[string]$b[0]] = $sh
    }

    # sticks
    foreach ($st in @(@('LS', 100, 92), @('RS', 240, 135))) {
        $base = New-PadShape 'ellipse' ([double]$st[1]) ([double]$st[2]) 56 56 'Line2'
        $knob = New-PadShape 'ellipse' ([double]$st[1]) ([double]$st[2]) 30 30
        $knob.StrokeThickness = 2
        $tr = New-Object System.Windows.Media.TranslateTransform(0, 0)
        $knob.RenderTransform = $tr
        [void]$c.Children.Add($base)
        [void]$c.Children.Add($knob)
        $script:PadParts[[string]$st[0]] = $knob
        $script:PadParts[([string]$st[0] + 'T')] = $tr
    }

    # d-pad
    foreach ($d in @(@('Up', 135, 121, 14, 18), @('Down', 135, 149, 14, 18), @('Left', 121, 135, 18, 14), @('Right', 149, 135, 18, 14))) {
        $sh = New-PadShape 'rect' ([double]$d[1]) ([double]$d[2]) ([double]$d[3]) ([double]$d[4])
        [void]$c.Children.Add($sh)
        $script:PadParts[[string]$d[0]] = $sh
    }

    # face buttons
    foreach ($f in @(@('A', 270, 110), @('B', 288, 92), @('X', 252, 92), @('Y', 270, 74))) {
        $sh = New-PadShape 'ellipse' ([double]$f[1]) ([double]$f[2]) 17 17
        [void]$c.Children.Add($sh)
        [void]$c.Children.Add((New-PadLabel ([string]$f[0]) ([double]$f[1]) ([double]$f[2])))
        $script:PadParts[[string]$f[0]] = $sh
    }

    # back and start
    foreach ($m in @(@('Back', 160), @('Start', 200))) {
        $sh = New-PadShape 'rect' ([double]$m[1]) 96 16 10
        [void]$c.Children.Add($sh)
        $script:PadParts[[string]$m[0]] = $sh
    }
    return , $c
}

function Set-PadShape {
    param([string]$Name, [bool]$On)
    $sh = $script:PadParts[$Name]
    if (-not $sh) { return }
    if ($On) { $sh.SetResourceReference([System.Windows.Shapes.Shape]::FillProperty, 'Acc') }
    else { $sh.Fill = [System.Windows.Media.Brushes]::Transparent }
}

function Reset-PadModel {
    foreach ($m in $script:PadMap) { Set-PadShape ([string]$m[0]) $false }
    $script:PadMask = 0
    try {
        $script:PadParts['LTT'].ScaleX = 0.0
        $script:PadParts['RTT'].ScaleX = 0.0
        $script:PadParts['LST'].X = 0.0
        $script:PadParts['LST'].Y = 0.0
        $script:PadParts['RST'].X = 0.0
        $script:PadParts['RST'].Y = 0.0
    } catch { }
}

function Update-PadLive {
    try {
        if (-not (Test-PadOk)) { return }
        $d = $null
        for ($i = 0; $i -lt 4; $i++) {
            $r = [ShoyPad]::Get($i)
            if ($r[0] -lt 0) { break }
            if ($r[0] -eq 1) { $d = $r; if ($script:PadIdx -ne $i) { $script:PadIdx = $i }; break }
        }
        $st = $script:InCtl['padText']
        $info = $script:InCtl['padInfo']
        if ($null -eq $d) {
            if ($script:PadIdx -ne -2) {
                $script:PadIdx = -2
                Reset-PadModel
                $script:PadLastPk = -1
                if ($st) { $st.Text = 'No controller found. Plug in an Xbox-compatible controller. PlayStation pads work through Steam Input or DS4Windows.' }
                if ($info) { $info.Text = ' ' }
            }
            return
        }
        $mask = [int]$d[1]
        $changed = $mask -bxor $script:PadMask
        if ($changed -ne 0) {
            foreach ($m in $script:PadMap) {
                $bit = [int]$m[1]
                if (($changed -band $bit) -ne 0) { Set-PadShape ([string]$m[0]) (($mask -band $bit) -ne 0) }
            }
            $script:PadMask = $mask
        }
        $script:PadParts['LTT'].ScaleX = [double]$d[2] / 255.0
        $script:PadParts['RTT'].ScaleX = [double]$d[3] / 255.0
        $lx = [double]$d[4] / 32768.0
        $ly = [double]$d[5] / 32768.0
        $rx = [double]$d[6] / 32768.0
        $ry = [double]$d[7] / 32768.0
        $script:PadParts['LST'].X = $lx * 13.0
        $script:PadParts['LST'].Y = -$ly * 13.0
        $script:PadParts['RST'].X = $rx * 13.0
        $script:PadParts['RST'].Y = -$ry * 13.0
        $lm = [Math]::Sqrt($lx * $lx + $ly * $ly) * 100.0
        $rm = [Math]::Sqrt($rx * $rx + $ry * $ry) * 100.0
        if ($lm -lt 25.0) { $script:PadDrift.L = $script:PadDrift.L * 0.92 + $lm * 0.08 }
        if ($rm -lt 25.0) { $script:PadDrift.R = $script:PadDrift.R * 0.92 + $rm * 0.08 }
        $pk = [int]$d[8]
        if ($pk -ne $script:PadLastPk) { $script:PadPkCount++; $script:PadLastPk = $pk }
        if (-not $script:PadWatch) { $script:PadWatch = [System.Diagnostics.Stopwatch]::StartNew() }
        if ($script:PadWatch.ElapsedMilliseconds -ge 1000) {
            $script:PadRate = $script:PadPkCount
            $script:PadPkCount = 0
            $script:PadWatch.Restart()
        }
        $script:PadTick++
        if (($script:PadTick % 8) -eq 0) {
            if ($st) { $st.Text = ('Controller {0} is connected.' -f ($script:PadIdx + 1)) }
            if ($info) {
                $verdict = 'fine'
                if (($script:PadDrift.L -gt 5.0) -or ($script:PadDrift.R -gt 5.0)) { $verdict = 'drift, the stick does not rest in the middle' }
                $info.Text = ('Stick rest offset: left {0:N1}%, right {1:N1}% ({2}). Updates per second: {3}.' -f $script:PadDrift.L, $script:PadDrift.R, $verdict, $script:PadRate)
            }
        }
    } catch { }
}

function Start-PadLive {
    $st = $script:InCtl['padText']
    if (-not (Test-PadOk)) {
        if ($st) { $st.Text = 'The controller test is not available on this PC.' }
        return
    }
    $script:PadIdx = -9
    if (-not $script:PadTimer) {
        $script:PadTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:PadTimer.Interval = [TimeSpan]::FromMilliseconds(33)
        $script:PadTimer.Add_Tick({ Update-PadLive })
    }
    $script:PadTimer.Start()
}

function Stop-PadLive {
    try { if ($script:PadTimer) { $script:PadTimer.Stop() } } catch { }
}

function Invoke-InputAction {
    param([string]$Action)
    try {
        switch ($Action) {
            'accel' {
                $cur = [string](Get-RegValue 'HKCU:\Control Panel\Mouse' 'MouseSpeed')
                Set-PointerAccel ($cur -eq '0')
                Update-InputPage
            }
            'neutral' {
                Set-PointerAccel $false
                Set-Reg 'HKCU:\Control Panel\Mouse' 'MouseSensitivity' '10' 'String'
                Set-Spi 0x0071 0 10
                Update-InputPage
                Write-Log 'Mouse: pointer speed 10 of 20, no acceleration.'
            }
            'peak' { if (Initialize-RawTool) { [ShoyRaw]::ResetPeak() } }
            'keytest' {
                $script:KeyTest = -not $script:KeyTest
                Reset-KeyModel
                $b = $script:InCtl['keytestBtn']
                if ($b) { if ($script:KeyTest) { $b.Content = 'Stop key test' } else { $b.Content = 'Start key test' } }
            }
            'kfast' {
                $k = 'HKCU:\Control Panel\Keyboard'
                Set-Reg $k 'KeyboardDelay' '0' 'String'
                Set-Reg $k 'KeyboardSpeed' '31' 'String'
                Set-KeyboardLive 31 0
                Update-InputPage
            }
            'kdef' {
                $k = 'HKCU:\Control Panel\Keyboard'
                Set-Reg $k 'KeyboardDelay' '1' 'String'
                Set-Reg $k 'KeyboardSpeed' '31' 'String'
                Set-KeyboardLive 31 1
                Update-InputPage
            }
            'packon'  { Invoke-TweakIds @('input', 'usbpower', 'kbdrate', 'kbdhotkey', 'sticky') $true; Update-InputPage }
            'packoff' { Invoke-TweakIds @('input', 'usbpower', 'kbdrate', 'kbdhotkey', 'sticky') $false; Update-InputPage }
        }
    } catch { Write-Log ('Error: ' + $_.Exception.Message) }
}

# ---- building blocks of the page ----
function New-InText {
    param([string]$Text, [string]$Brush = 'Txt', [double]$Size = 13, [bool]$Bold = $false)
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $Text
    $t.FontSize = $Size
    $t.TextWrapping = 'Wrap'
    if ($Bold) { $t.FontWeight = [System.Windows.FontWeights]::SemiBold }
    $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, $Brush)
    return $t
}

function New-InCard {
    param([string]$Title)
    $hostPanel = Get-Ui 'InputHost'
    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = New-Object System.Windows.CornerRadius(16)
    $card.Padding = New-Object System.Windows.Thickness(18, 14, 18, 10)
    $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 12)
    $card.Style = $script:Window.FindResource('Card')
    $stack = New-Object System.Windows.Controls.StackPanel
    $h = New-InText $Title 'Acc3' 15 $true
    $h.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
    [void]$stack.Children.Add($h)
    $card.Child = $stack
    [void]$hostPanel.Children.Add($card)
    return , $stack
}

function New-InButton {
    param([string]$Text, [string]$Tag)
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $Text
    $b.Style = $script:Window.FindResource('Ghost')
    $b.Margin = New-Object System.Windows.Thickness(0, 0, 8, 8)
    $b.Tag = $Tag
    $b.Add_Click({ Invoke-InputAction ([string]$args[0].Tag) })
    return $b
}

function Add-InSlider {
    param($Stack, [string]$Key, [string]$Label, [double]$Min, [double]$Max, [double]$Step)
    $g = New-Object System.Windows.Controls.Grid
    $g.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c1.Width = New-Object System.Windows.GridLength(150)
    $c2 = New-Object System.Windows.Controls.ColumnDefinition
    $c2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    $c3 = New-Object System.Windows.Controls.ColumnDefinition
    $c3.Width = New-Object System.Windows.GridLength(150)
    [void]$g.ColumnDefinitions.Add($c1)
    [void]$g.ColumnDefinitions.Add($c2)
    [void]$g.ColumnDefinitions.Add($c3)
    $l = New-InText $Label 'Txt3' 13 $false
    $l.VerticalAlignment = 'Center'
    $sl = New-Object System.Windows.Controls.Slider
    $sl.Minimum = $Min
    $sl.Maximum = $Max
    $sl.TickFrequency = $Step
    $sl.SmallChange = $Step
    $sl.LargeChange = $Step
    $sl.IsSnapToTickEnabled = $true
    $sl.Tag = $Key
    $sl.VerticalAlignment = 'Center'
    $sl.Margin = New-Object System.Windows.Thickness(0, 0, 12, 0)
    $sl.Add_ValueChanged({ Set-InputSlider ([string]$args[0].Tag) ([double]$args[1].NewValue) })
    [System.Windows.Controls.Grid]::SetColumn($sl, 1)
    $v = New-InText '' 'Txt' 13 $false
    $v.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($v, 2)
    [void]$g.Children.Add($l)
    [void]$g.Children.Add($sl)
    [void]$g.Children.Add($v)
    [void]$Stack.Children.Add($g)
    $script:InCtl[$Key] = $sl
    $script:InCtl[$Key + 'Val'] = $v
}

function New-ModelPath {
    param([string]$Data, [string]$Stroke = 'Acc2', [double]$Thick = 2)
    $p = New-Object System.Windows.Shapes.Path
    $p.Data = [System.Windows.Media.Geometry]::Parse($Data)
    $p.StrokeThickness = $Thick
    $p.StrokeLineJoin = 'Round'
    $p.Fill = [System.Windows.Media.Brushes]::Transparent
    $p.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, $Stroke)
    return $p
}

function New-ModelRect {
    param([double]$X, [double]$Y, [double]$W, [double]$H)
    $r = New-Object System.Windows.Shapes.Rectangle
    $r.Width = $W
    $r.Height = $H
    $r.RadiusX = 3
    $r.RadiusY = 3
    $r.StrokeThickness = 1.5
    $r.Fill = [System.Windows.Media.Brushes]::Transparent
    $r.SetResourceReference([System.Windows.Shapes.Shape]::StrokeProperty, 'Acc2')
    [System.Windows.Controls.Canvas]::SetLeft($r, $X)
    [System.Windows.Controls.Canvas]::SetTop($r, $Y)
    return $r
}

function New-MouseModel {
    $c = New-Object System.Windows.Controls.Canvas
    $c.Width = 120
    $c.Height = 176
    $c.HorizontalAlignment = 'Center'
    $c.Margin = New-Object System.Windows.Thickness(0, 14, 0, 14)
    $c.Background = [System.Windows.Media.Brushes]::Transparent
    $body = New-ModelPath 'M60,4 C30,4 12,26 12,62 L12,114 C12,148 32,170 60,170 C88,170 108,148 108,114 L108,62 C108,26 90,4 60,4 Z' 'Acc2' 2
    $left = New-ModelPath 'M58,6 C36,7 20,20 14,46 L13,76 L58,76 Z' 'Line2' 1.5
    $right = New-ModelPath 'M62,6 C84,7 100,20 106,46 L107,76 L62,76 Z' 'Line2' 1.5
    $wheel = New-ModelRect 56 22 8 26
    $x1 = New-ModelRect 5 90 9 16
    $x2 = New-ModelRect 5 110 9 16
    foreach ($e in @($body, $left, $right, $wheel, $x1, $x2)) { [void]$c.Children.Add($e) }
    $script:MouseParts = @{ Left = $left; Right = $right; Middle = $wheel; XButton1 = $x1; XButton2 = $x2 }
    return , $c
}

function New-KeyboardModel {
    $rows = @(
        @('Esc|Escape|1', '||0.6', 'F1|F1|1', 'F2|F2|1', 'F3|F3|1', 'F4|F4|1', '||0.4', 'F5|F5|1', 'F6|F6|1', 'F7|F7|1', 'F8|F8|1', '||0.4', 'F9|F9|1', 'F10|F10|1', 'F11|F11|1', 'F12|F12|1'),
        @('^|Oem5|1', '1|D1|1', '2|D2|1', '3|D3|1', '4|D4|1', '5|D5|1', '6|D6|1', '7|D7|1', '8|D8|1', '9|D9|1', '0|D0|1', 'ß|Oem4|1', '´|Oem6|1', 'Back|Back|2'),
        @('Tab|Tab|1.5', 'Q|Q|1', 'W|W|1', 'E|E|1', 'R|R|1', 'T|T|1', 'Z|Z|1', 'U|U|1', 'I|I|1', 'O|O|1', 'P|P|1', 'Ü|Oem1|1', '+|OemPlus|1', 'Enter|Return|1.5'),
        @('Caps|Capital|1.75', 'A|A|1', 'S|S|1', 'D|D|1', 'F|F|1', 'G|G|1', 'H|H|1', 'J|J|1', 'K|K|1', 'L|L|1', 'Ö|Oem3|1', 'Ä|Oem7|1', '#|Oem2|1', '||2.25'),
        @('Shift|LeftShift|1.25', '<|Oem102|1', 'Y|Y|1', 'X|X|1', 'C|C|1', 'V|V|1', 'B|B|1', 'N|N|1', 'M|M|1', ',|OemComma|1', '.|OemPeriod|1', '-|OemMinus|1', 'Shift|RightShift|2.75'),
        @('Ctrl|LeftCtrl|1.25', 'Win|LWin|1.25', 'Alt|LeftAlt|1.25', 'Space|Space|6.25', 'AltGr|RightAlt|1.25', 'Win|RWin|1.25', 'Menu|Apps|1.25', 'Ctrl|RightCtrl|1.25')
    )
    $unit = 36
    $gap = 3
    $panel = New-Object System.Windows.Controls.StackPanel
    $panel.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
    foreach ($row in $rows) {
        $sp = New-Object System.Windows.Controls.StackPanel
        $sp.Orientation = 'Horizontal'
        $sp.Margin = New-Object System.Windows.Thickness(0, 0, 0, $gap)
        foreach ($spec in $row) {
            $p = ([string]$spec) -split '\|'
            $label = [string]$p[0]
            $name = [string]$p[1]
            $w = [double]::Parse([string]$p[2], [System.Globalization.CultureInfo]::InvariantCulture)
            $b = New-Object System.Windows.Controls.Border
            $b.Width = ($unit * $w) - $gap
            $b.Height = 32
            $b.Margin = New-Object System.Windows.Thickness(0, 0, $gap, 0)
            if ($name) {
                $b.CornerRadius = New-Object System.Windows.CornerRadius(6)
                $b.BorderThickness = New-Object System.Windows.Thickness(1)
                $b.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Panel2')
                $b.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'Line2')
                $kg = New-Object System.Windows.Controls.Grid
                $lit = New-Object System.Windows.Controls.Border
                $lit.CornerRadius = New-Object System.Windows.CornerRadius(5)
                $lit.Opacity = 0.0
                $lit.IsHitTestVisible = $false
                $lit.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Acc')
                $t = New-InText $label 'Txt2' 11 $false
                $t.HorizontalAlignment = 'Center'
                $t.VerticalAlignment = 'Center'
                $t.TextWrapping = 'NoWrap'
                [void]$kg.Children.Add($lit)
                [void]$kg.Children.Add($t)
                $b.Child = $kg
                $script:KeyTiles[$name] = $b
                $script:KeyLit[$name] = $lit
            }
            [void]$sp.Children.Add($b)
        }
        [void]$panel.Children.Add($sp)
    }
    return , $panel
}

function Build-InputUi {
    # ---------- Mouse ----------
    $stack = New-InCard 'Mouse'
    $grid = New-Object System.Windows.Controls.Grid
    $col1 = New-Object System.Windows.Controls.ColumnDefinition
    $col1.Width = New-Object System.Windows.GridLength(170)
    $col2 = New-Object System.Windows.Controls.ColumnDefinition
    $col2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    [void]$grid.ColumnDefinitions.Add($col1)
    [void]$grid.ColumnDefinitions.Add($col2)

    $box = New-Object System.Windows.Controls.Border
    $box.Width = 150
    $box.CornerRadius = New-Object System.Windows.CornerRadius(12)
    $box.BorderThickness = New-Object System.Windows.Thickness(1)
    $box.VerticalAlignment = 'Top'
    $box.Margin = New-Object System.Windows.Thickness(0, 0, 18, 0)
    $box.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Panel2')
    $box.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'Line2')
    $box.Child = (New-MouseModel)
    $box.Add_PreviewMouseDown({ Set-MouseModel ([string]$args[1].ChangedButton) $true; Set-MouseLast ('Last: ' + [string]$args[1].ChangedButton + ' button down') })
    $box.Add_PreviewMouseUp({ Set-MouseModel ([string]$args[1].ChangedButton) $false })
    $box.Add_PreviewMouseWheel({
        if ($args[1].Delta -gt 0) { Set-MouseLast 'Last: wheel up' } else { Set-MouseLast 'Last: wheel down' }
    })
    [void]$grid.Children.Add($box)

    $right = New-Object System.Windows.Controls.StackPanel
    [System.Windows.Controls.Grid]::SetColumn($right, 1)
    $mt = New-InText 'Looking for your mouse ...' 'Txt' 13 $true
    $mt.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
    $script:InCtl['mouseText'] = $mt
    [void]$right.Children.Add($mt)

    [void]$right.Children.Add((New-InText 'Polling rate test: move the mouse fast in circles. Click on the mouse picture to test the buttons.' 'Txt3' 12 $false))
    $pv = New-InText '0 Hz' 'Acc2' 26 $true
    $pv.Margin = New-Object System.Windows.Thickness(0, 4, 0, 0)
    $script:InCtl['pollVal'] = $pv
    [void]$right.Children.Add($pv)
    $pp = New-InText 'Peak: 0 Hz' 'Txt2' 12 $false
    $script:InCtl['pollPeak'] = $pp
    [void]$right.Children.Add($pp)
    $ml = New-InText 'Last: -' 'Txt3' 12 $false
    $ml.Margin = New-Object System.Windows.Thickness(0, 0, 0, 12)
    $script:InCtl['mouseLast'] = $ml
    [void]$right.Children.Add($ml)

    Add-InSlider $right 'speed' 'Pointer speed' 1 20 1
    Add-InSlider $right 'dbl' 'Double-click time' 200 900 50
    Add-InSlider $right 'scroll' 'Scroll wheel' 1 10 1
    $ab = New-InButton 'Pointer acceleration' 'accel'
    $script:InCtl['accelBtn'] = $ab
    [void]$right.Children.Add($ab)
    $wp = New-Object System.Windows.Controls.WrapPanel
    [void]$wp.Children.Add((New-InButton 'Neutral 1:1 (speed 10, no acceleration)' 'neutral'))
    [void]$wp.Children.Add((New-InButton 'Reset peak' 'peak'))
    [void]$right.Children.Add($wp)
    [void]$grid.Children.Add($right)
    [void]$stack.Children.Add($grid)

    # ---------- Keyboard ----------
    $kstack = New-InCard 'Keyboard'
    $kt = New-InText 'Looking for your keyboard ...' 'Txt' 13 $true
    $kt.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
    $script:InCtl['kbText'] = $kt
    [void]$kstack.Children.Add($kt)
    [void]$kstack.Children.Add((New-KeyboardModel))
    $ks = New-InText 'Key test is off. Click "Start key test", then press keys.' 'Txt2' 12 $false
    $ks.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
    $script:InCtl['keyStat'] = $ks
    [void]$kstack.Children.Add($ks)
    $kw = New-Object System.Windows.Controls.WrapPanel
    $kb = New-InButton 'Start key test' 'keytest'
    $script:InCtl['keytestBtn'] = $kb
    [void]$kw.Children.Add($kb)
    [void]$kw.Children.Add((New-InButton 'Fastest key repeat' 'kfast'))
    [void]$kw.Children.Add((New-InButton 'Windows default repeat' 'kdef'))
    [void]$kstack.Children.Add($kw)
    Add-InSlider $kstack 'kdelay' 'Repeat delay' 0 3 1
    Add-InSlider $kstack 'krate' 'Repeat rate' 0 31 1
    [void]$kstack.Children.Add((New-InText 'The key map shows a German keyboard. Hold many keys at once to see how many your keyboard can send together (rollover).' 'Txt3' 12 $false))

    # ---------- Controller ----------
    $cstack = New-InCard 'Controller'
    $cst = New-InText 'Looking for a controller ...' 'Txt' 13 $true
    $cst.TextWrapping = 'Wrap'
    $cst.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)
    $script:InCtl['padText'] = $cst
    [void]$cstack.Children.Add($cst)
    $cbox = New-Object System.Windows.Controls.Border
    $cbox.Width = 400
    $cbox.HorizontalAlignment = 'Left'
    $cbox.CornerRadius = New-Object System.Windows.CornerRadius(12)
    $cbox.BorderThickness = New-Object System.Windows.Thickness(1)
    $cbox.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Panel2')
    $cbox.SetResourceReference([System.Windows.Controls.Border]::BorderBrushProperty, 'Line2')
    $cbox.Child = (New-PadModel)
    [void]$cstack.Children.Add($cbox)
    $cinf = New-InText ' ' 'Txt2' 12 $false
    $cinf.TextWrapping = 'Wrap'
    $cinf.Margin = New-Object System.Windows.Thickness(0, 8, 0, 4)
    $script:InCtl['padInfo'] = $cinf
    [void]$cstack.Children.Add($cinf)
    [void]$cstack.Children.Add((New-InText 'Press buttons, move the sticks and pull the triggers: the picture follows live. Leave both sticks alone for a few seconds to see if they drift. Under 5 percent is normal.' 'Txt3' 12 $false))

    # ---------- Lowest delay ----------
    $pstack = New-InCard 'Lowest input delay'
    [void]$pstack.Children.Add((New-InText 'The Zero-delay pack switches on: mouse without acceleration, no USB power saving for mouse and keyboard, shortest key repeat, no layout-switch hotkey, no sticky-keys popup and the input latency preset.' 'Txt2' 13 $false))
    $pw = New-Object System.Windows.Controls.WrapPanel
    $pw.Margin = New-Object System.Windows.Thickness(0, 10, 0, 6)
    [void]$pw.Children.Add((New-InButton 'Apply Zero-delay pack' 'packon'))
    [void]$pw.Children.Add((New-InButton 'Undo Zero-delay pack' 'packoff'))
    [void]$pstack.Children.Add($pw)
    $tips = @(
        'No setting gives 0 ms. What really counts is below.',
        '- Polling rate: set 1000 Hz or more in your mouse software. The test above shows what Windows receives.',
        '- DPI and polling rate are stored in the mouse itself. Windows cannot change them, so use G HUB, Razer Synapse or the software of your brand and save them to the onboard memory.',
        '- Use the cable or the 2.4 GHz dongle, not Bluetooth.',
        '- Plug the mouse and keyboard directly into a rear USB port of the motherboard, without a hub or extension.',
        '- Keep the frame rate above the refresh rate of your monitor. The shoy power plan and the graphics tweaks help here.',
        '- Limit of shoy: controller polling and real input latency in microseconds cannot be read or changed from a script. That needs a kernel driver, so shoy shows no switch for it.'
    )
    foreach ($tip in $tips) {
        $tb = New-InText $tip 'Txt3' 12 $false
        $tb.Margin = New-Object System.Windows.Thickness(0, 0, 0, 4)
        [void]$pstack.Children.Add($tb)
    }
}

# ---------------------------------------------------------------------------
#  Page transitions (real crossfade) and the sliding navigation pill
# ---------------------------------------------------------------------------
$script:PageMap = @{ Dash = 'PageDash'; Tweaks = 'PageTweaks'; Config = 'PageConfig'; Updates = 'PageUpdates'; System = 'PageSystem'; Storage = 'PageStorage'; Settings = 'PageSettings'; Specs = 'PageSpecs'; Input = 'PageInput'; Tuning = 'PageTuning'; Debloat = 'PageDebloat'; Procs = 'PageProcs'; Check = 'PageCheck' }
$script:PageOrder    = @('Dash', 'Input', 'Procs', 'Settings', 'Check', 'Specs', 'Tweaks', 'Tuning', 'Debloat', 'Config', 'Updates', 'System', 'Storage')
$script:NavMainNames = @('NavDash', 'NavInput', 'NavProcs', 'NavSettings')
$script:NavMoreNames = @('NavCheck', 'NavSpecs', 'NavTweaks', 'NavTuning', 'NavDebloat', 'NavConfig', 'NavUpdates', 'NavSystem', 'NavStorage')
$script:NavNames     = @($script:NavMainNames) + @($script:NavMoreNames)
$script:LeaveTimer   = $null

function Stop-PageFade {
    param($El)
    try {
        $El.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
        $El.Opacity = 1.0
        $El.IsHitTestVisible = $true
    } catch { }
}

# the page that is left fades out while the new one slides in, then it is hidden
function Start-PageLeave {
    param($El)
    try {
        $El.IsHitTestVisible = $false
        $El.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 0 170))
        if (-not $script:LeaveTimer) {
            $script:LeaveTimer = New-Object System.Windows.Threading.DispatcherTimer
            $script:LeaveTimer.Interval = [TimeSpan]::FromMilliseconds(200)
            $script:LeaveTimer.Add_Tick({
                $script:LeaveTimer.Stop()
                Complete-PageLeave
            })
        }
        $script:LeaveTimer.Stop()
        $script:LeaveTimer.Start()
    } catch {
        try { $El.Visibility = 'Collapsed' } catch { }
    }
}

function Complete-PageLeave {
    foreach ($k in @($script:PageMap.Keys)) {
        if ($k -eq $script:Page) { continue }
        $el = Get-Ui $script:PageMap[$k]
        if ($el -and ($el.Visibility -eq 'Visible')) {
            Stop-PageFade $el
            $el.Visibility = 'Collapsed'
        }
    }
}

# moves the highlight pill behind the active navigation item
function Move-NavSlider {
    param([bool]$Animate = $true)
    try {
        $slider = Get-Ui 'NavSlider'
        $grid = Get-Ui 'NavGrid'
        if ((-not $slider) -or (-not $grid)) { return }
        $btn = $null
        foreach ($n in $script:NavNames) {
            $b = Get-Ui $n
            if ($b -and $b.IsChecked) { $btn = $b; break }
        }
        if ((-not $btn) -or (-not $btn.IsVisible)) {
            $slider.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
            $slider.Opacity = 0.0
            return
        }
        $grid.UpdateLayout()
        if ($btn.ActualHeight -lt 1) { return }
        $pt = $btn.TransformToAncestor($grid).Transform((New-Object System.Windows.Point(0, 0)))
        $tt = $slider.RenderTransform -as [System.Windows.Media.TranslateTransform]
        if (-not $tt) { return }
        $h = [double]$btn.ActualHeight
        $y = [double]$pt.Y
        $shown = ($slider.Opacity -gt 0.01)
        if ($Animate -and $script:Settings.anim -and $shown -and $script:IntroDone) {
            $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, (New-Anim $y 380 $null 0 $true))
            $slider.BeginAnimation([System.Windows.FrameworkElement]::HeightProperty, (New-Anim $h 300))
        } else {
            $tt.BeginAnimation([System.Windows.Media.TranslateTransform]::YProperty, $null)
            $tt.Y = $y
            $slider.BeginAnimation([System.Windows.FrameworkElement]::HeightProperty, $null)
            $slider.Height = $h
        }
        if (-not $shown) {
            $slider.BeginAnimation([System.Windows.UIElement]::OpacityProperty, $null)
            if ($script:Settings.anim) { $slider.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 1 260)) } else { $slider.Opacity = 1.0 }
        }
    } catch { }
}

# opens or closes the second navigation group
function Set-NavMore {
    param([bool]$Open, [bool]$Save = $true)
    $g = Get-Ui 'NavMore'
    if (-not $g) { return }
    if ($Open) { $g.Visibility = 'Visible' } else { $g.Visibility = 'Collapsed' }
    $a = Get-Ui 'NavMoreArrow'
    if ($a) { if ($Open) { $a.Text = [string][char]0x25BE } else { $a.Text = [string][char]0x25B8 } }
    $script:Settings.navmore = $Open
    if ($Save) { Save-Settings }
    Move-NavSlider $false
}

function Show-Page {
    param([string]$Name)
    $old = $script:Page
    $script:Page = $Name
    $map = $script:PageMap
    $fade = ($script:IntroDone -and $script:Settings.anim -and $old -and ($old -ne $Name))
    $script:PageDir = 1
    if ($old) {
        $iOld = [array]::IndexOf($script:PageOrder, [string]$old)
        $iNew = [array]::IndexOf($script:PageOrder, [string]$Name)
        if (($iOld -ge 0) -and ($iNew -ge 0) -and ($iNew -lt $iOld)) { $script:PageDir = -1 }
    }
    foreach ($k in @($map.Keys)) {
        $el = Get-Ui $map[$k]
        if (-not $el) { continue }
        if ($k -eq $Name) {
            Stop-PageFade $el
            $el.Visibility = 'Visible'
        } elseif ($fade -and ($k -eq $old)) {
            Start-PageLeave $el
        } else {
            Stop-PageFade $el
            $el.Visibility = 'Collapsed'
        }
    }
    if (($old -eq 'Input') -and ($Name -ne 'Input')) { Stop-InputLive }
    if (($Name -eq 'Input') -and (-not $script:InputBuilt)) { Build-InputUi; $script:InputBuilt = $true }
    if ($Name -eq 'Input') { Enter-InputPage }
    $crumbs = @{ Dash = 'Dashboard'; Specs = 'Specs'; Input = 'Input'; Tweaks = 'Tweaks'; Tuning = 'Tuning'; Debloat = 'Debloat'; Procs = 'Processes'; Check = 'Checkup'; Config = 'Config'; Updates = 'Updates'; System = 'System'; Storage = 'Storage'; Settings = 'Settings' }
    $crumb = Get-Ui 'TitleCrumb'
    if ($crumb -and $crumbs.ContainsKey($Name)) { $crumb.Text = $crumbs[$Name] }
    if ($Name -eq 'Tuning') {
        if ($script:TuneInfo) { Build-TuneUi }
        else {
            Show-TuneLoading
            [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ if ($script:Page -eq 'Tuning') { Build-TuneUi } })
        }
    }
    if (($Name -eq 'Debloat') -and (-not $script:DebloatLoaded)) { Build-DebloatUi }
    if (($Name -eq 'Check') -and (-not $script:CheckLoaded) -and (-not $script:CheckBusy)) {
        Show-CheckLoading
        [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ try { if ($script:Page -eq 'Check') { Build-CheckUi } } catch { Write-Log ('Checkup error: ' + $_.Exception.Message) } })
    }
    if (($Name -eq 'Procs') -and (-not $script:ProcLoaded)) {
        Show-ProcLoading
        [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ if ($script:Page -eq 'Procs') { Build-ProcUi } })
    }
    if ($Name -eq 'Procs') { Update-ProcInfo; Show-Report }
    if ($Name -eq 'Storage') { Update-ShoyStorage }
    if ($Name -eq 'Input') {
        try { Build-InputDevUi; Start-DeviceScan } catch { }
        if ($null -eq $script:TweakStates) {
            [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ try { if ($script:Page -eq 'Input') { $script:TweakStates = Get-TweakStatesSafe; Build-InputDevUi } } catch { } })
        }
    }
    try {
        if ($script:NavMoreNames -contains ('Nav' + $Name)) {
            $mg = Get-Ui 'NavMore'
            if ($mg -and ($mg.Visibility -ne 'Visible')) { Set-NavMore $true $false }
        }
        Move-NavSlider $true
    } catch { }
    if ($script:IntroDone -and ($old -ne $Name)) { Start-PageEnter $Name }
}

# ---------------------------------------------------------------------------
#  Settings page
# ---------------------------------------------------------------------------
function Build-SettingsUi {
    $themeHost = Get-Ui 'ThemeHost'
    foreach ($name in $script:Themes.Keys) {
        $b = New-Object System.Windows.Controls.Button
        $b.Style = $script:Window.FindResource('Swatch')
        $b.Width = 44
        $b.Height = 44
        $b.Margin = New-Object System.Windows.Thickness(0, 0, 12, 0)
        $b.Tag = $name
        $b.ToolTip = $name
        $b.Background = (New-HslBrush ([double]$script:Themes[$name]) 1.0 0.5)
        $b.Add_Click({ Set-Theme ([string]$args[0].Tag); Save-Settings; Start-ThemeFade })
        [void]$themeHost.Children.Add($b)
        [void]$script:Swatches.Add($b)
    }
    foreach ($name in $script:Neutrals.Keys) {
        $b = New-Object System.Windows.Controls.Button
        $b.Style = $script:Window.FindResource('Swatch')
        $b.Width = 44
        $b.Height = 44
        $b.Margin = New-Object System.Windows.Thickness(0, 0, 12, 0)
        $b.Tag = $name
        $b.ToolTip = $name
        $nc = [System.Windows.Media.ColorConverter]::ConvertFromString([string]$script:Neutrals[$name][0])
        $b.Background = New-Object System.Windows.Media.SolidColorBrush($nc)
        $b.Add_Click({ Set-Theme ([string]$args[0].Tag); Save-Settings; Start-ThemeFade })
        [void]$themeHost.Children.Add($b)
        [void]$script:Swatches.Add($b)
    }
    $modeHost = Get-Ui 'ModeHost'
    foreach ($m in @(@('dark', 'Dark'), @('black', 'Black'), @('gray', 'Gray'), @('light', 'Light'))) {
        $b = New-Object System.Windows.Controls.Button
        $b.Style = $script:Window.FindResource('Ghost')
        $b.Content = $m[1]
        $b.Tag = $m[0]
        $b.Margin = New-Object System.Windows.Thickness(0, 0, 8, 6)
        $b.Add_Click({ Set-ThemeMode ([string]$args[0].Tag) })
        [void]$modeHost.Children.Add($b)
        [void]$script:ModeButtons.Add($b)
    }
    $opHost = Get-Ui 'OpacityHost'
    foreach ($p in @(100, 90, 80, 70, 60)) {
        $b = New-Object System.Windows.Controls.Button
        $b.Style = $script:Window.FindResource('Ghost')
        $b.Content = ('{0}%' -f $p)
        $b.Tag = $p
        $b.Margin = New-Object System.Windows.Thickness(0, 0, 8, 0)
        $b.Add_Click({ Set-WindowOpacity ([int]$args[0].Tag); Save-Settings })
        [void]$opHost.Children.Add($b)
        [void]$script:OpacityButtons.Add($b)
    }
    (Get-Ui 'TxtAbout').Text = ('shoy {0}   |   {1}   |   data folder: {2}' -f $script:Version, $script:Discord, $script:Root)
}

# ---------------------------------------------------------------------------
#  Version 1.5 - Tuning page (overclocking helper), Debloat page, shortcuts
# ---------------------------------------------------------------------------
$script:TuneInfo      = $null
$script:CardIndex     = 0
$script:DebloatLoaded = $false
$script:DebloatByKey  = @{}
$script:DebloatBoxes  = New-Object System.Collections.ArrayList
$script:ProgByKey     = @{}
$script:ProgBoxes     = New-Object System.Collections.ArrayList

# ----- small UI building blocks (used by the Tuning and Debloat pages) -----
function New-Pill {
    param([string]$Text, [string]$Kind = 'info')
    $b = New-Object System.Windows.Controls.Border
    $b.CornerRadius = New-Object System.Windows.CornerRadius(9)
    $b.Padding = New-Object System.Windows.Thickness(9, 2, 9, 3)
    $b.Margin = New-Object System.Windows.Thickness(0, 0, 8, 6)
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $Text
    $t.FontSize = 11
    $t.FontWeight = [System.Windows.FontWeights]::SemiBold
    switch ($Kind) {
        'ok'   { $b.Background = New-Brush '#2622C55E'; $t.Foreground = New-Brush '#4ADE80' }
        'warn' { $b.Background = New-Brush '#26F59E0B'; $t.Foreground = New-Brush '#FBBF24' }
        'bad'  { $b.Background = New-Brush '#26EF4444'; $t.Foreground = New-Brush '#F87171' }
        default {
            $b.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'NavActive')
            $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Acc3')
        }
    }
    $b.Child = $t
    return $b
}

function New-PageCard {
    param($HostPanel, [string]$Title, [string]$Sub = '')
    $card = New-Object System.Windows.Controls.Border
    $card.CornerRadius = New-Object System.Windows.CornerRadius(16)
    $card.Padding = New-Object System.Windows.Thickness(18, 14, 18, 8)
    $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 12)
    $card.Style = $script:Window.FindResource('Card')
    $stack = New-Object System.Windows.Controls.StackPanel

    $head = New-Object System.Windows.Controls.StackPanel
    $head.Orientation = 'Horizontal'
    $bar = New-Object System.Windows.Controls.Border
    $bar.Width = 3
    $bar.Height = 16
    $bar.CornerRadius = New-Object System.Windows.CornerRadius(2)
    $bar.Margin = New-Object System.Windows.Thickness(0, 0, 10, 0)
    $bar.SetResourceReference([System.Windows.Controls.Border]::BackgroundProperty, 'Acc2')
    [void]$head.Children.Add($bar)
    $h = New-InText $Title 'Acc3' 15 $true
    [void]$head.Children.Add($h)
    [void]$stack.Children.Add($head)

    if ($Sub -ne '') {
        $s = New-InText $Sub 'Txt3' 12 $false
        $s.Margin = New-Object System.Windows.Thickness(13, 3, 0, 0)
        [void]$stack.Children.Add($s)
    }
    $gap = New-Object System.Windows.Controls.Border
    $gap.Height = 10
    [void]$stack.Children.Add($gap)

    $card.Child = $stack
    [void]$HostPanel.Children.Add($card)
    Start-ItemEnter $card ([Math]::Min($script:CardIndex, 8) * 55)
    $script:CardIndex++
    return , $stack
}

function New-InfoRow {
    param([string]$Label, [string]$Value, [string]$Kind = '')
    $g = New-Object System.Windows.Controls.Grid
    $g.Margin = New-Object System.Windows.Thickness(0, 0, 0, 7)
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c1.Width = New-Object System.Windows.GridLength(150)
    $c2 = New-Object System.Windows.Controls.ColumnDefinition
    $c2.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    [void]$g.ColumnDefinitions.Add($c1)
    [void]$g.ColumnDefinitions.Add($c2)
    $l = New-InText $Label 'Txt3' 12 $false
    $v = New-InText $Value 'Txt' 13 $false
    if ($Kind -eq 'ok')   { $v.Foreground = New-Brush '#4ADE80' }
    if ($Kind -eq 'warn') { $v.Foreground = New-Brush '#FBBF24' }
    if ($Kind -eq 'bad')  { $v.Foreground = New-Brush '#F87171' }
    [System.Windows.Controls.Grid]::SetColumn($v, 1)
    [void]$g.Children.Add($l)
    [void]$g.Children.Add($v)
    return $g
}

function New-StepList {
    param([string[]]$Steps)
    $sp = New-Object System.Windows.Controls.StackPanel
    $sp.Margin = New-Object System.Windows.Thickness(0, 2, 0, 8)
    $n = 1
    foreach ($s in $Steps) {
        $t = New-InText ('{0}.  {1}' -f $n, $s) 'Txt2' 12.5 $false
        $t.Margin = New-Object System.Windows.Thickness(0, 0, 0, 5)
        [void]$sp.Children.Add($t)
        $n++
    }
    return $sp
}

function New-ActionButton {
    param([string]$Text, [string]$Tag, [bool]$Primary = $false)
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $Text
    if ($Primary) { $b.Style = $script:Window.FindResource('Primary') } else { $b.Style = $script:Window.FindResource('Ghost') }
    $b.Margin = New-Object System.Windows.Thickness(0, 0, 8, 8)
    $b.Tag = $Tag
    $b.Add_Click({ Invoke-TuneAction ([string]$args[0].Tag) })
    return $b
}

function New-ButtonRow {
    param($Buttons)
    $w = New-Object System.Windows.Controls.WrapPanel
    foreach ($x in $Buttons) { [void]$w.Children.Add($x) }
    return $w
}

# ----- driver software that already comes with the graphics driver: open it, never install anything -----
$script:VendorTools = @{
    adrenalin = @{ Name = 'AMD Software Adrenalin'; Start = '*AMD Software*' }
    nvapp     = @{ Name = 'NVIDIA app'; Start = '*NVIDIA app*' }
    arc       = @{ Name = 'Intel Graphics Software'; Start = '*Intel Graphics*' }
}

function Open-VendorTool {
    param([string]$Key, [bool]$Quiet = $false)
    $t = $script:VendorTools[$Key]
    if (-not $t) { return $false }
    try {
        $app = @(Get-StartApps -ErrorAction Stop | Where-Object { $_.Name -like $t.Start }) | Select-Object -First 1
        if ($app) {
            Start-Process -FilePath 'explorer.exe' -ArgumentList ('shell:AppsFolder\' + [string]$app.AppID)
            Write-Log ('Opening ' + $t.Name + ' ...')
            return $true
        }
    } catch { }
    if (-not $Quiet) { Write-Log ($t.Name + ' was not found. It comes with the graphics driver.') }
    return $false
}

# ----- hardware detection for the Tuning page -----
function Get-TuneInfo {
    $i = @{ CpuName = 'unknown'; CpuVendor = 'Other'; CpuUnlocked = $false; Cores = 0; Threads = 0; Gpus = (New-Object System.Collections.ArrayList); RamGB = 0; Modules = 0; RamType = 'RAM'; Rated = 0; Running = 0; Mixed = $false; Hags = $null; Rebar = '' }

    $cpu = @(Get-CimSafe 'Win32_Processor') | Select-Object -First 1
    if ($cpu) {
        $name = (([string]$cpu.Name) -replace '\s+', ' ').Trim()
        $i.CpuName = $name
        $i.Cores = [int]$cpu.NumberOfCores
        $i.Threads = [int]$cpu.NumberOfLogicalProcessors
        if ($name -match 'Intel') {
            $i.CpuVendor = 'Intel'
            if (($name -match '\b\d{3,5}[A-Z]*K[A-Z]*\b') -or ($name -match '\b\d{4,5}X[A-Z]?\b')) { $i.CpuUnlocked = $true }
        } elseif ($name -match 'AMD|Ryzen') {
            $i.CpuVendor = 'AMD'
            $i.CpuUnlocked = $true
        }
    }

    foreach ($g in @(Get-CimSafe 'Win32_VideoController')) {
        $n = ([string]$g.Name).Trim()
        if (($n -eq '') -or ($n -match 'Microsoft|Virtual|Remote|Parsec|Basic')) { continue }
        $v = 'Other'
        if ($n -match 'NVIDIA|GeForce|RTX|GTX|Quadro') { $v = 'NVIDIA' }
        elseif ($n -match 'AMD|Radeon|ATI') { $v = 'AMD' }
        elseif ($n -match 'Intel|\bArc\b') { $v = 'Intel' }
        [void]$i.Gpus.Add(@{ Name = $n; Vendor = $v })
    }

    $mods = @(Get-CimSafe 'Win32_PhysicalMemory')
    if ($mods.Count -gt 0) {
        $i.Modules = $mods.Count
        $total = 0.0
        $caps = @{}
        foreach ($m in $mods) {
            $total += [double]$m.Capacity
            $caps[[string]$m.Capacity] = 1
            if ([int]$m.Speed -gt $i.Rated) { $i.Rated = [int]$m.Speed }
            if ([int]$m.ConfiguredClockSpeed -gt $i.Running) { $i.Running = [int]$m.ConfiguredClockSpeed }
        }
        $i.RamGB = [int][Math]::Round($total / 1GB)
        $i.Mixed = ($caps.Count -gt 1)
        $ty = [int]$mods[0].SMBIOSMemoryType
        if (($ty -eq 34) -or ($ty -eq 35)) { $i.RamType = 'DDR5' }
        elseif ($ty -eq 26) { $i.RamType = 'DDR4' }
        elseif ($ty -eq 24) { $i.RamType = 'DDR3' }
        elseif ($i.Rated -ge 4400) { $i.RamType = 'DDR5' }
        elseif ($i.Rated -ge 2133) { $i.RamType = 'DDR4' }
    }

    $h = Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode'
    if ($null -ne $h) { $i.Hags = ([int]$h -eq 2) }

    # Resizable BAR (NVIDIA only): a BAR1 size much bigger than 256 MiB means it is on
    $smi = Get-NvidiaSmi
    if ($smi) {
        try {
            $q = Invoke-Native $smi @('-i', '0', '-q', '-d', 'MEMORY') 6000
            if ([string]$q.Out -match 'BAR1 Memory Usage\s+Total\s*:\s*(\d+)\s*MiB') {
                if ([int]$Matches[1] -ge 1024) { $i.Rebar = 'on' } else { $i.Rebar = 'off' }
            }
        } catch { }
    }
    return $i
}

function Get-GpuTemp {
    $smi = Get-NvidiaSmi
    if (-not $smi) { return $null }
    return (Get-NvidiaNumber $smi 'temperature.gpu')
}

function Show-Temps {
    Write-Log 'Temperatures:'
    $t = Get-GpuTemp
    if ($null -ne $t) { Write-Log ('   NVIDIA GPU: {0} C' -f [int]$t) } else { Write-Log '   GPU: no NVIDIA reading on this PC' }
    $shown = $false
    try {
        foreach ($z in @(Get-CimInstance -Namespace 'root/wmi' -ClassName 'MSAcpi_ThermalZoneTemperature' -ErrorAction Stop)) {
            $c = ([double]$z.CurrentTemperature / 10.0) - 273.15
            if (($c -gt 0) -and ($c -lt 130)) { Write-Log ('   board sensor: {0:N0} C' -f $c); $shown = $true }
        }
    } catch { }
    if (-not $shown) { Write-Log '   CPU: Windows does not expose a reliable CPU temperature. Watch the clock speed in Task Manager: if it drops while gaming, the CPU is too hot.' }
}

# ----- apply or revert tweaks without the Busy check (the caller holds it) -----
function Invoke-TweakList {
    param([string[]]$Ids, [bool]$Apply)
    $sess = $null
    try { $sess = New-BgSession } catch { $sess = $null }
    try {
        foreach ($id in $Ids) {
            $tw = @($script:Tweaks | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
            if (-not $tw) { continue }
            try {
                if ($Apply) { Write-Log ('Apply: ' + $tw.Name); Invoke-BgTweak $tw.Apply $sess }
                elseif ($tw.Undo) { Write-Log ('Undo: ' + $tw.Name); Invoke-BgTweak $tw.Undo $sess }
            } catch { Write-Log ('   error: ' + $_.Exception.Message) }
            Update-Ui
        }
    } finally { Close-BgSession $sess }
}

function Invoke-MaxFpsProfile {
    Write-Log 'Max FPS profile (the software side of tuning) ...'
    $temp = Get-GpuTemp
    $hot = (($null -ne $temp) -and ($temp -ge 80))
    if ($hot) { Write-Log ('   the GPU is already at {0} C - power limit and clock lock are skipped this time' -f [int]$temp) }
    $ids = @('restore', 'plan', 'gamemode', 'mmcss', 'timer', 'input', 'coreparking', 'hags', 'windowedopt', 'tdr', 'pwrthrottle')
    if (-not $hot) { $ids += @('gpuperf', 'gpupl', 'gpulock') }
    Invoke-TweakList $ids $true
    Write-Log 'Done. Power limit and clock lock reset at restart, the rest stays. Restart once so every part is active.'
    Show-Toast 'Max FPS profile applied'
}

function Invoke-StockProfile {
    Write-Log 'Going back to stock for the overclock settings ...'
    Invoke-TweakList @('gpulock', 'gpupl', 'pwrthrottle', 'gpuperf') $false
    Set-GpuPowerLimit 'default'
    Write-Log 'Done. Other tweaks can be undone in the Tweaks page.'
    Show-Toast 'Back to stock'
}

# ---------------------------------------------------------------------------
#  Tuning: per-game settings and repair tools
# ---------------------------------------------------------------------------
$script:TuneGamesFile = Join-Path $script:Root 'tune_games.json'

function Get-TuneGames {
    try {
        if (Test-Path -LiteralPath $script:TuneGamesFile) {
            $j = Get-Content -LiteralPath $script:TuneGamesFile -Raw | ConvertFrom-Json
            return @{ Gpu = @(@($j.Gpu) | Where-Object { $_ }); Prio = @(@($j.Prio) | Where-Object { $_ }) }
        }
    } catch { }
    return @{ Gpu = @(); Prio = @() }
}

function Save-TuneGames {
    param($G)
    try {
        if (-not (Test-Path -LiteralPath $script:Root)) { New-Item -ItemType Directory -Path $script:Root -Force | Out-Null }
        (@{ Gpu = @($G.Gpu); Prio = @($G.Prio) } | ConvertTo-Json) | Set-Content -LiteralPath $script:TuneGamesFile -Encoding UTF8
    } catch { Write-Log ('Game list not saved: ' + $_.Exception.Message) }
}

function Select-GameExe {
    try {
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Filter = 'Game or program (*.exe)|*.exe'
        $dlg.Title = 'Choose the game .exe'
        if ($dlg.ShowDialog()) { return [string]$dlg.FileName }
    } catch { }
    return ''
}

# this game always runs on the fast graphics card (Windows graphics settings, per user)
function Add-GamePref {
    $p = Select-GameExe
    if (-not $p) { return }
    $key = 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences'
    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }
    Set-ItemProperty -LiteralPath $key -Name $p -Value 'GpuPreference=2;' -Type String
    $g = Get-TuneGames
    if ($g.Gpu -notcontains $p) { $g.Gpu = @($g.Gpu) + @($p) }
    Save-TuneGames $g
    Write-Log ('High-performance graphics card set for ' + [IO.Path]::GetFileName($p))
    Show-Toast 'Game uses the fast graphics card'
}

# this game always starts with high CPU priority (Windows applies it every time the game starts)
function Add-GamePrio {
    $p = Select-GameExe
    if (-not $p) { return }
    $exe = [IO.Path]::GetFileName($p)
    $ans = [System.Windows.MessageBox]::Show(('Start {0} with high CPU priority every time?' -f $exe) + "`r`n`r`nSome anti-cheat systems do not like registry entries for their game. If a game complains, press Remove all game entries.", 'shoy', 'YesNo', 'Question')
    if ([string]$ans -ne 'Yes') { return }
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\' + $exe + '\PerfOptions'
    if (-not (Test-Path -LiteralPath $key)) { New-Item -Path $key -Force | Out-Null }
    Set-ItemProperty -LiteralPath $key -Name 'CpuPriorityClass' -Value 3 -Type DWord
    $g = Get-TuneGames
    if ($g.Prio -notcontains $exe) { $g.Prio = @($g.Prio) + @($exe) }
    Save-TuneGames $g
    Write-Log ('High CPU priority set for ' + $exe)
    Show-Toast ($exe + ' starts with high priority')
}

function Clear-GameEntries {
    $g = Get-TuneGames
    $n = 0
    foreach ($p in $g.Gpu) {
        try { Remove-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' -Name $p -ErrorAction Stop; $n++ } catch { }
    }
    foreach ($exe in $g.Prio) {
        $base = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\' + $exe
        try { Remove-Item -LiteralPath ($base + '\PerfOptions') -Recurse -Force -ErrorAction Stop; $n++ } catch { }
        try {
            $k = Get-Item -LiteralPath $base -ErrorAction Stop
            if (($k.SubKeyCount -eq 0) -and ($k.ValueCount -eq 0)) { Remove-Item -LiteralPath $base -Force -ErrorAction SilentlyContinue }
        } catch { }
    }
    Save-TuneGames @{ Gpu = @(); Prio = @() }
    Write-Log ('Removed {0} game entries.' -f $n)
    Show-Toast ('{0} game entries removed' -f $n)
}

# starts a game once with high priority, no registry change
function Start-GameHigh {
    $p = Select-GameExe
    if (-not $p) { return }
    try {
        $proc = Start-Process -FilePath $p -WorkingDirectory ([IO.Path]::GetDirectoryName($p)) -PassThru -ErrorAction Stop
        Start-Sleep -Milliseconds 600
        try { $proc.PriorityClass = 'High' } catch { }
        Write-Log ('Started {0} with high priority (this start only).' -f [IO.Path]::GetFileName($p))
        Show-Toast 'Game started with high priority'
    } catch { Write-Log ('Could not start the game: ' + $_.Exception.Message) }
}

function Reset-NetworkStack {
    $ans = [System.Windows.MessageBox]::Show("This resets Winsock and the IP stack. It can fix a broken connection.`r`nA restart is needed afterwards. VPN and custom network settings may have to be set up again.`r`n`r`nContinue?", 'shoy', 'YesNo', 'Warning')
    if ([string]$ans -ne 'Yes') { return }
    Write-Log 'Resetting Winsock and the IP stack ...'
    try { & netsh.exe winsock reset 2>&1 | Out-Null } catch { }
    try { & netsh.exe int ip reset 2>&1 | Out-Null } catch { }
    Write-Log 'Done. Restart the PC to finish.'
    Show-Toast 'Network reset done, restart needed'
}

function Invoke-TuneAction {
    param([string]$Action)
    if ($script:Busy) { return }
    $viaTool = @('gpustatus', 'plmax', 'pllow', 'pldef', 'clklock', 'clkfree', 'nvcp', 'wingfx', 'standby', 'shader')
    if ($viaTool -contains $Action) { Invoke-Tool $Action; return }
    $script:Busy = $true
    Start-BusyBar
    try {
        if ($Action -eq 'maxfps') { Invoke-MaxFpsProfile }
        elseif ($Action -eq 'stock') { Invoke-StockProfile }
        elseif ($Action -eq 'temps') { Show-Temps }
        elseif ($Action -eq 'refreshmax') { Set-MaxRefresh }
        elseif ($Action -eq 'refresh') { $script:TuneInfo = $null }
        elseif ($Action -eq 'gpupref') { Add-GamePref }
        elseif ($Action -eq 'prioexe') { Add-GamePrio }
        elseif ($Action -eq 'gameclear') { Clear-GameEntries }
        elseif ($Action -eq 'launchhigh') { Start-GameHigh }
        elseif ($Action -eq 'dnsflush') { Write-Log 'Flushing the DNS cache ...'; & ipconfig.exe /flushdns 2>&1 | Out-Null; Show-Toast 'DNS cache flushed' }
        elseif ($Action -eq 'netreset') { Reset-NetworkStack }
        elseif ($Action -eq 'sfc') { Write-Log 'Opening the system file check ...'; Start-Process -FilePath 'cmd.exe' -ArgumentList '/k sfc /scannow' }
        elseif ($Action -eq 'dism') { Write-Log 'Opening the Windows image repair ...'; Start-Process -FilePath 'cmd.exe' -ArgumentList '/k DISM /Online /Cleanup-Image /RestoreHealth' }
        elseif ($Action -eq 'gamemodeopen') { Start-Process 'ms-settings:gaming-gamemode' }
        elseif ($Action -eq 'memdiag') { Write-Log 'Opening Windows Memory Diagnostic ...'; Start-Process -FilePath 'mdsched.exe' }
        elseif ($Action -like 'open:*') { [void](Open-VendorTool ($Action.Substring(5))) }
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
    if ($Action -eq 'refresh') { Build-TuneUi }
}

# ----- the Tuning page -----
function Build-TuneUi {
    $hostPanel = Get-Ui 'TuneHost'
    if (-not $hostPanel) { return }
    $hostPanel.Children.Clear()
    $script:CardIndex = 0
    if (-not $script:TuneInfo) {
        try { $ti = @(Invoke-BgFn 'Get-TuneInfo'); if ($ti.Count -gt 0) { $script:TuneInfo = $ti[$ti.Count - 1] } } catch { Write-Log ('Hardware scan failed: ' + $_.Exception.Message); return }
        if (-not $script:TuneInfo) { return }
    }
    $i = $script:TuneInfo
    $hasNv = $false; $hasAmd = $false; $hasIntelGpu = $false
    foreach ($g in $i.Gpus) {
        if ($g.Vendor -eq 'NVIDIA') { $hasNv = $true }
        if ($g.Vendor -eq 'AMD') { $hasAmd = $true }
        if ($g.Vendor -eq 'Intel') { $hasIntelGpu = $true }
    }

    # ---- Your hardware ----
    $s = New-PageCard $hostPanel 'Your hardware' 'Windows itself cannot set voltage, multipliers or memory timings. This page does everything that is possible from Windows. Nothing has to be installed.'
    $pills = New-Object System.Windows.Controls.WrapPanel
    [void]$pills.Children.Add((New-Pill $i.CpuVendor 'info'))
    foreach ($v in @('NVIDIA', 'AMD', 'Intel')) {
        foreach ($g in $i.Gpus) { if ($g.Vendor -eq $v) { [void]$pills.Children.Add((New-Pill ($v + ' GPU') 'info')); break } }
    }
    if ($script:IsLaptop) { [void]$pills.Children.Add((New-Pill 'Laptop - safe mode' 'warn')) } else { [void]$pills.Children.Add((New-Pill 'Desktop PC' 'ok')) }
    [void]$s.Children.Add($pills)
    [void]$s.Children.Add((New-InfoRow 'CPU' ('{0}  ({1} cores, {2} threads)' -f $i.CpuName, $i.Cores, $i.Threads)))
    if ($i.CpuVendor -eq 'Intel') {
        if ($i.CpuUnlocked) { [void]$s.Children.Add((New-InfoRow 'Overclocking' 'multiplier unlocked (K / X model)' 'ok')) }
        else { [void]$s.Children.Add((New-InfoRow 'Overclocking' 'multiplier locked (non-K model) - memory is where the gain is' 'warn')) }
    } elseif ($i.CpuVendor -eq 'AMD') {
        [void]$s.Children.Add((New-InfoRow 'Overclocking' 'Ryzen is unlocked: PBO and Curve Optimizer' 'ok'))
    }
    foreach ($g in $i.Gpus) { [void]$s.Children.Add((New-InfoRow 'Graphics' ('{0}' -f $g.Name))) }
    if ($i.RamGB -gt 0) { [void]$s.Children.Add((New-InfoRow 'Memory' ('{0} GB {1}, {2} module(s), running at {3} MT/s (modules rated {4})' -f $i.RamGB, $i.RamType, $i.Modules, $i.Running, $i.Rated))) }
    [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Re-scan hardware' 'refresh'))))

    # ---- Max FPS ----
    $s = New-PageCard $hostPanel 'Max FPS profile' 'One click for the safe software side: power plan, GPU power limit and clock, scheduler, input, GPU scheduling. No voltage is touched.'
    if ($script:IsLaptop) { [void]$s.Children.Add((New-InfoRow 'Laptop' 'power limit, clock lock and power throttling are skipped, the cooling is not built for it' 'warn')) }
    [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Apply max FPS profile' 'maxfps' $true), (New-ActionButton 'Back to stock' 'stock'), (New-ActionButton 'Show temperatures' 'temps'))))
    [void]$s.Children.Add((New-InfoRow 'Good to know' 'GPU power limit and clock lock reset at restart. A restore point is created first. If the PC feels hot or crashes, press Back to stock.'))

    # ---- CPU ----
    $s = New-PageCard $hostPanel 'CPU overclocking' 'Multiplier and voltage live in the BIOS. Nothing has to be installed: follow the steps in order and test after every change.'
    if ($i.CpuVendor -eq 'Intel') {
        if ($i.CpuUnlocked) {
            [void]$s.Children.Add((New-StepList @(
                'Update the BIOS first. On 13th and 14th gen Intel the newest BIOS with the Intel microcode fix is a must for stability.',
                'In the BIOS enable XMP and Resizable BAR (Above 4G Decoding). Keep the Intel default power profile.',
                'Raise the P-core ratio in 100 MHz steps. Keep the voltage on Auto or Adaptive.',
                'After every step play a demanding game for 30 minutes and press Show temperatures. Stay under about 90 C. If it crashes or throttles, go one step back.',
                'Optional: a small negative voltage offset (undervolt) in the BIOS runs cooler and often boosts longer.')))
        } else {
            [void]$s.Children.Add((New-StepList @(
                'Your CPU has a locked multiplier, so there is no real CPU overclock. The gain is in the memory (see below).',
                'Some boards let you raise the power limits (PL1 / PL2) - check the BIOS and your cooler before you do.',
                'Make sure XMP and Resizable BAR are on.')))
        }
    } elseif ($i.CpuVendor -eq 'AMD') {
        [void]$s.Children.Add((New-StepList @(
            'Update the BIOS (AGESA) and the AMD chipset driver.',
            'In the BIOS enable EXPO / DOCP and Resizable BAR.',
            'Enable PBO (Advanced). Curve Optimizer: All Cores, Negative, start at 10 and raise by 5 after each stable test. Most chips reach 15 to 30.',
            'Optional: Max boost override +100 to +200 MHz if the temperature stays under about 85 C.',
            'Do not use a fixed all-core overclock on Ryzen, it throws away the single-core boost. Older X3D models (5800X3D, 7800X3D): Curve Optimizer only.')))
    } else {
        [void]$s.Children.Add((New-InfoRow 'CPU' 'The CPU maker could not be recognised, so no vendor steps are shown.' 'warn'))
    }
    if ($script:IsLaptop) { [void]$s.Children.Add((New-InfoRow 'Laptop' 'CPU overclocking on a laptop is not recommended, the cooling is too small.' 'warn')) }
    [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Show temperatures' 'temps'))))

    # ---- Memory ----
    $s = New-PageCard $hostPanel 'Memory (RAM)' 'RAM is the part that gives the most FPS for the least risk, mostly through XMP / EXPO and dual channel.'
    if ($i.RamGB -gt 0) {
        if ($i.Modules -eq 1) {
            [void]$s.Children.Add((New-InfoRow 'Channels' 'only ONE module found = single channel. A second identical stick in the right slot can raise FPS a lot.' 'bad'))
        } else {
            [void]$s.Children.Add((New-InfoRow 'Channels' ('{0} modules - dual channel is likely (check the slots: usually A2 and B2)' -f $i.Modules) 'ok'))
        }
        if (($i.Rated -gt 0) -and ($i.Running -gt 0) -and ($i.Running -lt ($i.Rated * 0.95))) {
            [void]$s.Children.Add((New-InfoRow 'Speed' ('running at {0} MT/s, the modules can do {1}. XMP / EXPO is OFF - switch it on in the BIOS.' -f $i.Running, $i.Rated) 'bad'))
        } elseif ($i.Running -gt 0) {
            [void]$s.Children.Add((New-InfoRow 'Speed' ('{0} MT/s (rated {1}) - the profile is active' -f $i.Running, $i.Rated) 'ok'))
        }
        if ($i.Mixed) { [void]$s.Children.Add((New-InfoRow 'Modules' 'modules with different sizes are mixed. That limits speed and can cause crashes.' 'warn')) }
    }
    $ramSteps = @('Use two sticks in the slots the board manual names (usually A2 and B2). Four sticks run slower.', 'Keep the voltage the XMP / EXPO profile uses. After a change run the Windows Memory Diagnostic (button below). If Windows crashes or reports errors, drop the speed one step.')
    if ($i.CpuVendor -eq 'AMD') { $ramSteps = @('Best value on AMD: DDR5-6000 CL30 (AM5) or DDR4-3600 CL16 (AM4). Faster often runs worse because the Infinity Fabric stops matching.') + $ramSteps }
    elseif ($i.CpuVendor -eq 'Intel') { $ramSteps = @('Intel likes fast RAM: DDR5-6400 and up on Z-series boards. DDR4-3600 CL16 is a safe pick, 4000 in Gear 1 if the CPU allows it.') + $ramSteps }
    [void]$s.Children.Add((New-StepList $ramSteps))
    [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Windows Memory Diagnostic' 'memdiag'), (New-ActionButton 'Clear standby RAM' 'standby'))))

    # ---- Graphics ----
    $s = New-PageCard $hostPanel 'Graphics card' 'NVIDIA power limit and clock lock work straight from here with the tool that comes with the NVIDIA driver. Nothing to install.'
    if ($i.Hags -eq $true) { [void]$s.Children.Add((New-InfoRow 'GPU scheduling' 'hardware-accelerated GPU scheduling is ON' 'ok')) }
    elseif ($i.Hags -eq $false) { [void]$s.Children.Add((New-InfoRow 'GPU scheduling' 'hardware-accelerated GPU scheduling is OFF (Max FPS profile turns it on)' 'warn')) }
    if ((Test-SysOk)) {
        try {
            $disp = [ShoySys]::Display()
            if ($disp[0] -gt 0) {
                if ($disp[0] -ge $disp[1]) {
                    [void]$s.Children.Add((New-InfoRow 'Screen' ('{0} Hz at {1} x {2} - the highest your screen offers' -f $disp[0], $disp[2], $disp[3]) 'ok'))
                } else {
                    [void]$s.Children.Add((New-InfoRow 'Screen' ('running at {0} Hz, but your screen can do {1} Hz. Free FPS feel: press the button.' -f $disp[0], $disp[1]) 'bad'))
                    [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Set maximum refresh rate' 'refreshmax' $true))))
                }
            }
        } catch { }
    }
    if ($hasNv) {
        if ($i.Rebar -eq 'on') { [void]$s.Children.Add((New-InfoRow 'Resizable BAR' 'ON' 'ok')) }
        elseif ($i.Rebar -eq 'off') { [void]$s.Children.Add((New-InfoRow 'Resizable BAR' 'OFF - enable Above 4G Decoding and Resizable BAR in the BIOS' 'warn')) }
        [void]$s.Children.Add((New-StepList @(
            'Press "Power limit: maximum" so the card may use its full power budget.',
            'Press "Clock: keep high" so the card does not drop to low clocks while you play. "Clock: free again" undoes it.',
            'Press "Show GPU status" to check clock, power and temperature. If the card gets hotter than about 83 C while gaming, go back to "Power limit: default".',
            'Core and memory offsets need a third-party tool, so shoy does not offer them.')))
        [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Show GPU status' 'gpustatus'), (New-ActionButton 'Power limit: default' 'pldef'), (New-ActionButton 'Power limit: 90%' 'pllow'), (New-ActionButton 'Power limit: maximum' 'plmax' $true), (New-ActionButton 'Clock: keep high' 'clklock'), (New-ActionButton 'Clock: free again' 'clkfree'))))
        [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'NVIDIA Control Panel' 'nvcp'), (New-ActionButton 'Windows graphics settings' 'wingfx'))))
    }
    if ($hasAmd) {
        [void]$s.Children.Add((New-InfoRow 'AMD Radeon' 'Tuning is done in AMD Software: Adrenalin. It already came with your graphics driver.'))
        [void]$s.Children.Add((New-StepList @(
            'Open Adrenalin > Performance > Tuning. Choose Custom and accept the warning.',
            'GPU Tuning: undervolt first (about -50 mV), then Power Tuning +10 to +15 percent. Test 10 minutes.',
            'VRAM Tuning: switch to Fast Timing, then raise the memory clock 50 MHz per round. Apply and test.',
            'If the screen goes black or the driver resets, go one step back. Smart Access Memory needs Above 4G Decoding and Resizable BAR in the BIOS.')))
        [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Open AMD Software' 'open:adrenalin' $true), (New-ActionButton 'Windows graphics settings' 'wingfx'))))
    }
    if ($hasIntelGpu -and (-not $hasNv) -and (-not $hasAmd)) {
        [void]$s.Children.Add((New-InfoRow 'Intel graphics' 'Intel Graphics Software has a performance tab with power limit and voltage offset for Arc cards. Resizable BAR should be on.'))
        [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Open Intel Graphics Software' 'open:arc' $true), (New-ActionButton 'Windows graphics settings' 'wingfx'))))
    }
    if ((-not $hasNv) -and (-not $hasAmd) -and (-not $hasIntelGpu)) {
        [void]$s.Children.Add((New-InfoRow 'Graphics' 'No graphics card was recognised.' 'warn'))
    }

    # ---- Per game and repair ----
    $s = New-PageCard $hostPanel 'Per game' 'Settings that belong to one game. Choose the .exe of the game. Everything can be removed again with one button.'
    $gm = Get-TuneGames
    if ((@($gm.Gpu).Count + @($gm.Prio).Count) -gt 0) { [void]$s.Children.Add((New-InfoRow 'Saved by shoy' ('{0} on the fast graphics card, {1} with high CPU priority' -f @($gm.Gpu).Count, @($gm.Prio).Count) 'ok')) }
    [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Game uses the fast graphics card...' 'gpupref' $true), (New-ActionButton 'Game starts with high priority...' 'prioexe'), (New-ActionButton 'Start a game once with high priority...' 'launchhigh'), (New-ActionButton 'Remove all game entries' 'gameclear'))))
    $s = New-PageCard $hostPanel 'Cleanup and repair' 'Small tools for stutter, a broken connection or damaged Windows files.'
    [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Clear shader caches' 'shader'), (New-ActionButton 'Flush DNS cache' 'dnsflush'), (New-ActionButton 'Reset network stack' 'netreset'), (New-ActionButton 'Check system files (sfc)' 'sfc'), (New-ActionButton 'Repair Windows image (DISM)' 'dism'), (New-ActionButton 'Game Mode settings' 'gamemodeopen'))))

    # ---- Safety ----
    $s = New-PageCard $hostPanel 'Safety and stability' 'Overclocking can cause crashes and may void the warranty. These rules keep it safe.'
    [void]$s.Children.Add((New-StepList @(
        'Change one thing at a time and test after each change.',
        'Press Show temperatures while a game runs: GPU under about 83 C is fine. Ryzen can run up to about 95 C by design, Intel should stay under about 90 C.',
        'A game that runs for an hour without a crash is a good stability test. The Windows Memory Diagnostic tests the RAM.',
        'Blue screens, game crashes or "display driver stopped" mean the setting is too high. Go back one step.',
        'Do not raise voltage on purpose without knowing the limits of your exact chip. When in doubt, leave it on Auto.')))
    [void]$s.Children.Add((New-ButtonRow @((New-ActionButton 'Show temperatures' 'temps'))))
}

function Show-TuneLoading {
    $hostPanel = Get-Ui 'TuneHost'
    if (-not $hostPanel) { return }
    $hostPanel.Children.Clear()
    $script:CardIndex = 0
    Add-LoadingBars (New-PageCard $hostPanel 'Scanning your hardware ...' 'This takes a moment the first time.')
}

# ---------------------------------------------------------------------------
#  Debloat page
# ---------------------------------------------------------------------------
$script:AppxProtected = 'Microsoft\.Windows\.|Microsoft\.WindowsStore|StorePurchaseApp|DesktopAppInstaller|VCLibs|NET\.Native|UI\.Xaml|WindowsAppRuntime|SecHealthUI|ShellExperienceHost|StartMenuExperienceHost|CloudExperienceHost|AAD\.BrokerPlugin|AccountsControl|LockApp|Win32WebViewHost|ContentDeliveryManager|ImmersiveControlPanel|CapturePicker|PeopleExperienceHost|PinningConfirmationDialog|CredDialogHost|ECApp|OOBENetwork|AsyncTextService|NarratorQuickStart|ParentalControls|SecureAssessmentBrowser|WindowsTerminal|WindowsCalculator|WindowsNotepad|Paint|ScreenSketch|Extension|NVIDIACorp|AdvancedMicroDevices|RealtekSemiconductor|DolbyLaboratories|Edge|MicrosoftWindows\.|Microsoft\.UI|DirectX|LanguageExperiencePack|WidgetsPlatformRuntime|Services\.Store|Advertising|Winget|GamingServices|XboxGameCallableUI|OneDrive|Intel|Lenovo|Nahimic|Waves|Photos'

$script:DebloatCatalog = @(
    @{ Pat = 'Clipchamp.Clipchamp'; Name = 'Clipchamp'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Video editor that ships with Windows 11.' },
    @{ Pat = 'Microsoft.BingNews'; Name = 'News'; Group = 'Microsoft apps'; Safe = $true; Desc = 'News feed app.' },
    @{ Pat = 'Microsoft.BingWeather'; Name = 'Weather'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Weather app.' },
    @{ Pat = 'Microsoft.BingSearch'; Name = 'Bing Search'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Web results in Start.' },
    @{ Pat = 'Microsoft.MicrosoftSolitaireCollection'; Name = 'Solitaire Collection'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Card games with ads.' },
    @{ Pat = 'Microsoft.GetHelp'; Name = 'Get Help'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Support chat app.' },
    @{ Pat = 'Microsoft.Getstarted'; Name = 'Tips'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Windows tips and tricks.' },
    @{ Pat = 'Microsoft.WindowsFeedbackHub'; Name = 'Feedback Hub'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Sends feedback to Microsoft.' },
    @{ Pat = 'Microsoft.MicrosoftOfficeHub'; Name = 'Microsoft 365 hub'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Office advertising app.' },
    @{ Pat = 'Microsoft.People'; Name = 'People'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Contacts app.' },
    @{ Pat = 'Microsoft.WindowsMaps'; Name = 'Maps'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Offline maps app.' },
    @{ Pat = 'Microsoft.ZuneVideo'; Name = 'Movies and TV'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Video player and store.' },
    @{ Pat = 'Microsoft.SkypeApp'; Name = 'Skype'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Old Skype app.' },
    @{ Pat = 'Microsoft.MixedReality.Portal'; Name = 'Mixed Reality Portal'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Only needed for Windows Mixed Reality headsets.' },
    @{ Pat = 'Microsoft.Microsoft3DViewer'; Name = '3D Viewer'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Opens 3D models.' },
    @{ Pat = 'Microsoft.Print3D'; Name = 'Print 3D'; Group = 'Microsoft apps'; Safe = $true; Desc = '3D printing app.' },
    @{ Pat = 'Microsoft.549981C3F5F10'; Name = 'Cortana'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Old voice assistant.' },
    @{ Pat = 'MicrosoftTeams'; Name = 'Microsoft Teams (personal)'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Chat app that starts with Windows.' },
    @{ Pat = 'MSTeams'; Name = 'Microsoft Teams (Windows 11)'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Chat app that starts with Windows.' },
    @{ Pat = 'Microsoft.PowerAutomateDesktop'; Name = 'Power Automate'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Automation tool.' },
    @{ Pat = 'Microsoft.YourPhone'; Name = 'Phone Link'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Connects your phone to the PC.' },
    @{ Pat = 'Microsoft.OutlookForWindows'; Name = 'New Outlook'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Mail app that pushes itself.' },
    @{ Pat = 'Microsoft.Windows.DevHome'; Name = 'Dev Home'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Developer dashboard.' },
    @{ Pat = 'Microsoft.Copilot'; Name = 'Copilot app'; Group = 'Microsoft apps'; Safe = $true; Desc = 'AI assistant app.' },
    @{ Pat = 'MicrosoftCorporationII.MicrosoftFamily'; Name = 'Family'; Group = 'Microsoft apps'; Safe = $true; Desc = 'Family safety app.' },
    @{ Pat = 'MicrosoftCorporationII.QuickAssist'; Name = 'Quick Assist'; Group = 'Microsoft apps'; Safe = $false; Desc = 'Remote help tool. Keep it if friends help you with your PC.' },
    @{ Pat = 'microsoft.windowscommunicationsapps'; Name = 'Mail and Calendar'; Group = 'Microsoft apps'; Safe = $false; Desc = 'Old mail app. Keep it if you use it.' },
    @{ Pat = 'Microsoft.Todos'; Name = 'Microsoft To Do'; Group = 'Microsoft apps'; Safe = $false; Desc = 'To-do list.' },
    @{ Pat = 'Microsoft.MicrosoftStickyNotes'; Name = 'Sticky Notes'; Group = 'Microsoft apps'; Safe = $false; Desc = 'Desktop notes.' },
    @{ Pat = 'Microsoft.ZuneMusic'; Name = 'Media Player / Groove'; Group = 'Microsoft apps'; Safe = $false; Desc = 'Music and video player. Keep it if you use it.' },
    @{ Pat = 'Microsoft.WindowsAlarms'; Name = 'Alarms and Clock'; Group = 'Microsoft apps'; Safe = $false; Desc = 'Alarms, timer, stopwatch.' },
    @{ Pat = 'Microsoft.WindowsSoundRecorder'; Name = 'Sound Recorder'; Group = 'Microsoft apps'; Safe = $false; Desc = 'Voice recorder.' },
    @{ Pat = 'Microsoft.WindowsCamera'; Name = 'Camera'; Group = 'Microsoft apps'; Safe = $false; Desc = 'Webcam app. Keep it if you use a webcam.' },

    @{ Pat = 'SpotifyAB.SpotifyMusic'; Name = 'Spotify'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Store version of Spotify.' },
    @{ Pat = 'Disney.*'; Name = 'Disney+'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Streaming app.' },
    @{ Pat = '4DF9E0F8.Netflix'; Name = 'Netflix'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Streaming app.' },
    @{ Pat = 'BytedancePte.Ltd.TikTok'; Name = 'TikTok'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Video app.' },
    @{ Pat = 'Facebook.InstagramBeta'; Name = 'Instagram'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Social app.' },
    @{ Pat = 'Facebook.Facebook'; Name = 'Facebook'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Social app.' },
    @{ Pat = 'AmazonVideo.PrimeVideo'; Name = 'Prime Video'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Streaming app.' },
    @{ Pat = 'king.com.*'; Name = 'Candy Crush and King games'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Preinstalled mobile-style games.' },
    @{ Pat = '*LinkedIn*'; Name = 'LinkedIn'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Social app.' },
    @{ Pat = '*Twitter*'; Name = 'Twitter / X'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Social app.' },
    @{ Pat = '*Hulu*'; Name = 'Hulu'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Streaming app.' },
    @{ Pat = '*McAfee*'; Name = 'McAfee (Store version)'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Trial antivirus. Windows Defender is enough.' },
    @{ Pat = '*Duolingo*'; Name = 'Duolingo'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Language app.' },
    @{ Pat = 'AdobeSystemsIncorporated.AdobeExpress'; Name = 'Adobe Express'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Design app.' },
    @{ Pat = 'Amazon.com.Amazon'; Name = 'Amazon'; Group = 'Promoted apps (ads and trials)'; Safe = $true; Desc = 'Shopping app.' },
    @{ Pat = '5319275A.WhatsAppDesktop'; Name = 'WhatsApp'; Group = 'Promoted apps (ads and trials)'; Safe = $false; Desc = 'Keep it if you use WhatsApp on the PC.' },

    @{ Pat = 'Microsoft.GamingApp'; Name = 'Xbox app'; Group = 'Xbox and gaming apps (keep if you use Game Pass)'; Safe = $false; Desc = 'Needed for Game Pass and many Store games.' },
    @{ Pat = 'Microsoft.XboxGamingOverlay'; Name = 'Xbox Game Bar'; Group = 'Xbox and gaming apps (keep if you use Game Pass)'; Safe = $false; Desc = 'The Win+G overlay. Safe to remove if you do not use it.' },
    @{ Pat = 'Microsoft.Xbox.TCUI'; Name = 'Xbox TCUI'; Group = 'Xbox and gaming apps (keep if you use Game Pass)'; Safe = $false; Desc = 'Xbox sign-in and social windows.' },
    @{ Pat = 'Microsoft.XboxApp'; Name = 'Xbox Console Companion'; Group = 'Xbox and gaming apps (keep if you use Game Pass)'; Safe = $false; Desc = 'Old Xbox app.' },
    @{ Pat = 'Microsoft.XboxSpeechToTextOverlay'; Name = 'Xbox speech overlay'; Group = 'Xbox and gaming apps (keep if you use Game Pass)'; Safe = $false; Desc = 'Speech to text in games.' },
    @{ Pat = 'Microsoft.XboxIdentityProvider'; Name = 'Xbox Identity Provider'; Group = 'Xbox and gaming apps (keep if you use Game Pass)'; Safe = $false; Desc = 'Needed to sign in to Minecraft, Game Pass and Store games.' }
)

$script:ProgSuspect = 'McAfee|Norton|WildTangent|Dropbox|ExpressVPN|Booking\.com|Candy Crush|CCleaner|Driver Booster|SupportAssist|Digital Delivery|HP Support Assistant|HP JumpStart|HP Smart|Lenovo Welcome|Acer Care|Acer Portal|Avast|AVG |Opera GX|Bing|Trial|Evernote|Spotify|MyASUS|Armoury Crate|Razer Cortex|Overwolf'
$script:ProgHidden  = 'Visual C\+\+|\.NET|Windows Driver Package|NVIDIA (Graphics|PhysX|HD Audio|Frame|USBC)|AMD (Software|Chipset)|Chipset|Realtek|Microsoft Edge|WebView2|Windows SDK|DirectX|Java|OpenAL|Vulkan'

function Update-DebloatCount {
    $n = 0
    foreach ($cb in $script:DebloatBoxes) { if ($cb.IsChecked) { $n++ } }
    $m = 0
    foreach ($cb in $script:ProgBoxes) { if ($cb.IsChecked) { $m++ } }
    $t = Get-Ui 'TxtDbCount'
    if ($t) { $t.Text = ('{0} apps selected' -f $n) }
}

function Get-AppxScan {
    $found = New-Object System.Collections.ArrayList
    $pkgs = @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { (-not $_.IsFramework) -and (-not $_.NonRemovable) })
    $claimed = @{}
    foreach ($e in $script:DebloatCatalog) {
        $m = @($pkgs | Where-Object { $_.Name -like $e.Pat })
        if ($m.Count -eq 0) { continue }
        foreach ($p in $m) { $claimed[[string]$p.PackageFullName] = $true }
        [void]$found.Add(@{ Key = ('c:' + $e.Pat); Name = $e.Name; Desc = $e.Desc; Group = $e.Group; Safe = [bool]$e.Safe; Pkgs = $m })
    }
    $others = @{}
    foreach ($p in $pkgs) {
        if ($claimed.ContainsKey([string]$p.PackageFullName)) { continue }
        if ([string]$p.Name -match $script:AppxProtected) { continue }
        if (-not $others.ContainsKey([string]$p.Name)) { $others[[string]$p.Name] = New-Object System.Collections.ArrayList }
        [void]$others[[string]$p.Name].Add($p)
    }
    foreach ($n in @($others.Keys | Sort-Object)) {
        [void]$found.Add(@{ Key = ('o:' + $n); Name = $n; Desc = 'Other Store app. Only remove it if you know what it is.'; Group = 'Other Store apps'; Safe = $false; Pkgs = @($others[$n]) })
    }
    return ,$found
}

function Get-InstalledPrograms {
    $list = New-Object System.Collections.ArrayList
    $seen = @{}
    foreach ($root in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*')) {
        foreach ($k in @(Get-ItemProperty -Path $root -ErrorAction SilentlyContinue)) {
            $n = ([string]$k.DisplayName).Trim()
            if ($n -eq '') { continue }
            if ([int]$k.SystemComponent -eq 1) { continue }
            if ($k.ParentKeyName) { continue }
            if ($seen.ContainsKey($n)) { continue }
            $cmd = [string]$k.QuietUninstallString
            $quiet = $true
            if ($cmd.Trim() -eq '') { $cmd = [string]$k.UninstallString; $quiet = $false }
            if ($cmd.Trim() -eq '') { continue }
            $seen[$n] = $true
            [void]$list.Add(@{ Key = ('p:' + $n); Name = $n; Publisher = [string]$k.Publisher; Cmd = $cmd; Quiet = $quiet })
        }
    }
    return ,$list
}

function Add-DebloatBox {
    param($Panel, [string]$Key, [string]$Name, [string]$Desc, [bool]$Checked, [bool]$IsProgram)
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Width = 330
    $cb.Margin = New-Object System.Windows.Thickness(0, 0, 22, 10)
    $cb.Tag = $Key
    $stack = New-Object System.Windows.Controls.StackPanel
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = $Name
    $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
    $t1.TextTrimming = 'CharacterEllipsis'
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = $Desc
    $t2.FontSize = 12
    $t2.TextWrapping = 'Wrap'
    $t2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
    [void]$stack.Children.Add($t1)
    [void]$stack.Children.Add($t2)
    $cb.Content = $stack
    $cb.IsChecked = $Checked
    $cb.Add_Checked({ Update-DebloatCount })
    $cb.Add_Unchecked({ Update-DebloatCount })
    [void]$Panel.Children.Add($cb)
    if ($IsProgram) { [void]$script:ProgBoxes.Add($cb) } else { [void]$script:DebloatBoxes.Add($cb) }
}

function Add-ProgramBoxes {
    param($Panel, [bool]$ShowAll)
    $script:ProgBoxes.Clear()
    $Panel.Children.Clear()
    $script:ProgByKey = @{}
    $count = 0
    $progList = @()
    try { $pr = @(Invoke-BgFn 'Get-InstalledPrograms'); if ($pr.Count -gt 0) { $progList = @($pr[0]) } } catch { }
    foreach ($p in $progList) {
        $sus = ($p.Name -match $script:ProgSuspect)
        if ((-not $ShowAll) -and (-not $sus)) { continue }
        if (($p.Name -match $script:ProgHidden) -and (-not $sus)) { continue }
        $script:ProgByKey[$p.Key] = $p
        $desc = $p.Publisher
        if ($sus) { $desc = ('Often bloat. ' + $p.Publisher) }
        Add-DebloatBox $Panel $p.Key $p.Name $desc $false $true
        $count++
    }
    if ($count -eq 0) {
        $t = New-InText 'No typical bloat programs found.' 'Txt3' 12 $false
        [void]$Panel.Children.Add($t)
    }
}

function Build-DebloatUi {
    $hostPanel = Get-Ui 'DebloatHost'
    if (-not $hostPanel) { return }
    $hostPanel.Children.Clear()
    $script:DebloatBoxes.Clear()
    $script:DebloatByKey = @{}
    $script:CardIndex = 0
    Write-Log 'Scanning installed apps ...'
    Start-BusyBar
    Update-Ui
    $found = $null
    try { $fr = @(Invoke-BgFn 'Get-AppxScan'); if ($fr.Count -gt 0) { $found = $fr[0] } } catch { Write-Log ('Scan failed: ' + $_.Exception.Message) }
    Stop-BusyBar
    if ($null -eq $found) { return }

    $groups = @('Microsoft apps', 'Promoted apps (ads and trials)', 'Xbox and gaming apps (keep if you use Game Pass)', 'Other Store apps')
    foreach ($gname in $groups) {
        $items = @($found | Where-Object { $_.Group -eq $gname })
        if ($items.Count -eq 0) { continue }
        $sub = 'Ticked items are the recommended ones. Untick anything you use.'
        if ($gname -eq 'Other Store apps') { $sub = 'Nothing is ticked here. Drivers, the Store, Terminal, Calculator and other system parts are hidden on purpose.' }
        $s = New-PageCard $hostPanel ('{0}  ({1})' -f $gname, $items.Count) $sub
        $wrap = New-Object System.Windows.Controls.WrapPanel
        foreach ($it in $items) {
            $script:DebloatByKey[$it.Key] = $it
            Add-DebloatBox $wrap $it.Key $it.Name $it.Desc $it.Safe $false
        }
        [void]$s.Children.Add($wrap)
    }
    if ($found.Count -eq 0) {
        $s = New-PageCard $hostPanel 'Nothing to remove' 'No removable Store apps from the list were found. Your PC is already clean.'
    }

    # classic programs
    $s = New-PageCard $hostPanel 'Installed programs' 'Typical trial software and vendor apps. Select and press Uninstall. Programs with their own uninstaller open it in a window.'
    $progPanel = New-Object System.Windows.Controls.WrapPanel
    $progPanel.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)
    Add-ProgramBoxes $progPanel $false
    [void]$s.Children.Add($progPanel)
    $bAll = New-Object System.Windows.Controls.Button
    $bAll.Content = 'List all installed programs'
    $bAll.Style = $script:Window.FindResource('Ghost')
    $bAll.Margin = New-Object System.Windows.Thickness(0, 0, 8, 8)
    $bAll.Tag = 'progall'
    $bAll.Add_Click({ Invoke-DebloatAction ([string]$args[0].Tag) })
    $bUn = New-Object System.Windows.Controls.Button
    $bUn.Content = 'Uninstall selected programs'
    $bUn.Style = $script:Window.FindResource('Primary')
    $bUn.Margin = New-Object System.Windows.Thickness(0, 0, 8, 8)
    $bUn.Tag = 'proguninstall'
    $bUn.Add_Click({ Invoke-DebloatAction ([string]$args[0].Tag) })
    [void]$s.Children.Add((New-ButtonRow @($bAll, $bUn)))
    $script:ProgPanel = $progPanel

    # extras
    $s = New-PageCard $hostPanel 'Extras' 'More ways to take weight off Windows. Restart tweaks like Widgets, Copilot and startup entries live in the Tweaks page.'
    $bOd = New-Object System.Windows.Controls.Button
    $bOd.Content = 'Uninstall OneDrive'
    $bOd.Style = $script:Window.FindResource('Ghost')
    $bOd.Margin = New-Object System.Windows.Thickness(0, 0, 8, 8)
    $bOd.Tag = 'onedrive'
    $bOd.Add_Click({ Invoke-DebloatAction ([string]$args[0].Tag) })
    $bBk = New-Object System.Windows.Controls.Button
    $bBk.Content = 'Open removed-apps list'
    $bBk.Style = $script:Window.FindResource('Ghost')
    $bBk.Margin = New-Object System.Windows.Thickness(0, 0, 8, 8)
    $bBk.Tag = 'openlist'
    $bBk.Add_Click({ Invoke-DebloatAction ([string]$args[0].Tag) })
    [void]$s.Children.Add((New-ButtonRow @($bOd, $bBk)))

    $script:DebloatLoaded = $true
    Update-DebloatCount
    Write-Log ('Scan done: {0} removable app groups found.' -f $found.Count)
}

function Set-DebloatSelection {
    param([string]$Mode)
    foreach ($cb in $script:DebloatBoxes) {
        $it = $script:DebloatByKey[[string]$cb.Tag]
        if ($Mode -eq 'all') { $cb.IsChecked = $true }
        elseif ($Mode -eq 'none') { $cb.IsChecked = $false }
        elseif ($Mode -eq 'recommended') { $cb.IsChecked = [bool]($it -and $it.Safe) }
    }
    Update-DebloatCount
}

function Remove-AppxCore {
    param($sel)
    try {
        Write-Log 'Creating a restore point first ...'
        Invoke-TweakList @('restore') $true
        $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue)
        $listFile = Join-Path $script:BakDir 'removed_apps.txt'
        try { Add-Content -LiteralPath $listFile -Value ('--- ' + (Get-Date -Format 'yyyy-MM-dd HH:mm') + ' ---') } catch { }
        $ok = 0
        foreach ($it in $sel) {
            Write-Log ('Removing ' + $it.Name + ' ...')
            foreach ($p in @($it.Pkgs)) {
                try {
                    Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction Stop
                    $ok++
                    try { Add-Content -LiteralPath $listFile -Value ([string]$p.PackageFullName) } catch { }
                } catch {
                    Write-Log ('   could not remove ' + $p.Name + ' (' + $_.Exception.Message + ')')
                }
                foreach ($pp in @($prov | Where-Object { $_.DisplayName -eq $p.Name })) {
                    try { Remove-AppxProvisionedPackage -Online -PackageName $pp.PackageName -ErrorAction Stop | Out-Null } catch { }
                }
            }
            Update-Ui
        }
        Write-Log ('Done. {0} packages removed. The list is saved in {1}' -f $ok, $listFile)
        return $ok
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    }
    return 0
}

function Remove-SelectedApps {
    $sel = New-Object System.Collections.ArrayList
    foreach ($cb in $script:DebloatBoxes) {
        if ($cb.IsChecked) { [void]$sel.Add($script:DebloatByKey[[string]$cb.Tag]) }
    }
    if ($sel.Count -eq 0) { Show-Toast 'Nothing selected'; return }
    $names = @($sel | ForEach-Object { $_.Name }) -join ', '
    if ($names.Length -gt 300) { $names = $names.Substring(0, 300) + ' ...' }
    $q = ('Remove {0} apps?' -f $sel.Count) + "`r`n`r`n" + $names + "`r`n`r`n" + 'A restore point is created first. Removed apps can be installed again from the Microsoft Store.'
    $ans = [System.Windows.MessageBox]::Show($q, 'shoy', 'YesNo', 'Warning')
    if ($ans -ne 'Yes') { return }
    if ($script:Busy) { return }
    $script:Busy = $true
    Start-BusyBar
    try {
        $res = @(Invoke-BgFn 'Remove-AppxCore' @(,$sel))
        $okn = 0
        if ($res.Count -gt 0) { $okn = [int]$res[$res.Count - 1] }
        Show-Toast ('{0} packages removed' -f $okn)
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
    $script:DebloatLoaded = $false
    Build-DebloatUi
}

function Remove-ProgramsCore {
    param($sel)
        foreach ($p in $sel) {
            $cmd = [string]$p.Cmd
            if ($cmd -match '(?i)msiexec') {
                $cmd = $cmd -replace '(?i)\s/I\s*(\{)', ' /X$1'
                if ($cmd -notmatch '(?i)/q') { $cmd = $cmd + ' /qn /norestart' }
                $p.Quiet = $true
            }
            Write-Log ('Uninstalling ' + $p.Name + ' ...')
            try {
                $proc = Start-Process -FilePath 'cmd.exe' -ArgumentList @('/c', ('"' + $cmd + '"')) -WindowStyle Hidden -PassThru
                if ($p.Quiet) {
                    $t = 0
                    while ((-not $proc.HasExited) -and ($t -lt 240)) { Start-Sleep -Milliseconds 500; $t++; Update-Ui }
                    if ($proc.HasExited) { Write-Log '   finished' } else { Write-Log '   still running in the background' }
                } else {
                    Write-Log '   the uninstaller of this program opened - finish it in its own window'
                }
            } catch {
                Write-Log ('   could not start the uninstaller: ' + $_.Exception.Message)
            }
        }
}

function Remove-SelectedPrograms {
    $sel = New-Object System.Collections.ArrayList
    foreach ($cb in $script:ProgBoxes) {
        if ($cb.IsChecked) { [void]$sel.Add($script:ProgByKey[[string]$cb.Tag]) }
    }
    if ($sel.Count -eq 0) { Show-Toast 'No program selected'; return }
    $names = @($sel | ForEach-Object { $_.Name }) -join ', '
    $ans = [System.Windows.MessageBox]::Show(('Uninstall these programs?' + "`r`n`r`n" + $names), 'shoy', 'YesNo', 'Warning')
    if ($ans -ne 'Yes') { return }
    if ($script:Busy) { return }
    $script:Busy = $true
    Start-BusyBar
    try {
        [void](Invoke-BgFn 'Remove-ProgramsCore' @(,$sel))
        Show-Toast 'Uninstall started'
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
}

function Remove-OneDriveCore {
    try {
        & taskkill.exe /f /im OneDrive.exe 2>$null | Out-Null
        $setup = Join-Path $env:SystemRoot 'SysWOW64\OneDriveSetup.exe'
        if (-not (Test-Path -LiteralPath $setup)) { $setup = Join-Path $env:SystemRoot 'System32\OneDriveSetup.exe' }
        if (Test-Path -LiteralPath $setup) {
            Write-Log 'Uninstalling OneDrive ...'
            $proc = Start-Process -FilePath $setup -ArgumentList '/uninstall' -PassThru
            $t = 0
            while ((-not $proc.HasExited) -and ($t -lt 120)) { Start-Sleep -Milliseconds 500; $t++; Update-Ui }
            Write-Log 'OneDrive removed.'
        } else {
            Write-Log 'OneDrive setup was not found - it is probably already removed.'
        }
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    }
}

function Remove-OneDriveApp {
    $q = 'Uninstall OneDrive?' + "`r`n`r`n" + 'Files that are only stored online are not on this PC. Make sure everything in your OneDrive folder is fully downloaded or backed up first.'
    $ans = [System.Windows.MessageBox]::Show($q, 'shoy', 'YesNo', 'Warning')
    if ($ans -ne 'Yes') { return }
    if ($script:Busy) { return }
    $script:Busy = $true
    Start-BusyBar
    try {
        [void](Invoke-BgFn 'Remove-OneDriveCore')
        Show-Toast 'OneDrive step finished'
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
}

function Invoke-DebloatAction {
    param([string]$Action)
    if ($script:Busy) { return }
    if ($Action -eq 'progall') { Add-ProgramBoxes $script:ProgPanel $true; return }
    if ($Action -eq 'proguninstall') { Remove-SelectedPrograms; return }
    if ($Action -eq 'onedrive') { Remove-OneDriveApp; return }
    if ($Action -eq 'openlist') {
        $f = Join-Path $script:BakDir 'removed_apps.txt'
        if (Test-Path -LiteralPath $f) { Start-Process -FilePath 'notepad.exe' -ArgumentList $f } else { Write-Log 'No apps have been removed yet, so there is no list.' }
        return
    }
}

# ---------------------------------------------------------------------------
#  Shortcuts (desktop + Start menu, started as administrator, with the icon)
# ---------------------------------------------------------------------------
function New-ShoyShortcuts {
    if (-not $script:SelfPath) {
        Write-Log 'Shortcuts need shoy.ps1 on disk (download the folder, do not run it from a link).'
        return
    }
    $dir = Split-Path -Parent $script:SelfPath
    $ico = Join-Path $dir 'shoy.ico'
    $ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $made = 0
    try {
        $ws = New-Object -ComObject WScript.Shell
        foreach ($folder in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
            if (-not $folder) { continue }
            $lnk = Join-Path $folder 'shoy.lnk'
            $s = $ws.CreateShortcut($lnk)
            $s.TargetPath = $ps
            $s.Arguments = ('-NoProfile -STA -File "{0}"' -f $script:SelfPath)
            $s.WorkingDirectory = $dir
            $s.Description = 'shoy - Windows optimizer'
            if (Test-Path -LiteralPath $ico) { $s.IconLocation = ($ico + ',0') }
            $s.Save()
            # set the "run as administrator" flag of the shortcut
            $bytes = [System.IO.File]::ReadAllBytes($lnk)
            $bytes[0x15] = ($bytes[0x15] -bor 0x20)
            [System.IO.File]::WriteAllBytes($lnk, $bytes)
            $made++
            Write-Log ('   shortcut created: ' + $lnk)
        }
    } catch {
        Write-Log ('Could not create the shortcut: ' + $_.Exception.Message)
    }
    if ($made -gt 0) {
        Write-Log 'Done. For the Start screen: open the Start menu, find shoy, right click > Pin to Start.'
        Show-Toast 'Shortcuts created (Desktop + Start menu)'
    }
}

# ---------------------------------------------------------------------------
#  Processes page: shows every running program and lets you end it, and keep it off
# ---------------------------------------------------------------------------
$script:ProcCore = 'System|Idle|Registry|smss|csrss|wininit|winlogon|services|lsass|lsaiso|svchost|fontdrvhost|dwm|explorer|sihost|taskhostw|ctfmon|RuntimeBroker|dllhost|conhost|WmiPrvSE|audiodg|Memory Compression|MemCompression|MsMpEng|NisSrv|MpDefenderCoreService|SecurityHealthService|SecurityHealthSystray|SgrmBroker|ApplicationFrameHost|StartMenuExperienceHost|ShellExperienceHost|SearchHost|TextInputHost|LockApp|SystemSettings|backgroundTaskHost|wlms|spoolsv|WUDFHost|dasHost|smartscreen|userinit|LogonUI|VSSVC|TrustedInstaller|TiWorker|MoUsoCoreWorker|NVDisplay\.Container|EasyAntiCheat.*|BEService|BEDaisy|vgc|vgtray|FortniteClient.*|FiveM.*|GTA5.*|Roblox.*|taskmgr|powershell|pwsh|WindowsTerminal|OpenConsole|cmd'
$script:ProcBoxes      = New-Object System.Collections.ArrayList
$script:SvcBoxes       = New-Object System.Collections.ArrayList
$script:SvcScan        = $null
$script:ProcBreakdown  = @{}
$script:ProcByKey      = @{}
$script:ProcLoaded     = $false
$script:ProcCoreCount  = 0

function Get-RunMap {
    $map = @{}
    foreach ($key in $script:RunKeysAll) {
        try {
            $item = Get-Item -LiteralPath $key -ErrorAction Stop
            foreach ($v in @($item.Property)) {
                $data = [string]$item.GetValue($v)
                $m = [regex]::Match($data, '([^\\/"]+?)\.exe', 'IgnoreCase')
                if ($m.Success) {
                    $exe = $m.Groups[1].Value.ToLower()
                    if (-not $map.ContainsKey($exe)) { $map[$exe] = New-Object System.Collections.ArrayList }
                    [void]$map[$exe].Add(@{ Key = $key; Name = [string]$v })
                }
            }
        } catch { }
    }
    return $map
}

# ---------------------------------------------------------------------------
#  Service host grouping: the setting only works after a restart
# ---------------------------------------------------------------------------
$script:SvcPending = $null

function Get-SvchostPending {
    $r = @{ Set = $false; N = 0; Pending = $false }
    try {
        $v = Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control' 'SvcHostSplitThresholdInKB'
        if (($null -ne $v) -and (([int64]$v -lt 0) -or ([int64]$v -ge 4294967295))) { $r.Set = $true }
        $r.N = @(Get-Process -Name 'svchost' -ErrorAction SilentlyContinue).Count
        if ($r.Set -and ($r.N -gt 24)) { $r.Pending = $true }
    } catch { }
    return $r
}

function Request-Restart {
    param([bool]$Ask = $true)
    $ans = [System.Windows.MessageBoxResult]::Yes
    if ($Ask) {
        $ans = [System.Windows.MessageBox]::Show("Restart Windows now?`r`n`r`nSave your work first. The restart merges the service host processes (about 50 fewer) and finishes the process diet.", 'shoy - restart', 'YesNo', 'Question')
    }
    if ($ans -eq [System.Windows.MessageBoxResult]::Yes) {
        Write-Log 'Restarting Windows in 15 seconds ...'
        try { Start-Process -FilePath 'shutdown.exe' -ArgumentList '/r', '/t', '15', '/c', 'shoy: restart to finish the process diet' -WindowStyle Hidden } catch { Write-Log ('Could not restart: ' + $_.Exception.Message) }
    }
}

# category of a process for the breakdown on the Processes page
function Get-ProcCategory {
    param([string]$Name)
    $n = $Name.ToLower()
    if ($n -eq 'svchost') { return 'Windows services (svchost)' }
    if ($n -match '^(msmpeng|nissrv|mpdefendercoreservice|securityhealthservice|securityhealthsystray|smartscreen|sgrmbroker)$') { return 'Windows Security' }
    if ($n -match '^(chrome|msedge|msedgewebview2|firefox|brave|opera|vivaldi|iexplore)') { return 'Browsers and web views' }
    if ($n -match '^(steam|discord|epicgames|epicwebhelper|battle\.net|riotclient|eadesktop|origin|upc|ubisoft|galaxyclient|spotify|whatsapp|telegram|slack|teams|ms-teams|zoom)') { return 'Launchers, chat and music' }
    if ($n -match '^(nv|nvidia|nvdisplay|nvcontainer|amd|radeon|ati|igfx|intel|rtk|realtek|ravbg|ravcpl|nahimic|waves)') { return 'Graphics and audio drivers' }
    return $null
}

function Get-ProcScanPack {
    $l = Get-ProcScan
    return @{ List = $l; Svc = $script:SvcScan; Core = $script:ProcCoreCount; Break = $script:ProcBreakdown }
}

function Get-ProcScan {
    $ErrorActionPreference = 'SilentlyContinue'
    $snap = @{}
    foreach ($p0 in @(Get-Process)) {
        try { $snap[[int]$p0.Id] = [double]$p0.TotalProcessorTime.TotalMilliseconds } catch { }
    }
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    Start-Sleep -Milliseconds 700
    $procs = @(Get-Process)
    $elapsed = [Math]::Max(1.0, [double]$sw.Elapsed.TotalMilliseconds)
    $cores = [Math]::Max(1, [Environment]::ProcessorCount)
    $svcByPid = @{}
    $svcList = New-Object System.Collections.ArrayList
    try {
        foreach ($sv in @(Get-CimInstance -ClassName Win32_Service -Filter "State='Running'" -ErrorAction Stop)) {
            $spid = [int]$sv.ProcessId
            if ($spid -gt 0) {
                if (-not $svcByPid.ContainsKey($spid)) { $svcByPid[$spid] = New-Object System.Collections.ArrayList }
                [void]$svcByPid[$spid].Add([string]$sv.Name)
            }
            [void]$svcList.Add(@{ Name = [string]$sv.Name; Display = [string]$sv.DisplayName; Mode = [string]$sv.StartMode; Own = (([string]$sv.PathName) -notmatch 'svchost') })
        }
    } catch { }
    $script:SvcScan = $svcList
    $runMap = Get-RunMap
    $corePattern = '^(' + $script:ProcCore + ')$'
    $items = @{}
    $core = 0
    $breakdown = @{}
    $companyCache = @{}
    foreach ($p in $procs) {
        $name = [string]$p.ProcessName
        $id = [int]$p.Id
        if ($id -eq $PID) { $core++; continue }
        $path = ''
        try { $path = [string]$p.Path } catch { }
        $isBloat = ($script:BloatProcs -contains $name)
        $isCore = ($name -match $corePattern)
        if ((-not $isCore) -and ($path -eq '')) { $isCore = $true }
        if ((-not $isCore) -and (-not $isBloat) -and $path.StartsWith($env:windir, [System.StringComparison]::OrdinalIgnoreCase)) { $isCore = $true }
        $cat = Get-ProcCategory $name
        if (-not $cat) { if ($isCore) { $cat = 'Windows system and shell' } else { $cat = 'Other programs' } }
        if ($breakdown.ContainsKey($cat)) { $breakdown[$cat] = $breakdown[$cat] + 1 } else { $breakdown[$cat] = 1 }
        if ($isCore) { $core++; continue }
        $key = $name.ToLower()
        if (-not $items.ContainsKey($key)) {
            $company = ''
            if ($companyCache.ContainsKey($path)) { $company = $companyCache[$path] }
            else {
                try { $company = [string][System.Diagnostics.FileVersionInfo]::GetVersionInfo($path).CompanyName } catch { }
                $companyCache[$path] = $company
            }
            $items[$key] = @{ Key = $key; Name = $name; Num = 0; Mem = 0.0; Cpu = 0.0; CpuPct = 0.0; Ids = (New-Object System.Collections.ArrayList); Path = $path; Company = $company; Window = $false; Svcs = (New-Object System.Collections.ArrayList); Bloat = $isBloat; Startup = $false; Helper = $false }
        }
        $it = $items[$key]
        $it.Num = $it.Num + 1
        $it.Mem = $it.Mem + ([double]$p.WorkingSet64 / 1MB)
        [void]$it.Ids.Add($id)
        try {
            $cpuNow = [double]$p.TotalProcessorTime.TotalMilliseconds
            if ($snap.ContainsKey($id)) { $it.Cpu = $it.Cpu + [Math]::Max(0.0, $cpuNow - $snap[$id]) }
        } catch { }
        try { if ($p.MainWindowHandle -ne [IntPtr]::Zero) { $it.Window = $true } } catch { }
        if ($svcByPid.ContainsKey($id)) {
            foreach ($sn in $svcByPid[$id]) { if ($it.Svcs -notcontains $sn) { [void]$it.Svcs.Add($sn) } }
        }
    }
    $script:ProcCoreCount = $core
    $script:ProcBreakdown = $breakdown
    $out = New-Object System.Collections.ArrayList
    foreach ($k in $items.Keys) {
        $it = $items[$k]
        $it.Startup = $runMap.ContainsKey($k)
        $it.CpuPct = 100.0 * [double]$it.Cpu / ($elapsed * $cores)
        $it.Helper = ($it.Bloat -or ($it.Name -match 'update|updater|crashhandler|crashreport|crashpad'))
        [void]$out.Add($it)
    }
    return , $out
}

function Update-ProcCount {
    $n = 0; $procs = 0; $mb = 0.0
    foreach ($cb in $script:ProcBoxes) {
        if ($cb.IsChecked) {
            $it = $script:ProcByKey[[string]$cb.Tag]
            if ($it) { $n++; $procs += [int]$it.Num; $mb += [double]$it.Mem }
        }
    }
    $sn = 0
    foreach ($cb in $script:SvcBoxes) { if ($cb.IsChecked) { $sn++ } }
    $t = Get-Ui 'TxtPrCount'
    if ($t) { $t.Text = ('{0} programs selected  ({1} processes, {2:N0} MB)   {3} services selected' -f $n, $procs, $mb, $sn) }
}

function Add-ProcBox {
    param($Panel, $It, [bool]$Checked)
    $cb = New-Object System.Windows.Controls.CheckBox
    $cb.Width = 400
    $cb.Margin = New-Object System.Windows.Thickness(0, 0, 14, 10)
    $cb.Tag = $It.Key
    $title = [string]$It.Name
    if ($It.Num -gt 1) { $title = ('{0}  x{1}' -f $It.Name, $It.Num) }
    $parts = New-Object System.Collections.ArrayList
    if ($It.Company) { [void]$parts.Add([string]$It.Company) }
    [void]$parts.Add(('{0:N0} MB' -f $It.Mem))
    if ($It.CpuPct -ge 0.1) { [void]$parts.Add(('{0:N1}% CPU' -f $It.CpuPct)) }
    if ($It.Svcs.Count -gt 0) { [void]$parts.Add('service: ' + ((@($It.Svcs) | Select-Object -First 2) -join ', ')) }
    if ($It.Startup) { [void]$parts.Add('starts with Windows') }
    $stack = New-Object System.Windows.Controls.StackPanel
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = $title
    $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
    $t1.TextTrimming = 'CharacterEllipsis'
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = ($parts -join '  -  ')
    $t2.FontSize = 12
    $t2.TextTrimming = 'CharacterEllipsis'
    $t2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
    [void]$stack.Children.Add($t1)
    [void]$stack.Children.Add($t2)
    $cb.Content = $stack
    $cb.ToolTip = [string]$It.Path
    $cb.IsChecked = $Checked
    $cb.Add_Checked({ Update-ProcCount })
    $cb.Add_Unchecked({ Update-ProcCount })
    [void]$Panel.Children.Add($cb)
    [void]$script:ProcBoxes.Add($cb)
}

function Show-ProcLoading {
    $hostPanel = Get-Ui 'ProcHost'
    if (-not $hostPanel) { return }
    $hostPanel.Children.Clear()
    $script:CardIndex = 0
    Add-LoadingBars (New-PageCard $hostPanel 'Scanning running programs ...' 'This takes a moment.')
}

function Build-ProcUi {
    $hostPanel = Get-Ui 'ProcHost'
    if (-not $hostPanel) { return }
    $hostPanel.Children.Clear()
    $script:ProcBoxes.Clear()
    $script:SvcBoxes.Clear()
    $script:ProcByKey = @{}
    $script:CardIndex = 0
    Start-BusyBar
    Update-Ui
    $list = $null
    try {
        $pack = @(Invoke-BgFn 'Get-ProcScanPack')
        if ($pack.Count -gt 0) {
            $pk = $pack[$pack.Count - 1]
            $list = $pk.List
            $script:SvcScan = $pk.Svc
            $script:ProcCoreCount = $pk.Core
            $script:ProcBreakdown = $pk.Break
        }
    } catch { Write-Log ('Process scan failed: ' + $_.Exception.Message) } finally { Stop-BusyBar }
    if ($null -eq $list) { return }
    $total = Get-ProcCount
    $third = 0
    foreach ($it in $list) { $third += [int]$it.Num; $script:ProcByKey[[string]$it.Key] = $it }
    [void](New-PageCard $hostPanel 'Overview' ('{0} processes are running. {1} belong to Windows and are protected, {2} belong to {3} other programs. Goal: about {4}. CPU use is measured over the last second.' -f $total, $script:ProcCoreCount, $third, $list.Count, $script:ProcessTarget))
    # where the processes come from
    try {
        $bd = New-PageCard $hostPanel 'Where your processes come from' 'Windows needs most of the first lines. The rest is yours to trim.'
        $advice = @{
            'Windows services (svchost)' = 'Restart once after the svchost tweak and they merge to about 10.'
            'Windows system and shell' = 'Needed by Windows. Not removable.'
            'Windows Security' = 'Defender and its helpers. Kept on purpose.'
            'Browsers and web views' = 'Every tab and extension is a process. Close what you do not use.'
            'Launchers, chat and music' = 'Close Steam, Epic, Discord and friends when you are not using them.'
            'Graphics and audio drivers' = 'Driver helpers. The Processes list below shows the optional ones.'
            'Other programs' = 'Your own software. Tick what you do not need below.'
        }
        foreach ($k in @($script:ProcBreakdown.Keys | Sort-Object { -[int]$script:ProcBreakdown[$_] })) {
            $a = ''
            if ($advice.ContainsKey($k)) { $a = [string]$advice[$k] }
            $state = ''
            if (($k -eq 'Windows services (svchost)') -and ([int]$script:ProcBreakdown[$k] -gt 24)) { $state = 'warn' }
            if ($state) { [void]$bd.Children.Add((New-InfoRow ('{0}  x{1}' -f $k, $script:ProcBreakdown[$k]) $a $state)) }
            else { [void]$bd.Children.Add((New-InfoRow ('{0}  x{1}' -f $k, $script:ProcBreakdown[$k]) $a)) }
        }
    } catch { }
    $groups = @(
        @{ Title = 'Helpers and updaters'; Sub = 'Safe to end. They only update, report crashes or help another program. Ticked by default.'; Check = $true; Items = @($list | Where-Object { $_.Helper } | Sort-Object @{ Expression = { [double]$_.CpuPct }; Descending = $true }, @{ Expression = { [double]$_.Mem }; Descending = $true }) },
        @{ Title = 'Background programs'; Sub = 'No window. Tick what you do not need while you play: launchers, RGB and tuning software, sync tools. Nothing is ticked here.'; Check = $false; Items = @($list | Where-Object { (-not $_.Helper) -and (-not $_.Window) } | Sort-Object @{ Expression = { [double]$_.CpuPct }; Descending = $true }, @{ Expression = { [double]$_.Mem }; Descending = $true }) },
        @{ Title = 'Programs with a window'; Sub = 'Programs you opened. Ending them closes them without saving. Nothing is ticked here.'; Check = $false; Items = @($list | Where-Object { (-not $_.Helper) -and $_.Window } | Sort-Object @{ Expression = { [double]$_.CpuPct }; Descending = $true }, @{ Expression = { [double]$_.Mem }; Descending = $true }) }
    )
    foreach ($g in $groups) {
        if ($g.Items.Count -eq 0) { continue }
        $s = New-PageCard $hostPanel ('{0}  ({1})' -f $g.Title, $g.Items.Count) $g.Sub
        $wrap = New-Object System.Windows.Controls.WrapPanel
        foreach ($it in $g.Items) { Add-ProcBox $wrap $it ([bool]$g.Check) }
        [void]$s.Children.Add($wrap)
    }
    # services that are running right now (each one with its own process counts as a process)
    try {
        $svcRows = New-Object System.Collections.ArrayList
        $seenSvc = @{}
        foreach ($sv in @($script:SvcScan)) {
            if ($sv.Mode -eq 'Disabled') { continue }
            $tmpl = ([string]$sv.Name) -replace '_[0-9a-fA-F]{4,8}$', ''
            if ($seenSvc.ContainsKey($tmpl)) { continue }
            if (Test-SvcProtected $tmpl) { continue }
            $seenSvc[$tmpl] = 1
            [void]$svcRows.Add(@{ Name = $tmpl; Display = [string]$sv.Display; Own = [bool]$sv.Own })
        }
        if ($svcRows.Count -gt 0) {
            $sorted = @($svcRows | Sort-Object @{ Expression = { $_.Own }; Descending = $true }, @{ Expression = { $_.Display } } | Select-Object -First 90)
            $sc = New-PageCard $hostPanel ('Windows and driver services running now  ({0})' -f $svcRows.Count) 'Services marked "own process" count as a process by themselves. Turn off only what you recognise. A copy is saved, restore on the System page. Nothing is ticked.'
            $swrap = New-Object System.Windows.Controls.WrapPanel
            foreach ($row in $sorted) {
                $cb = New-Object System.Windows.Controls.CheckBox
                $cb.Width = 400
                $cb.Margin = New-Object System.Windows.Thickness(0, 0, 14, 10)
                $cb.Tag = [string]$row.Name
                $stack = New-Object System.Windows.Controls.StackPanel
                $t1 = New-Object System.Windows.Controls.TextBlock
                $t1.Text = [string]$row.Display
                $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
                $t1.TextTrimming = 'CharacterEllipsis'
                $t2 = New-Object System.Windows.Controls.TextBlock
                $kind = 'shared service process'
                if ($row.Own) { $kind = 'own process' }
                $t2.Text = ('{0}  -  {1}' -f $row.Name, $kind)
                $t2.FontSize = 12
                $t2.TextTrimming = 'CharacterEllipsis'
                $t2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
                [void]$stack.Children.Add($t1)
                [void]$stack.Children.Add($t2)
                $cb.Content = $stack
                $cb.Add_Checked({ Update-ProcCount })
                $cb.Add_Unchecked({ Update-ProcCount })
                [void]$swrap.Children.Add($cb)
                [void]$script:SvcBoxes.Add($cb)
            }
            [void]$sc.Children.Add($swrap)
        }
    } catch { Write-Log ('Service list: ' + $_.Exception.Message) }
    $script:ProcLoaded = $true
    Update-ProcCount
    Write-Log ('Process scan done: {0} processes, {1} programs you can end.' -f $total, $list.Count)
}

function Invoke-SvcAction {
    if ($script:Busy) { return }
    $names = New-Object System.Collections.ArrayList
    foreach ($cb in $script:SvcBoxes) { if ($cb.IsChecked) { [void]$names.Add([string]$cb.Tag) } }
    if ($names.Count -eq 0) { Show-Toast 'Tick at least one service first'; return }
    $show = (@($names | Select-Object -First 8) -join ', ')
    if ($names.Count -gt 8) { $show += (' and {0} more' -f ($names.Count - 8)) }
    $msg = ("Turn off {0} services for good?`r`n`r`n{1}`r`n`r`nA copy is saved. You can restore everything on the System page. Restart Windows afterwards." -f $names.Count, $show)
    $ans = [System.Windows.MessageBox]::Show($msg, 'shoy - services', 'YesNo', 'Question')
    if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { return }
    $script:Busy = $true
    Start-BusyBar
    $before = Get-ProcCount
    try {
        [void](Invoke-BgFn 'Disable-Svc' @(,[string[]]$names))
        Write-Log ('Services turned off: ' + ($names -join ', '))
        Start-Sleep -Milliseconds 600
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
    $after = Get-ProcCount
    Show-Toast ('Services off. Processes: {0} -> {1}' -f $before, $after)
    $script:ProcLoaded = $false
    Build-ProcUi
}

function Set-ProcSelection {
    param([string]$Mode)
    foreach ($cb in $script:ProcBoxes) {
        $it = $script:ProcByKey[[string]$cb.Tag]
        if (-not $it) { continue }
        if ($Mode -eq 'helpers') { $cb.IsChecked = [bool]$it.Helper }
        elseif ($Mode -eq 'background') { $cb.IsChecked = [bool]((-not $it.Window)) }
        elseif ($Mode -eq 'none') { $cb.IsChecked = $false }
    }
    Update-ProcCount
}

function Invoke-ProcActionCore {
    param($sel, [string]$Mode)
        $runMap = $null
        $tasks = $null
        if ($Mode -eq 'off') {
            Write-Log 'Turning off service, startup entry and scheduled task of the ticked programs ...'
            $runMap = Get-RunMap
            try { $tasks = @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskPath -notlike '\Microsoft\Windows\*' }) } catch { $tasks = @() }
            Backup-RunKeys
        }
        foreach ($it in $sel) {
            if ($Mode -eq 'off') {
                $svc = @($it.Svcs | Where-Object { -not (Test-SvcProtected ([string]$_)) })
                if ($svc.Count -gt 0) { Disable-Svc ([string[]]$svc); Write-Log ('   service off: ' + ($svc -join ', ')) }
                if ($runMap.ContainsKey($it.Key)) {
                    foreach ($e in $runMap[$it.Key]) {
                        Remove-ItemProperty -LiteralPath $e.Key -Name $e.Name -ErrorAction SilentlyContinue
                        Write-Log ('   startup entry removed: ' + $e.Name)
                    }
                }
                $exe = ([string]$it.Name + '.exe').ToLower()
                foreach ($t in $tasks) {
                    $hit = $false
                    foreach ($a in @($t.Actions)) { if (([string]$a.Execute).ToLower().EndsWith($exe) -or ([string]$a.Execute).ToLower().Contains($exe + '"')) { $hit = $true } }
                    if ($hit -and ($t.State -ne 'Disabled')) {
                        Add-Content -LiteralPath ($script:BakDir + '\tasks.txt') -Value ($t.TaskPath + '|' + $t.TaskName)
                        Disable-ScheduledTask -TaskPath $t.TaskPath -TaskName $t.TaskName -ErrorAction SilentlyContinue | Out-Null
                        Write-Log ('   scheduled task off: ' + $t.TaskName)
                    }
                }
            }
            foreach ($id in @($it.Ids)) {
                try { Stop-Process -Id ([int]$id) -Force -ErrorAction Stop } catch { }
            }
            Write-Log ('   ended: ' + $it.Name)
            Update-Ui
        }
    Start-Sleep -Milliseconds 700
}

function Invoke-ProcAction {
    param([string]$Mode)
    if ($script:Busy) { return }
    $sel = New-Object System.Collections.ArrayList
    foreach ($cb in $script:ProcBoxes) {
        if ($cb.IsChecked) {
            $it = $script:ProcByKey[[string]$cb.Tag]
            if ($it) { [void]$sel.Add($it) }
        }
    }
    if ($sel.Count -eq 0) { Show-Toast 'Tick at least one program first'; return }
    $names = (@($sel | Select-Object -First 8 | ForEach-Object { $_.Name }) -join ', ')
    if ($sel.Count -gt 8) { $names += (' and {0} more' -f ($sel.Count - 8)) }
    if ($Mode -eq 'off') {
        $msg = ("End {0} programs and keep them off?`r`n`r`n{1}`r`n`r`nTheir service, startup entry and scheduled task are turned off too. A copy is saved, you can restore everything on the System page." -f $sel.Count, $names)
    } else {
        $msg = ("End {0} programs now?`r`n`r`n{1}`r`n`r`nUnsaved work in them is lost. They can start again later." -f $sel.Count, $names)
    }
    $ans = [System.Windows.MessageBox]::Show($msg, 'shoy - processes', 'YesNo', 'Question')
    if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { return }

    $script:Busy = $true
    Start-BusyBar
    $before = Get-ProcCount
    try {
        [void](Invoke-BgFn 'Invoke-ProcActionCore' @($sel, $Mode))
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
    $after = Get-ProcCount
    Write-Log ('Done: {0} -> {1} processes.' -f $before, $after)
    Show-Toast ('Processes: {0} -> {1}' -f $before, $after)
    $script:ProcLoaded = $false
    Build-ProcUi
}

# ---------------------------------------------------------------------------
#  Screen refresh rate
# ---------------------------------------------------------------------------
function Set-MaxRefresh {
    if (-not (Test-SysOk)) { Write-Log 'Refresh rate: not available on this PC'; return }
    try {
        $d = [ShoySys]::Display()
        $r = [ShoySys]::SetMaxRefresh()
        if ($r -lt 0) {
            Write-Log 'Refresh rate: Windows refused the change. Set it in Settings > System > Display > Advanced display.'
            Show-Toast 'Could not change the refresh rate'
        } elseif ($r -le $d[0]) {
            Write-Log ('Refresh rate: already at the maximum ({0} Hz)' -f $r)
        } else {
            Write-Log ('Refresh rate: {0} Hz -> {1} Hz' -f $d[0], $r)
            Show-Toast ('Refresh rate: {0} Hz -> {1} Hz' -f $d[0], $r)
        }
    } catch { Write-Log ('Refresh rate: ' + $_.Exception.Message) }
}

# ---------------------------------------------------------------------------
#  Game Boost
# ---------------------------------------------------------------------------
$script:BoostOn      = $false
$script:BoostTimer   = $null
$script:BoostSeen    = @{}
$script:GameRunning  = $false
$script:BoostLastCount = -1
$script:BoostTickNo   = 0
$script:BoostStopped = New-Object System.Collections.ArrayList
$script:GameNames    = @('FortniteClient-Win64-Shipping', 'cs2', 'csgo', 'r5apex', 'GTA5', 'FiveM*', 'RobloxPlayerBeta', 'RustClient', 'Overwatch', 'RainbowSix*', 'cod', 'destiny2', 'EscapeFromTarkov', 'dota2', 'Cyberpunk2077', 'eldenring', 'RocketLeague', 'Minecraft.Windows', 'TslGame')

function Get-GameNames {
    $names = New-Object System.Collections.ArrayList
    foreach ($n in $script:GameNames) { [void]$names.Add($n) }
    try {
        $f = ($script:Root + '\games.txt')
        if (Test-Path -LiteralPath $f) {
            foreach ($line in @(Get-Content -LiteralPath $f -ErrorAction Stop)) {
                $t = ([string]$line).Trim()
                if (($t -ne '') -and (-not $t.StartsWith('#'))) { [void]$names.Add(($t -replace '\.exe$', '')) }
            }
        }
    } catch { }
    return @($names)
}

function Update-BoostUi {
    param([string]$Info)
    $btn = Get-Ui 'BtnBoost'
    $txt = Get-Ui 'TxtBoostState'
    $chip = Get-Ui 'ChipBoost'
    if ($script:BoostOn) {
        $btn.Content = 'Turn off'
        Set-BoostPulse $true
        $txt.Text = 'ON'
        $txt.Foreground = New-Brush '#4ADE80'
        $chip.Background = New-Brush '#2622C55E'
    } else {
        $btn.Content = 'Turn on'
        Set-BoostPulse $false
        $txt.Text = 'OFF'
        $txt.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
        $chip.Background = New-Brush '#26FFFFFF'
    }
    if ($Info) { (Get-Ui 'TxtBoostInfo').Text = $Info }
    Update-SideStatus
}

function Invoke-BoostTick {
    if ((-not $script:BoostOn) -or $script:Busy) { return }
    $script:BoostTickNo++
    $cnt = Get-ProcCount
    if (($cnt -eq $script:BoostLastCount) -and (($script:BoostTickNo % 6) -ne 0)) { return }
    $script:BoostLastCount = $cnt
    try {
        $found = @(Get-Process -Name (Get-GameNames) -ErrorAction SilentlyContinue)
        $names = New-Object System.Collections.ArrayList
        foreach ($p in $found) {
            $nm = [string]$p.ProcessName
            if ($names -notcontains $nm) { [void]$names.Add($nm) }
            try {
                if ($p.PriorityClass -ne [System.Diagnostics.ProcessPriorityClass]::High) {
                    $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::High
                    Write-Log ('Game Boost: ' + $nm + ' now runs with high priority')
                }
            } catch { }
            if (-not $script:BoostSeen.ContainsKey($nm)) {
                $script:BoostSeen[$nm] = 1
                Write-Log ('Game Boost: observed game process ' + $nm + '; unrelated apps are left untouched')
            }
        }
        $script:GameRunning = ($names.Count -gt 0)
        if ($script:Settings.aggr) {
            if (($names.Count -gt 0) -and (-not $script:AggrDone)) { $script:AggrDone = $true; Invoke-AggressiveBoost ([string[]]@($names)) }
            elseif (($names.Count -eq 0) -and $script:AggrDone) { $script:AggrDone = $false; Restore-AggressiveBoost }
        }
        if ($names.Count -gt 0) { Update-BoostUi ('Boosting: ' + ($names -join ', ')) }
        else { Update-BoostUi 'Waiting for a game ... start it now.' }
    } catch { }
}

function Set-Boost {
    param([bool]$On)
    if ($On -eq $script:BoostOn) { return }
    $script:BoostOn = $On
    if ($On) {
        Write-Log 'Game Boost on.'
        try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal } catch { }
        if ((Test-SysOk)) {
            try { Write-Log ('   timer resolution now {0:N2} ms' -f [ShoySys]::SetTimer(0.5)) } catch { }
        }
        if ([int](Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel' 'GlobalTimerResolutionRequests') -ne 1) {
            Set-Reg 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel' 'GlobalTimerResolutionRequests' 1
            Write-Log '   restart once so games can use the fast timer too'
        }
        $script:BoostStopped.Clear()
        Write-Log 'Game Boost leaves Windows services and unrelated applications running.'
        $script:BoostSeen = @{}
        if (-not $script:BoostTimer) {
            $script:BoostTimer = New-Object System.Windows.Threading.DispatcherTimer
            $script:BoostTimer.Interval = [TimeSpan]::FromSeconds(5)
            $script:BoostTimer.Add_Tick({ Invoke-BoostTick })
        }
        $script:BoostTimer.Start()
        Update-BoostUi 'Waiting for a game ... start it now.'
        Show-Toast 'Game Boost is on'
        Invoke-BoostTick
    } else {
        if ($script:BoostTimer) { $script:BoostTimer.Stop() }
        $script:GameRunning = $false
        try { [System.Diagnostics.Process]::GetCurrentProcess().PriorityClass = [System.Diagnostics.ProcessPriorityClass]::Normal } catch { }
        if ((Test-SysOk) -and (-not $script:Settings.timer)) { try { [ShoySys]::ReleaseTimer() } catch { } }
        foreach ($svc in @($script:BoostStopped)) { try { Start-Service -Name $svc -ErrorAction SilentlyContinue } catch { } }
        $script:BoostStopped.Clear()
        Write-Log 'Game Boost off. Timer and Windows Update are back to normal.'
        Update-BoostUi 'Turn it on, then start your game. shoy finds the game by itself.'
        Show-Toast 'Game Boost is off'
    }
}

# ---------------------------------------------------------------------------
#  Checkup page
# ---------------------------------------------------------------------------
$script:CheckLoaded  = $false
$script:CheckResults = @{}
$script:CheckScore   = -1

function Test-PingQuality {
    $ping = New-Object System.Net.NetworkInformation.Ping
    $times = New-Object System.Collections.ArrayList
    $lost = 0
    for ($i = 0; $i -lt 10; $i++) {
        try {
            $r = $ping.Send('1.1.1.1', 800)
            if ($r.Status -eq [System.Net.NetworkInformation.IPStatus]::Success) { [void]$times.Add([double]$r.RoundtripTime) } else { $lost++ }
        } catch { $lost++ }
        Start-Sleep -Milliseconds 70
    }
    if ($times.Count -eq 0) { return $null }
    $avg = ($times | Measure-Object -Average).Average
    $jit = 0.0
    if ($times.Count -gt 1) {
        for ($i = 1; $i -lt $times.Count; $i++) { $jit += [Math]::Abs($times[$i] - $times[$i - 1]) }
        $jit = $jit / ($times.Count - 1)
    }
    return @{ Avg = $avg; Jit = $jit; Loss = ($lost * 10) }
}

function Get-CheckNetResult {
    $q = Test-PingQuality
    if ($null -eq $q) { return @{ S = 'info'; V = 'no internet connection to test' } }
    $txt = ('ping {0:N0} ms, jitter {1:N1} ms, {2}% lost' -f $q.Avg, $q.Jit, $q.Loss)
    if (($q.Loss -ge 10) -or ($q.Avg -gt 120)) { return @{ S = 'bad'; V = $txt } }
    if (($q.Loss -gt 0) -or ($q.Jit -gt 8) -or ($q.Avg -gt 60)) { return @{ S = 'warn'; V = ($txt + ' - a cable is steadier than Wi-Fi') } }
    return @{ S = 'ok'; V = $txt }
}

function Get-CheckDefs {
    return @(
        @{ Id = 'refresh'; Cat = 'Input and latency'; Name = 'Screen refresh rate'; Fix = 'refresh'; Test = {
            if (-not (Test-SysOk)) { return @{ S = 'info'; V = 'not available' } }
            $d = [ShoySys]::Display()
            if ($d[0] -le 0) { return @{ S = 'info'; V = 'could not be read' } }
            if ($d[0] -ge $d[1]) { return @{ S = 'ok'; V = ('{0} Hz at {1} x {2}, the highest your screen offers' -f $d[0], $d[2], $d[3]) } }
            return @{ S = 'bad'; V = ('running at {0} Hz, your screen can do {1} Hz' -f $d[0], $d[1]) }
        } }
        @{ Id = 'timer'; Cat = 'Input and latency'; Name = 'Timer resolution'; Fix = @('timer'); Test = {
            $g = Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\kernel' 'GlobalTimerResolutionRequests'
            $now = ''
            if ((Test-SysOk)) { $t = [ShoySys]::Timer(); $now = ('timer now {0:N2} ms' -f $t[2]) }
            if ($g -eq 1) { return @{ S = 'ok'; V = ('fast timer requests count for every program. ' + $now) } }
            return @{ S = 'warn'; V = ('a fast timer only counts for the program that asks for it. ' + $now) }
        } }
        @{ Id = 'mouse'; Cat = 'Input and latency'; Name = 'Mouse acceleration'; Fix = @('input'); Test = {
            $v = [string](Get-RegValue 'HKCU:\Control Panel\Mouse' 'MouseSpeed')
            if ($v -eq '0') { return @{ S = 'ok'; V = 'off, the pointer moves 1:1' } }
            return @{ S = 'bad'; V = 'Enhance pointer precision is on' }
        } }
        @{ Id = 'fso'; Cat = 'Input and latency'; Name = 'Classic exclusive fullscreen'; Fix = @('fso'); Test = {
            if ([int](Get-RegValue 'HKCU:\System\GameConfigStore' 'GameDVR_FSEBehaviorMode') -eq 2) { return @{ S = 'ok'; V = 'fullscreen optimizations are off' } }
            return @{ S = 'warn'; V = 'fullscreen optimizations are on' }
        } }
        @{ Id = 'windowed'; Cat = 'Input and latency'; Name = 'Windowed game optimizations'; Fix = @('windowedopt'); Test = {
            if ([string](Get-RegValue 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' 'DirectXUserGlobalSettings') -match 'SwapEffectUpgradeEnable=1') { return @{ S = 'ok'; V = 'on, borderless fullscreen uses the fast flip mode' } }
            return @{ S = 'warn'; V = 'off' }
        } }
        @{ Id = 'vrr'; Cat = 'Input and latency'; Name = 'Variable refresh in windowed games'; Fix = @('vrr'); Test = {
            if ([string](Get-RegValue 'HKCU:\Software\Microsoft\DirectX\UserGpuPreferences' 'DirectXUserGlobalSettings') -match 'VRROptimizeEnable=1') { return @{ S = 'ok'; V = 'on' } }
            return @{ S = 'warn'; V = 'off (only matters with a G-Sync or FreeSync monitor)' }
        } }
        @{ Id = 'sched'; Cat = 'Input and latency'; Name = 'Game scheduling'; Fix = @('mmcss'); Test = {
            $sr = Get-RegValue 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile' 'SystemResponsiveness'
            $ps = Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\PriorityControl' 'Win32PrioritySeparation'
            if (($sr -eq 0) -and ($ps -eq 38)) { return @{ S = 'ok'; V = 'games get the higher priority, foreground boost is short' } }
            return @{ S = 'warn'; V = 'Windows defaults' }
        } }
        @{ Id = 'plan'; Cat = 'Input and latency'; Name = 'Power plan'; Fix = @('plan'); Test = {
            $o = (& powercfg.exe /getactivescheme 2>$null | Out-String)
            if ($o -match [regex]::Escape($script:PlanGuid)) { return @{ S = 'ok'; V = 'shoy plan (full power)' } }
            if (($o -match 'e9a42b02-d5df-448d-aa00-03f14749eb61') -or ($o -match '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c')) { return @{ S = 'ok'; V = 'a high performance plan is active' } }
            return @{ S = 'bad'; V = 'a balanced or power saving plan is active' }
        } }
        @{ Id = 'throttle'; Cat = 'Input and latency'; Name = 'Power throttling'; Fix = @('pwrthrottle'); Test = {
            if ($script:IsLaptop) { return @{ S = 'info'; V = 'laptop: left on to save battery' } }
            if ([int](Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Power\PowerThrottling' 'PowerThrottlingOff') -eq 1) { return @{ S = 'ok'; V = 'off, every thread keeps full speed' } }
            return @{ S = 'warn'; V = 'Windows may slow down background threads' }
        } }
        @{ Id = 'net'; Cat = 'Input and latency'; Name = 'Network quality'; Fix = @('network'); Test = { Get-CheckNetResult } }
        @{ Id = 'gamemode'; Cat = 'FPS'; Name = 'Game Mode'; Fix = @('gamemode'); Test = {
            if ([int](Get-RegValue 'HKCU:\Software\Microsoft\GameBar' 'AutoGameModeEnabled') -eq 1) { return @{ S = 'ok'; V = 'on' } }
            return @{ S = 'warn'; V = 'off' }
        } }
        @{ Id = 'dvr'; Cat = 'FPS'; Name = 'Game Bar and background recording'; Fix = @('gamedvr'); Test = {
            if (([int](Get-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled') -eq 0) -and ($null -ne (Get-RegValue 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR' 'AppCaptureEnabled'))) { return @{ S = 'ok'; V = 'off' } }
            return @{ S = 'warn'; V = 'Windows may record in the background' }
        } }
        @{ Id = 'hags'; Cat = 'FPS'; Name = 'Hardware-accelerated GPU scheduling'; Fix = @('hags'); Test = {
            $h = Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers' 'HwSchMode'
            if ($null -eq $h) { return @{ S = 'info'; V = 'not supported by this graphics driver' } }
            if ([int]$h -eq 2) { return @{ S = 'ok'; V = 'on' } }
            return @{ S = 'warn'; V = 'off' }
        } }
        @{ Id = 'ram'; Cat = 'FPS'; Name = 'Memory speed and channels'; Fix = 'tuning'; Test = {
            if (-not $script:TuneInfo) { $ti2 = @(Invoke-BgFn 'Get-TuneInfo'); if ($ti2.Count -gt 0) { $script:TuneInfo = $ti2[$ti2.Count - 1] } }
            $i = $script:TuneInfo
            if ($i.RamGB -le 0) { return @{ S = 'info'; V = 'could not be read' } }
            if ($i.Modules -eq 1) { return @{ S = 'bad'; V = 'only one memory stick = single channel, a second one can raise FPS a lot' } }
            if (($i.Rated -gt 0) -and ($i.Running -gt 0) -and ($i.Running -lt ($i.Rated * 0.95))) { return @{ S = 'bad'; V = ('running at {0} MT/s, the sticks can do {1}: XMP / EXPO is off (BIOS)' -f $i.Running, $i.Rated) } }
            return @{ S = 'ok'; V = ('{0} GB, {1} sticks, {2} MT/s' -f $i.RamGB, $i.Modules, $i.Running) }
        } }
        @{ Id = 'memint'; Cat = 'FPS'; Name = 'Memory Integrity (VBS)'; Fix = @('memint'); Opt = $true; Test = {
            if ([int](Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' 'Enabled') -eq 1) { return @{ S = 'warn'; V = 'on: safer, but costs a few percent FPS. Optional.' } }
            return @{ S = 'ok'; V = 'off' }
        } }
        @{ Id = 'faststart'; Cat = 'FPS'; Name = 'Fast startup'; Fix = @('faststart'); Test = {
            if ([int](Get-RegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' 'HiberbootEnabled') -eq 0) { return @{ S = 'ok'; V = 'off, every start is a clean start' } }
            return @{ S = 'warn'; V = 'on, drivers keep stale state between starts' }
        } }
        @{ Id = 'gpudriver'; Cat = 'FPS'; Name = 'Graphics driver age'; Fix = $null; Test = {
            $v = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop | Where-Object { ([string]$_.Name -notmatch 'Microsoft|Basic|Remote|Virtual') -and $_.DriverDate })
            if ($v.Count -eq 0) { return @{ S = 'info'; V = 'could not be read' } }
            $best = $v | Sort-Object DriverDate -Descending | Select-Object -First 1
            $months = [int][Math]::Floor(((Get-Date) - [DateTime]$best.DriverDate).TotalDays / 30.4)
            $txt = ('{0}: driver from {1:yyyy-MM-dd} ({2} months old)' -f $best.Name, [DateTime]$best.DriverDate, $months)
            if ($months -gt 12) { return @{ S = 'warn'; V = ($txt + '. A newer driver often fixes stutter and adds FPS: update it on the maker site.') } }
            return @{ S = 'ok'; V = $txt }
        } }
        @{ Id = 'ssd'; Cat = 'System'; Name = 'Drive type'; Fix = $null; Test = {
            if (Test-SystemSsd) { return @{ S = 'ok'; V = 'Windows is on an SSD' } }
            return @{ S = 'warn'; V = 'Windows is not on an SSD, or it could not be detected. Games load much faster from an SSD.' }
        } }
        @{ Id = 'svchost'; Cat = 'System'; Name = 'Service host processes (svchost)'; Fix = @('svchost'); Test = {
            $p = Get-SvchostPending
            if ($p.Pending) { return @{ S = 'warn'; V = ('the grouping is set, but {0} svchost processes still run. Restart Windows once to merge them.' -f $p.N); Fix = 'restart' } }
            if ($p.Set) { return @{ S = 'ok'; V = ('grouped, {0} svchost processes' -f $p.N) } }
            if ($p.N -gt 24) { return @{ S = 'warn'; V = ('{0} separate svchost processes. The svchost tweak merges them after a restart (about 50 fewer).' -f $p.N) } }
            return @{ S = 'ok'; V = ('{0} svchost processes' -f $p.N) }
        } }
        @{ Id = 'procs'; Cat = 'System'; Name = 'Running processes'; Fix = 'lean'; Test = {
            $n = Get-ProcCount
            if ($n -le ($script:ProcessTarget + 35)) { return @{ S = 'ok'; V = ('{0} processes (goal about {1})' -f $n, $script:ProcessTarget) } }
            if ($n -le 140) { return @{ S = 'warn'; V = ('{0} processes (goal about {1})' -f $n, $script:ProcessTarget) } }
            return @{ S = 'bad'; V = ('{0} processes (goal about {1})' -f $n, $script:ProcessTarget) }
        } }
        @{ Id = 'startup'; Cat = 'System'; Name = 'Programs that start with Windows'; Fix = @('startup'); Test = {
            $n = 0
            foreach ($key in $script:RunKeysAll) { try { $n += @((Get-Item -LiteralPath $key -ErrorAction Stop).Property).Count } catch { } }
            foreach ($d in @([Environment]::GetFolderPath('Startup'), [Environment]::GetFolderPath('CommonStartup'))) {
                if ($d -and (Test-Path -LiteralPath $d)) { $n += @(Get-ChildItem -LiteralPath $d -Filter '*.lnk' -ErrorAction SilentlyContinue).Count }
            }
            if ($n -le 6) { return @{ S = 'ok'; V = ('{0} entries' -f $n) } }
            if ($n -le 12) { return @{ S = 'warn'; V = ('{0} entries' -f $n) } }
            return @{ S = 'bad'; V = ('{0} entries' -f $n) }
        } }
        @{ Id = 'disk'; Cat = 'System'; Name = 'Free space on the system drive'; Fix = @('temp'); Test = {
            $d = New-Object System.IO.DriveInfo ($env:SystemDrive)
            $pct = 100.0 * [double]$d.AvailableFreeSpace / [double]$d.TotalSize
            $txt = ('{0:N0} GB free ({1:N0}%)' -f ([double]$d.AvailableFreeSpace / 1GB), $pct)
            if ($pct -lt 10) { return @{ S = 'bad'; V = $txt } }
            if ($pct -lt 20) { return @{ S = 'warn'; V = $txt } }
            return @{ S = 'ok'; V = $txt }
        } }
    )
}

$script:CheckBusy    = $false
$script:CheckLoading = $false
$script:CheckGen     = 0
$script:CheckRows    = @{}
$script:CheckOk      = 0
$script:CheckDefsCur = @()
$script:CheckTotal   = 0
$script:CheckCount   = 0

function Show-CheckLoading {
    $hostPanel = Get-Ui 'CheckHost'
    if (-not $hostPanel) { return }
    $script:CheckLoading = $true
    $hostPanel.Children.Clear()
    $script:CardIndex = 0
    Add-LoadingBars (New-PageCard $hostPanel 'Checking this PC ...' 'Settings are read first, the connection test follows a few seconds later.')
    $t = Get-Ui 'TxtScoreSub'
    if ($t) { $t.Text = 'Checking ...' }
}

function Show-CheckError {
    param([string]$Msg)
    $hostPanel = Get-Ui 'CheckHost'
    if (-not $hostPanel) { return }
    $hostPanel.Children.Clear()
    $script:CardIndex = 0
    $s = New-PageCard $hostPanel 'The checkup could not finish' 'Nothing was changed. Press "Check again" to retry. Details are in the log.'
    [void]$s.Children.Add((New-InText $Msg 'Txt2' 12 $false))
    $t = Get-Ui 'TxtScoreSub'
    if ($t) { $t.Text = 'The checkup failed, see the log.' }
}

function Get-CheckColor {
    param([string]$S)
    if ($S -eq 'ok') { return '#4ADE80' }
    if ($S -eq 'warn') { return '#FBBF24' }
    if ($S -eq 'bad') { return '#F87171' }
    return '#94A3B8'
}

function New-CheckFixButton {
    param($Def, $Res)
    $eff = $Def.Fix
    if ($Res.Fix) { $eff = $Res.Fix }
    $hasFix = (($Res.S -eq 'warn') -or ($Res.S -eq 'bad')) -and ($null -ne $eff)
    if (-not $hasFix) { return $null }
    $label = 'Fix'
    if ($eff -is [string]) {
        if ($eff -eq 'refresh') { $label = 'Set maximum' }
        elseif ($eff -eq 'lean') { $label = 'Slim down' }
        elseif ($eff -eq 'tuning') { $label = 'Open Tuning' }
        elseif ($eff -eq 'restart') { $label = 'Restart now' }
    }
    $btn = New-Object System.Windows.Controls.Button
    $btn.Content = $label
    $btn.Style = $script:Window.FindResource('Ghost')
    $btn.Padding = New-Object System.Windows.Thickness(14, 6, 14, 6)
    $btn.Margin = New-Object System.Windows.Thickness(12, 0, 0, 0)
    $btn.VerticalAlignment = 'Center'
    $btn.Tag = [string]$Def.Id
    [System.Windows.Controls.Grid]::SetColumn($btn, 2)
    $btn.Add_Click({ Invoke-CheckFix ([string]$args[0].Tag) })
    return $btn
}

function Add-CheckRow {
    param($Panel, $Def, $Res)
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $script:Window.FindResource('Card')
    $card.CornerRadius = New-Object System.Windows.CornerRadius(14)
    $card.Padding = New-Object System.Windows.Thickness(16, 11, 14, 11)
    $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 8)
    $grid = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition
    $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c1.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    $c2 = New-Object System.Windows.Controls.ColumnDefinition
    $c2.Width = [System.Windows.GridLength]::Auto
    [void]$grid.ColumnDefinitions.Add($c0)
    [void]$grid.ColumnDefinitions.Add($c1)
    [void]$grid.ColumnDefinitions.Add($c2)
    $dot = New-Object System.Windows.Shapes.Ellipse
    $dot.Width = 10
    $dot.Height = 10
    $dot.Margin = New-Object System.Windows.Thickness(0, 0, 14, 0)
    $dot.VerticalAlignment = 'Center'
    $dot.Fill = New-Brush (Get-CheckColor ([string]$Res.S))
    [void]$grid.Children.Add($dot)
    $stack = New-Object System.Windows.Controls.StackPanel
    $stack.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($stack, 1)
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = [string]$Def.Name
    $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
    $t1.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt')
    $t2 = New-Object System.Windows.Controls.TextBlock
    $t2.Text = [string]$Res.V
    $t2.FontSize = 12
    $t2.TextWrapping = 'Wrap'
    $t2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
    [void]$stack.Children.Add($t1)
    [void]$stack.Children.Add($t2)
    [void]$grid.Children.Add($stack)
    $btn = New-CheckFixButton $Def $Res
    if ($btn) { [void]$grid.Children.Add($btn) }
    $card.Child = $grid
    [void]$Panel.Children.Add($card)
    $script:CheckRows[[string]$Def.Id] = @{ Dot = $dot; Sub = $t2; Grid = $grid; Btn = $btn; Def = $Def }
}

# updates one row in place (used when the slow connection test arrives)
function Set-CheckRowResult {
    param([string]$Id, $Res)
    $row = $script:CheckRows[$Id]
    if (-not $row) { return }
    try {
        $row.Dot.Fill = New-Brush (Get-CheckColor ([string]$Res.S))
        $row.Sub.Text = [string]$Res.V
        if ($script:Settings.anim) { $row.Dot.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim 1 320 0.15)) }
        if ($row.Btn) { $row.Grid.Children.Remove($row.Btn); $row.Btn = $null }
        $btn = New-CheckFixButton $row.Def $Res
        if ($btn) { [void]$row.Grid.Children.Add($btn); $row.Btn = $btn }
    } catch { }
}

# runs ONE check inside the background runner
function Get-CheckOne {
    param([string]$Id)
    foreach ($d in @(Get-CheckDefs)) {
        if ([string]$d.Id -ne $Id) { continue }
        $r = $null
        try { $r = & $d.Test } catch { $r = @{ S = 'info'; V = 'could not be read' } }
        return $r
    }
    return @{ S = 'info'; V = 'unknown check' }
}

# checks that can take seconds (drivers, WMI, storage, ping) run in the background with a time limit
$script:CheckSlowIds = @('refresh', 'timer', 'plan', 'ssd', 'gpudriver', 'ram', 'net')

function Invoke-CheckTest {
    param($Def)
    $id = [string]$Def.Id
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $r = $null
    try {
        if ($script:CheckSlowIds -contains $id) {
            $got = @(Invoke-BgFn 'Get-CheckOne' @($id) 15)
            if ($got.Count -gt 0) { $r = $got[$got.Count - 1] }
            else { $r = @{ S = 'info'; V = 'took too long, skipped' } }
        } else {
            $r = & $Def.Test
        }
    } catch {
        Write-Log ('Checkup: {0} failed: {1}' -f $id, $_.Exception.Message)
        $r = $null
    }
    if ($r -is [System.Management.Automation.PSObject]) { $r = $r.BaseObject }
    if ($sw.ElapsedMilliseconds -gt 1500) { Write-Log ('Checkup: {0} took {1} ms' -f $id, $sw.ElapsedMilliseconds) }
    if (($null -eq $r) -or ($null -eq $r.S)) { $r = @{ S = 'info'; V = 'could not be read' } }
    return $r
}

function Update-CheckScore {
    $points = 0.0; $count = 0; $ok = 0; $waiting = 0
    $defsNow = @($script:CheckDefsCur)
    if ($defsNow.Count -eq 0) { $defsNow = @(Get-CheckDefs) }
    foreach ($d in $defsNow) {
        $r = $script:CheckResults[[string]$d.Id]
        if (-not $r) { continue }
        if ($r.S -eq 'wait') { $waiting++; continue }
        if ($r.S -eq 'info') { continue }
        $count++
        if ($r.S -eq 'ok') { $points += 1.0; $ok++ } elseif ($r.S -eq 'warn') { $points += 0.5 }
    }
    $pct = 0
    if ($count -gt 0) { $pct = [int][Math]::Round(100.0 * $points / $count) }
    $script:CheckScore = $pct
    $script:CheckOk = $ok
    $script:CheckCount = $count
    $title = 'Needs work'
    if ($pct -ge 90) { $title = 'Game ready' } elseif ($pct -ge 70) { $title = 'Almost there' }
    if ($waiting -gt 0) { $title = 'Checking ...' }
    Set-CountText 'StatScore' $pct '%'
    try { $rs = Get-Ui 'RingScore'; if ($pct -ge 90) { $rs.Stroke = New-Brush '#4ADE80' } elseif ($pct -ge 70) { $rs.Stroke = New-Brush '#FBBF24' } else { $rs.Stroke = New-Brush '#F87171' } } catch { }
    $tt = Get-Ui 'TxtScoreTitle'
    if ($tt) { $tt.Text = $title }
    $sub = ('{0} of {1} checks are fine. Yellow = could be better, red = costs you FPS or adds delay.' -f $ok, $count)
    if ($waiting -gt 0) { $sub = ('Checking ... {0} of {1} done.' -f ($script:CheckTotal - $waiting), $script:CheckTotal) }
    $ts = Get-Ui 'TxtScoreSub'
    if ($ts) { $ts.Text = $sub }
    Set-Ring 'RingScore' $pct
    try {
        Set-CountText 'StatScoreMini' $pct
        (Get-Ui 'SubScoreMini').Text = ('{0} - {1} of {2} checks fine' -f $title, $ok, $count)
    } catch { }
}

function Build-CheckUi {
    $hostPanel = Get-Ui 'CheckHost'
    if (-not $hostPanel) { return }
    if ($script:CheckBusy) { return }
    $script:CheckBusy = $true
    $script:CheckGen++
    $gen = $script:CheckGen
    try {
        $defs = @(Get-CheckDefs)
        $script:CheckDefsCur = $defs
        $script:CheckTotal = $defs.Count
        $script:CheckResults = @{}
        $script:CheckRows = @{}
        $hostPanel.Children.Clear()
        $script:CardIndex = 0
        $wait = @{ S = 'wait'; V = 'checking ...' }
        foreach ($cat in @('Input and latency', 'FPS', 'System')) {
            $s = New-PageCard $hostPanel $cat ''
            foreach ($d in $defs) {
                if ($d.Cat -ne $cat) { continue }
                $script:CheckResults[[string]$d.Id] = $wait
                Add-CheckRow $s $d $wait
            }
        }
        $script:CheckLoading = $false
        Start-BusyBar
        Update-CheckScore
        Update-Ui

        # quick checks first, the ones that can take seconds last
        $order = @()
        foreach ($d in $defs) { if ($script:CheckSlowIds -notcontains [string]$d.Id) { $order += $d } }
        foreach ($d in $defs) { if ($script:CheckSlowIds -contains [string]$d.Id) { $order += $d } }
        foreach ($d in $order) {
            if ($gen -ne $script:CheckGen) { break }
            $k = [string]$d.Id
            $r = Invoke-CheckTest $d
            $script:CheckResults[$k] = $r
            Set-CheckRowResult $k $r
            Update-CheckScore
            Update-Ui
        }
        $script:CheckLoaded = $true
        Write-Log ('Checkup done: {0}% ({1} of {2} fine).' -f $script:CheckScore, $script:CheckOk, $script:CheckCount)
    } catch {
        $script:CheckLoading = $false
        $script:CheckLoaded = $false
        Write-Log ('Checkup error: ' + $_.Exception.Message + ' (script line ' + $_.InvocationInfo.ScriptLineNumber + ')')
        try { Show-CheckError ([string]$_.Exception.Message) } catch { }
    } finally {
        $script:CheckBusy = $false
        Stop-BusyBar
    }
}

function Invoke-CheckFix {
    param([string]$Id)
    if ($script:Busy -or $script:CheckBusy) { return }
    $def = @(Get-CheckDefs | Where-Object { $_.Id -eq $Id }) | Select-Object -First 1
    if (-not $def) { return }
    $fix = $def.Fix
    $rr = $script:CheckResults[$Id]
    if ($rr -and $rr.Fix) { $fix = $rr.Fix }
    if ($fix -is [string]) {
        if ($fix -eq 'restart') { Request-Restart; return }
        if ($fix -eq 'tuning') { (Get-Ui 'NavTuning').IsChecked = $true; return }
        if ($fix -eq 'lean') { Invoke-LeanMode; $script:CheckLoaded = $false; Build-CheckUi; return }
        if ($fix -eq 'refresh') { Set-MaxRefresh }
    } else {
        $ids = [string[]]@($fix)
        foreach ($tid in $ids) {
            $tw = @($script:Tweaks | Where-Object { $_.Id -eq $tid }) | Select-Object -First 1
            if ($tw -and $tw.Caution) {
                $ans = [System.Windows.MessageBox]::Show(("{0}`r`n`r`n{1}`r`n`r`nApply it?" -f $tw.Name, $tw.Desc), 'shoy - caution', 'YesNo', 'Warning')
                if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { return }
            }
        }
        $script:Busy = $true
        Start-BusyBar
        try { Invoke-TweakList $ids $true } finally { $script:Busy = $false; Stop-BusyBar }
        Show-Toast ('Fixed: ' + $def.Name)
    }
    Build-CheckUi
}

function Invoke-CheckFixAll {
    if ($script:Busy -or $script:CheckBusy) { Show-Toast 'The checkup is still running'; return }
    $ids = New-Object System.Collections.ArrayList
    $refresh = $false
    foreach ($d in @(Get-CheckDefs)) {
        $r = $script:CheckResults[[string]$d.Id]
        if ((-not $r) -or (($r.S -ne 'warn') -and ($r.S -ne 'bad'))) { continue }
        if ($d.Opt -or ($null -eq $d.Fix)) { continue }
        if ($d.Fix -is [string]) { if ($d.Fix -eq 'refresh') { $refresh = $true }; continue }
        foreach ($tid in @($d.Fix)) {
            $tw = @($script:Tweaks | Where-Object { $_.Id -eq [string]$tid }) | Select-Object -First 1
            if ($tw -and (-not $tw.Caution) -and ($ids -notcontains [string]$tid)) { [void]$ids.Add([string]$tid) }
        }
    }
    if (($ids.Count -eq 0) -and (-not $refresh)) { Show-Toast 'Nothing to fix automatically'; return }
    $msg = ("This applies {0} missing tweaks" -f $ids.Count)
    if ($refresh) { $msg += ' and sets your screen to its highest refresh rate' }
    $msg += ". Tweaks marked caution are left out.`r`n`r`nContinue?"
    $ans = [System.Windows.MessageBox]::Show($msg, 'shoy - fix everything', 'YesNo', 'Question')
    if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { return }
    $script:Busy = $true
    Start-BusyBar
    try {
        if ($ids.Count -gt 0) { Invoke-TweakList ([string[]]$ids) $true }
        if ($refresh) { Set-MaxRefresh }
    } finally { $script:Busy = $false; Stop-BusyBar }
    Show-Toast 'Fixed. Some changes need a restart.'
    Build-CheckUi
}

# ---------------------------------------------------------------------------
#  Live PC model (dashboard)
# ---------------------------------------------------------------------------
$script:StatCpuV = 0.0
$script:StatRamV = 0.0
$script:StatDiskV = 0.0
$script:PcTier   = -1
$script:PcRot    = @{}
$script:PcFansOn = $false

$script:PcSecs     = @{}
$script:LiveData   = @{ Gpu = -1; Disk = -1; Net = -1 }
$script:LivePs     = $null
$script:LiveHandle = $null
$script:LiveScript = @'
$r = @{ Gpu = -1; Disk = -1; Net = -1 }
try {
    $g = @(Get-CimInstance -ClassName Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -ErrorAction Stop | Where-Object { [string]$_.Name -like '*engtype_3D*' })
    $sum = 0.0
    foreach ($x in $g) { $sum += [double]$x.UtilizationPercentage }
    $r.Gpu = [Math]::Min(100.0, [Math]::Round($sum))
} catch { }
try {
    $d = @(Get-CimInstance -ClassName Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'" -ErrorAction Stop) | Select-Object -First 1
    if ($d) { $r.Disk = [Math]::Min(100.0, [double]$d.PercentDiskTime) }
} catch { }
try {
    $t = 0.0
    foreach ($x in @(Get-CimInstance -ClassName Win32_PerfFormattedData_Tcpip_NetworkInterface -ErrorAction Stop)) { $t += [double]$x.BytesTotalPerSec }
    $r.Net = $t
} catch { }
$r
'@

# GPU, drive activity and network come from Windows performance data. The query runs in its own runspace and never blocks the window.
function Update-LiveExtras {
    try {
        if ($script:LiveHandle -and $script:LiveHandle.IsCompleted) {
            try {
                $o = @($script:LivePs.EndInvoke($script:LiveHandle))
                if ($o.Count -gt 0) {
                    $v = $o[$o.Count - 1]
                    if ($v -is [System.Management.Automation.PSObject]) { $v = $v.BaseObject }
                    $script:LiveData = $v
                }
            } catch { }
            try { $script:LivePs.Dispose() } catch { }
            $script:LivePs = $null
            $script:LiveHandle = $null
        }
        if (-not $script:LiveHandle) {
            $ps = [System.Management.Automation.PowerShell]::Create()
            [void]$ps.AddScript($script:LiveScript)
            $script:LivePs = $ps
            $script:LiveHandle = $ps.BeginInvoke()
        }
    } catch { }
}

# a fan keeps its angle when its speed changes, so it never jumps
function Set-PcFanSpeed {
    param([string]$Name, [double]$Secs)
    try {
        if (-not $script:Settings.anim) { return }
        $el = Get-Ui $Name
        if (-not $el) { return }
        if (-not $script:PcRot.ContainsKey($Name)) {
            $rt0 = New-Object System.Windows.Media.RotateTransform(0)
            $el.RenderTransform = $rt0
            $script:PcRot[$Name] = $rt0
        }
        $rt = $script:PcRot[$Name]
        $old = 0.0
        if ($script:PcSecs.ContainsKey($Name)) { $old = [double]$script:PcSecs[$Name] }
        if (($old -gt 0) -and ([Math]::Abs($old - $Secs) / $old -lt 0.15)) { return }
        $from = [double]$rt.Angle % 360.0
        $a = New-Object System.Windows.Media.Animation.DoubleAnimation
        $a.From = $from
        $a.To = $from + 360.0
        $a.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromSeconds($Secs))
        $a.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
        try { [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($a, 30) } catch { }
        $rt.BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $a)
        $script:PcSecs[$Name] = $Secs
    } catch { }
}

function Start-PcFans {
    param([int]$Tier = -1)
    if (-not $script:Settings.anim) { return }
    $script:PcFansOn = $true
    $script:PcSecs = @{}
    try {
        foreach ($n in @('PcTraceA', 'PcTraceB', 'PcTraceC')) {
            $p = Get-Ui $n
            if (-not $p) { continue }
            $d = New-Object System.Windows.Media.Animation.DoubleAnimation
            $d.From = 0.0
            $d.To = -14.0
            $d.Duration = New-Object System.Windows.Duration -ArgumentList ([TimeSpan]::FromMilliseconds(900))
            $d.RepeatBehavior = [System.Windows.Media.Animation.RepeatBehavior]::Forever
            try { [System.Windows.Media.Animation.Timeline]::SetDesiredFrameRate($d, 30) } catch { }
            $p.BeginAnimation([System.Windows.Shapes.Shape]::StrokeDashOffsetProperty, $d)
        }
    } catch { }
    Update-PcModel $script:StatCpuV $script:StatRamV $script:StatDiskV
}

function Stop-PcFans {
    if (-not $script:PcFansOn) { return }
    $script:PcFansOn = $false
    $script:PcSecs = @{}
    try {
        foreach ($n in @($script:PcRot.Keys)) { $script:PcRot[$n].BeginAnimation([System.Windows.Media.RotateTransform]::AngleProperty, $null) }
        foreach ($n in @('PcTraceA', 'PcTraceB', 'PcTraceC')) {
            $p = Get-Ui $n
            if ($p) { $p.BeginAnimation([System.Windows.Shapes.Shape]::StrokeDashOffsetProperty, $null) }
        }
    } catch { }
}

function Update-PcModel {
    param([double]$Cpu, [double]$Ram, [double]$Disk)
    Update-LiveExtras
    $gpu = -1.0; $busy = -1.0; $net = -1.0
    try {
        $gpu = [double]$script:LiveData.Gpu
        $busy = [double]$script:LiveData.Disk
        $net = [double]$script:LiveData.Net
    } catch { }
    # every part updates on its own, so one failing element can never freeze the rest of the model
    try {
        $glow = Get-Ui 'PcCpuGlow'
        if ($glow) { $glow.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim ([Math]::Min(0.9, $Cpu / 100.0 * 0.95)) 600)) }
        (Get-Ui 'PcCpuTxt').Text = ('CPU {0:N0}%' -f $Cpu)
    } catch { }
    try {
        foreach ($n in @('PcRamA', 'PcRamB')) {
            $sc = Get-OwnScale (Get-Ui $n)
            $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleYProperty, (New-Anim ([Math]::Max(0.02, $Ram / 100.0)) 600))
        }
        (Get-Ui 'PcRamTxt').Text = ('RAM {0:N0}%' -f $Ram)
    } catch { }
    try {
        (Get-OwnScale (Get-Ui 'PcDiskBar')).BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-Anim ([Math]::Max(0.02, $Disk / 100.0)) 600))
        if ($busy -ge 0) { (Get-Ui 'PcDiskTxt').Text = ('DRIVE {0:N0}% full, {1:N0}% busy' -f $Disk, $busy) } else { (Get-Ui 'PcDiskTxt').Text = ('DRIVE {0:N0}% full' -f $Disk) }
    } catch { }
    try {
        $gg = Get-Ui 'PcGpuGlow'
        if ($gg -and ($gpu -ge 0)) { $gg.BeginAnimation([System.Windows.UIElement]::OpacityProperty, (New-Anim ([Math]::Min(0.6, $gpu / 100.0 * 0.65)) 600)) }
        if ($gpu -ge 0) { (Get-Ui 'PcGpuTxt').Text = ('load {0:N0}%' -f $gpu) } else { (Get-Ui 'PcGpuTxt').Text = 'load not readable on this PC' }
    } catch { }
    try {
        $nt = Get-Ui 'PcNetTxt'
        if ($nt) {
            if ($net -ge 0) { $nt.Text = ('NETWORK {0:N2} MB/s' -f ($net / 1MB)) } else { $nt.Text = 'NETWORK' }
        }
    } catch { }
    # fan speed follows the real load: graphics fans the GPU (CPU if unknown), the case fan the CPU
    if ($script:PcFansOn) {
        try {
            $gl = $gpu
            if ($gl -lt 0) { $gl = $Cpu }
            Set-PcFanSpeed 'PcFanA' (3.0 - 2.4 * [Math]::Min(100.0, $gl) / 100.0)
            Set-PcFanSpeed 'PcFanB' (3.0 - 2.4 * [Math]::Min(100.0, $gl) / 100.0)
            Set-PcFanSpeed 'PcFanC' (4.0 - 3.2 * [Math]::Min(100.0, $Cpu) / 100.0)
        } catch { }
    }
}

# ---------------------------------------------------------------------------
#  Process diet: "Slim down now"
# ---------------------------------------------------------------------------
function Stop-BloatProcesses {
    # Deliberately non-destructive: browser/voice/chat helpers may contain user
    # sessions, downloads, calls, extensions or unsaved work. Game Boost never
    # terminates unrelated applications automatically.
    Write-Log 'Background-app cleanup skipped: review candidates in Processes and close them manually.'
    return 0
}

# ---------------------------------------------------------------------------
#  shoy 3.0 additions: storage inventory, safe recommendations and appearance
# ---------------------------------------------------------------------------
function Update-WallpaperLook {
    # no wallpaper image any more: clean background, the accent color stands out
    try {
        $wp = Get-Ui 'Wallpaper'
        if ($wp) { $wp.Visibility = 'Collapsed' }
        # the veil becomes the solid base color, so a see-through window never shows the desktop
        $bg = $script:Window.FindResource('Bg')
        $c = $bg.Color
        Set-ThemeBrush 'Veil' (New-Object System.Windows.Media.SolidColorBrush ([System.Windows.Media.Color]::FromArgb(255, $c.R, $c.G, $c.B)))
    } catch { }
}

function Set-ShoyWallpaper {
    param([string]$Path)
    try {
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return }
        $bmp = New-Object System.Windows.Media.Imaging.BitmapImage
        $bmp.BeginInit()
        $bmp.CacheOption = [System.Windows.Media.Imaging.BitmapCacheOption]::OnLoad
        $bmp.UriSource = New-Object System.Uri((Resolve-Path -LiteralPath $Path).Path)
        $bmp.EndInit()
        $bmp.Freeze()
        (Get-Ui 'Wallpaper').Source = $bmp
        $script:Settings.wallpaper = $true
        try { (Get-Ui 'ChkWallpaper').IsChecked = $true } catch { }
        Update-WallpaperLook
        Save-Settings
        Set-Content -LiteralPath (Join-Path $script:Root 'wallpaper.path') -Value $Path -Encoding UTF8
        Write-Log ('Wallpaper set: ' + [IO.Path]::GetFileName($Path))
    } catch { Write-Log ('Wallpaper could not be loaded: ' + $_.Exception.Message) }
}
function Get-ShoyInstalledApps {
    $paths = @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
               'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
               'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*')
    $seen = @{}
    foreach ($path in $paths) {
        foreach ($app in @(Get-ItemProperty -Path $path -ErrorAction SilentlyContinue)) {
            $name = [string]$app.DisplayName
            if ([string]::IsNullOrWhiteSpace($name) -or $app.SystemComponent -eq 1 -or $app.ParentKeyName) { continue }
            $key = $name.ToLowerInvariant()
            if ($seen.ContainsKey($key)) { continue }
            $seen[$key] = $true
            $bytes = 0L
            if ($app.EstimatedSize) { $bytes = [int64]$app.EstimatedSize * 1KB }
            $uninstall = [string]$app.UninstallString
            $reason = ''
            if ($bytes -ge 1GB) { $reason = 'Large app — review if you no longer use it' }
            elseif ($name -match '(?i)trial|toolbar|coupon|helper|updater') { $reason = 'Optional component — check whether it is still needed' }
            [pscustomobject]@{ Name=$name; Publisher=[string]$app.Publisher; Size=$bytes; Uninstall=$uninstall; Suggestion=$reason }
        }
    }
}
function Format-ShoySize {
    param([int64]$Bytes)
    if ($Bytes -le 0) { return 'Size not reported' }
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N0} MB' -f ($Bytes / 1MB)) }
    return ('{0:N0} KB' -f ($Bytes / 1KB))
}
function Add-ShoyStorageText {
    param($HostPanel,[string]$Text,[string]$Brush='Txt2',[double]$Size=12,[bool]$Bold=$false)
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $Text; $t.TextWrapping = 'Wrap'; $t.Margin = New-Object System.Windows.Thickness(0,3,0,3); $t.FontSize=$Size
    if ($Bold) { $t.FontWeight=[System.Windows.FontWeights]::SemiBold }
    $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty,$Brush)
    [void]$HostPanel.Children.Add($t)
}
function New-ShoyStorageLabel {
    param($Parent,[string]$Text,[double]$Size=12,[string]$Brush='Txt2',[bool]$Bold=$false)
    $t=New-Object System.Windows.Controls.TextBlock; $t.Text=$Text; $t.FontSize=$Size; $t.TextWrapping='Wrap'; $t.Margin='0,2,0,2'
    if($Bold){$t.FontWeight='SemiBold'}; $t.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty,$Brush); [void]$Parent.Children.Add($t); return $t
}
function Invoke-ShoyAppUninstall {
    param($App)
    if(-not $App -or [string]::IsNullOrWhiteSpace([string]$App.Uninstall)){ [void][System.Windows.MessageBox]::Show('Windows did not provide an uninstall command for this application.','shoy','OK','Information'); return }
    $answer=[System.Windows.MessageBox]::Show(('Start the registered uninstaller for this application?' + "`r`n`r`n" + $App.Name + "`r`n" + (Format-ShoySize $App.Size) + "`r`n`r`n" + 'This opens the vendor/Windows uninstaller. Review its prompts before confirming.'),'Uninstall application','YesNo','Warning')
    if($answer -ne 'Yes'){return}
    try {
        $cmd=[Environment]::ExpandEnvironmentVariables(([string]$App.Uninstall).Trim())
        if($cmd -match '(?i)msiexec(?:\.exe)?\s+.*?/(?:i|x)\s*\{(?<guid>[0-9a-f-]{36})\}') {
            $guid=$Matches.guid
            Start-Process -FilePath 'msiexec.exe' -ArgumentList @('/x',('{'+$guid+'}'))
        } elseif($cmd -match '^\s*"(?<exe>[^"]+)"\s*(?<args>.*)$') {
            $exe=$Matches.exe; $argsText=$Matches.args
            if(-not (Test-Path -LiteralPath $exe) -and $exe -notmatch '^(?i)rundll32(?:\.exe)?$') { throw 'The registered uninstaller executable was not found.' }
            if($exe -match '^(?i)rundll32(?:\.exe)?$') { Start-Process -FilePath 'rundll32.exe' -ArgumentList $argsText }
            else { Start-Process -FilePath $exe -ArgumentList $argsText }
        } else {
            $parts=$cmd -split '\s+',2; $exe=$parts[0]; $argsText=if($parts.Count -gt 1){$parts[1]}else{''}
            if(-not (Test-Path -LiteralPath $exe) -and $exe -notmatch '^(?i)(uninstall|setup|msiexec)(?:\.exe)?$') { throw 'Could not safely identify the registered uninstaller. Open Windows Settings > Apps to uninstall this application.' }
            Start-Process -FilePath $exe -ArgumentList $argsText
        }
        Write-Log ('Started registered uninstaller: '+$App.Name)
        Show-Toast 'Uninstaller started'
    } catch { Write-Log ('Could not start uninstaller: '+$_.Exception.Message); [void][System.Windows.MessageBox]::Show($_.Exception.Message,'shoy','OK','Error') }
}
function Get-ShoyStorageData {
    $disks = @()
    try { $disks = @(Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' -ErrorAction Stop) } catch { }
    $apps = @(Get-ShoyInstalledApps | Sort-Object Size -Descending)
    return @{ Disks = $disks; Apps = $apps }
}

function Update-ShoyStorage {
    $driveHost=Get-Ui 'StorageDriveHost'; $appHost=Get-Ui 'StorageAppsHost'
    if(-not $driveHost -or -not $appHost){return}
    $driveHost.Children.Clear(); $appHost.Children.Clear()
    try {
        $sd = $null
        try { $sdr = @(Invoke-BgFn 'Get-ShoyStorageData'); if ($sdr.Count -gt 0) { $sd = $sdr[$sdr.Count - 1] } } catch { }
        if (-not $sd) { throw 'storage data could not be read' }
        foreach($d in @($sd.Disks)){
            if([int64]$d.Size -le 0){continue}; $used=[int64]$d.Size-[int64]$d.FreeSpace; $pct=[math]::Round(($used/[double]$d.Size)*100,1)
            $card=New-Object System.Windows.Controls.Border; $card.Padding='12'; $card.Margin='0,0,0,8'; $card.CornerRadius='8'; $card.Background=[System.Windows.Media.Brushes]::Transparent; $card.BorderBrush=$script:Window.Resources['Line']; $card.BorderThickness='1'
            $stack=New-Object System.Windows.Controls.StackPanel
            $grid=New-Object System.Windows.Controls.Grid; $c1=New-Object System.Windows.Controls.ColumnDefinition; $c2=New-Object System.Windows.Controls.ColumnDefinition; $c2.Width='Auto'; [void]$grid.ColumnDefinitions.Add($c1); [void]$grid.ColumnDefinitions.Add($c2)
            $name=New-Object System.Windows.Controls.TextBlock; $name.Text=('{0}  {1}' -f $d.DeviceID,$d.VolumeName); $name.FontWeight='SemiBold'; $name.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty,'Txt'); [void]$grid.Children.Add($name)
            $right=New-Object System.Windows.Controls.TextBlock; $right.Text=('{0} / {1} used ({2}%)' -f (Format-ShoySize $used),(Format-ShoySize ([int64]$d.Size)),$pct); $right.HorizontalAlignment='Right'; $right.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty,'Txt2'); [System.Windows.Controls.Grid]::SetColumn($right,1); [void]$grid.Children.Add($right); [void]$stack.Children.Add($grid)
            $bar=New-Object System.Windows.Controls.ProgressBar; $bar.Minimum=0; $bar.Maximum=100; $bar.Value=$pct; $bar.Height=12; $bar.Margin='0,8,0,0'; $bar.SetResourceReference([System.Windows.Controls.Control]::ForegroundProperty,'Acc'); [void]$stack.Children.Add($bar)
            $card.Child=$stack; [void]$driveHost.Children.Add($card)
        }
        $script:StorageApps=@($sd.Apps)
        $known=@($script:StorageApps|Where-Object{$_.Size -gt 0}).Count
        (Get-Ui 'TxtStorageSummary').Text=('{0} applications · {1} with reported size' -f $script:StorageApps.Count,$known)
        Render-ShoyStorageApps
    } catch { (Get-Ui 'TxtStorageSummary').Text='Storage scan failed'; New-ShoyStorageLabel $appHost ('Could not scan: '+$_.Exception.Message) 12 'Txt3' }
}
function Render-ShoyStorageApps {
    $hostPanel=Get-Ui 'StorageAppsHost'; if(-not $hostPanel){return}; $hostPanel.Children.Clear()
    $filter=''; if(Get-Ui 'TxtStorageFilter'){$filter=(Get-Ui 'TxtStorageFilter').Text}
    $sort='Largest first'; if((Get-Ui 'CmbStorageSort').SelectedItem){$sort=(Get-Ui 'CmbStorageSort').SelectedItem.Content}
    $apps=@($script:StorageApps)
    if($filter){$apps=@($apps|Where-Object{$_.Name -like ('*'+$filter+'*') -or $_.Publisher -like ('*'+$filter+'*')})}
    if($sort -eq 'Smallest first'){$apps=@($apps|Sort-Object Size)} elseif($sort -eq 'Name A–Z'){$apps=@($apps|Sort-Object Name)} else {$apps=@($apps|Sort-Object Size -Descending)}
    foreach($app in $apps){
        $border=New-Object System.Windows.Controls.Border; $border.Padding='10'; $border.Margin='0,0,0,6'; $border.CornerRadius='7'; $border.BorderBrush=$script:Window.Resources['Line']; $border.BorderThickness='1'
        $grid=New-Object System.Windows.Controls.Grid; $grid.ColumnDefinitions.Add((New-Object System.Windows.Controls.ColumnDefinition))|Out-Null; $col=New-Object System.Windows.Controls.ColumnDefinition; $col.Width='Auto'; $grid.ColumnDefinitions.Add($col)|Out-Null
        $st=New-Object System.Windows.Controls.StackPanel; $title=New-Object System.Windows.Controls.TextBlock; $title.Text=$app.Name; $title.FontWeight='SemiBold'; $title.TextWrapping='Wrap'; $title.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty,'Txt'); [void]$st.Children.Add($title)
        $sub=New-Object System.Windows.Controls.TextBlock; $sub.Text=('{0}  ·  {1}' -f (Format-ShoySize $app.Size),$(if($app.Publisher){$app.Publisher}else{'Publisher unknown'})); $sub.FontSize=11; $sub.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty,'Txt3'); [void]$st.Children.Add($sub)
        if($app.Suggestion){$hint=New-Object System.Windows.Controls.TextBlock; $hint.Text=$app.Suggestion; $hint.FontSize=10; $hint.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty,'Acc3'); [void]$st.Children.Add($hint)}
        [void]$grid.Children.Add($st)
        $btn=New-Object System.Windows.Controls.Button; $btn.Content='Uninstall'; $btn.Style=$script:Window.FindResource('Ghost'); $btn.Margin='12,0,0,0'; $btn.VerticalAlignment='Center'; $btn.Tag=$app; $btn.Add_Click({ $sender=$args[0]; Invoke-ShoyAppUninstall $sender.Tag }.GetNewClosure()); [System.Windows.Controls.Grid]::SetColumn($btn,1); [void]$grid.Children.Add($btn)
        $border.Child=$grid; [void]$hostPanel.Children.Add($border)
    }
    if($apps.Count -eq 0){New-ShoyStorageLabel $hostPanel 'No matching applications found.' 12 'Txt3'}
}

# ---------------------------------------------------------------------------
#  Live helpers: timer hold, standby cleaner, smart background debloat,
#  aggressive Game Boost, before/after report
# ---------------------------------------------------------------------------
$script:BgNativeSrc = @'
using System;
using System.Runtime.InteropServices;
public static class ShoyBg {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("psapi.dll")] static extern bool EmptyWorkingSet(IntPtr h);
    [StructLayout(LayoutKind.Sequential)] struct PPT { public uint Version; public uint ControlMask; public uint StateMask; }
    [DllImport("kernel32.dll")] static extern bool SetProcessInformation(IntPtr h, int cls, ref PPT info, int size);
    [DllImport("ntdll.dll")] static extern int NtQuerySystemInformation(int cls, IntPtr buf, int len, out int ret);
    public static int ForegroundPid() { uint pid; GetWindowThreadProcessId(GetForegroundWindow(), out pid); return (int)pid; }
    public static bool Trim(IntPtr h) { return EmptyWorkingSet(h); }
    public static bool Eco(IntPtr h, bool on) { PPT p = new PPT(); p.Version = 1; p.ControlMask = 1; p.StateMask = on ? 1u : 0u; return SetProcessInformation(h, 4, ref p, 12); }
    public static double FreeMb() {
        IntPtr buf = Marshal.AllocHGlobal(256);
        try {
            int ret;
            int r = NtQuerySystemInformation(80, buf, 256, out ret);
            if (r != 0) return -1;
            long zero = Marshal.ReadInt64(buf, 0);
            long free = Marshal.ReadInt64(buf, 8);
            return (zero + free) * 4096.0 / 1048576.0;
        } finally { Marshal.FreeHGlobal(buf); }
    }
}
public static class ShoyBench {
    public static double[] Run(int seconds) {
        long freq = System.Diagnostics.Stopwatch.Frequency;
        System.Diagnostics.Stopwatch sw = System.Diagnostics.Stopwatch.StartNew();
        System.Collections.Generic.List<double> frames = new System.Collections.Generic.List<double>();
        System.Collections.Generic.List<double> sleeps = new System.Collections.Generic.List<double>();
        double sink = 1.0;
        long end = freq * seconds;
        long prev = sw.ElapsedTicks;
        while (sw.ElapsedTicks < end) {
            for (int i = 1; i < 6000; i++) { sink += Math.Sqrt(i * 1.0001) * Math.Sin(sink * 0.0001 + i); }
            long s0 = sw.ElapsedTicks;
            System.Threading.Thread.Sleep(1);
            long s1 = sw.ElapsedTicks;
            sleeps.Add((s1 - s0) * 1000.0 / freq);
            long now = sw.ElapsedTicks;
            frames.Add((now - prev) * 1000.0 / freq);
            prev = now;
        }
        frames.Sort(); sleeps.Sort();
        int n = frames.Count;
        if (n < 10) return new double[] { 0, 0, 0, 0, 0, n, sink };
        double sum = 0;
        for (int i = 0; i < n; i++) sum += frames[i];
        double avgMs = sum / n;
        int k = Math.Max(1, n / 100);
        double worst = 0;
        for (int i = n - k; i < n; i++) worst += frames[i];
        worst /= k;
        double sAvg = 0;
        for (int i = 0; i < sleeps.Count; i++) sAvg += sleeps[i];
        sAvg /= sleeps.Count;
        int pi = (int)(sleeps.Count * 0.99);
        if (pi >= sleeps.Count) pi = sleeps.Count - 1;
        return new double[] { 1000.0 / avgMs, 1000.0 / worst, sAvg, sleeps[pi], frames[n - 1], n, sink };
    }
}
'@

function Initialize-BgNative {
    if (('ShoyBg' -as [type]) -and ('ShoyBench' -as [type])) { return $true }
    try { Add-Type -TypeDefinition $script:BgNativeSrc -ErrorAction Stop; return $true } catch { return $false }
}

# ----- 0.5 ms timer held while shoy is open -----
function Set-TimerHold {
    param([bool]$On)
    if (-not (Test-SysOk)) { Write-Log 'Timer resolution is not available on this PC'; return }
    if ($On) {
        try { Write-Log ('[OK] Timer resolution -> {0:N2} ms (held while shoy is open)' -f [ShoySys]::SetTimer(0.5)) } catch { }
    } elseif (-not $script:BoostOn) {
        try { [ShoySys]::ReleaseTimer(); Write-Log '[OK] Timer resolution released' } catch { }
    }
}

# ----- standby list cleaner -----
$script:StbLast = [datetime]::MinValue
$script:StandbyMinFreeMb = 1024
function Invoke-StandbyTick {
    if (-not $script:Settings.standby) { return }
    if (((Get-Date) - $script:StbLast).TotalSeconds -lt 30) { return }
    if (-not (Initialize-BgNative)) { return }
    $free = [ShoyBg]::FreeMb()
    if (($free -lt 0) -or ($free -ge $script:StandbyMinFreeMb)) { return }
    if (-not (Initialize-MemTool)) { return }
    $r = [ShoyMem]::PurgeStandby()
    $script:StbLast = Get-Date
    if ($r -eq 'ok') { Write-Log ('[OK] Standby list cleared (free RAM {0:N0} MB -> {1:N0} MB)' -f $free, [ShoyBg]::FreeMb()) }
    else { Write-Log ('Standby cleaner: ' + $r) }
}

# ----- smart background debloat -----
$script:SbgSince = @{}
$script:SbgDone  = @{}
function Invoke-SmartBgTick {
    if (-not $script:Settings.smartbg) { return }
    if (-not (Initialize-BgNative)) { return }
    $fgPid = [ShoyBg]::ForegroundPid()
    $fgName = ''
    try { $fgName = ([System.Diagnostics.Process]::GetProcessById($fgPid)).ProcessName.ToLower() } catch { }
    $now = Get-Date
    $alive = @{}
    foreach ($p in @(Get-Process -Name 'chrome', 'msedge', 'spotify' -ErrorAction SilentlyContinue)) {
        $id = [int]$p.Id
        $alive[$id] = $true
        $name = ([string]$p.ProcessName).ToLower()
        if ($name -eq $fgName) {
            $script:SbgSince.Remove($id)
            if ($script:SbgDone.ContainsKey($id)) {
                try { $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::Normal; [void][ShoyBg]::Eco($p.Handle, $false) } catch { }
                $script:SbgDone.Remove($id)
                Write-Log ('[OK] ' + $name + ' is in front again: priority and efficiency mode restored')
            }
            continue
        }
        if ($script:SbgDone.ContainsKey($id)) { continue }
        if (-not $script:SbgSince.ContainsKey($id)) { $script:SbgSince[$id] = $now; continue }
        if (($now - $script:SbgSince[$id]).TotalSeconds -lt 30) { continue }
        try {
            $before = [double]$p.WorkingSet64 / 1MB
            $p.PriorityClass = [System.Diagnostics.ProcessPriorityClass]::BelowNormal
            [void][ShoyBg]::Eco($p.Handle, $true)
            [void][ShoyBg]::Trim($p.Handle)
            $script:SbgDone[$id] = $true
            Write-Log ('[OK] Background: {0} (pid {1}) -> below normal priority, EcoQoS, RAM trimmed ({2:N0} MB before)' -f $name, $id, $before)
        } catch { }
    }
    foreach ($k in @($script:SbgSince.Keys)) { if (-not $alive.ContainsKey([int]$k)) { $script:SbgSince.Remove($k) } }
    foreach ($k in @($script:SbgDone.Keys)) { if (-not $alive.ContainsKey([int]$k)) { $script:SbgDone.Remove($k) } }
}

# ----- aggressive Game Boost: strict keep list, curated kill list -----
$script:AggrDone   = $false
$script:AggrKilled = @()
$script:CloseableRx = '^(chrome|msedge|msedgewebview2|firefox|brave|opera|vivaldi|steamwebhelper|epicwebhelper|onedrive|teams|ms-teams|icue|icuedevicepluginhost|armourycrate.*|armoury.*|asus.*|lghub.*|razer.*|rz.*|synapse.*|rgbfusion|signalrgb|spotify|skype.*|telegram|whatsapp|slack|zoom|dropbox|googledrivefs|ccxprocess|adobe.*|jusched|googleupdate|microsoftedgeupdate|.*updater|phoneexperiencehost|yourphone.*|widgets|wallpaper32|wallpaper64|webex.*|notion|figma.*)$'

function Invoke-AggressiveCore {
    param([string[]]$Games)
    $keep = '^(system|idle|registry|memcompression|smss|csrss|wininit|winlogon|services|lsass|lsaiso|svchost|dwm|explorer|fontdrvhost|sihost|taskhostw|ctfmon|runtimebroker|searchhost|searchindexer|startmenuexperiencehost|shellexperiencehost|textinputhost|conhost|audiodg|wudfhost|dllhost|applicationframehost|lockapp|securityhealth.*|msmpeng|nissrv|smartscreen|powershell|pwsh|cmd|discord|vgc|vgtray|easyanticheat.*|eac.*|beservice|beclient|battleye.*|faceit.*|esea.*|xigncode.*|gameguard.*|npggnt.*|equ8.*|steam|steamservice|epicgameslauncher|battle\.net|eadesktop|origin|upc|ubisoftconnect|galaxyclient|riotclient.*|leagueclient.*|nv.*|nvidia.*|amd.*|radeon.*|rtk.*|realtek.*|nahimic.*|igfx.*|intel.*|obs.*|streamlabs.*|medal.*|xsplit.*|ts3client.*|teamspeak.*|mumble|msiafterburner|rtss|hwinfo.*|vrserver|vrmonitor|vrcompositor|ovrserver.*|oculus.*|openvpn.*|wireguard.*|nordvpn.*|protonvpn.*|mullvad.*|expressvpn.*|avast.*|avg.*|kaspersky.*|bdagent|bitdefender.*|eset.*|norton.*|mcafee.*|mbam.*|sophos.*)$'
    $kill = $script:CloseableRx
    $userKill = @(); $userKeep = @()
    try { if (Test-Path -LiteralPath ($script:Root + '\boost_kill.txt')) { $userKill = @(Get-Content -LiteralPath ($script:Root + '\boost_kill.txt') | ForEach-Object { ([string]$_).Trim().ToLower() -replace '\.exe$', '' } | Where-Object { $_ -and (-not $_.StartsWith('#')) }) } } catch { }
    try { if (Test-Path -LiteralPath ($script:Root + '\boost_keep.txt')) { $userKeep = @(Get-Content -LiteralPath ($script:Root + '\boost_keep.txt') | ForEach-Object { ([string]$_).Trim().ToLower() -replace '\.exe$', '' } | Where-Object { $_ -and (-not $_.StartsWith('#')) }) } } catch { }
    $killed = New-Object System.Collections.ArrayList
    $win = [string]$env:SystemRoot
    foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
        $n = ([string]$p.ProcessName).ToLower()
        if (($p.Id -eq $PID) -or ($p.SessionId -eq 0)) { continue }
        $isGame = $false
        foreach ($g in $Games) { if ($n -like ([string]$g).ToLower()) { $isGame = $true } }
        if ($isGame) { continue }
        if ($userKeep -contains $n) { continue }
        $wanted = ($userKill -contains $n)
        if (-not $wanted) {
            if ($n -match $keep) { continue }
            if ($n -notmatch $kill) { continue }
        }
        $path = ''
        try { $path = [string]$p.Path } catch { }
        if ($path -and $path.StartsWith($win, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
        $mb = 0; $th = 0
        try { $mb = [int]($p.WorkingSet64 / 1MB); $th = [int]$p.Threads.Count } catch { }
        try {
            $p.Kill()
            [void]$killed.Add(@{ Name = [string]$p.ProcessName; Path = $path; Mb = $mb; Threads = $th })
            Write-Log ('[KILLED] {0}.exe ({1} MB RAM, {2} threads saved)' -f $p.ProcessName, $mb, $th)
        } catch { }
    }
    return ,$killed
}

function Invoke-AggressiveBoost {
    param([string[]]$Games)
    $before = Get-ProcCount
    Write-Log ('Aggressive Game Boost: closing launcher helpers, browsers, RGB and cloud apps for ' + ($Games -join ', '))
    $res = @()
    try { $res = @(Invoke-BgFn 'Invoke-AggressiveCore' @(,[string[]]$Games)) } catch { Write-Log ('Aggressive Game Boost failed: ' + $_.Exception.Message) }
    $list = @()
    if ($res.Count -gt 0) { $list = @($res[0]) }
    $script:AggrKilled = $list
    $mb = 0; $th = 0
    foreach ($k in $list) { $mb += [int]$k.Mb; $th += [int]$k.Threads }
    Write-Log ('Aggressive Game Boost: {0} programs closed, about {1} MB RAM and {2} threads freed. Processes {3} -> {4}' -f $list.Count, $mb, $th, $before, (Get-ProcCount))
}

function Restore-AggressiveBoost {
    $skip = '^(chrome|msedge|msedgewebview2|firefox|brave|opera|vivaldi|googleupdate|microsoftedgeupdate)$|updater$'
    $seen = @{}
    foreach ($k in @($script:AggrKilled)) {
        $path = [string]$k.Path
        if ((-not $path) -or $seen.ContainsKey($path) -or (-not (Test-Path -LiteralPath $path))) { continue }
        if (([string]$k.Name).ToLower() -match $skip) { continue }
        $seen[$path] = $true
        try { Start-Process -FilePath $path -WindowStyle Minimized; Write-Log ('[RESTORED] ' + [string]$k.Name) } catch { }
    }
    $script:AggrKilled = @()
}

# ----- before / after report -----
function Get-SystemSnapshot {
    [void](Initialize-BgNative)
    $p = @(Get-Process -ErrorAction SilentlyContinue)
    $thr = 0
    foreach ($x in $p) { try { $thr += $x.Threads.Count } catch { } }
    $avail = -1.0
    try { $m = [ShoyPerf]::Mem(); $avail = [Math]::Round(($m[0] - $m[1]) * 1024.0) } catch { }
    $free = -1.0
    try { $free = [Math]::Round([ShoyBg]::FreeMb()) } catch { }
    $dpc = -1.0
    try {
        $pc = New-Object System.Diagnostics.PerformanceCounter('Processor', '% DPC Time', '_Total')
        [void]$pc.NextValue()
        Start-Sleep -Milliseconds 1200
        $dpc = [Math]::Round([double]$pc.NextValue(), 2)
        $pc.Dispose()
    } catch { }
    $tm = -1.0
    try { $tm = [Math]::Round(([ShoySys]::Timer())[2], 2) } catch { }
    $b = [ShoyBench]::Run(10)
    return @{
        Time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); Procs = $p.Count; Threads = $thr; AvailMb = $avail; FreeMb = $free; Dpc = $dpc; TimerMs = $tm
        Fps = [Math]::Round($b[0], 1); Low1 = [Math]::Round($b[1], 1); SleepAvg = [Math]::Round($b[2], 2); SleepP99 = [Math]::Round($b[3], 2); MaxFrame = [Math]::Round($b[4], 2)
    }
}

function Read-ReportFile {
    param([string]$Name)
    try {
        $f = Join-Path $script:Root $Name
        if (Test-Path -LiteralPath $f) { return (Get-Content -LiteralPath $f -Raw | ConvertFrom-Json) }
    } catch { }
    return $null
}

function Show-Report {
    $b = Read-ReportFile 'report_before.json'
    $a = Read-ReportFile 'report_after.json'
    $rows = @(
        @('Processes', 'Procs', '{0:N0}', $false), @('Threads', 'Threads', '{0:N0}', $false),
        @('Available RAM (MB)', 'AvailMb', '{0:N0}', $true), @('Free RAM list (MB)', 'FreeMb', '{0:N0}', $true),
        @('DPC time (%)', 'Dpc', '{0:N2}', $false), @('Timer resolution (ms)', 'TimerMs', '{0:N2}', $false),
        @('Synthetic avg FPS', 'Fps', '{0:N1}', $true), @('Synthetic 1% low FPS', 'Low1', '{0:N1}', $true),
        @('Sleep(1) average (ms)', 'SleepAvg', '{0:N2}', $false), @('Sleep(1) 99th pct (ms)', 'SleepP99', '{0:N2}', $false),
        @('Worst frame (ms)', 'MaxFrame', '{0:N2}', $false)
    )
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine(('{0,-26}{1,12}{2,12}{3,12}' -f '', 'before', 'after', 'change'))
    foreach ($r in $rows) {
        $bv = $null; $av = $null
        if ($b) { $bv = $b.($r[1]) }
        if ($a) { $av = $a.($r[1]) }
        $bs = '-'; $as = '-'; $ds = ''
        if ($null -ne $bv) { $bs = ($r[2] -f [double]$bv) }
        if ($null -ne $av) { $as = ($r[2] -f [double]$av) }
        if (($null -ne $bv) -and ($null -ne $av)) { $d = [double]$av - [double]$bv; $ds = ('{0:+0.##;-0.##;0}' -f $d) }
        [void]$sb.AppendLine(('{0,-26}{1,12}{2,12}{3,12}' -f $r[0], $bs, $as, $ds))
    }
    [void]$sb.AppendLine('')
    if ($b) { [void]$sb.AppendLine('before: ' + [string]$b.Time) }
    if ($a) { [void]$sb.AppendLine('after:  ' + [string]$a.Time) }
    [void]$sb.AppendLine('Synthetic FPS = a CPU frame loop with a 1 ms wait, not a game. Sleep(1) shows how precise the Windows timer is.')
    [void]$sb.AppendLine('DPC time is the share of CPU spent in driver interrupts. Real DPC latency in microseconds needs LatencyMon.')
    $script:ReportText = $sb.ToString()
    (Get-Ui 'TxtReport').Text = $script:ReportText
}

function Invoke-ReportSnapshot {
    param([string]$Which)
    if ($script:Busy) { return }
    $script:Busy = $true
    Start-BusyBar
    try {
        [void](Test-SysOk)
        [void](Initialize-BgNative)
        Write-Log ('Taking the ' + $Which + ' snapshot (about 12 seconds) ...')
        (Get-Ui 'TxtReport').Text = 'Measuring for about 12 seconds. Keep other programs idle for a clean result.'
        $r = @(Invoke-BgFn 'Get-SystemSnapshot')
        if ($r.Count -gt 0) {
            $snap = [pscustomobject]$r[$r.Count - 1]
            ($snap | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $script:Root ('report_' + $Which + '.json')) -Encoding UTF8
            Write-Log ('[OK] {0} snapshot saved: {1} processes, {2} threads, {3} MB RAM available, 1% low {4}' -f $Which, $snap.Procs, $snap.Threads, $snap.AvailMb, $snap.Low1)
        }
        Show-Report
    } catch {
        Write-Log ('Snapshot failed: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
}

function Set-LiveOption {
    param([string]$Key, [bool]$On)
    if (($Key -eq 'aggr') -and $On) {
        $msg = "Turn on the aggressive Game Boost?`r`n`r`nWhile Game Boost is on and a game runs, shoy closes browsers (Chrome, Edge, Firefox ...), Steam/Epic web helpers, RGB software (iCUE, Armoury Crate, Synapse, G HUB), OneDrive, Teams, Spotify, updaters and similar helpers. Windows, GPU/audio drivers, anti-cheat, the game and Discord are never touched.`r`n`r`nUnsaved work in the closed programs is lost. Closed helpers (not browsers) are started again when the game ends.`r`n`r`nAdd your own names to boost_kill.txt or boost_keep.txt in " + $script:Root + '.'
        $ans = [System.Windows.MessageBox]::Show($msg, 'shoy - aggressive Game Boost', 'YesNo', 'Warning')
        if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { (Get-Ui 'ChkAggr').IsChecked = $false; return }
    }
    $script:Settings[$Key] = $On
    Save-Settings
    switch ($Key) {
        'timer'   { Set-TimerHold $On }
        'standby' { if ($On) { $script:StbTimer.Start() } else { $script:StbTimer.Stop() } }
        'smartbg' { if ($On) { $script:SbgTimer.Start() } else { $script:SbgTimer.Stop() } }
    }
}

# ---------------------------------------------------------------------------
#  shoy 7: profiles, snapshot, live process tracker and gap analysis
# ---------------------------------------------------------------------------
$script:ProcBase = $null
$script:ProfileDefs = [ordered]@{
    balanced = @{
        Title = 'Balanced Performance'; Goal = 'about 110-130 processes'; Target = 120; Kill = $false
        Ids = @('telemetry', 'activity', 'consumer', 'wer', 'gamedvr', 'gamemode', 'mmcss', 'timer', 'input', 'usbpower', 'hags', 'windowedopt', 'plan', 'svcsafe', 'tasks', 'bgapps', 'widgets', 'copilot', 'searchlean', 'startup', 'ntfsatime', 'svchost')
        Loses = @('Telemetry, activity history and error reporting', 'Suggested apps and ads', 'Game Bar recording', 'Widgets, Copilot and Recall', 'Background apps and telemetry tasks', 'Autostart of OneDrive, Teams and similar')
        Keeps = 'Audio, Wi-Fi/LAN, Bluetooth, Windows Update, Store and anti-cheat keep working.'
    }
    competitive = @{
        Title = 'Competitive / Ultra-Low'; Goal = 'about 80 processes'; Target = 80; Kill = $true
        Ids = @('telemetry', 'activity', 'consumer', 'wer', 'gamedvr', 'location', 'storage', 'gamemode', 'mmcss', 'timer', 'input', 'usbpower', 'hags', 'windowedopt', 'plan', 'coreparking', 'pwrthrottle', 'sysmain', 'svcsafe', 'svcextra', 'svcultra', 'svcvendor', 'tasks', 'taskswild', 'bgapps', 'rmapps', 'bloat', 'widgets', 'copilot', 'edge', 'browserprocs', 'onedrive', 'toasts', 'searchlean', 'startup', 'ntfsatime', 'ndu', 'faststart', 'svchost')
        Loses = @('Printing and scanner services', 'Biometrics / Windows Hello fingerprint services', 'Xbox and Store background services', 'Windows Search indexing', 'Telemetry, diagnostics and error reporting', 'OneDrive sync and Widgets, Copilot, Recall', 'Preinstalled and background apps', 'Updater and vendor helper services', 'Browser background processes', 'SysMain / Prefetch and notifications', 'Location and Storage Sense')
        Keeps = 'Protected on purpose: Windows core, audio, network, GPU drivers, Defender, Windows Update and every anti-cheat (Vanguard, EAC, BattlEye, FACEIT).'
    }
    laptop = @{
        Title = 'Laptop Performance (AC)'; Goal = 'about 100-120 processes'; Target = 110; Kill = $false
        Ids = @('telemetry', 'activity', 'consumer', 'wer', 'gamedvr', 'gamemode', 'mmcss', 'timer', 'input', 'usbpower', 'hags', 'windowedopt', 'plan', 'svcsafe', 'tasks', 'bgapps', 'widgets', 'copilot', 'searchlean', 'startup', 'ntfsatime')
        Loses = @('Telemetry, activity history and error reporting', 'Game Bar recording', 'Widgets, Copilot and Recall', 'Background apps and telemetry tasks', 'USB and Bluetooth power saving (a little battery)')
        Keeps = 'No core parking or power throttling changes, no aggressive service cuts: the laptop keeps its thermal and power limits. Use it plugged in.'
    }
}

function Get-OnAcPower {
    try { Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop; return ([System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -ne [System.Windows.Forms.PowerLineStatus]::Offline) } catch { return $true }
}

function Get-AntiCheatState {
    $found = New-Object System.Collections.ArrayList
    try {
        foreach ($s in @(Get-Service -ErrorAction Stop)) {
            if (([string]$s.Name -match '^(vgc|vgk|EasyAntiCheat.*|BEService.*|FACEIT.*|ESEA.*|xhunter.*|npggsvc)$') -and ($s.Status -eq 'Running')) { [void]$found.Add([string]$s.Name) }
        }
    } catch { }
    try {
        foreach ($p in @(Get-Process -ErrorAction SilentlyContinue)) {
            if ([string]$p.ProcessName -match '^(vgtray|EasyAntiCheat.*|EACLauncher|BEService|BEClient.*|FACEIT.*)$') { [void]$found.Add([string]$p.ProcessName) }
        }
    } catch { }
    return @($found | Select-Object -Unique)
}

function Get-ProcGroupOf {
    param([string]$Name, [string]$Path)
    $n = $Name.ToLower()
    if ($n -match '^(vgc|vgtray|vgk|easyanticheat.*|eac.*|beservice|beclient.*|battleye.*|faceit.*|esea.*|xigncode.*|gameguard.*|npggnt.*|equ8.*)$') { return 'Anti-cheat' }
    if ($n -match '^(system|idle|registry|memcompression|smss|csrss|wininit|winlogon|services|lsass|lsaiso|svchost|dwm|explorer|fontdrvhost|sihost|taskhostw|ctfmon|runtimebroker|conhost|audiodg|dllhost|wudfhost|searchhost|searchindexer|startmenuexperiencehost|shellexperiencehost|textinputhost|securityhealthsystray|securityhealthservice|msmpeng|nissrv|smartscreen|spoolsv|wmiprvse|lsm|tiworker|trustedinstaller|sppsvc|usocoreworker|applicationframehost|lockapp|backgroundtaskhost|systemsettings|taskmgr|dashost|unsecapp|sgrmbroker|powershell|pwsh)$') { return 'System / Kernel' }
    if ($Path -and $env:SystemRoot -and $Path.StartsWith([string]$env:SystemRoot, [System.StringComparison]::OrdinalIgnoreCase)) { return 'System / Kernel' }
    if ($n -match '^(nv.*|nvidia.*|amd.*|radeon.*|rtk.*|realtek.*|nahimic.*|igfx.*|intel.*|logi.*|lghub.*|razer.*|rz.*|corsair.*|icue.*|asus.*|armoury.*|msi.*|steelseries.*|nzxt.*|wacom.*|elan.*|synaptics.*|ibtsiva|dtshd.*|waves.*|dolby.*|killer.*|rivet.*)$') { return 'Driver / Hardware' }
    return 'User / Other'
}

# One honest reason per process: why it still runs and whether shoy leaves it alone on purpose.
# Returns @(kind, text). kinds: core, shell, protected, service, hardware, closeable, user
function Get-ProcWhy {
    param([string]$Name, [string]$Group)
    $n = $Name.ToLower()
    if ($Group -eq 'Anti-cheat') { return @('protected', 'Anti-cheat. Protected on purpose: touching it can stop games from starting or risk a ban.') }
    if ($n -match '^(system|idle|registry|memcompression)$') { return @('core', 'Part of the Windows kernel. It cannot be ended.') }
    if ($n -match '^(smss|csrss|wininit|winlogon|services|lsass|lsaiso|lsm|sgrmbroker)$') { return @('core', 'Windows core for sign-in and sessions. Ending it logs you out or blue-screens the PC.') }
    if ($n -eq 'svchost') { return @('service', 'Windows service hosts. Every one carries services that audio, network, Update, Defender or sign-in need. Fewer after svchost grouping and a restart.') }
    if ($n -eq 'dwm') { return @('shell', 'Desktop compositor. It draws every window and your game. It cannot be removed.') }
    if ($n -eq 'explorer') { return @('shell', 'Taskbar and Start menu. Ending it removes the desktop until it restarts.') }
    if ($n -match '^(fontdrvhost|sihost|taskhostw|ctfmon|runtimebroker|textinputhost|startmenuexperiencehost|shellexperiencehost|searchhost|applicationframehost|lockapp|backgroundtaskhost|systemsettings)$') { return @('shell', 'Part of the Windows shell (Start, input method, tray, notifications). The desktop needs it.') }
    if ($n -eq 'audiodg') { return @('protected', 'Windows audio engine. Protected on purpose: no sound without it.') }
    if ($n -match '^(msmpeg|msmpeng|nissrv|securityhealthservice|securityhealthsystray|smartscreen)$') { return @('protected', 'Windows Defender. Protected on purpose: shoy never switches off your antivirus.') }
    if ($n -match '^(searchindexer|searchprotocolhost|searchfilterhost)$') { return @('service', 'Windows Search indexer. The Competitive profile stops it, Balanced keeps it.') }
    if ($n -eq 'spoolsv') { return @('service', 'Print spooler. The Competitive profile stops it, Balanced keeps printing.') }
    if ($n -match '^(wmiprvse|wmiapsrv)$') { return @('service', 'Windows management (WMI). It starts when a tool asks about your hardware, shoy included, and ends when idle.') }
    if ($n -match '^(tiworker|trustedinstaller|usocoreworker|sppsvc)$') { return @('service', 'Windows Update and licensing. Protected on purpose: shoy does not block security updates.') }
    if ($n -match '^(wudfhost|dllhost|conhost|dashost|unsecapp)$') { return @('service', 'Host process for drivers, COM objects or console windows. It stays while something uses it.') }
    if ($n -match '^(powershell|pwsh)$') { return @('core', 'This is shoy itself (or another PowerShell window).') }
    if ($Group -eq 'Driver / Hardware') { return @('hardware', 'Driver or hardware helper (graphics, audio, mouse, keyboard, RGB). Needed for its control panel or overlay. shoy leaves drivers alone.') }
    if ($n -match $script:CloseableRx) { return @('closeable', 'Helper or launcher you can close before gaming. Game Boost ends it for you.') }
    if ($Group -eq 'System / Kernel') { return @('core', 'Part of Windows (it lives in the Windows folder). Not touched.') }
    return @('user', 'A program or launcher you started or installed. Close it yourself if you do not need it.')
}

function Get-ProcGapReport {
    param([int]$BaseProcs = 0, [int]$BaseThreads = 0, [int]$Goal = 80)
    $all = @(Get-Process -ErrorAction SilentlyContinue)
    $thr = 0; $hnd = 0; $ram = 0.0
    $groups = [ordered]@{ 'System / Kernel' = @{}; 'Driver / Hardware' = @{}; 'Anti-cheat' = @{}; 'User / Other' = @{} }
    $kinds = @{ core = 0; shell = 0; protected = 0; service = 0; hardware = 0; closeable = 0; user = 0 }
    foreach ($p in $all) {
        try { $thr += $p.Threads.Count; $hnd += $p.HandleCount; $ram += [double]$p.WorkingSet64 } catch { }
        $path = ''
        try { $path = [string]$p.Path } catch { }
        $g = Get-ProcGroupOf ([string]$p.ProcessName) $path
        $n = [string]$p.ProcessName
        $w = Get-ProcWhy $n $g
        $kinds[[string]$w[0]]++
        if (-not $groups[$g].ContainsKey($n)) { $groups[$g][$n] = @{ N = 0; Mb = 0.0; Kind = [string]$w[0]; Why = [string]$w[1] } }
        $groups[$g][$n].N++
        try { $groups[$g][$n].Mb += [double]$p.WorkingSet64 / 1MB } catch { }
    }
    $n = $all.Count
    $sb = New-Object System.Text.StringBuilder
    $gapTxt = ''
    if ($n -gt $Goal) { $gapTxt = ('{0} to go' -f ($n - $Goal)) } else { $gapTxt = 'reached' }
    if ($BaseProcs -gt 0) { [void]$sb.AppendLine(('PROCESSES  start {0} -> now {1}  ({2:+0;-0;0})   goal {3}: {4}' -f $BaseProcs, $n, ($n - $BaseProcs), $Goal, $gapTxt)) }
    else { [void]$sb.AppendLine(('PROCESSES  now {0}   goal {1}: {2}' -f $n, $Goal, $gapTxt)) }
    if ($BaseThreads -gt 0) { [void]$sb.AppendLine(('THREADS    before {0} -> now {1}  ({2:+0;-0;0})' -f $BaseThreads, $thr, ($thr - $BaseThreads))) }
    else { [void]$sb.AppendLine(('THREADS    {0}' -f $thr)) }
    [void]$sb.AppendLine(('HANDLES    {0:N0}      RAM in use by processes {1:N1} GB' -f $hnd, ($ram / 1GB)))
    [void]$sb.AppendLine('')

    # why the rest still runs: counted by reason, then the realistic floor of this PC
    $userTotal = [int]$kinds['closeable'] + [int]$kinds['user']
    $floor = $n - $userTotal
    [void]$sb.AppendLine('WHY THE REST STILL RUNS')
    [void]$sb.AppendLine(('   {0,-58} {1,4}' -f 'Windows core and kernel (cannot be removed)', $kinds['core']))
    [void]$sb.AppendLine(('   {0,-58} {1,4}' -f 'Desktop and shell (needed to show anything)', $kinds['shell']))
    [void]$sb.AppendLine(('   {0,-58} {1,4}' -f 'Service hosts and Windows services (fewer after restart)', $kinds['service']))
    [void]$sb.AppendLine(('   {0,-58} {1,4}' -f 'Protected on purpose (audio, Defender, anti-cheat, Update)', $kinds['protected']))
    [void]$sb.AppendLine(('   {0,-58} {1,4}' -f 'Drivers and hardware helpers', $kinds['hardware']))
    [void]$sb.AppendLine(('   {0,-58} {1,4}' -f 'Helpers and launchers you can close', $kinds['closeable']))
    [void]$sb.AppendLine(('   {0,-58} {1,4}' -f 'Other programs of yours', $kinds['user']))
    if ($floor -gt $Goal) {
        [void]$sb.AppendLine(('FLOOR      Even with all your own programs closed, about {0} processes stay on this PC (Windows, drivers, protected parts).' -f $floor))
        [void]$sb.AppendLine(('           The goal of {0} is a target, not a promise: with this Windows build and these drivers it is out of reach.' -f $Goal))
    } else {
        [void]$sb.AppendLine(('FLOOR      With all your own programs closed about {0} processes remain. The goal of {1} is realistic on this PC.' -f $floor, $Goal))
    }
    [void]$sb.AppendLine('')

    $counts = @{}
    foreach ($g in $groups.Keys) {
        $cnt = 0
        foreach ($v in $groups[$g].Values) { $cnt += $v.N }
        $counts[$g] = $cnt
        [void]$sb.AppendLine(('{0}: {1} processes' -f $g.ToUpper(), $cnt))
        $top = @($groups[$g].GetEnumerator() | Sort-Object { $_.Value.N * 100000 + $_.Value.Mb } -Descending | Select-Object -First 7)
        foreach ($e in $top) {
            [void]$sb.AppendLine(('   {0,-30} x{1,-3} {2,7:N0} MB' -f $e.Key, $e.Value.N, $e.Value.Mb))
            [void]$sb.AppendLine(('        why it stays: {0}' -f $e.Value.Why))
        }
        [void]$sb.AppendLine('')
    }
    return @{ Count = $n; Threads = $thr; Handles = $hnd; Groups = $counts; Floor = $floor; Text = $sb.ToString() }
}

function Update-ProcInfo {
    $bp = 0; $bt = 0
    if ($script:ProcBase) { $bp = [int]$script:ProcBase.Procs; $bt = [int]$script:ProcBase.Threads }
    $r = $null
    try { $rr = @(Invoke-BgFn 'Get-ProcGapReport' @($bp, $bt, [int]$script:ProcessTarget)); if ($rr.Count -gt 0) { $r = $rr[$rr.Count - 1] } } catch { }
    if (-not $r) { return }
    $script:LastGap = $r
    if (-not $script:ProcBase) { $script:ProcBase = @{ Procs = [int]$r.Count; Threads = [int]$r.Threads; Time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') } }
    elseif ([int]$script:ProcBase.Threads -le 0) { $script:ProcBase.Threads = [int]$r.Threads }
    $left = [int]$r.Count - [int]$script:ProcessTarget
    $gap = if ($left -gt 0) { ('{0} to go' -f $left) } else { 'goal reached' }
    (Get-Ui 'TxtProcCount').Text = ('{0} processes · {1:N0} threads · {2:N0} handles   (goal {3}: {4})' -f $r.Count, $r.Threads, $r.Handles, $script:ProcessTarget, $gap)
    Set-BarValue (Get-Ui 'ProcBar') ([Math]::Min([int]$r.Count, 250))
    (Get-Ui 'TxtProcList').Text = [string]$r.Text
}

function New-ShoySnapshotCore {
    param([string]$Dir)
    New-Item -ItemType Directory -Path $Dir -Force | Out-Null
    $rows = New-Object System.Collections.ArrayList
    foreach ($k in @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services' -ErrorAction SilentlyContinue)) {
        try {
            $p = Get-ItemProperty -LiteralPath $k.PSPath -ErrorAction Stop
            if ($null -ne $p.Start) { [void]$rows.Add([pscustomobject]@{ Name = [string]$k.PSChildName; Start = [int]$p.Start; Delayed = [int]$p.DelayedAutostart }) }
        } catch { }
    }
    $rows | Export-Csv -LiteralPath (Join-Path $Dir 'services.csv') -NoTypeInformation -Encoding UTF8
    try { Get-ScheduledTask -ErrorAction Stop | Select-Object TaskPath, TaskName, @{ n = 'State'; e = { [string]$_.State } } | Export-Csv -LiteralPath (Join-Path $Dir 'tasks.csv') -NoTypeInformation -Encoding UTF8 } catch { }
    try {
        $plan = (& powercfg.exe /getactivescheme) -join ' '
        Set-Content -LiteralPath (Join-Path $Dir 'powerplan.txt') -Value $plan -Encoding UTF8
        & powercfg.exe /export (Join-Path $Dir 'powerplan.pow') SCHEME_CURRENT 2>$null | Out-Null
    } catch { }
    $keys = [ordered]@{
        run_hkcu = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run'; run_hklm = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Run'
        mouse = 'HKCU\Control Panel\Mouse'; keyboard = 'HKCU\Control Panel\Keyboard'
        memory = 'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Memory Management'; kernel = 'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\kernel'
        priority = 'HKLM\SYSTEM\CurrentControlSet\Control\PriorityControl'; sysprofile = 'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
        graphics = 'HKLM\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'; gamebar = 'HKCU\Software\Microsoft\GameBar'; gameconfig = 'HKCU\System\GameConfigStore'
        tcpip = 'HKLM\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters'; mouclass = 'HKLM\SYSTEM\CurrentControlSet\Services\mouclass\Parameters'; kbdclass = 'HKLM\SYSTEM\CurrentControlSet\Services\kbdclass\Parameters'
        datacollection = 'HKLM\SOFTWARE\Policies\Microsoft\Windows\DataCollection'; contentdelivery = 'HKCU\Software\Microsoft\Windows\CurrentVersion\ContentDeliveryManager'
        bgapps = 'HKCU\Software\Microsoft\Windows\CurrentVersion\BackgroundAccessApplications'; power = 'HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
    }
    foreach ($k in $keys.Keys) { & reg.exe export $keys[$k] (Join-Path $Dir ($k + '.reg')) /y 2>$null | Out-Null }
    $all = @(Get-Process -ErrorAction SilentlyContinue)
    $thr = 0; $hnd = 0
    foreach ($p in $all) { try { $thr += $p.Threads.Count; $hnd += $p.HandleCount } catch { } }
    $ram = 0
    try { $m = [ShoyPerf]::Mem(); $ram = [Math]::Round($m[1] * 1024) } catch { }
    $base = @{ Time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); Procs = $all.Count; Threads = $thr; Handles = $hnd; RamUsedMb = $ram; Services = $rows.Count }
    ($base | ConvertTo-Json) | Set-Content -LiteralPath (Join-Path $Dir 'baseline.json') -Encoding UTF8
    return $base
}

function New-ShoySnapshot {
    $dir = Join-Path $script:SnapDir ('snapshot_' + (Get-Date -Format 'yyyyMMdd_HHmmss'))
    Write-Log ('Snapshot: saving services, tasks, power plan, autostarts and registry keys to ' + $dir + ' ...')
    $base = $null
    try { $r = @(Invoke-BgFn 'New-ShoySnapshotCore' @($dir)); if ($r.Count -gt 0) { $base = $r[$r.Count - 1] } } catch { Write-Log ('   snapshot problem: ' + $_.Exception.Message) }
    if ($base) {
        $script:ProcBase = @{ Procs = [int]$base.Procs; Threads = [int]$base.Threads; Time = [string]$base.Time }
        Write-Log ('[OK] Snapshot saved: {0} processes, {1} threads, {2} handles, {3} service start types' -f $base.Procs, $base.Threads, $base.Handles, $base.Services)
    }
    return $dir
}

# ---------------------------------------------------------------------------
#  Before / after moment after a profile (real numbers, not a score)
# ---------------------------------------------------------------------------
function Get-QuickMetrics {
    $all = @(Get-Process -ErrorAction SilentlyContinue)
    $thr = 0; $hnd = 0
    foreach ($p in $all) { try { $thr += $p.Threads.Count; $hnd += $p.HandleCount } catch { } }
    $ram = 0.0
    try { $m = [ShoyPerf]::Mem(); $ram = [Math]::Round([double]$m[1], 2) } catch { }
    return @{ Procs = $all.Count; Threads = $thr; Handles = $hnd; RamGb = $ram; Time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss') }
}

function Get-QuickMetricsSafe {
    try {
        $r = @(Invoke-BgFn 'Get-QuickMetrics')
        if ($r.Count -gt 0) { return $r[$r.Count - 1] }
    } catch { }
    try { return (Get-QuickMetrics) } catch { }
    return $null
}

$script:DeltaTimer = $null
$script:DeltaItems = @()
$script:DeltaWatch = $null

function Start-DeltaCount {
    param($Items)
    $script:DeltaItems = @($Items)
    $script:DeltaWatch = [System.Diagnostics.Stopwatch]::StartNew()
    if (-not $script:DeltaTimer) {
        $script:DeltaTimer = New-Object System.Windows.Threading.DispatcherTimer
        $script:DeltaTimer.Interval = [TimeSpan]::FromMilliseconds(30)
        $script:DeltaTimer.Add_Tick({
            $t = [Math]::Min(1.0, $script:DeltaWatch.Elapsed.TotalMilliseconds / 1300.0)
            $e = 1.0 - [Math]::Pow(1.0 - $t, 3)
            foreach ($it in $script:DeltaItems) {
                $v = [double]$it.From + ([double]$it.To - [double]$it.From) * $e
                try { (Get-Ui ([string]$it.Name)).Text = ([string]$it.Fmt -f $v) } catch { }
            }
            if ($t -ge 1.0) { $script:DeltaTimer.Stop() }
        })
    }
    $script:DeltaTimer.Stop()
    $script:DeltaTimer.Start()
}

function Show-ProfileDelta {
    param($Before, $After, [string]$Title, [string]$Phase)
    $card = Get-Ui 'CardDelta'
    if ((-not $card) -or (-not $Before) -or (-not $After)) { return }
    $card.Visibility = 'Visible'
    (Get-Ui 'TxtDeltaTitle').Text = ('{0}  -  {1}' -f $Phase.ToUpper(), $Title.ToUpper())
    $rows = @(
        @{ Key = 'Proc'; B = [double]$Before.Procs;   A = [double]$After.Procs;   Fmt = '{0:N0}'; Unit = '' },
        @{ Key = 'Thr';  B = [double]$Before.Threads; A = [double]$After.Threads; Fmt = '{0:N0}'; Unit = '' },
        @{ Key = 'Hnd';  B = [double]$Before.Handles; A = [double]$After.Handles; Fmt = '{0:N0}'; Unit = '' },
        @{ Key = 'Ram';  B = [double]$Before.RamGb;   A = [double]$After.RamGb;   Fmt = '{0:N1}'; Unit = ' GB' }
    )
    $items = @()
    foreach ($r in $rows) {
        $diff = $r.A - $r.B
        $now = Get-Ui ('Delta' + $r.Key + 'Now')
        $df = Get-Ui ('Delta' + $r.Key + 'Diff')
        $was = Get-Ui ('Delta' + $r.Key + 'Was')
        if ($was) { $was.Text = ('before ' + ($r.Fmt -f $r.B) + $r.Unit) }
        if ($df) {
            if ($r.Key -eq 'Ram') { $df.Text = (('{0:+0.0;-0.0;0.0}' -f $diff) + ' GB') } else { $df.Text = ('{0:+0;-0;0}' -f $diff) }
            if ($diff -lt 0) { $df.Foreground = New-Brush '#4ADE80' } elseif ($diff -gt 0) { $df.Foreground = New-Brush '#FBBF24' } else { $df.Foreground = $script:Window.FindResource('Txt3') }
        }
        if ($now) {
            if ($script:Settings.anim) { $now.Text = ($r.Fmt -f $r.B) } else { $now.Text = ($r.Fmt -f $r.A) }
        }
        $items += @{ Name = ('Delta' + $r.Key + 'Now'); From = $r.B; To = $r.A; Fmt = $r.Fmt }
    }
    $dp = [int]($Before.Procs - $After.Procs)
    $chip = Get-Ui 'TxtDeltaChip'
    if ($chip) { if ($dp -gt 0) { $chip.Text = ('{0} processes fewer' -f $dp) } else { $chip.Text = 'little change yet' } }
    $note = Get-Ui 'TxtDeltaNote'
    if ($note) {
        $msg = 'Measured live: processes, threads, handles, RAM in use. Not measured: input latency in milliseconds (that needs ETW or a kernel driver).'
        if ($Phase -ne 'After restart') { $msg += ' Many service changes only finish after a restart. shoy measures again after your next start.' }
        $note.Text = $msg
    }
    $bar = Get-Ui 'DeltaBarAfter'
    if ($bar) {
        $ratio = 1.0
        if ([double]$Before.Procs -gt 0) { $ratio = [Math]::Max(0.03, [Math]::Min(1.2, [double]$After.Procs / [double]$Before.Procs)) }
        $sc = $bar.RenderTransform -as [System.Windows.Media.ScaleTransform]
        if ($sc) {
            if ($script:Settings.anim) { $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, (New-Anim $ratio 1300 1.0 250)) }
            else { $sc.BeginAnimation([System.Windows.Media.ScaleTransform]::ScaleXProperty, $null); $sc.ScaleX = $ratio }
        }
    }
    if ($script:Settings.anim) { Start-ItemEnter $card 0 1; Start-DeltaCount $items }
}

function Save-ProfileState {
    param([string]$Name, [string]$Title, $Before, $After)
    try {
        $o = @{ Name = $Name; Title = $Title; Time = (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'); RestartShown = $false
                Before = @{ Procs = [int]$Before.Procs; Threads = [int]$Before.Threads; Handles = [int]$Before.Handles; RamGb = [double]$Before.RamGb }
                After  = @{ Procs = [int]$After.Procs;  Threads = [int]$After.Threads;  Handles = [int]$After.Handles;  RamGb = [double]$After.RamGb } }
        ($o | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $script:Root 'profile.state.json') -Encoding UTF8
    } catch { Write-Log ('Could not save the profile measurement: ' + $_.Exception.Message) }
}

# after the next restart: compare against the measurement taken before the profile
function Show-DeltaAfterRestart {
    try {
        $f = Join-Path $script:Root 'profile.state.json'
        if (-not (Test-Path -LiteralPath $f)) { return }
        $j = Get-Content -LiteralPath $f -Raw | ConvertFrom-Json
        if ($j.RestartShown) { return }
        $boot = (Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop).LastBootUpTime
        if ([datetime]$j.Time -ge $boot) { return }
        $now = Get-QuickMetricsSafe
        if (-not $now) { return }
        Show-ProfileDelta $j.Before $now ([string]$j.Title) 'After restart'
        $j.RestartShown = $true
        ($j | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath $f -Encoding UTF8
        Write-Log ('After restart: {0} processes (before the profile: {1}).' -f $now.Procs, $j.Before.Procs)
    } catch { }
}

# what stops working: shown in a red box next to the profile buttons
function Show-ProfileLoses {
    param([string]$Name)
    try {
        $def = $script:ProfileDefs[$Name]
        if (-not $def) { return }
        $t = Get-Ui 'DeadTitle'
        $x = Get-Ui 'DeadText'
        if ((-not $t) -or (-not $x)) { return }
        $t.Text = ('AFTER ' + ([string]$def.Title).ToUpper() + ' THIS STOPS OR IS PAUSED')
        $x.Text = ((@($def.Loses) -join '   -   ') + "`r`n" + [string]$def.Keeps + '  Full restore brings everything back.')
    } catch { }
}

function Invoke-Profile {
    param([string]$Name)
    if ($script:Busy) { return }
    if ($Name -eq 'restore') { Invoke-ProfileRestore; return }
    $def = $script:ProfileDefs[$Name]
    if (-not $def) { return }
    $ac = @(Get-AntiCheatState)
    $msg = ('{0}  ({1})' -f $def.Title, $def.Goal) + "`r`n`r`n" + 'What gets turned off or paused:' + "`r`n"
    foreach ($l in $def.Loses) { $msg += ('  - ' + $l + "`r`n") }
    $msg += "`r`n" + $def.Keeps + "`r`n"
    if ($ac.Count -gt 0) { $msg += "`r`nAnti-cheat running right now: " + ($ac -join ', ') + ' (stays untouched).' + "`r`n" }
    if (($Name -eq 'laptop') -and (-not (Get-OnAcPower))) { $msg += "`r`nWARNING: the laptop runs on battery. Plug in the charger first, this profile is meant for AC power." + "`r`n" }
    if (($Name -eq 'laptop') -and (-not $script:IsLaptop)) { $msg += "`r`nThis PC was not detected as a laptop. The Balanced profile fits it better." + "`r`n" }
    if (($Name -eq 'competitive') -and $script:IsLaptop) { $msg += "`r`nThis is a laptop: Competitive keeps cores awake and removes power throttling. Use it plugged in and watch the temperatures." + "`r`n" }
    $msg += "`r`nA restore point and a full snapshot (services, tasks, registry, autostarts) are created first. 'Full restore' brings everything back. Continue?"
    $ans = [System.Windows.MessageBox]::Show($msg, 'shoy - ' + $def.Title, 'YesNo', 'Question')
    if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { return }
    $script:Busy = $true
    Start-BusyBar
    $before = Get-ProcCount
    $beforeM = Get-QuickMetricsSafe
    try {
        $script:ProcessTarget = [int]$def.Target
        [void](New-ShoySnapshot)
        Write-Log ('Profile {0}: {1} processes right now, goal {2}.' -f $def.Title, $before, $def.Goal)
        Invoke-TweakList (@('restore') + @($def.Ids)) $true
        if ($def.Kill) { Write-Log 'Ending helper programs that are running ...'; [void](Stop-BloatProcesses) }
        Start-Sleep -Milliseconds 900
        Update-Ui
        try { Set-Content -LiteralPath ($script:Root + '\profile.last') -Value $Name } catch { }
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
    $after = Get-ProcCount
    Write-Log ('Profile done: {0} -> {1} processes (goal {2}). Restart once: service and svchost changes finish after a restart.' -f $before, $after, $def.Target)
    try { (Get-Ui 'TxtLeanLast').Text = ('{0}: {1} -> {2} processes. Restart for the full effect.' -f $def.Title, $before, $after) } catch { }
    Show-Toast ('{0}: {1} -> {2} processes' -f $def.Title, $before, $after)
    Update-Stats
    try {
        $afterM = Get-QuickMetricsSafe
        if ($beforeM -and $afterM) {
            Save-ProfileState $Name ([string]$def.Title) $beforeM $afterM
            Show-ProfileDelta $beforeM $afterM ([string]$def.Title) 'Right after'
        }
    } catch { Write-Log ('Before/after card: ' + $_.Exception.Message) }
    try { $pend = Get-SvchostPending; if ($pend.Set -and ($pend.N -gt 24)) { Request-Restart } } catch { }
}

function Invoke-LeanMode { Invoke-Profile 'competitive' }

function Invoke-ProfileRestore {
    $msg = "Full restore?`r`n`r`nEvery tweak from the profiles is undone, services, scheduled tasks and autostart entries go back to the saved state, and the registry values and power plan of the oldest snapshot are imported again. Closed helper programs are started again.`r`n`r`nContinue?"
    $ans = [System.Windows.MessageBox]::Show($msg, 'shoy - full restore', 'YesNo', 'Question')
    if ($ans -ne [System.Windows.MessageBoxResult]::Yes) { return }
    $script:Busy = $true
    Start-BusyBar
    $before = Get-ProcCount
    try {
        $ids = New-Object System.Collections.ArrayList
        foreach ($d in $script:ProfileDefs.Values) { foreach ($i in $d.Ids) { if (($i -ne 'restore') -and ($i -ne 'temp') -and (-not $ids.Contains($i))) { [void]$ids.Add($i) } } }
        Write-Log ('Full restore: undoing {0} tweaks ...' -f $ids.Count)
        Invoke-TweakList @($ids) $false
        [void](Invoke-BgFn 'Restore-AllCore')
        $first = @(Get-ChildItem -LiteralPath $script:SnapDir -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'snapshot_*' } | Sort-Object Name) | Select-Object -First 1
        if ($first) {
            Write-Log ('Importing registry values from the oldest snapshot: ' + $first.Name)
            foreach ($f in @(Get-ChildItem -LiteralPath $first.FullName -Filter '*.reg' -ErrorAction SilentlyContinue)) {
                & reg.exe import $f.FullName 2>$null | Out-Null
                Write-Log ('[OK] Registry imported: ' + $f.Name)
            }
            $pp = Join-Path $first.FullName 'powerplan.txt'
            if (Test-Path -LiteralPath $pp) {
                $m = [regex]::Match((Get-Content -LiteralPath $pp -Raw), '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')
                if ($m.Success) { & powercfg.exe /setactive $m.Value 2>$null | Out-Null; Write-Log ('[OK] Power plan restored: ' + $m.Value) }
            }
        } else { Write-Log 'No snapshot found, only the tweak undo steps were used.' }
        try { Restore-AggressiveBoost } catch { }
    } catch {
        Write-Log ('Error: ' + $_.Exception.Message)
    } finally {
        $script:Busy = $false
        Stop-BusyBar
    }
    $script:ProcessTarget = 80
    Write-Log ('Full restore finished: {0} -> {1} processes. Restart your PC.' -f $before, (Get-ProcCount))
    Show-Toast 'Everything restored - restart your PC'
    Update-Stats
    Request-Restart
}

function Export-ShoyReport {
    try {
        $f = Join-Path $script:LogDir ('report_' + (Get-Date -Format 'yyyyMMdd_HHmmss') + '.txt')
        $sb = New-Object System.Text.StringBuilder
        [void]$sb.AppendLine(('shoy {0} report   {1}' -f $script:Version, (Get-Date -Format 'yyyy-MM-dd HH:mm:ss')))
        $last = ''
        try { $last = (Get-Content -LiteralPath ($script:Root + '\profile.last') -ErrorAction Stop | Select-Object -First 1) } catch { }
        [void]$sb.AppendLine(('Last profile: {0}    PC type: {1}' -f $(if ($last) { $last } else { 'none' }), $(if ($script:IsLaptop) { 'laptop' } else { 'desktop' })))
        [void]$sb.AppendLine('')
        if ($script:LastGap) { [void]$sb.AppendLine($script:LastGap.Text) }
        if ($script:ReportText) { [void]$sb.AppendLine('BEFORE / AFTER'); [void]$sb.AppendLine($script:ReportText) }
        Set-Content -LiteralPath $f -Value $sb.ToString() -Encoding UTF8
        Write-Log ('[OK] Report exported: ' + $f)
        Show-Toast 'Report saved to the logs folder'
        Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"' + $f + '"')
    } catch { Write-Log ('Report export failed: ' + $_.Exception.Message) }
}

# ---------------------------------------------------------------------------
#  Wire everything up
# ---------------------------------------------------------------------------
# =============================================================================
#  shoy input engine: devices, device database, device rules
# =============================================================================
$script:IsAdmin = $false
try { $script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator) } catch { }
$script:WinBuild = 0
try { $script:WinBuild = [int](Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop).CurrentBuild } catch { }

$script:DeviceDbFile = Join-Path $script:Root 'devices.json'
$script:Devices      = $null
$script:DeviceSig    = ''
$script:GpuNames     = ''
$script:DevJob       = $null
$script:DevLastScan  = [datetime]::MinValue
$script:DevTimer     = $null
$script:TweakStates  = $null
$script:BoxTip       = @{}

# USB vendor ids. "(chip maker)" = the id belongs to the chip, many brands use it, so the brand stays unproven.
$script:VendorTable = @{
    '046D' = 'Logitech'; '1532' = 'Razer'; '1038' = 'SteelSeries'; '1B1C' = 'Corsair'; '045E' = 'Microsoft'
    '054C' = 'Sony'; '0B05' = 'ASUS'; '31E3' = 'Wooting'; '3434' = 'Keychron'; '046A' = 'Cherry'
    '03F0' = 'HP / HyperX'; '0951' = 'Kingston / HyperX'; '1EA7' = 'SHARKOON'; '3367' = 'Endgame Gear'
    '24AE' = 'Rapoo'; '05AC' = 'Apple'; '17EF' = 'Lenovo'; '413C' = 'Dell'
    '258A' = 'SINO WEALTH (chip maker)'; '093A' = 'Pixart (chip maker)'; '0C45' = 'Microdia (chip maker)'
    '04D9' = 'Holtek (chip maker)'; '1A2C' = 'China Resource (chip maker)'; '0416' = 'Winbond (chip maker)'
    '0461' = 'Primax (chip maker)'; '1BCF' = 'Sunplus (chip maker)'
}

# which tweaks only make sense with a certain device. A rule is a list of needs, one of them must be met.
$script:TweakDeviceRule = @{
    input     = @('mouse', 'keyboard')
    usbpower  = @('usbbt')
    msiusb    = @('usbbt')
    kbdrate   = @('keyboard')
    kbdhotkey = @('keyboard')
}

# tweak id -> checkup id that can prove the setting is in place
function Get-TweakCheckMap {
    return @{ input = 'mouse'; timer = 'timer'; fso = 'fso'; windowedopt = 'windowed'; vrr = 'vrr'; mmcss = 'sched'; plan = 'plan'
              pwrthrottle = 'throttle'; gamemode = 'gamemode'; gamedvr = 'dvr'; hags = 'hags'; memint = 'memint'; faststart = 'faststart'; svchost = 'svchost' }
}

# runs inside the background runner: id -> $true when the setting already has the wanted value
function Get-TweakStates {
    $res = @{}
    $defs = @{}
    foreach ($d in @(Get-CheckDefs)) { $defs[[string]$d.Id] = $d }
    $map = Get-TweakCheckMap
    foreach ($k in @($map.Keys)) {
        $d = $defs[[string]$map[$k]]
        if (-not $d) { continue }
        try { $r = & $d.Test; $res[[string]$k] = ([string]$r.S -eq 'ok') } catch { }
    }
    return $res
}

function Get-TweakStatesSafe {
    try {
        $r = @(Invoke-BgFn 'Get-TweakStates' @() 40)
        if ($r.Count -gt 0) {
            $v = $r[$r.Count - 1]
            if ($v -is [System.Management.Automation.PSObject]) { $v = $v.BaseObject }
            return $v
        }
    } catch { Write-Log ('Tweak state check failed: ' + $_.Exception.Message) }
    return @{}
}

# ---------------------------------------------------------------------------
#  Device detection (pure function, also runs in its own runspace)
# ---------------------------------------------------------------------------
function Get-InputDeviceList {
    param($Vendors)
    $out = New-Object System.Collections.ArrayList
    $generic = '^(HID[- ]?(compliant|konform|kompatibel)|HID-Tastatur|HID-Ger|USB[- ]?(Input|Eingabe|Composite|Verbund)|Standard|Keyboard Device|Mouse Device|PS/2|Microsoft (PS/2|USB|Basic)|Unknown|Unbekannt|(USB )?(Gaming |Optical |Wireless )?(Mouse|Keyboard|Maus|Tastatur)( Device)?$)'
    $devs = @()
    try { $devs = @(Get-PnpDevice -PresentOnly -ErrorAction Stop | Where-Object { ([string]$_.Class -eq 'Mouse') -or ([string]$_.Class -eq 'Keyboard') }) } catch { return @() }
    $seen = @{}
    foreach ($d in $devs) {
        $id = [string]$d.InstanceId
        if (($id -like 'ROOT\*') -or ($id -like 'TERMINPUT*') -or ($id -like '*RDP*')) { continue }
        $type = 'keyboard'
        if ([string]$d.Class -eq 'Mouse') { $type = 'mouse' }
        $hw = @()
        try { $hw = @((Get-PnpDeviceProperty -InstanceId $id -KeyName 'DEVPKEY_Device_HardwareIds' -ErrorAction Stop).Data) } catch { }
        $vidv = ''
        $pidv = ''
        foreach ($h in (@($id) + $hw)) {
            $hs = [string]$h
            if ($hs -match 'VID&[0-9A-Fa-f]{4}([0-9A-Fa-f]{4})_PID&([0-9A-Fa-f]{4})') { $vidv = $Matches[1].ToUpper(); $pidv = $Matches[2].ToUpper(); break }
            if ($hs -match 'VID_([0-9A-Fa-f]{4}).*?PID_([0-9A-Fa-f]{4})') { $vidv = $Matches[1].ToUpper(); $pidv = $Matches[2].ToUpper(); break }
        }
        # the product name is often only known by a parent device (the USB device above the HID interface)
        $names = New-Object System.Collections.ArrayList
        $manus = New-Object System.Collections.ArrayList
        $chain = New-Object System.Collections.ArrayList
        $cur = $id
        for ($lvl = 0; ($lvl -lt 4) -and $cur; $lvl++) {
            [void]$chain.Add($cur)
            try { $p1 = Get-PnpDeviceProperty -InstanceId $cur -KeyName 'DEVPKEY_Device_BusReportedDeviceDesc' -ErrorAction Stop; if ($p1.Data) { [void]$names.Add([string]$p1.Data) } } catch { }
            try { $p2 = Get-PnpDeviceProperty -InstanceId $cur -KeyName 'DEVPKEY_Device_Manufacturer' -ErrorAction Stop; if ($p2.Data) { [void]$manus.Add([string]$p2.Data) } } catch { }
            $nxt = $null
            try { $nxt = [string](Get-PnpDeviceProperty -InstanceId $cur -KeyName 'DEVPKEY_Device_Parent' -ErrorAction Stop).Data } catch { }
            $cur = $nxt
        }
        if ($d.FriendlyName) { [void]$names.Add([string]$d.FriendlyName) }
        $model = ''
        $isGeneric = $true
        foreach ($n in $names) {
            $t = ([string]$n).Trim()
            if ((-not $t) -or ($t -match $generic)) { continue }
            $model = $t; $isGeneric = $false; break
        }
        if (-not $model) { foreach ($n in $names) { if (([string]$n).Trim()) { $model = ([string]$n).Trim(); break } } }
        $manu = ''
        foreach ($m in $manus) {
            $t = ([string]$m).Trim()
            if ((-not $t) -or ($t -match '^\(|^Standard|Compatible|Generic')) { continue }
            if (($t -eq 'Microsoft') -and ($vidv -ne '045E')) { continue }
            $manu = $t; break
        }
        $vendor = ''
        $chip = $false
        if ($vidv -and $Vendors -and $Vendors.ContainsKey($vidv)) {
            $vendor = [string]$Vendors[$vidv]
            if ($vendor -match 'chip maker') { $chip = $true }
        }
        $all = (@($chain) -join ' ') + ' ' + $id
        $conn = 'unknown'
        if ($all -match 'BTHENUM|BTHLE|HID\\\{0000') { $conn = 'Bluetooth' }
        elseif ($all -match 'USB\\VID|HID\\VID') { $conn = 'USB' }
        elseif ($all -match 'ACPI|PS2|i8042') { $conn = 'PS/2 or built-in' }
        $receiver = ($model -match 'Receiver|Empf|Dongle|Unifying')
        if ($receiver) { $conn = 'USB wireless receiver' }
        $quality = 'unknown'
        $why = 'Windows reports only a generic name and no known vendor.'
        if ((-not $isGeneric) -and (-not $receiver) -and ($vendor -or $manu)) { $quality = 'exact'; $why = 'The device itself reports this name, the vendor is known.' }
        elseif ((-not $isGeneric) -and (-not $receiver)) { $quality = 'probable'; $why = 'The device reports a name, but the vendor is not known.' }
        elseif ($receiver) { $quality = 'probable'; $why = 'A wireless receiver hides the real mouse or keyboard model.' }
        elseif ($vendor) { $quality = 'probable'; $why = 'The vendor id is known, but the driver hides the model name.' }
        if ($chip -and ($quality -eq 'exact') -and (-not $manu)) { $quality = 'probable'; $why = 'The id belongs to a chip maker that many brands use.' }
        $key = ('{0}|{1}|{2}|{3}' -f $type, $vidv, $pidv, $model)
        if ($seen.ContainsKey($key)) { $seen[$key].Interfaces++; continue }
        $first = ''
        if ($hw.Count -gt 0) { $first = [string]$hw[0] } else { $first = $id }
        $rec = @{ Type = $type; Vendor = $vendor; Chip = $chip; Manufacturer = $manu; Model = $model; Vid = $vidv; Pid = $pidv
                  Connection = $conn; HardwareId = $first; InstanceId = $id; Quality = $quality; QualityWhy = $why; Interfaces = 1
                  DbId = ''; DbRecognition = ''; Caps = @{} }
        $seen[$key] = $rec
        [void]$out.Add($rec)
    }
    return $out
}

$script:DevScanTail = @'
$g = ''
try { $g = (@(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop | ForEach-Object { [string]$_.Name }) -join ' / ') } catch { }
@{ Gpu = $g; Devices = @(Get-InputDeviceList $v) }
'@

# ---------------------------------------------------------------------------
#  Local device database (devices.json): profiles, devices seen, no duplicates
# ---------------------------------------------------------------------------
function New-DeviceDbSeed {
    return @{
        version  = 1
        profiles = @(
            @{ device_id = 'logitech_g_pro_series_mouse'; device_type = 'mouse'; manufacturer = 'Logitech'; model = 'G PRO series (matched by the name the device reports)'
               identifiers = @{ vid = @('046D'); pid = @(); hardware_ids = @(); name_regex = 'G ?PRO|SUPERLIGHT' }
               capabilities = @{ dpi_profiles = $false; polling_rate_measurement = $true; windows_acceleration_control = $true; onboard_memory = $null }
               profile = 'competitive_fps'; recognition = 'requires_identifier_verification' }
            @{ device_id = 'wooting_keyboard'; device_type = 'keyboard'; manufacturer = 'Wooting'; model = 'Wooting keyboards (vendor id match)'
               identifiers = @{ vid = @('31E3'); pid = @(); hardware_ids = @(); name_regex = '' }
               capabilities = @{ rapid_trigger = $true; actuation_point = $true; polling_rate_measurement = $true }
               profile = 'competitive_fps'; recognition = 'vendor_id_match' }
        )
        seen = @()
    }
}

function Get-DeviceDb {
    try {
        if (Test-Path -LiteralPath $script:DeviceDbFile) {
            $j = Get-Content -LiteralPath $script:DeviceDbFile -Raw -ErrorAction Stop | ConvertFrom-Json
            if ($j -and ($null -ne $j.profiles)) { return $j }
        }
    } catch { Write-Log ('devices.json could not be read, a fresh one is created: ' + $_.Exception.Message) }
    $seed = New-DeviceDbSeed
    try {
        if (-not (Test-Path -LiteralPath $script:Root)) { New-Item -ItemType Directory -Path $script:Root -Force | Out-Null }
        ($seed | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $script:DeviceDbFile -Encoding UTF8
        return (Get-Content -LiteralPath $script:DeviceDbFile -Raw | ConvertFrom-Json)
    } catch { }
    return ($seed | ConvertTo-Json -Depth 8 | ConvertFrom-Json)
}

function Resolve-DeviceProfile {
    param($Dev, $Db)
    foreach ($p in @($Db.profiles)) {
        if ([string]$p.device_type -ne [string]$Dev.Type) { continue }
        $vl = @(@($p.identifiers.vid) | ForEach-Object { [string]$_ } | Where-Object { $_ })
        $pl = @(@($p.identifiers.pid) | ForEach-Object { [string]$_ } | Where-Object { $_ })
        if (($vl.Count -gt 0) -and ($vl -notcontains [string]$Dev.Vid)) { continue }
        if (($pl.Count -gt 0) -and ($pl -notcontains [string]$Dev.Pid)) { continue }
        $rx = [string]$p.identifiers.name_regex
        if ($rx -and ([string]$Dev.Model -notmatch $rx)) { continue }
        if (($vl.Count -eq 0) -and ($pl.Count -eq 0) -and (-not $rx)) { continue }
        return $p
    }
    return $null
}

# keeps one entry per device, marks old ones, never writes the same device twice
function Register-SeenDevices {
    param($List)
    try {
        $db = Get-DeviceDb
        $seen = @{}
        foreach ($x in @($db.seen)) {
            if ($x -and $x.key) { $seen[[string]$x.key] = @{ key = [string]$x.key; type = [string]$x.type; vendor = [string]$x.vendor; model = [string]$x.model; vid = [string]$x.vid; pid = [string]$x.pid; connection = [string]$x.connection; quality = [string]$x.quality; first_seen = [string]$x.first_seen; last_seen = [string]$x.last_seen } }
        }
        $now = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
        foreach ($d in @($List)) {
            $k = ('{0}|{1}|{2}|{3}' -f $d.Type, $d.Vid, $d.Pid, $d.Model)
            $first = $now
            if ($seen.ContainsKey($k)) { $first = [string]$seen[$k].first_seen }
            $seen[$k] = @{ key = $k; type = [string]$d.Type; vendor = [string]$d.Vendor; model = [string]$d.Model; vid = [string]$d.Vid; pid = [string]$d.Pid; connection = [string]$d.Connection; quality = [string]$d.Quality; first_seen = $first; last_seen = $now }
        }
        $profiles = @($db.profiles)
        $o = @{ version = 1; profiles = $profiles; seen = @($seen.Values) }
        ($o | ConvertTo-Json -Depth 8) | Set-Content -LiteralPath $script:DeviceDbFile -Encoding UTF8
    } catch { Write-Log ('devices.json not updated: ' + $_.Exception.Message) }
}

function Get-DeviceDbSummary {
    try {
        $db = Get-DeviceDb
        $seen = @($db.seen)
        $unknown = 0; $stale = 0
        foreach ($x in $seen) {
            if ([string]$x.quality -eq 'unknown') { $unknown++ }
            try { if (((Get-Date) - [datetime][string]$x.last_seen).TotalDays -gt 180) { $stale++ } } catch { }
        }
        return ('Database: {0} profiles, {1} devices seen, {2} unknown, {3} not seen for 6 months ({4})' -f @($db.profiles).Count, $seen.Count, $unknown, $stale, $script:DeviceDbFile)
    } catch { return 'Database: not readable' }
}

# ---------------------------------------------------------------------------
#  Scan control: never blocks the window
# ---------------------------------------------------------------------------
function Start-DeviceScan {
    if ($script:DevJob) { return }
    try {
        $def = (Get-Command Get-InputDeviceList -CommandType Function).Definition
        $text = "param(`$v)`r`nfunction Get-InputDeviceList {`r`n" + $def + "`r`n}`r`n" + $script:DevScanTail
        $ps = [System.Management.Automation.PowerShell]::Create()
        [void]$ps.AddScript($text)
        [void]$ps.AddArgument($script:VendorTable)
        $script:DevJob = @{ Ps = $ps; H = $ps.BeginInvoke(); T0 = (Get-Date) }
        $script:DevLastScan = Get-Date
    } catch { Write-Log ('Device scan could not start: ' + $_.Exception.Message); $script:DevJob = $null }
}

# returns $true when a finished scan was taken over
function Receive-DeviceScan {
    if (-not $script:DevJob) { return $false }
    $job = $script:DevJob
    if (-not $job.H.IsCompleted) {
        if (((Get-Date) - $job.T0).TotalSeconds -gt 45) {
            try { $job.Ps.Stop() } catch { }
            try { $job.Ps.Dispose() } catch { }
            $script:DevJob = $null
            Write-Log 'Device scan took too long and was stopped.'
        }
        return $false
    }
    $r = $null
    try {
        $o = @($job.Ps.EndInvoke($job.H))
        if ($o.Count -gt 0) { $r = $o[$o.Count - 1]; if ($r -is [System.Management.Automation.PSObject]) { $r = $r.BaseObject } }
    } catch { Write-Log ('Device scan failed: ' + $_.Exception.Message) }
    try { $job.Ps.Dispose() } catch { }
    $script:DevJob = $null
    if ($r) { try { Set-DeviceInventory $r } catch { Write-Log ('Device list not updated: ' + $_.Exception.Message) } }
    return $true
}

function Set-DeviceInventory {
    param($R)
    $list = @()
    foreach ($x in @($R.Devices)) {
        $h = $x
        if ($h -is [System.Management.Automation.PSObject]) { $h = $h.BaseObject }
        if ($h -is [hashtable]) { $list += $h }
    }
    $db = Get-DeviceDb
    foreach ($d in $list) {
        $p = Resolve-DeviceProfile $d $db
        if ($p) {
            $d['DbId'] = [string]$p.device_id
            $d['DbRecognition'] = [string]$p.recognition
            $caps = @{}
            try { foreach ($pr in $p.capabilities.PSObject.Properties) { $caps[[string]$pr.Name] = $pr.Value } } catch { }
            $d['Caps'] = $caps
            if ((@($p.identifiers.pid).Count -gt 0) -and ([string]$p.recognition -ne 'requires_identifier_verification')) { $d['Quality'] = 'exact'; $d['QualityWhy'] = 'Vendor and product id match a shoy database profile.' }
        }
    }
    if ($R.Gpu) { $script:GpuNames = [string]$R.Gpu }
    $sig = (@($list | ForEach-Object { '{0}|{1}|{2}|{3}' -f $_.Type, $_.Vid, $_.Pid, $_.Model } | Sort-Object) -join ';')
    $first = ($null -eq $script:Devices)
    $changed = ($sig -ne $script:DeviceSig)
    $script:Devices = $list
    if ($first -or $changed) {
        $script:DeviceSig = $sig
        Write-Log ('Input devices: ' + $(if ($list.Count -eq 0) { 'none found' } else { (($list | ForEach-Object { '{0} {1} ({2})' -f $_.Type, $_.Model, $_.Quality }) -join ', ') }))
        Register-SeenDevices $list
        try { Build-InputDevUi } catch { }
        try { Update-DeviceTweakRules } catch { }
        if ((-not $first) -and $changed) { Show-Toast 'Input devices changed, profile updated' }
    }
}

function Start-DeviceWatch {
    if ($script:DevTimer) { return }
    $script:DevTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:DevTimer.Interval = [TimeSpan]::FromSeconds(2)
    $script:DevTimer.Add_Tick({
        try {
            [void](Receive-DeviceScan)
            if ((-not $script:DevJob) -and (@('Input', 'Tweaks') -contains [string]$script:Page) -and (((Get-Date) - $script:DevLastScan).TotalSeconds -gt 6)) { Start-DeviceScan }
        } catch { }
    })
    $script:DevTimer.Start()
}

# ---------------------------------------------------------------------------
#  Device rules for tweaks and per-device capabilities
# ---------------------------------------------------------------------------
function Test-DevicePresent {
    param([string]$Need)
    $d = @($script:Devices)
    if ($Need -eq 'mouse') { return (@($d | Where-Object { $_.Type -eq 'mouse' }).Count -gt 0) }
    if ($Need -eq 'keyboard') { return (@($d | Where-Object { $_.Type -eq 'keyboard' }).Count -gt 0) }
    if ($Need -eq 'usbbt') { return (@($d | Where-Object { ([string]$_.Connection) -match 'USB|Bluetooth' }).Count -gt 0) }
    return $true
}

function Get-DeviceRuleResult {
    param([string]$Id)
    if (-not $script:TweakDeviceRule.ContainsKey($Id)) { return @{ Ok = $true; Why = '' } }
    if ($null -eq $script:Devices) { return @{ Ok = $true; Why = 'devices not scanned yet' } }
    $needs = @($script:TweakDeviceRule[$Id])
    foreach ($n in $needs) { if (Test-DevicePresent $n) { return @{ Ok = $true; Why = '' } } }
    $txt = @{ mouse = 'no mouse'; keyboard = 'no keyboard'; usbbt = 'no USB or Bluetooth input device' }
    $parts = @($needs | ForEach-Object { $txt[[string]$_] })
    return @{ Ok = $false; Why = ($parts -join ' and no ') + ' detected' }
}

# a tweak that needs a device is switched off in the Tweaks page when the device is missing
function Update-DeviceTweakRules {
    foreach ($id in @($script:TweakDeviceRule.Keys)) {
        $cb = $script:Boxes[$id]
        if (-not $cb) { continue }
        $r = Get-DeviceRuleResult $id
        try {
            if (-not $script:BoxTip.ContainsKey($id)) { $script:BoxTip[$id] = $cb.ToolTip }
            if ($r.Ok) { $cb.IsEnabled = $true; $cb.ToolTip = $script:BoxTip[$id] }
            else { $cb.IsChecked = $false; $cb.IsEnabled = $false; $cb.ToolTip = ('Not available for this PC: ' + $r.Why) }
        } catch { }
    }
}

function Get-DeviceCaps {
    param($Dev)
    $av = New-Object System.Collections.ArrayList
    $no = New-Object System.Collections.ArrayList
    $caps = $Dev.Caps
    $isUsbBt = (([string]$Dev.Connection) -match 'USB|Bluetooth')
    if ($Dev.Type -eq 'mouse') {
        [void]$av.Add('Windows pointer speed and acceleration check (tweak: Input lag preset)')
        [void]$av.Add('Polling rate as Windows receives it, movement and drift test (Input Lab below)')
        if ($isUsbBt) { [void]$av.Add('USB and Bluetooth power saving check (tweak: No USB / Bluetooth power saving)') }
        [void]$av.Add('Connection watch: this list updates when the mouse is plugged in or removed')
        if ($caps.ContainsKey('dpi_profiles') -and ($caps['dpi_profiles'] -eq $true)) { [void]$av.Add('DPI profiles (database says the model exposes them)') }
        else { [void]$no.Add('DPI profiles: Windows cannot read the DPI from a mouse. Use the maker software.') }
        [void]$no.Add('Onboard memory: not readable without the maker driver.')
    } else {
        [void]$av.Add('Key repeat rate check (tweak: Keyboard repeat rate)')
        [void]$av.Add('Live key test, N-key rollover and ghosting test (Input Lab below)')
        if ($isUsbBt) { [void]$av.Add('USB and Bluetooth power saving check') }
        [void]$av.Add('Connection watch: this list updates when the keyboard is plugged in or removed')
        if ($caps.ContainsKey('rapid_trigger') -and ($caps['rapid_trigger'] -eq $true)) { [void]$av.Add('Rapid Trigger and actuation point: the database lists this vendor as supporting it. Set it in the maker software, shoy cannot change it.') }
        else { [void]$no.Add('Rapid Trigger and actuation point: no proof that this keyboard supports it.') }
    }
    if (([string]$Dev.Connection) -match 'receiver') { [void]$no.Add('Exact model: a wireless receiver hides it from Windows.') }
    return @{ Avail = @($av); No = @($no) }
}

# ---------------------------------------------------------------------------
#  Small UI helpers for the new pages
# ---------------------------------------------------------------------------
function New-EngButton {
    param([string]$Text, [scriptblock]$OnClick, [bool]$Primary = $false)
    $b = New-Object System.Windows.Controls.Button
    $b.Content = $Text
    if ($Primary) { $b.Style = $script:Window.FindResource('Primary') } else { $b.Style = $script:Window.FindResource('Ghost') }
    $b.Padding = New-Object System.Windows.Thickness(16, 8, 16, 8)
    $b.Margin = New-Object System.Windows.Thickness(0, 0, 8, 8)
    $b.Add_Click($OnClick)
    return $b
}

function New-EngChip {
    param([string]$Text, [string]$Color)
    $c = New-Object System.Windows.Controls.Border
    $c.CornerRadius = New-Object System.Windows.CornerRadius(9)
    $c.Padding = New-Object System.Windows.Thickness(10, 2, 10, 3)
    $c.Background = New-Brush ('#26' + $Color.TrimStart('#'))
    $c.VerticalAlignment = 'Center'
    $t = New-Object System.Windows.Controls.TextBlock
    $t.Text = $Text
    $t.FontSize = 11
    $t.FontWeight = [System.Windows.FontWeights]::SemiBold
    $t.Foreground = New-Brush $Color
    $c.Child = $t
    return $c
}

function Add-EngRow {
    param($Panel, [string]$Title, [string]$Text, [string]$Status = 'info')
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $script:Window.FindResource('Card')
    $card.CornerRadius = New-Object System.Windows.CornerRadius(14)
    $card.Padding = New-Object System.Windows.Thickness(16, 10, 14, 10)
    $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 6)
    $grid = New-Object System.Windows.Controls.Grid
    $c0 = New-Object System.Windows.Controls.ColumnDefinition
    $c0.Width = [System.Windows.GridLength]::Auto
    $c1 = New-Object System.Windows.Controls.ColumnDefinition
    $c1.Width = New-Object System.Windows.GridLength(1, [System.Windows.GridUnitType]::Star)
    [void]$grid.ColumnDefinitions.Add($c0)
    [void]$grid.ColumnDefinitions.Add($c1)
    $dot = New-Object System.Windows.Shapes.Ellipse
    $dot.Width = 10
    $dot.Height = 10
    $dot.Margin = New-Object System.Windows.Thickness(0, 0, 14, 0)
    $dot.VerticalAlignment = 'Center'
    $dot.Fill = New-Brush (Get-CheckColor $Status)
    [void]$grid.Children.Add($dot)
    $st = New-Object System.Windows.Controls.StackPanel
    $st.VerticalAlignment = 'Center'
    [System.Windows.Controls.Grid]::SetColumn($st, 1)
    $t1 = New-Object System.Windows.Controls.TextBlock
    $t1.Text = $Title
    $t1.FontWeight = [System.Windows.FontWeights]::SemiBold
    $t1.TextWrapping = 'Wrap'
    $t1.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt')
    [void]$st.Children.Add($t1)
    if ($Text) {
        $t2 = New-Object System.Windows.Controls.TextBlock
        $t2.Text = $Text
        $t2.FontSize = 12
        $t2.TextWrapping = 'Wrap'
        $t2.SetResourceReference([System.Windows.Controls.TextBlock]::ForegroundProperty, 'Txt2')
        [void]$st.Children.Add($t2)
    }
    [void]$grid.Children.Add($st)
    $card.Child = $grid
    [void]$Panel.Children.Add($card)
    return $card
}

# ---------------------------------------------------------------------------
#  Input page: device cards
# ---------------------------------------------------------------------------
function Add-DeviceBlock {
    param($Panel, $Dev)
    $card = New-Object System.Windows.Controls.Border
    $card.Style = $script:Window.FindResource('Card')
    $card.CornerRadius = New-Object System.Windows.CornerRadius(14)
    $card.Padding = New-Object System.Windows.Thickness(18, 14, 18, 14)
    $card.Margin = New-Object System.Windows.Thickness(0, 0, 0, 10)
    $st = New-Object System.Windows.Controls.StackPanel
    $dock = New-Object System.Windows.Controls.DockPanel
    $qc = '#94A3B8'; $qt = 'Unknown device'
    if ($Dev.Quality -eq 'exact') { $qc = '#4ADE80'; $qt = 'Exact model' } elseif ($Dev.Quality -eq 'probable') { $qc = '#FBBF24'; $qt = 'Probable' }
    $chip = New-EngChip $qt $qc
    [System.Windows.Controls.DockPanel]::SetDock($chip, 'Right')
    [void]$dock.Children.Add($chip)
    $kind = 'Keyboard'
    if ($Dev.Type -eq 'mouse') { $kind = 'Mouse' }
    $disp = [string]$Dev.Model
    if ($Dev.Vendor -and (-not $Dev.Chip) -and $disp -and ($disp -notlike ('*' + $Dev.Vendor + '*'))) { $disp = ($Dev.Vendor + ' ' + $disp) }
    if (-not $disp) { $disp = 'name not reported' }
    $title = ($kind + '  -  ' + $disp)
    $h = New-InText $title 'Txt' 15 $true
    [void]$dock.Children.Add($h)
    [void]$st.Children.Add($dock)
    $vp = ''
    if ($Dev.Vid) { $vp = ('VID {0}   PID {1}' -f $Dev.Vid, $Dev.Pid) } else { $vp = 'no vendor / product id reported' }
    $vend = $Dev.Vendor
    if (-not $vend) { $vend = $Dev.Manufacturer }
    if (-not $vend) { $vend = 'unknown' }
    $l1 = New-InText ('Vendor: {0}     {1}     Connection: {2}' -f $vend, $vp, $Dev.Connection) 'Txt2' 12 $false
    $l1.Margin = New-Object System.Windows.Thickness(0, 6, 0, 0)
    [void]$st.Children.Add($l1)
    $l2 = New-InText ('Hardware ID: ' + $Dev.HardwareId) 'Txt3' 11 $false
    [void]$st.Children.Add($l2)
    $l3 = New-InText ('Recognition: ' + $Dev.QualityWhy) 'Txt3' 11.5 $false
    [void]$st.Children.Add($l3)
    if ($Dev.DbId) {
        $dbn = ('Database profile: {0} ({1})' -f $Dev.DbId, $Dev.DbRecognition)
        [void]$st.Children.Add((New-InText $dbn 'Txt3' 11.5 $false))
    }
    $caps = Get-DeviceCaps $Dev
    $ha = New-InText 'Available for this device' 'Acc3' 12 $true
    $ha.Margin = New-Object System.Windows.Thickness(0, 10, 0, 2)
    [void]$st.Children.Add($ha)
    foreach ($a in $caps.Avail) { [void]$st.Children.Add((New-InText ('  +  ' + $a) 'Txt2' 12 $false)) }
    if ($caps.No.Count -gt 0) {
        $hn = New-InText 'Not available (and why)' 'Txt3' 12 $true
        $hn.Margin = New-Object System.Windows.Thickness(0, 8, 0, 2)
        [void]$st.Children.Add($hn)
        foreach ($n in $caps.No) { [void]$st.Children.Add((New-InText ('  -  ' + $n) 'Txt3' 12 $false)) }
    }
    # device tweaks with their real state
    $ids = @()
    foreach ($id in @($script:TweakDeviceRule.Keys)) {
        foreach ($need in @($script:TweakDeviceRule[$id])) {
            if (($need -eq $Dev.Type) -or (($need -eq 'usbbt') -and (([string]$Dev.Connection) -match 'USB|Bluetooth'))) { if ($ids -notcontains $id) { $ids += $id }; break }
        }
    }
    if ($ids.Count -gt 0) {
        $ht = New-InText 'Tweaks that apply to this device' 'Acc3' 12 $true
        $ht.Margin = New-Object System.Windows.Thickness(0, 8, 0, 2)
        [void]$st.Children.Add($ht)
        foreach ($id in ($ids | Sort-Object)) {
            $tw = @($script:Tweaks | Where-Object { $_.Id -eq $id }) | Select-Object -First 1
            if (-not $tw) { continue }
            $state = 'state not checked yet'
            if ($script:TweakStates -and $script:TweakStates.ContainsKey($id)) { if ($script:TweakStates[$id]) { $state = 'already in place' } else { $state = 'not applied yet' } }
            elseif ($script:TweakStates -and (-not (Get-TweakCheckMap).ContainsKey($id))) { $state = 'cannot be verified automatically' }
            [void]$st.Children.Add((New-InText ('  >  {0}  -  {1}' -f $tw.Name, $state) 'Txt2' 12 $false))
        }
    }
    $card.Child = $st
    [void]$Panel.Children.Add($card)
}

function Build-InputDevUi {
    $h = Get-Ui 'InputDevHost'
    if (-not $h) { return }
    $h.Children.Clear()
    $script:CardIndex = 0
    $s = New-PageCard $h 'shoy Input Engine' 'Model and connection of your mouse and keyboard, read from Windows Plug and Play. shoy never invents a model: when a device does not report one, it says so.'
    if ($null -eq $script:Devices) {
        [void]$s.Children.Add((New-InText 'Scanning devices ...' 'Txt2' 12 $false))
        return
    }
    $list = @($script:Devices)
    if ($list.Count -eq 0) { [void]$s.Children.Add((New-InText 'No mouse or keyboard was found. Plug one in, this list updates by itself.' 'Txt2' 12 $false)) }
    foreach ($d in ($list | Sort-Object { $_.Type })) { Add-DeviceBlock $s $d }
    [void]$s.Children.Add((New-InText (Get-DeviceDbSummary) 'Txt3' 11 $false))
    $b = New-EngButton 'Scan again' { Start-DeviceScan; Show-Toast 'Scanning devices ...' }
    $b.Margin = New-Object System.Windows.Thickness(0, 8, 0, 0)
    $b.HorizontalAlignment = 'Left'
    [void]$s.Children.Add($b)
}

try {
    try {
        $script:Window.Dispatcher.add_UnhandledException({
            param($sender, $e)
            try { Write-Log ('UI error (the window stays open): ' + $e.Exception.Message) } catch { }
            try { Add-Content -LiteralPath ($script:Root + '\error.log') -Value ('[{0}] UI error: {1}' -f (Get-Date), $e.Exception.ToString()) } catch { }
            try { $e.Handled = $true } catch { }
        })
    } catch { }
    Build-TweakUi
    Build-ConfigUi
    Build-SettingsUi
    Read-Settings
    Set-ThemeColors
    Set-WindowOpacity ([int]$script:Settings.opacity)

    $chkAnim = Get-Ui 'ChkAnim'
    $chkAnim.IsChecked = [bool]$script:Settings.anim
    $chkAnim.Add_Checked({ Set-Animations $true; Save-Settings })
    $chkAnim.Add_Unchecked({ Set-Animations $false; Save-Settings })
    $chkAuto = Get-Ui 'ChkAutoBoost'
    $chkAuto.IsChecked = [bool]$script:Settings.autoboost
    $chkAuto.Add_Checked({ $script:Settings.autoboost = $true; Save-Settings })
    $chkAuto.Add_Unchecked({ $script:Settings.autoboost = $false; Save-Settings })
    $chkWp = Get-Ui 'ChkWallpaper'
    if ($chkWp) {
        $chkWp.IsChecked = [bool]$script:Settings.wallpaper
        $chkWp.Add_Checked({ $script:Settings.wallpaper = $true; Update-WallpaperLook; Save-Settings })
        $chkWp.Add_Unchecked({ $script:Settings.wallpaper = $false; Update-WallpaperLook; Save-Settings })
    }
    Update-WallpaperLook
    (Get-Ui 'BtnLean').Add_MouseEnter({ Show-ProfileLoses 'competitive' })
    (Get-Ui 'BtnProfBalanced').Add_MouseEnter({ Show-ProfileLoses 'balanced' })
    (Get-Ui 'BtnProfLaptop').Add_MouseEnter({ Show-ProfileLoses 'laptop' })
    Show-ProfileLoses 'competitive'
    if (-not $script:Settings.anim) { (Get-Ui 'Splash').Visibility = 'Collapsed'; $script:IntroDone = $true }

    $script:StbTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:StbTimer.Interval = [TimeSpan]::FromSeconds(10)
    $script:StbTimer.Add_Tick({ try { Invoke-StandbyTick } catch { } })
    $script:SbgTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:SbgTimer.Interval = [TimeSpan]::FromSeconds(5)
    $script:SbgTimer.Add_Tick({ try { Invoke-SmartBgTick } catch { } })
    foreach ($pair in @(@('ChkTimer', 'timer'), @('ChkStandby', 'standby'), @('ChkSmartBg', 'smartbg'), @('ChkAggr', 'aggr'))) {
        $cb = Get-Ui $pair[0]
        $cb.IsChecked = [bool]$script:Settings[$pair[1]]
        $cb.Add_Checked({ param($s, $e) Set-LiveOption ([string]$s.Tag) $true })
        $cb.Add_Unchecked({ param($s, $e) Set-LiveOption ([string]$s.Tag) $false })
    }
    if ($script:Settings.standby) { $script:StbTimer.Start() }
    if ($script:Settings.smartbg) { $script:SbgTimer.Start() }
    if ($script:Settings.timer) { Set-TimerHold $true }

    $script:ToastTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:ToastTimer.Interval = [TimeSpan]::FromSeconds(3.2)
    $script:ToastTimer.Add_Tick({ $script:ToastTimer.Stop(); Hide-Toast })
    $script:Window.Add_StateChanged({
        try {
            if ($script:Window.WindowState -eq [System.Windows.WindowState]::Minimized) {
                Stop-PcFans
                [System.GC]::Collect()
                if ($script:SysOk -eq $true) { [ShoySys]::TrimSelf() }
            } elseif ($script:Page -eq 'Dash') {
                Start-PcFans
            }
        } catch { }
    })
    $script:Window.Add_PreviewKeyDown({
        param($sender, $e)
        try {
            if (([System.Windows.Input.Keyboard]::Modifiers -band [System.Windows.Input.ModifierKeys]::Control) -ne 0) {
                $keys = @{ D1 = 'NavDash'; D2 = 'NavCheck'; D3 = 'NavSpecs'; D4 = 'NavInput'; D5 = 'NavTweaks'; D6 = 'NavTuning'; D7 = 'NavDebloat'; D8 = 'NavProcs'; D9 = 'NavConfig' }
                $k = [string]$e.Key
                if ($keys.ContainsKey($k)) { (Get-Ui $keys[$k]).IsChecked = $true; $e.Handled = $true }
                elseif ($k -eq 'B') { Set-Boost (-not $script:BoostOn); $e.Handled = $true }
            }
        } catch { }
    })
    $script:Window.Add_Loaded({ try { Set-WindowCorners } catch { }; try { if ($script:Settings.autoboost) { Set-Boost $true } } catch { }; try { Start-Intro } catch { try { (Get-Ui 'Splash').Visibility = 'Collapsed'; $script:IntroDone = $true } catch { } } })

    (Get-Ui 'TitleBar').Add_MouseLeftButtonDown({ try { $script:Window.DragMove() } catch { } })
    (Get-Ui 'BtnMin').Add_Click({ $script:Window.WindowState = [System.Windows.WindowState]::Minimized })
    (Get-Ui 'BtnClose').Add_Click({ $script:Window.Close() })
    $script:Window.Add_PreviewKeyDown({ Receive-InputKey $args[1] $true })
    $script:Window.Add_PreviewKeyUp({ Receive-InputKey $args[1] $false })
    (Get-Ui 'BtnLog').Add_Click({
        $p = Get-Ui 'LogPanel'
        if ($p.Visibility -eq 'Visible') { $p.Visibility = 'Collapsed' } else { $p.Visibility = 'Visible' }
    })
    (Get-Ui 'BtnDiscord').Add_Click({ Start-Process -FilePath ('https://' + $script:Discord) })

    foreach ($n in @('NavDash', 'NavCheck', 'NavSpecs', 'NavInput', 'NavTweaks', 'NavTuning', 'NavDebloat', 'NavProcs', 'NavConfig', 'NavUpdates', 'NavSystem', 'NavStorage', 'NavSettings')) {
        (Get-Ui $n).Add_Checked({ Show-Page ([string]$args[0].Tag) })
    }
    (Get-Ui 'NavMoreHead').Add_MouseLeftButtonUp({ Set-NavMore (-not ((Get-Ui 'NavMore').Visibility -eq 'Visible')) })
    (Get-Ui 'NavGrid').Add_SizeChanged({ Move-NavSlider $false })
    Set-NavMore ([bool]$script:Settings.navmore) $false
    foreach ($n in @('BtnDashStandard', 'BtnDashGaming', 'BtnDashMax', 'BtnDashMinimal')) {
        (Get-Ui $n).Add_Click({
            Set-Preset ([string]$args[0].Tag)
            (Get-Ui 'NavTweaks').IsChecked = $true
        })
    }

    (Get-Ui 'SearchBox').Add_TextChanged({
        $q = ([string](Get-Ui 'SearchBox').Text).Trim().ToLower()
        foreach ($g in $script:GroupUi) {
            $any = $false
            foreach ($id in $g.Ids) {
                $tw = $script:TweakById[$id]
                $match = ($q -eq '') -or $tw.Name.ToLower().Contains($q) -or $tw.Desc.ToLower().Contains($q)
                if ($match) { $script:Boxes[$id].Visibility = 'Visible'; $any = $true }
                else { $script:Boxes[$id].Visibility = 'Collapsed' }
            }
            if ($any) { $g.Section.Visibility = 'Visible' } else { $g.Section.Visibility = 'Collapsed' }
        }
    })

    (Get-Ui 'BtnPStandard').Add_Click({ Set-Preset 'Standard' })
    (Get-Ui 'BtnPGaming').Add_Click({ Set-Preset 'Gaming' })
    (Get-Ui 'BtnPMax').Add_Click({ Set-Preset 'Max' })
    (Get-Ui 'BtnPMinimal').Add_Click({ Set-Preset 'Minimal' })
    (Get-Ui 'BtnPClear').Add_Click({ Set-Preset 'Clear' })
    (Get-Ui 'BtnPLean').Add_Click({ Set-Preset 'Lean' })
    (Get-Ui 'BtnLean').Add_Click({ Invoke-LeanMode })
    (Get-Ui 'BtnLeanProcs').Add_Click({ (Get-Ui 'NavProcs').IsChecked = $true })
    (Get-Ui 'BtnBoost').Add_Click({ Set-Boost (-not $script:BoostOn) })
    (Get-Ui 'BtnCheckOpen').Add_Click({ (Get-Ui 'NavCheck').IsChecked = $true })
    (Get-Ui 'BtnCkScan').Add_Click({ if ((-not $script:Busy) -and (-not $script:CheckBusy)) { $script:CheckLoaded = $false; Build-CheckUi } })
    (Get-Ui 'BtnCkFix').Add_Click({ Invoke-CheckFixAll })
    (Get-Ui 'BtnPrScan').Add_Click({ if (-not $script:Busy) { $script:ProcLoaded = $false; Build-ProcUi } })
    (Get-Ui 'BtnPrHelpers').Add_Click({ Set-ProcSelection 'helpers' })
    (Get-Ui 'BtnPrBg').Add_Click({ Set-ProcSelection 'background' })
    (Get-Ui 'BtnPrNone').Add_Click({ Set-ProcSelection 'none' })
    (Get-Ui 'BtnPrEnd').Add_Click({ Invoke-ProcAction 'end' })
    (Get-Ui 'BtnPrOff').Add_Click({ Invoke-ProcAction 'off' })
    (Get-Ui 'BtnPrSvcOff').Add_Click({ Invoke-SvcAction })
    (Get-Ui 'BtnRun').Add_Click({ Invoke-Selected 'Apply' })
    (Get-Ui 'BtnUndo').Add_Click({ Invoke-Selected 'Undo' })

    (Get-Ui 'BtnInstallFeatures').Add_Click({ Install-SelectedFeatures })
    (Get-Ui 'BtnDbRecommended').Add_Click({ Set-DebloatSelection 'recommended' })
    (Get-Ui 'BtnDbAll').Add_Click({ Set-DebloatSelection 'all' })
    (Get-Ui 'BtnDbNone').Add_Click({ Set-DebloatSelection 'none' })
    (Get-Ui 'BtnDbScan').Add_Click({ if (-not $script:Busy) { $script:DebloatLoaded = $false; Build-DebloatUi } })
    (Get-Ui 'BtnDbRemove').Add_Click({ Remove-SelectedApps })
    (Get-Ui 'BtnShortcut').Add_Click({ New-ShoyShortcuts })
    (Get-Ui 'BtnUpdDefault').Add_Click({ Set-Updates 'Default' })
    (Get-Ui 'BtnUpdSecurity').Add_Click({ Set-Updates 'Security' })
    (Get-Ui 'BtnUpdDisable').Add_Click({ Set-Updates 'Disable' })

    (Get-Ui 'BtnDevAuto').Add_Click({ Set-DeviceMode 'Auto' })
    (Get-Ui 'BtnDevPC').Add_Click({ Set-DeviceMode 'PC' })
    (Get-Ui 'BtnDevLaptop').Add_Click({ Set-DeviceMode 'Laptop' })
    (Get-Ui 'BtnRefresh').Add_Click({ Update-ProcInfo })
    (Get-Ui 'BtnSpecsRefresh').Add_Click({ Update-Specs })
    (Get-Ui 'BtnStorageScan').Add_Click({ Update-ShoyStorage })
    (Get-Ui 'TxtStorageFilter').Add_TextChanged({ Render-ShoyStorageApps })
    (Get-Ui 'CmbStorageSort').Add_SelectionChanged({ if($script:StorageApps){Render-ShoyStorageApps} })
    (Get-Ui 'BtnOpenApps').Add_Click({ Start-Process 'ms-settings:appsfeatures' })
    (Get-Ui 'BtnAccentPick').Add_Click({ Invoke-ShoyColorDialog })
    (Get-Ui 'BtnRepBefore').Add_Click({ Invoke-ReportSnapshot 'before' })
    (Get-Ui 'BtnRepAfter').Add_Click({ Invoke-ReportSnapshot 'after' })
    (Get-Ui 'BtnProfBalanced').Add_Click({ Invoke-Profile 'balanced' })
    (Get-Ui 'BtnProfLaptop').Add_Click({ Invoke-Profile 'laptop' })
    (Get-Ui 'BtnProfRestore').Add_Click({ Invoke-Profile 'restore' })
    (Get-Ui 'BtnRepExport').Add_Click({ Export-ShoyReport })
    (Get-Ui 'BtnRepCopy').Add_Click({ if ($script:ReportText) { Set-Clipboard -Value $script:ReportText; Show-Toast 'Report copied' } })
    (Get-Ui 'BtnAccentApply').Add_Click({ Set-AccentHex ([string](Get-Ui 'TxtAccentHex').Text) })
    (Get-Ui 'BtnWallCustom').Add_Click({
        $dlg = New-Object Microsoft.Win32.OpenFileDialog
        $dlg.Filter = 'Image files|*.png;*.jpg;*.jpeg;*.bmp;*.gif|All files|*.*'
        $dlg.Title = 'Choose a wallpaper image'
        if ($dlg.ShowDialog()) { Set-ShoyWallpaper $dlg.FileName }
    })
    (Get-Ui 'BtnWallDefault').Add_Click({
        $p = Join-Path (Split-Path -Parent $script:SelfPath) 'shoy_background.jpg'
        if (Test-Path -LiteralPath $p) { Set-ShoyWallpaper $p }
        else { (Get-Ui 'Wallpaper').Source = $null; Remove-Item (Join-Path $script:Root 'wallpaper.path') -Force -ErrorAction SilentlyContinue }
    })
    (Get-Ui 'BtnSpecsCopy').Add_Click({
        if ($script:SpecsText) { Set-Clipboard -Value $script:SpecsText.ToString(); Write-Log 'Specs copied to the clipboard.'; Show-Toast 'Specs copied to the clipboard' }
    })
    (Get-Ui 'BtnTaskMgr').Add_Click({ Start-Process -FilePath 'taskmgr.exe' })
    (Get-Ui 'BtnRestoreAll').Add_Click({
        if ($script:Busy) { return }
        $script:Busy = $true
        try {
            [void](Invoke-BgFn 'Restore-AllCore')
            Write-Log 'Services, tasks and startup entries restored from the backup. Restart your PC.'
        } catch {
            Write-Log ('Error: ' + $_.Exception.Message)
        } finally {
            $script:Busy = $false
        }
    })
    (Get-Ui 'BtnSysRestore').Add_Click({ Start-Process -FilePath 'rstrui.exe' })
    (Get-Ui 'BtnOpenBackup').Add_Click({ Start-Process -FilePath 'explorer.exe' -ArgumentList $script:BakDir })
    (Get-Ui 'BtnClearLog').Add_Click({ $script:LogBox.Clear() })

    $script:StatTimer = New-Object System.Windows.Threading.DispatcherTimer
    $script:StatTimer.Interval = [TimeSpan]::FromSeconds(2)
    $script:StatTimer.Add_Tick({ Update-Stats })

    Update-DeviceUi
    Update-SelectedCount
    Start-DeviceWatch
    Start-DeviceScan
    Show-Page 'Dash'
    [void]$script:Window.Dispatcher.BeginInvoke([System.Windows.Threading.DispatcherPriority]::Background, [Action]{ try { Show-DeltaAfterRestart } catch { } })
    Write-Log ('shoy ' + $script:Version + ' is ready.')
    Write-Log 'Pick a preset (Standard, Gaming or Max), look through the list and press Run. Every preset starts with a restore point.'
    $script:StatTimer.Start()

    [void]$script:Window.ShowDialog()
    $script:StatTimer.Stop()
} catch {
    Show-Fatal ('shoy stopped:' + "`r`n" + $_.Exception.Message + "`r`n" + $_.ScriptStackTrace)
}
