$log = 'D:\keyboard-fix\driver\state-log.txt'
function Log($m) {
    $line = '[' + (Get-Date -Format 'HH:mm:ss') + '] ' + $m
    Write-Host $line
    Add-Content -Path $log -Value $line -Encoding ASCII
}
Set-Content -Path $log -Value '' -Encoding ASCII

Log '=== boot config ==='
$bcd = & bcdedit /enum '{current}' 2>&1 | Out-String
foreach ($line in ($bcd -split "`r?`n")) {
    if ($line -match 'testsigning|integrity|hypervisor|vsm|bootmenupolicy') { Log ('  ' + $line.Trim()) }
}
Log ('=== secure boot: ' + (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' -Name UEFISecureBootEnabled -ErrorAction SilentlyContinue).UEFISecureBootEnabled)
Log ('=== hvci: ' + (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\DeviceGuard\Scenarios\HypervisorEnforcedCodeIntegrity' -Name Enabled -ErrorAction SilentlyContinue).Enabled)

Log '=== apple devices ==='
foreach ($d in (Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -like '*VID_05AC&PID_0320*' })) {
    Log ('  ' + $d.Status + '  ' + $d.Class + '  ' + $d.InstanceId)
}

Log '=== filter ==='
$roots = @('HKLM:\SYSTEM\CurrentControlSet\Enum\HID', 'HKLM:\SYSTEM\CurrentControlSet\Enum\USB')
foreach ($root in $roots) {
    Get-ChildItem -LiteralPath $root -Recurse -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -like '*VID_05AC&PID_0320*' } |
        ForEach-Object {
            $item = Get-Item -LiteralPath $_.PSPath
            foreach ($n in @('LowerFilters', 'UpperFilters')) {
                $p = $item.PSObject.Properties[$n]
                if ($p -and $p.Value) { Log ('  ' + $_.PSChildName + ' ' + $n + ' = ' + ((@($p.Value)) -join ',')) }
            }
        }
}

Log '=== services / agent ==='
foreach ($s in @('AppleKeyMedia13', 'AppleKeyMedia14')) {
    $x = Get-Service $s -ErrorAction SilentlyContinue
    if ($x) { Log ('  ' + $s + ': ' + $x.Status + ' start=' + $x.StartType) } else { Log ('  ' + $s + ': absent') }
}
$p = Get-Process AppleKeyMediaAgent -ErrorAction SilentlyContinue
if ($p) { Log ('  agent pid ' + $p.Id) } else { Log '  agent NOT running' }

Log '=== agent log tail ==='
$al = Join-Path $env:TEMP 'AppleKeyMediaAgent.log'
if (Test-Path $al) { Get-Content $al -Tail 15 | ForEach-Object { Log ('  ' + $_) } }

Log '=== done ==='
Read-Host 'Press Enter to close'
