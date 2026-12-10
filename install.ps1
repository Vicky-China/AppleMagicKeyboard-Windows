# Install / update the Apple Magic Keyboard media-key filter.
# Requires: Administrator + test signing enabled (bcdedit /set testsigning on) + reboot.
# ASCII only.  Usage:
#   powershell -NoProfile -ExecutionPolicy Bypass -File D:\keyboard-fix\final\install.ps1

$ErrorActionPreference = 'Continue'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$log  = Join-Path $here 'install-log.txt'
function Log($m) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding ASCII
}
Set-Content -Path $log -Value '' -Encoding ASCII

$svc    = 'AppleKeyMedia17'
$sysSrc = Join-Path $here 'AppleKeyMedia17.sys'
$sysDst = 'C:\Windows\System32\drivers\AppleKeyMedia17.sys'
$agent  = Join-Path $here 'AppleKeyMediaAgent.exe'
$cfgDir = 'D:\keyboard-fix\agent'
$devTxt = Join-Path $cfgDir 'device.txt'
$modeTxt = Join-Path $cfgDir 'mode.txt'
$ours   = '^(AppleKbdProbe|AppleMagKbdFilter|AppleKeyMedia|AppleSniff|UsbTap|HidTap)'
$roots  = @('HKLM:\SYSTEM\CurrentControlSet\Enum\HID', 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB')

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
Log ('admin: ' + $admin)
if (-not $admin) { Log 'ERROR: run as Administrator'; exit 1 }

$sig = (Get-AuthenticodeSignature $sysSrc).Status
Log ('driver signature: ' + $sig)
if ($sig -ne 'Valid') { Log 'ERROR: driver is not signed, aborting'; exit 2 }

Log '=== materialize config folder ==='
if (-not (Test-Path -LiteralPath $cfgDir)) { New-Item -ItemType Directory -Force -Path $cfgDir | Out-Null }

Log '=== strip old filters ==='
$keys = @()
foreach ($root in $roots) {
    $keys += Get-ChildItem -LiteralPath $root -Recurse -ErrorAction SilentlyContinue |
             Where-Object { $_.Name -match 'VID_05AC&PID_0320' -or $_.Name -match 'VID&0001004C_PID&0320' }
}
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

Log '=== install service ==='
Get-Process AppleKeyMediaAgent -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Milliseconds 600
$existing = & sc.exe query $svc 2>&1
if ($LASTEXITCODE -eq 0) { & sc.exe stop $svc | Out-Null; & sc.exe delete $svc | Out-Null; Start-Sleep -Milliseconds 800 }
Copy-Item -LiteralPath $sysSrc -Destination $sysDst -Force
& sc.exe @('create', $svc, 'type=', 'kernel', 'start=', 'demand', 'binPath=', $sysDst) | Out-Null
Set-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $svc) -Name ImagePath -Value ('\SystemRoot\System32\drivers\' + $svc + '.sys')
& sc.exe start $svc | Out-Null
Start-Sleep -Seconds 1
Log ('  service: ' + ((& sc.exe query $svc | Select-String 'STATE').ToString().Trim()))

Log '=== attach to keyboard collections ==='
$nodes = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object {
    $_.InstanceId -match 'PID[&_](0?320)' -and $_.Service -eq 'kbdhid' -and
    ($_.InstanceId -match 'VID_05AC' -or $_.InstanceId -match 'VID&0001004C')
}
if (-not $nodes) { Log '  WARNING: no keyboard collection present (plug the keyboard in)' }
foreach ($n in $nodes) {
    $leaf = ($n.InstanceId -split '\\')[-1]
    $key = $keys | Where-Object { $_.PSChildName -ieq $leaf } | Select-Object -First 1
    if (-not $key) { Log ('  key NOT FOUND: ' + $n.InstanceId); continue }
    Set-ItemProperty -LiteralPath $key.PSPath -Name LowerFilters -Value ([string[]]@($svc))
    Log ('  ' + $leaf + ' LF=[' + ((Get-ItemProperty -LiteralPath $key.PSPath -Name LowerFilters).LowerFilters -join ',') + ']')
    & pnputil.exe /restart-device "$($n.InstanceId)" | Out-Null
    Start-Sleep -Seconds 3
}

Log '=== agent ==='
Set-Content -LiteralPath $devTxt -Value ('\\.\AppleKeyMediaCtl_' + $svc) -Encoding ASCII
Set-Content -LiteralPath $modeTxt -Value '1' -Encoding ASCII
Copy-Item -LiteralPath $agent -Destination (Join-Path $cfgDir 'AppleKeyMediaAgent.exe') -Force
$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'AppleKeyMediaAgent.lnk'
$sh = New-Object -ComObject WScript.Shell
$sc = $sh.CreateShortcut($lnk)
$sc.TargetPath = Join-Path $cfgDir 'AppleKeyMediaAgent.exe'
$sc.WorkingDirectory = $cfgDir
$sc.WindowStyle = 7
$sc.Save()
Log ('  startup shortcut: ' + $lnk)
Start-Process -FilePath (Join-Path $cfgDir 'AppleKeyMediaAgent.exe') -WindowStyle Hidden
Start-Sleep -Seconds 2
$ap = Get-Process AppleKeyMediaAgent -ErrorAction SilentlyContinue
if ($ap) { Log ('  agent pid ' + $ap.Id) } else { Log '  agent NOT running' }

Log '=== state ==='
foreach ($d in (Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match 'PID[&_](0?320)' })) {
    $p = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction SilentlyContinue).Data
    Log ('  ' + $d.Status + '  problem=' + $p + '  ' + $d.InstanceId)
}
Log 'done.'
