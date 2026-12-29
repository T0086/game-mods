param(
    [string]$BrotatoDir = "E:\SteamLibrary\steamapps\common\Brotato"
)
$ErrorActionPreference = "Stop"
$root = Split-Path -Parent (Split-Path -Parent $BrotatoDir)          # steamapps
$workshop = Join-Path $root "workshop\content\1942280"
$onlineDir = Join-Path $workshop "3741034628"
$betterDir = Join-Path $workshop "3801438069"

$manifestPath = Join-Path $PSScriptRoot "mods-unpacked\Brotato-CoopPlus\manifest.json"
if (-not (Test-Path $manifestPath)) { throw "找不到 $manifestPath" }
$ver = (Get-Content $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json).version_number
$zip = Join-Path $PSScriptRoot "dist\Brotato-CoopPlus-v$ver.zip"

if (-not (Test-Path $zip)) { throw "找不到 $zip，请先运行 python build.py" }
if (-not (Test-Path $onlineDir)) { throw "找不到 BrotatoOnline 工坊目录：$onlineDir（请先订阅 six666-BrotatoOnline）" }

New-Item -ItemType Directory -Path $onlineDir -Force | Out-Null
# 清理旧版/旧名安装包，避免两个版本同时加载
Get-ChildItem $onlineDir -Filter "kjcoop.zip" -ErrorAction SilentlyContinue | Remove-Item -Force
Get-ChildItem $onlineDir -Filter "coopplus*.zip" -ErrorAction SilentlyContinue | Remove-Item -Force
Get-ChildItem $onlineDir -Filter "Brotato-CoopPlus-v*.zip" -ErrorAction SilentlyContinue | Remove-Item -Force
$target = Join-Path $onlineDir "Brotato-CoopPlus-v$ver.zip"
Copy-Item $zip $target -Force
Write-Host "已安装：$target"

$betterZip = Join-Path $betterDir "Potato-BetterOnline.zip"
if (Test-Path $betterZip) {
    $disabled = $betterZip + ".disabled"
    if (Test-Path $disabled) { Remove-Item $disabled -Force }
    Rename-Item $betterZip (Split-Path -Leaf $disabled)
    Write-Host "已停用 BetterOnline：$disabled"
} else {
    Write-Host "BetterOnline 已经没有以 .zip 存在（或未订阅），无需处理。"
}
Write-Host "完成。启动游戏后检查 %APPDATA%\Brotato\logs\modloader.log 里是否有 Brotato-CoopPlus-v$ver.zip 与 Brotato-CoopPlus。"
