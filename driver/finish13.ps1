$ErrorActionPreference = 'Continue'
$log = 'D:\keyboard-fix\driver\finish13-log.txt'
function Log($m) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding ASCII
}
Set-Content -Path $log -Value '' -Encoding ASCII

$ours = '^(AppleKbdProbe|AppleMagKbdFilter|UsbTap|HidTap)'
$enumRoots = @('HKLM:\SYSTEM\CurrentControlSet\Enum\HID', 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB')

function Get-PropArr($key, [string]$name) {
    $item = Get-Item -LiteralPath $key.PSPath -ErrorAction SilentlyContinue
    if (-not $item) { return @() }
    $prop = $item.PSObject.Properties[$name]
    if (-not $prop) { return @() }
    return @($prop.Value)
}
function Find-AppleKeys {
    $out = @()
    foreach ($root in $enumRoots) {
        $out += Get-ChildItem -LiteralPath $root -Recurse -ErrorAction SilentlyContinue |
                Where-Object { $_.Name -like '*VID_05AC&PID_0320*' }
    }
    return $out
}

Log '=== strip leftover probe filters ==='
foreach ($k in (Find-AppleKeys)) {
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

Log '=== delete leftover services ==='
foreach ($svc in @('AppleKbdProbe9','AppleKbdProbe10','AppleKbdProbe11','AppleKbdProbe12','AppleMagKbdFilter6','AppleMagKbdFilter12','AppleMagKbdFilter13','AppleMagKbdFilter14','UsbTap','UsbTap2','UsbTap3','HidTap')) {
    $x = Get-Service $svc -ErrorAction SilentlyContinue
    if ($x) { & sc.exe stop $svc | Out-Null; & sc.exe delete $svc | Out-Null; Log ('  deleted ' + $svc) }
}

Log '=== delete leftover driver files ==='
Get-ChildItem 'C:\Windows\System32\drivers' -Filter '*.sys' -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^(AppleKbdProbe|AppleMagKbdFilter|UsbTap|HidTap)' } |
    ForEach-Object {
        try { Remove-Item -LiteralPath $_.FullName -Force -ErrorAction Stop; Log ('  removed ' + $_.Name) }
        catch { Log ('  locked ' + $_.Name + ' (gone after reboot)') }
    }

Log '=== state ==='
foreach ($k in (Find-AppleKeys)) {
    $lf = (Get-PropArr $k 'LowerFilters') -join ','
    $uf = (Get-PropArr $k 'UpperFilters') -join ','
    if ($lf -or $uf) { Log ('  ' + $k.PSChildName + ' LF=' + $lf + ' UF=' + $uf) }
}
foreach ($svc in @('AppleKeyMedia13')) {
    $x = Get-Service $svc -ErrorAction SilentlyContinue
    if ($x) { Log ('  ' + $svc + ': ' + $x.Status) } else { Log ('  ' + $svc + ': absent') }
}
Log '=== done ==='
Read-Host 'Press Enter to close'
