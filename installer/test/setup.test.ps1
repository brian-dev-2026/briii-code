# Tests installer/setup.iss itself (install, staged updates, uninstall) with a tiny fake app and
# its own AppId, so an installed Briii Code is never touched. Needs Inno Setup 6.
# Run: powershell -NoProfile -File installer/test/setup.test.ps1
$ErrorActionPreference = 'Stop'
$failed = 0
function Check($name, [scriptblock]$test) {
	try { if (& $test) { "ok   $name" } else { $script:failed++; "FAIL $name" } }
	catch { $script:failed++; "FAIL $name - $($_.Exception.Message)" }
}

$iscc = @("$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe", "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6 not found' }
$id = [guid]::NewGuid().ToString()
$name = "Briii setup test $($id.Substring(0, 8))"
$root = Join-Path $env:TEMP "briii-setup-test-$($id.Substring(0, 8))"
$source = Join-Path $root 'source'
$app = Join-Path $root 'app'
$uninstallKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\{$id}_is1"

# A fake app: an exe and 200 files, enough for the uninstall log's size to show what it records.
New-Item -ItemType Directory -Force "$source\resources", "$source\bin" | Out-Null
Copy-Item "$env:SystemRoot\System32\where.exe" "$source\Fake App.exe"
1..200 | ForEach-Object { [IO.File]::WriteAllText("$source\resources\file-$_.txt", 'x') }
[IO.File]::WriteAllText("$source\bin\fake.cmd", '@echo off')

function Build-Setup([string]$version) {
	$brand = Join-Path $root 'brand.iss'
	@"
#define AppName "$name"
#define AppVersion "$version"
#define AppPublisher "Briii test"
#define AppId "{{$id}"
#define AppMutex "briii-setup-test-$id"
#define AppUserModelId "Briii.SetupTest"
#define AppCli "fake"
#define ExeName "Fake App"
#define RegName "BriiiSetupTest"
#define UrlProtocol "briii-setup-test"
#define IconFile "$(Join-Path $PSScriptRoot '..\..\brand\icons\app.ico')"
#define SourceDir "$source"
#define OutputDir "$root"
#define OutputBaseFilename "setup-$version"
#define TopLevelItems "$((Get-ChildItem -LiteralPath $source -Force | ForEach-Object Name) -join '|')"
"@ | Set-Content $brand -Encoding UTF8
	& $iscc /Q "/DBrandInclude=$brand" (Join-Path $PSScriptRoot '..\setup.iss') | Out-Null
	if ($LASTEXITCODE) { throw "ISCC exit $LASTEXITCODE" }
	return Join-Path $root "setup-$version.exe"
}
# /TASKS= with nothing: no PATH entry, no context menus; /NOSHELL=1: no Explorer registration.
function Invoke-Setup([string]$exe, [string[]]$more = @()) {
	$p = Start-Process $exe -Wait -PassThru -ArgumentList (@('/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART', '/CURRENTUSER', '/NOSHELL=1', '/TASKS=""', "/DIR=`"$app`"") + $more)
	return $p.ExitCode
}

try {
	$v1 = Build-Setup '1'
	$v2 = Build-Setup '2'
	$r = Invoke-Setup $v1
	$first = (Get-Item "$app\unins000.dat").Length
	Check 'a first install works' { $r -eq 0 -and (Test-Path "$app\resources\file-200.txt") }

	# An update that Windows cut short leaves setup's temp copy of the uninstaller behind.
	[IO.File]::WriteAllText("$app\is-TEST12345.tmp", 'x')
	$codes = 1..3 | ForEach-Object { Invoke-Setup $v2 @('/update=1', '/NOCLOSEAPPLICATIONS') }
	$after = (Get-Item "$app\unins000.dat").Length
	Check 'staged updates work' { ($codes -join ',') -eq '0,0,0' -and (Test-Path "$app\resources\file-200.txt") -and -not (Test-Path "$app\_") }
	Check "updates do not grow the uninstall log ($first -> $after bytes)" { $after -lt 1.5 * $first }
	Check "an interrupted update's temp file is cleaned up" { -not (Test-Path "$app\is-*.tmp") }

	$p = Start-Process "$app\unins000.exe" -Wait -PassThru -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'
	# The uninstaller finishes from a temp copy; give it a moment.
	for ($i = 0; $i -lt 20 -and (Test-Path $app); $i++) { Start-Sleep -Milliseconds 500 }
	Check 'uninstalling after updates leaves nothing behind' {
		if (Test-Path $app) { throw "left: $((Get-ChildItem $app -Recurse -Force | Select-Object -First 5 | ForEach-Object Name) -join ', ') (folder still there)" }
		$p.ExitCode -eq 0 -and -not (Test-Path $uninstallKey) -and
			-not (Test-Path "$([Environment]::GetFolderPath('Programs'))\$name.lnk")
	}
} finally {
	if (Test-Path "$app\unins000.exe") { Start-Process "$app\unins000.exe" -Wait -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', '/NORESTART'; Start-Sleep 2 }
	Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { "$failed failed"; exit 1 }
'all passed'
