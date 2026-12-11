# Build the C# host and drop it beside the Flutter runner so ui.exe finds it.
#
#   powershell -File tools\bundle_host.ps1
#   powershell -File tools\bundle_host.ps1 -Lane 748
#
# Expects the workspace layout: nyaxis/, Injector/ and main/ as siblings of ui/.
# The host owns the injector and the script pipe; the Flutter window only
# renders what it reports.  It starts through the license API like the shipped
# app, and reads the injector it installs into host\Bin.
param(
    [string]$Configuration = "Release",
    [string]$Lane = "748"
)

$ErrorActionPreference = 'Stop'
$ui = Split-Path -Parent $PSScriptRoot
$repo = Split-Path -Parent $ui
$hostProj = Join-Path $repo 'nyaxis\src\Nyaxis.Host\Nyaxis.Host.csproj'
$hostOut = Join-Path $repo ("nyaxis\src\Nyaxis.Host\bin\{0}\net10.0-windows" -f $Configuration)

if (-not (Test-Path $hostProj)) { throw "no host project: $hostProj" }
dotnet build $hostProj -c $Configuration --nologo -v q | Out-Host
if ($LASTEXITCODE -ne 0) { throw "host build failed" }

$runner = Join-Path $ui ("build\windows\x64\runner\{0}" -f $Configuration)
if (-not (Test-Path $runner)) { throw "no runner output: $runner (flutter build windows -$($Configuration.ToLower()) first)" }
$dest = Join-Path $runner 'host'
New-Item -ItemType Directory -Force $dest | Out-Null

Get-ChildItem $hostOut -File | Where-Object {
    $_.Extension -in '.exe', '.dll', '.json'
} | Copy-Item -Destination $dest -Force

$injector = Join-Path $repo 'Injector\build'
$payload = Join-Path $repo ("main\build{0}\night_payload.dll" -f $Lane)
$bin = Join-Path $dest 'Bin'
New-Item -ItemType Directory -Force $bin | Out-Null
Copy-Item (Join-Path $injector 'night_loader.exe') (Join-Path $bin 'night_loader.exe') -Force
Copy-Item (Join-Path $injector 'night_stage2_native.dll') (Join-Path $bin 'night_stage2.dll') -Force
Copy-Item $payload (Join-Path $bin 'velocity_payload.dll') -Force

Write-Host "host  -> $dest"
Write-Host "bin   -> $bin"
Get-ChildItem $bin | Select-Object Name, Length | Format-Table -AutoSize
