# Tests for installer/staged-update.iss (the staged update swap). Needs Inno Setup 6.
# Run: powershell -NoProfile -File installer/test/swap.test.ps1
$ErrorActionPreference = 'Stop'
$failed = 0
function Check($name, [scriptblock]$test) {
	try { if (& $test) { "ok   $name" } else { $script:failed++; "FAIL $name" } }
	catch { $script:failed++; "FAIL $name - $($_.Exception.Message)" }
}

$iscc = @("$env:LOCALAPPDATA\Programs\Inno Setup 6\ISCC.exe", "${env:ProgramFiles(x86)}\Inno Setup 6\ISCC.exe", "$env:ProgramFiles\Inno Setup 6\ISCC.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $iscc) { throw 'Inno Setup 6 not found' }
$root = Join-Path $env:TEMP "briii-swap-test-$([guid]::NewGuid().ToString('N').Substring(0, 8))"
New-Item -ItemType Directory $root | Out-Null
$exe = Join-Path $root 'swap-test.exe'
& $iscc /Q "/O$root" (Join-Path $PSScriptRoot 'swap-test.iss') | Out-Null
if ($LASTEXITCODE) { throw "ISCC exit $LASTEXITCODE" }

# An installed app (old) with a staged update (new) in <app>\_.
function New-App([string]$name) {
	$app = Join-Path $root $name
	foreach ($v in @(@{ dir = $app; text = 'old' }, @{ dir = "$app\_"; text = 'new' })) {
		New-Item -ItemType Directory -Force "$($v.dir)\resources" | Out-Null
		[IO.File]::WriteAllText("$($v.dir)\resources\a.txt", $v.text)
		[IO.File]::WriteAllText("$($v.dir)\app.dll", $v.text)
	}
	return $app
}
function Invoke-Swap([string]$app, [int]$killAfter = 30, [int]$giveUp = 60) {
	$result = Join-Path $root "$([IO.Path]::GetFileName($app)).result"
	Start-Process $exe -Wait -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', "/app=`"$app`"", '/items="resources|app.dll"', "/killafter=$killAfter", "/giveup=$giveUp", "/result=`"$result`"" | Out-Null
	return (Get-Content $result -Raw -ErrorAction SilentlyContinue)
}
$readNew = { param($app) (Get-Content "$app\resources\a.txt" -Raw) -eq 'new' -and (Get-Content "$app\app.dll" -Raw) -eq 'new' }

# The background extension's block in workbench.html (non-ASCII, as in a real image path).
$html = 'resources\app\out\vs\code\electron-browser\workbench\workbench.html'
$utf8 = New-Object Text.UTF8Encoding $false
$block = "<!-- vscode-background-start background.ver.3.1.0 -->`n<script>/* C:/Users/Jos$([char]0xE9)/$([char]0x58C1)$([char]0x7EB8).png */</script>`n<!-- vscode-background-end -->"
function Write-Html([string]$path, [string]$text) {
	New-Item -ItemType Directory -Force (Split-Path $path) | Out-Null
	[IO.File]::WriteAllText($path, $text, $utf8)
}
function Read-Html([string]$path) { [IO.File]::ReadAllText($path, $utf8) }
function Invoke-Carry([string]$from, [string]$to) {
	$result = Join-Path $root 'carry.result'
	Start-Process $exe -Wait -ArgumentList '/VERYSILENT', '/SUPPRESSMSGBOXES', "/carryfrom=`"$from`"", "/carryto=`"$to`"", "/result=`"$result`"" | Out-Null
	return (Get-Content $result -Raw -ErrorAction SilentlyContinue)
}
$count = { param($text) ([regex]::Matches($text, 'vscode-background-start')).Count }
# The extension also lets its inline script run: it adds 'unsafe-inline' after script-src.
$cspOff = "<meta content=`"script-src`n`t'self';`">"
$cspOn = "<meta content=`"script-src 'unsafe-inline'`n`t'self';`">"

try {
	$app = New-App 'plain'
	$r = Invoke-Swap $app
	Check 'with nothing in the way, the update is swapped in' { $r -eq 'ok' -and (& $readNew $app) -and -not (Test-Path "$app\_") }

	# Something outside the app keeps a file open for 6 s (a terminal or server shutting down).
	$app = New-App 'busy'
	$holder = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "`$f = [IO.File]::Open('$app\resources\a.txt', 'Open', 'Read', 'None'); Start-Sleep 6; `$f.Close()"
	Start-Sleep 2
	$r = Invoke-Swap $app
	$holder.WaitForExit()
	Check 'a file in use for a few seconds delays the swap, then it succeeds' { $r -eq 'ok' -and (& $readNew $app) }

	# A program left running from the app folder (an orphaned ruff.exe or OpenConsole.exe).
	$app = New-App 'leftover'
	Copy-Item "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" "$app\resources\leftover.exe"
	$left = Start-Process "$app\resources\leftover.exe" -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "`$f = [IO.File]::Open('$app\resources\a.txt', 'Open', 'Read', 'None'); Start-Sleep 600"
	Start-Sleep 2
	$r = Invoke-Swap $app -killAfter 4 -giveUp 40
	$left.WaitForExit(10000) | Out-Null # a killed process can still hold its files for a moment
	Check 'a program left running from the app folder is closed, then the swap succeeds' { $r -eq 'ok' -and (& $readNew $app) -and $left.HasExited }
	if (-not $left.HasExited) { $left.Kill() }

	# A window open from the app folder is someone using Briii Code (its mutex not created yet, or
	# missing as before 2026-12-23): never close it. Give up instead, leaving the old version whole.
	$app = New-App 'window'
	Copy-Item "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" "$app\resources\windowed.exe"
	$win = Start-Process "$app\resources\windowed.exe" -PassThru -WindowStyle Minimized -ArgumentList '-NoProfile', '-Command', "`$f = [IO.File]::Open('$app\resources\a.txt', 'Open', 'Read', 'None'); Start-Sleep 600"
	for ($i = 0; $i -lt 20 -and $win.MainWindowHandle -eq 0; $i++) { Start-Sleep -Milliseconds 250; $win.Refresh() }
	$r = Invoke-Swap $app -killAfter 2 -giveUp 8
	$alive = -not $win.HasExited
	if ($alive) { $win.Kill(); $win.WaitForExit() }
	Check 'a program with a window open from the app folder is never closed' { $win.MainWindowHandle -ne 0 -and $alive -and $r -eq 'failed' -and (Get-Content "$app\app.dll" -Raw) -eq 'old' }

	# Something outside the app never lets go: give up, and leave the old version whole.
	$app = New-App 'stuck'
	$stuck = Start-Process powershell -PassThru -WindowStyle Hidden -ArgumentList '-NoProfile', '-Command', "`$f = [IO.File]::Open('$app\resources\a.txt', 'Open', 'Read', 'None'); Start-Sleep 600"
	Start-Sleep 2
	$r = Invoke-Swap $app -killAfter 2 -giveUp 8
	$stuck.Kill()
	$stuck.WaitForExit()
	Check 'a file that stays in use makes it give up, with the old version intact' { $r -eq 'failed' -and (Get-Content "$app\resources\a.txt" -Raw) -eq 'old' -and (Get-Content "$app\app.dll" -Raw) -eq 'old' }

	# The background extension patches the installed workbench.html; an update must keep it.
	$app = New-App 'background'
	Write-Html "$app\$html" "<html>$cspOn old`n$block`n</html>"
	Write-Html "$app\_\$html" "<html>$cspOff new`n</html>"
	$r = Invoke-Swap $app
	$t = Read-Html "$app\$html"
	Check 'a background applied to the old version is carried into the update' { $r -eq 'ok' -and $t -eq "<html>$cspOn new`n$block`n</html>" }

	$app = New-App 'nobackground'
	Write-Html "$app\$html" "<html>$cspOff old`n</html>"
	Write-Html "$app\_\$html" "<html>$cspOff new`n</html>"
	$r = Invoke-Swap $app
	Check "without a background, the update's workbench.html is left as built" { $r -eq 'ok' -and (Read-Html "$app\$html") -eq "<html>$cspOff new`n</html>" }

	# A manual install: setup keeps a copy of the old workbench.html, then carries from it.
	$from = Join-Path $root 'before.html'; $to = Join-Path $root 'after.html'
	Write-Html $from "<html>$cspOn old`n$block`n</html>"
	Write-Html $to "<html>$cspOff new`n</html>"
	$r1 = Invoke-Carry $from $to
	$r2 = Invoke-Carry $from $to
	$t = Read-Html $to
	Check 'carrying the background keeps it byte for byte, and twice adds it only once' { $r1 -eq 'ok' -and $r2 -eq 'ok' -and $t -eq "<html>$cspOn new`n$block`n</html>" -and (& $count $t) -eq 1 }
} finally {
	Get-Process leftover, windowed -ErrorAction SilentlyContinue | Stop-Process -Force -ErrorAction SilentlyContinue
	Start-Sleep 1
	Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}
if ($failed) { "$failed failed"; exit 1 }
'all passed'
