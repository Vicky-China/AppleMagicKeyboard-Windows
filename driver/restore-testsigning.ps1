# Re-enable test signing for AppleKeyMedia14 and reboot.
# Run as Administrator.
$ErrorActionPreference = 'Continue'

$id = [Security.Principal.WindowsIdentity]::GetCurrent()
$pr = New-Object Security.Principal.WindowsPrincipal($id)
if (-not $pr.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Host "ERROR: not running as Administrator. Right-click -> Run as administrator." -ForegroundColor Red
    exit 1
}

Write-Host "== enable testsigning =="
bcdedit.exe /set testsigning on
Write-Host ""
Write-Host "== current bcdedit flags =="
bcdedit.exe /enum | Select-String -Pattern 'testsigning|nointegritychecks'

Write-Host ""
Write-Host "Reboot in 10 seconds to load AppleKeyMedia14 (Ctrl+C to abort)..."
Start-Sleep -Seconds 10
shutdown.exe /r /t 0
