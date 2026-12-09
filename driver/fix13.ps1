# Emergency rollback: detach every filter we ever installed from the Apple keyboard.
# Run as administrator (from the laptop keyboard if the Magic Keyboard stops working).
$ErrorActionPreference = 'Continue'
$log = 'D:\keyboard-fix\driver\fix13-log.txt'
function Log($m) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding ASCII
}
Set-Content -Path $log -Value '' -Encoding ASCII

$ours = '^(AppleKbdProbe|AppleMagKbdFilter|AppleKeyMedia|UsbTap|HidTap)'
$enumRoots = @('HKLM:\SYSTEM\CurrentControlSet\Enum\HID', 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB')

function Get-PropArr($key, [string]$name) {
    $item = Get-Item -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
    if (-not $item) { return @() }
    $prop = $item.PSObject.Properties[$name]
    if (-not $prop) { return @() }
    return @($prop.Value)
}

$keys = @()
foreach ($root in $enumRoots) {
    $keys += Get-ChildItem -LiteralPath $root -Recurse -ErrorAction SilentlyContinue |
             Where-Object { $_.Name -like '*VID_05AC&PID_0320*' }
}

Log '=== remove our filters from every Apple node ==='
foreach ($k in $keys) {
    foreach ($name in @('LowerFilters', 'UpperFilters')) {
        $cur = Get-PropArr $k $name
        if ($cur.Count -eq 0) { continue }
        $keep = @($cur | Where-Object { $_ -notmatch $ours })
        if (($keep -join ',') -ne ($cur -join ',')) {
            if ($keep.Count -eq 0) { Remove-ItemProperty -LiteralPath $k.PSPath -Name $name -ErrorAction SilentlyContinue }
            else { New-ItemProperty -LiteralPath $k.PSPath -Name $name -PropertyType MultiString -Value $keep -Force | Out-Null }
            Log ('  ' + $name + ' -> ' + ($keep -join ',') + ' on ' + $k.PSChildName)
        }
    }
}

Log '=== delete our services ==='
Get-Service | Where-Object { $_.Name -match $ours } | ForEach-Object {
    & sc.exe stop $_.Name | Out-Null
    & sc.exe delete $_.Name | Out-Null
    Log ('  deleted ' + $_.Name)
}

Log '=== stop agent ==='
Get-Process AppleKeyMediaAgent -ErrorAction SilentlyContinue | Stop-Process -Force
$lnk = Join-Path ([Environment]::GetFolderPath('Startup')) 'AppleKeyMediaAgent.lnk'
if (Test-Path $lnk) { Remove-Item -LiteralPath $lnk -Force; Log '  removed autostart shortcut' }

Log '=== restart Apple devices ==='
foreach ($d in (Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like '*VID_05AC&PID_0320*' })) {
    & pnputil.exe /restart-device "$($d.InstanceId)" | Out-Null
    Start-Sleep -Milliseconds 600
    $st = 'unknown'
    try { $st = (Get-PnpDevice -InstanceId $d.InstanceId -ErrorAction Stop).Status } catch {}
    Log ('  ' + $st + '  ' + $d.InstanceId)
}

Log '=== done: keyboard is back to stock behaviour ==='
Read-Host 'Press Enter to close'
