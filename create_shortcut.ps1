# Creates a Desktop and Start menu shortcut for shoy (works in folders with spaces, e.g. "shoy_v7 3").
$dir = $PSScriptRoot
if (-not $dir) { $dir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$launcher = Join-Path $dir 'start_shoy.bat'
$ico = Join-Path $dir 'shoy.ico'
if (-not (Test-Path -LiteralPath $launcher)) {
    Write-Host ('start_shoy.bat was not found in: ' + $dir) -ForegroundColor Yellow
    exit 1
}
$failed = $false
try {
    $ws = New-Object -ComObject WScript.Shell
    $cmd = Join-Path $env:SystemRoot 'System32\cmd.exe'
    foreach ($folder in @([Environment]::GetFolderPath('Desktop'), [Environment]::GetFolderPath('Programs'))) {
        if (-not $folder) { continue }
        try {
            $lnk = Join-Path $folder 'shoy.lnk'
            $s = $ws.CreateShortcut($lnk)
            $s.TargetPath = $cmd
            $s.Arguments = ('/c ""{0}""' -f $launcher)
            $s.WorkingDirectory = $dir
            $s.WindowStyle = 7
            $s.Description = 'shoy - Windows gaming and latency optimizer'
            if (Test-Path -LiteralPath $ico) { $s.IconLocation = ($ico + ',0') }
            $s.Save()
            Write-Host ('Created: ' + $lnk) -ForegroundColor Green
        } catch {
            Write-Host ('Could not create a shortcut in ' + $folder + ': ' + $_.Exception.Message) -ForegroundColor Yellow
            $failed = $true
        }
    }
} catch {
    Write-Host ('Shortcut creation failed: ' + $_.Exception.Message) -ForegroundColor Red
    exit 2
}
if ($failed) { exit 3 }
Write-Host 'Done. The shortcut starts start_shoy.bat, shoy asks for administrator rights by itself.'
exit 0
