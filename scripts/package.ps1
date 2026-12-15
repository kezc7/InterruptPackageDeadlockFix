# Builds InterruptPackageDeadlockFix in release through neutral paths (scripts\neutral-paths.ps1), runs its unit
# tests, packages it as an installable mod and checks that the DLL holds no local paths (pdbpaths.py):
#   dist/InterruptPackageDeadlockFix-<version>/SKSE/Plugins/InterruptPackageDeadlockFix.dll (+ readme, licence, third-party notices)
#   dist/InterruptPackageDeadlockFix-<version>.zip
# The version comes from set_version() in xmake.lua.
# Run from PowerShell 7:  pwsh -File scripts\package.ps1
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$match = Select-String -Path (Join-Path $root 'xmake.lua') -Pattern "^set_version\('([0-9.]+)'\)"
if (-not $match) { throw 'no set_version() in xmake.lua' }
$version = $match.Matches[0].Groups[1].Value
$name = 'InterruptPackageDeadlockFix'

# xmake keeps its packages, cache and temporary files in this mod's own folder, never the user folder.
$globalDir = Join-Path ([IO.Path]::GetPathRoot($root)) "xmake-global\$name"
New-Item -ItemType Directory -Force -Path $globalDir, (Join-Path $globalDir 'release\packages'),
    (Join-Path $globalDir 'cache'), (Join-Path $globalDir 'tmp') | Out-Null
# With this set, tools started by the build can't find programs beside themselves.
Remove-Item Env:NoDefaultCurrentDirectoryInExePath -ErrorAction SilentlyContinue

# Every package the lock pins must already be installed: a release build downloads nothing.
foreach ($m in [regex]::Matches([IO.File]::ReadAllText((Join-Path $root 'xmake-requires.lock')), '\["([a-z0-9]+)[ #]')) {
    $pkg = $m.Groups[1].Value
    if ($pkg -eq 'cmake') { continue }  # from the system
    $dir = Join-Path $globalDir "release\packages\$($pkg[0])\$pkg"
    if (-not (Test-Path -LiteralPath $dir)) { throw "package $pkg isn't installed in $dir; a release build downloads nothing (copy it from a neutral build's release\packages)" }
}

# A release always starts from an empty build\ and .xmake\: MSVC merges type records from earlier builds, with their
# local paths, into the shared compile PDB, and /pathmap only rewrites the paths it sees in this run.
foreach ($dir in @((Join-Path $root 'build'), (Join-Path $root '.xmake'))) {
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
}
$lockPath = Join-Path $root 'xmake-requires.lock'
$lockBytes = [IO.File]::ReadAllBytes($lockPath)
$lockBefore = [IO.File]::ReadAllText($lockPath).Replace("`r`n", "`n")

. (Join-Path $PSScriptRoot 'neutral-paths.ps1')
$neutral = Enter-NeutralPaths $root $globalDir
try {
    Push-Location -LiteralPath $neutral.Root
    # Always release, Visual Studio 2022 (MSVC 14.4x), whatever the tree was last configured for.
    xmake f -c -P $neutral.Root -y -p windows -a x64 -m release --vs=2022 --skyrim_ae=y --skyrim_se=y --skyrim_vr=n
    if ($LASTEXITCODE -ne 0) { throw 'configure failed' }
    xmake build -r -P $neutral.Root -y $name
    if ($LASTEXITCODE -ne 0) { throw 'build failed' }
    xmake build -P $neutral.Root -y callsite-tests
    if ($LASTEXITCODE -ne 0) { throw 'test build failed' }
    xmake run -P $neutral.Root callsite-tests
    if ($LASTEXITCODE -ne 0) { throw 'unit tests failed' }
} finally {
    Pop-Location
    Exit-NeutralPaths $neutral
}
if ([IO.File]::ReadAllText($lockPath).Replace("`r`n", "`n") -ne $lockBefore) {
    throw 'the build changed xmake-requires.lock (a package recipe re-pin): commit it on purpose with its reason, or restore it'
}
[IO.File]::WriteAllBytes($lockPath, $lockBytes)  # line endings alone don't count: put them back

$dll = Join-Path $root "build\windows\x64\release\$name.dll"
if (-not (Test-Path $dll)) { throw "no release DLL at $dll (configure with -m release)" }
$fileVersion = (Get-Item $dll).VersionInfo.FileVersion
if ($fileVersion -ne "$version.0") { throw "DLL is $fileVersion, xmake.lua says $version" }

$stage = Join-Path $root "dist\$name-$version"
if (Test-Path $stage) { Remove-Item -Recurse -Force $stage }
$plugins = Join-Path $stage 'SKSE\Plugins'
New-Item -ItemType Directory -Force $plugins | Out-Null
Copy-Item $dll $plugins
Copy-Item (Join-Path $root "release\$name-readme.txt") $plugins
Copy-Item (Join-Path $root 'LICENSE') (Join-Path $plugins 'InterruptPackageDeadlockFix-LICENSE.txt')
Copy-Item (Join-Path $root 'EXCEPTIONS.md') (Join-Path $plugins 'InterruptPackageDeadlockFix-EXCEPTIONS.md')
Copy-Item (Join-Path $root 'THIRD_PARTY_NOTICES.txt') (Join-Path $plugins 'InterruptPackageDeadlockFix-THIRD_PARTY_NOTICES.txt')

$zip = Join-Path $root "dist\$name-$version.zip"
if (Test-Path $zip) { Remove-Item -Force $zip }
& "$env:SystemRoot\System32\tar.exe" -a -cf $zip -C $stage SKSE
if ($LASTEXITCODE -ne 0) { throw 'zip failed' }

# No local paths in the DLL: neutral paths only.
$pdbpaths = Join-Path (Split-Path -Parent (Split-Path -Parent $root)) 'DovahSuite PO\tools\po\pdbpaths.py'
if (-not (Test-Path -LiteralPath $pdbpaths)) { $pdbpaths = Join-Path (Split-Path -Parent $root) 'DovahSuite PO\tools\po\pdbpaths.py' }
& python -I $pdbpaths $zip
if ($LASTEXITCODE -ne 0) { throw "local paths in the DLL: see the list above; $zip is not a release" }

Write-Host "Packaged: $zip"
& "$env:SystemRoot\System32\tar.exe" -tvf $zip
Write-Host ("SHA-256 {0}" -f (Get-FileHash $dll -Algorithm SHA256).Hash)
