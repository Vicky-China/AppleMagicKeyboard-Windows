$ErrorActionPreference = 'Continue'
$log = 'D:\keyboard-fix\driver\deploy14-log.txt'
function Log($m) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding ASCII
}
Set-Content -Path $log -Value '' -Encoding ASCII

$thumb   = 'A99A5CC0925C47F8DB91066510E7A1E50A65C415'
$src     = 'D:\keyboard-fix\driver\AppleKeyMedia14.sys'
$dst     = 'C:\Windows\System32\drivers\AppleKeyMedia14.sys'
$svc     = 'AppleKeyMedia14'
$devTxt  = 'D:\keyboard-fix\agent\device.txt'
$agent   = 'D:\keyboard-fix\agent\AppleKeyMediaAgent.exe'
$ours    = '^(AppleKbdProbe|AppleMagKbdFilter|AppleKeyMedia|UsbTap|HidTap)'
$enumRoots = @('HKLM:\SYSTEM\CurrentControlSet\Enum\HID', 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB')

function Get-PropArr($key, [string]$name) {
    $item = Get-Item -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
    if (-not $item) { return @() }
    $prop = $item.PSObject.Properties[$name]
    if (-not $prop) { return @() }
    return @($prop.Value)
}
function Set-PropArr($key, [string]$name, [string[]]$arr) {
    $clean = @($arr | Where-Object { $_ -and $_.Trim().Length -gt 0 })
    if ($clean.Count -eq 0) {
        Remove-ItemProperty -LiteralPath $key.PSPath -Name $name -ErrorAction SilentlyContinue
        Log ('  ' + $name + ' cleared on ' + $key.PSChildName)
    } else {
        New-ItemProperty -LiteralPath $key.PSPath -Name $name -PropertyType MultiString -Value $clean -Force | Out-Null
        Log ('  ' + $name + ' = ' + ($clean -join ',') + ' on ' + $key.PSChildName)
    }
}
function Find-AppleKeys {
    $out = @()
    foreach ($root in $enumRoots) {
        $keys = Get-ChildItem -LiteralPath $root -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like '*VID_05AC&PID_0320*' }
        foreach ($k in $keys) { $out += $k }
    }
    return $out
}
function Find-InstanceKey([string]$iid) {
    $leaf = ($iid -split '\\')[-1]
    foreach ($k in (Find-AppleKeys)) {
        if ($k.PSChildName -ieq $leaf) { return $k }
    }
    return $null
}
function Strip-OurFilters {
    $hits = 0
    foreach ($k in (Find-AppleKeys)) {
        foreach ($name in @('LowerFilters', 'UpperFilters')) {
            $cur = Get-PropArr $k $name
            if ($cur.Count -eq 0) { continue }
            $keep = @($cur | Where-Object { $_ -notmatch $ours })
            if (($keep -join ',') -ne ($cur -join ',')) {
                Set-PropArr $k $name $keep
                $hits++
            }
        }
    }
    Log ('  stripped filter entries: ' + $hits)
}
function Get-Status($iid) {
    try { return (Get-PnpDevice -InstanceId $iid -ErrorAction Stop).Status } catch { return 'unknown' }
}

Log '=== step 1: strip all old filters ==='
Strip-OurFilters

Log '=== step 2: find COL01 ==='
$col01 = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue |
         Where-Object { $_.InstanceId -like '*VID_05AC&PID_0320&MI_01&COL01*' } |
         Select-Object -First 1
if (-not $col01) { Log '  COL01 NOT FOUND'; exit 1 }
$iid = $col01.InstanceId
Log ('  ' + $iid)

Log '=== step 3: restart COL01 without any filter ==='
& pnputil.exe /restart-device "$iid" | Out-Null
Start-Sleep -Seconds 4
Log ('  COL01 status: ' + (Get-Status $iid))
& sc.exe stop AppleKbdProbe12 | Out-Null
& sc.exe delete AppleKbdProbe12 | Out-Null

Log '=== step 4: sign driver ==='
$signtool = Get-ChildItem 'C:\Program Files (x86)\Windows Kits\10\bin' -Recurse -Filter signtool.exe -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -match '\\x64\\' } | Sort-Object FullName -Descending | Select-Object -First 1
if (-not $signtool) { Log '  signtool NOT FOUND'; exit 1 }
& $signtool.FullName sign /fd sha256 /sha1 $thumb /s My /sm $src | Out-Null
if ($LASTEXITCODE -ne 0) { Log ('  sign FAILED ' + $LASTEXITCODE); exit 1 }
Log ('  signature: ' + (Get-AuthenticodeSignature $src).Status)

Log '=== step 5: install service ==='
Copy-Item $src $dst -Force
& sc.exe stop $svc | Out-Null
& sc.exe delete $svc | Out-Null
Start-Sleep -Milliseconds 800
& sc.exe @('create', $svc, 'type=', 'kernel', 'start=', 'demand', 'binPath=', $dst) | Out-Null
Set-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $svc) -Name ImagePath -Value ('\SystemRoot\System32\drivers\' + $svc + '.sys')
Log ('  ImagePath: ' + (Get-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\' + $svc)).ImagePath)
& sc.exe start $svc | Out-Null
Start-Sleep -Seconds 1
Log ('  service: ' + ((& sc.exe query $svc | Select-String 'STATE').ToString().Trim()))

Log '=== step 6: attach to COL01 ==='
$key = Find-InstanceKey $iid
if (-not $key) { Log '  instance key NOT FOUND'; exit 1 }
Log ('  key: ' + $key.Name)
$lf = @(Get-PropArr $key 'LowerFilters' | Where-Object { $_ -notmatch $ours })
$lf += $svc
Set-PropArr $key 'LowerFilters' $lf

Log '=== step 7: restart COL01 and verify ==='
& pnputil.exe /restart-device "$iid" | Out-Null
Start-Sleep -Seconds 5
$st = Get-Status $iid
Log ('  COL01 status: ' + $st)
if ($st -ne 'OK') {
    Log '  attach FAILED - rolling back'
    $lf2 = @(Get-PropArr $key 'LowerFilters' | Where-Object { $_ -notmatch $ours })
    Set-PropArr $key 'LowerFilters' $lf2
    & pnputil.exe /restart-device "$iid" | Out-Null
    Start-Sleep -Seconds 5
    Log ('  after rollback: ' + (Get-Status $iid))
    exit 1
}

Log '=== step 8: device.txt + mode + agent ==='
Set-Content -Path $devTxt -Value ('\\.\AppleKeyMediaCtl_' + $svc) -Encoding ASCII
Log ('  device.txt = ' + (Get-Content $devTxt))
Set-Content -Path 'D:\keyboard-fix\agent\mode.txt' -Value '1' -Encoding ASCII
Log '  mode.txt = 1 (media on Fn, bare F = standard key)'
Get-Process AppleKeyMediaAgent -ErrorAction SilentlyContinue | Stop-Process -Force
Start-Sleep -Milliseconds 800
$newExe = 'D:\keyboard-fix\agent\AppleKeyMediaAgent.new.exe'
if (Test-Path $newExe) {
    Copy-Item $newExe $agent -Force
    Log '  agent binary replaced'
}
if (Test-Path $agent) {
    Start-Process -FilePath $agent | Out-Null
    Start-Sleep -Seconds 1
    $p = Get-Process AppleKeyMediaAgent -ErrorAction SilentlyContinue
    if ($p) { Log ('  agent running pid ' + $p.Id) } else { Log '  agent NOT running' }
}

Log '=== done ==='
Write-Host ''
Write-Host 'Test: bare F1/F2 brightness, F10/F11/F12 mute/volume, globe+F11 = normal F11.'
Read-Host 'Press Enter to close'
