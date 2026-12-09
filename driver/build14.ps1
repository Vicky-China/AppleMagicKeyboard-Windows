$ErrorActionPreference = 'Stop'

$here = 'D:\keyboard-fix\driver'
$src = Join-Path $here 'media14.c'
$obj = Join-Path $here 'media14.obj'
$sys = Join-Path $here 'AppleKeyMedia14.sys'

$wdk = 'C:\Program Files (x86)\Windows Kits\10'
$ver = '10.0.26100.0'
$kmInclude = Join-Path $wdk "Include\$ver\km"
$sharedInclude = Join-Path $wdk "Include\$ver\shared"
$ucrtInclude = Join-Path $wdk "Include\$ver\ucrt"
$kmLib = Join-Path $wdk "Lib\$ver\km\x64"

$vswhere = 'C:\Program Files (x86)\Microsoft Visual Studio\Installer\vswhere.exe'
$vsPath = & $vswhere -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
$msvcDir = Get-ChildItem (Join-Path $vsPath 'VC\Tools\MSVC') -Directory | Sort-Object Name -Descending | Select-Object -First 1
$msvcInclude = Join-Path $msvcDir.FullName 'include'
$clDir = Join-Path $msvcDir.FullName 'bin\Hostx64\x64'

Remove-Item $obj, $sys -ErrorAction SilentlyContinue

$clArgs = @('/nologo','/c','/kernel','/GS-','/Zl','/W4','/WX-','/D_AMD64_','/DWIN32=100','/D_WIN32_WINNT=0x0A00','/DNTDDI_VERSION=0x0A000000',"/I$kmInclude","/I$sharedInclude","/I$ucrtInclude","/I$msvcInclude","/Fo$obj",$src)
& (Join-Path $clDir 'cl.exe') @clArgs
if ($LASTEXITCODE -ne 0) { throw "cl failed with $LASTEXITCODE" }

$linkArgs = @('/nologo','/DRIVER','/SUBSYSTEM:NATIVE,6.02','/MACHINE:X64','/INCREMENTAL:NO',"/OUT:$sys",'/ENTRY:DriverEntry','/NODEFAULTLIB','/MERGE:.rdata=.data',$obj,(Join-Path $kmLib 'ntoskrnl.lib'))
& (Join-Path $clDir 'link.exe') @linkArgs
if ($LASTEXITCODE -ne 0) { throw "link failed with $LASTEXITCODE" }

$size = (Get-Item $sys).Length
Write-Host "BUILD OK: $sys ($size bytes)"
