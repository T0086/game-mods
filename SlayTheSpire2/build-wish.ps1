# Build WishRoulette and copy it into the game's mods folder.
# Run: powershell -NoProfile -ExecutionPolicy Bypass -File build-wish.ps1
# (keep this file ASCII-only: the write tool saves without BOM and PS 5.1 reads GBK)
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$dotnet = 'C:\Users\Administrator\.dotnet\dotnet.exe'
if (-not (Test-Path $dotnet)) { $dotnet = 'dotnet' }

$env:DOTNET_ROOT = 'C:\Users\Administrator\.dotnet'
$env:PATH = "C:\Users\Administrator\.dotnet;$env:PATH"

Write-Host '--- build ---'
& $dotnet build (Join-Path $root 'src\WishRoulette\WishRoulette.csproj') -c Release -v m
if ($LASTEXITCODE -ne 0) { throw 'build failed' }

$out = Join-Path $root 'src\WishRoulette\bin\Release'
$mods = 'E:\SteamLibrary\steamapps\common\Slay the Spire 2\mods\WishRoulette'
New-Item -ItemType Directory -Force -Path $mods | Out-Null
Copy-Item (Join-Path $out 'WishRoulette.dll') $mods -Force
Copy-Item (Join-Path $root 'src\WishRoulette\WishRoulette.json') $mods -Force

Write-Host '--- deployed ---'
Get-ChildItem $mods | Select-Object Name, Length, LastWriteTime | Format-Table -AutoSize
