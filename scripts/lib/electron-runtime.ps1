# Electron runtime swap (used by build.ps1 and verify.ps1). Briii only moves when VSCodium
# releases, and VSCodium can fall behind on security fixes in Electron's Node. VSCodium ships
# stock Electron (its exe's fuses match electron.exe's), so build.ps1 replaces a runtime whose
# Node is too old with a fixed Electron release of the same major version: same Chromium and
# native-module ABI. It turns itself off once VSCodium ships a Node that is new enough.

$ElectronSwap = @{
	# VS Code 1.149 and 1.150 ship this Electron (Node 24.22.3).
	version = '43.8.13'
	# electron-v43.8.13-win32-x64.zip, as in the release's SHASUMS256.txt.
	sha256 = '305bc5a79c5f0c67918a6a368a71755c780f6160a679a9dfc815c8aa79c00e52'
	# CVE-2026-111497 (Node Brotli decompression RCE, exploited) is fixed from Node 24.22.1.
	minNode = '24.22.1'
}

# The Electron and Node versions an Electron exe runs (as [version]s), read by running it as Node.
function Get-ElectronRuntime([string]$Exe) {
	$Exe = (Resolve-Path -LiteralPath $Exe -ErrorAction Stop).Path
	$ErrorActionPreference = 'Continue'   # stderr from a native exe must not throw in PS 5.1
	$saved = $env:ELECTRON_RUN_AS_NODE
	$env:ELECTRON_RUN_AS_NODE = '1'
	# Electron is a GUI-subsystem exe: PowerShell only waits for it and reads its output through a pipe.
	# No quotes in the script: PowerShell 5.1 drops inner double quotes from native arguments.
	try { $out = & $Exe -p 'String([process.versions.electron,process.versions.node])' 2>$null | Out-String }
	finally { $env:ELECTRON_RUN_AS_NODE = $saved }
	$electron, $node = $out.Trim() -split ','
	if ($LASTEXITCODE -ne 0 -or -not $node) { throw "Could not read Electron's versions from $Exe (exit code $LASTEXITCODE, output '$out')." }
	@{ electron = [version]$electron; node = [version]$node }
}

# 'keep' when the app's Node is new enough, 'swap' when the pinned Electron replaces it.
# Throws when the pinned Electron can't be used, so a vulnerable runtime is never shipped quietly.
function Get-ElectronSwapPlan([version]$Electron, [version]$Node, $Swap = $ElectronSwap) {
	if ($Node -ge [version]$Swap.minNode) { return 'keep' }
	$pinned = [version]$Swap.version
	$why = "VSCodium's Electron $Electron has Node $Node, older than $($Swap.minNode)"
	if ($Electron.Major -ne $pinned.Major) {
		throw "$why, and the pinned Electron $pinned is a different major version. Pin a fixed $($Electron.Major).x release in scripts/lib/electron-runtime.ps1."
	}
	if ($Electron -ge $pinned) {
		throw "$why, and the pinned Electron $pinned is no newer. Pin a newer fixed release in scripts/lib/electron-runtime.ps1."
	}
	'swap'
}
