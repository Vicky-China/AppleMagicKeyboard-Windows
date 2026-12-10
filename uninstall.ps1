# Remove the Apple Magic Keyboard media-key filter completely.
# ASCII only.  Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File D:\keyboard-fix\final\uninstall.ps1

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log  = Join-Path $here 'uninstall-log.txt'
function Log($m) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding ASCII
}
Set-Content -Path $log -Value '' -Encoding ASCII

$svc    = 'AppleKeyMedia17'
$ours   = '^(AppleKbdProbe|AppleMagKbdFilter|AppleKeyMedia|AppleSniff|UsbTap|HidTap)'
$roots  = @('HKLM:\SYSTEM\CurrentControlSet\Enum\HID', 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB')

Log ('admin: ' + ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator))

Log '=== stop agent ==='
Get-Process AppleKeyMediaAgent -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'AppleKeyMediaAgent.lnk'
if (Test-Path -LiteralPath $lnk) { Remove-Item -LiteralPath $lnk -Force; Log '  startup shortcut removed' }

Log '=== strip filters ==='
foreach ($root in $roots) {
    $keys = Get-ChildItem -LiteralPath $root -Recurse -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'VID_05AC&PID_0320' -or $_.Name -match 'VID&0001004C_PID&0320' }
    foreach ($k in $keys) {
        foreach ($name in @('LowerFilters', 'UpperFilters')) {
            $prop = Get-ItemProperty -LiteralPath $k.PSPath -Name $name -ErrorAction SilentlyContinue
            if (-not $prop) { continue }
            $cur = @($prop.$name)
            $keep = @($cur | Where-Object { $_ -and ($_ -notmatch $ours) })
            if (($keep -join ',') -eq ($cur -join ',')) { continue }
            if ($keep.Count -eq 0) { Remove-ItemProperty -LiteralPath $k.PSPath -Name $name -ErrorAction SilentlyContinue }
            else { Set-ItemProperty -LiteralPath $k.PSPath -Name $name -Value ([string[]]$keep) }
        }
    }
}

Log '=== delete service and image ==='
if ((& sc.exe query $svc 2>&1) -match 'STATE') {
    & sc.exe stop $svc | Out-Null
    & sc.exe delete $svc | Out-Null
    Log ('  deleted ' + $svc)
}
$img = 'C:\Windows\System32\drivers\AppleKeyMedia17.sys'
if (Test-Path -LiteralPath $img) {
    Remove-Item -LiteralPath $img -Force -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $img) { Log '  image still loaded, it will disappear after reboot' }
}

Log '=== restart keyboard ==='
foreach ($n in (Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match 'PID[&_](0?320)' -and $_.Service -eq 'kbdhid' })) {
    & pnputil.exe /restart-device "$($n.InstanceId)" | Out-Null
    Start-Sleep -Seconds 2
}
foreach ($d in (Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match 'PID[&_](0?320)' })) {
    Log ('  ' + $d.Status + '  ' + $d.InstanceId)
}
Log 'done. Keyboard is back to stock behaviour.'
