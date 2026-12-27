# 隐私时间胶囊 V1 — 第 3 步：绑定测试网地址并重新打包 Flap 官方 UI ZIP
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host "  隐私时间胶囊 V1 — 第 3 步：绑定 UI 并生成官方上传 ZIP   " -ForegroundColor Cyan
Write-Host "==========================================================" -ForegroundColor Cyan
Write-Host ""

$factory = (Read-Host "请输入已部署的 ShieldedCapsuleFactory 地址").Trim()
$token = (Read-Host "请输入已发射的 7777 结尾测试代币 CA 地址").Trim()
if ($factory -notmatch '^0x[0-9a-fA-F]{40}$' -or $token -notmatch '^0x[0-9a-fA-F]{36}7777$') {
    Write-Host "地址格式不正确（代币 CA 必须以 7777 结尾）！" -ForegroundColor Red
    pause
    exit 1
}

$uiRoot = "C:\Users\Administrator\Downloads\flap-vault-ui-build"
$manifestPath = Join-Path $uiRoot "src\vaults\shielded-time-capsule\manifest.json"
$mirrorPath = Join-Path (Split-Path -Parent $PSScriptRoot) "ui\flap-vault-ui\manifest.json"

$manifest = Get-Content $manifestPath -Raw -Encoding UTF8 | ConvertFrom-Json
$manifest.match.bindings = @(
    [ordered]@{
        chainId = 97
        factoryAddress = $factory.Trim().ToLower()
        tokenAddresses = @($token.Trim().ToLower())
    }
)
$jsonText = ($manifest | ConvertTo-Json -Depth 10) + "`n"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($manifestPath, $jsonText, $utf8NoBom)
[System.IO.File]::WriteAllText($mirrorPath, $jsonText, $utf8NoBom)

Set-Location $uiRoot
Write-Host ""
Write-Host "[1/4] 正在执行 vault:check 静态合规检查..." -ForegroundColor Green
node --input-type=module -e "import { runVaultCheckWithTokenContracts } from './scripts/vault-check.mjs'; const r = await runVaultCheckWithTokenContracts('shielded-time-capsule'); console.log(JSON.stringify(r.summary)); process.exit(r.summary.blocking > 0 ? 1 : 0);"
if ($LASTEXITCODE -ne 0) { pause; exit $LASTEXITCODE }

Write-Host ""
Write-Host "[2/4] 正在执行 vault:e2e 三端浏览器验收..." -ForegroundColor Green
npx --yes yarn@1.22.22 vault:e2e shielded-time-capsule --chain 97
if ($LASTEXITCODE -ne 0) { pause; exit $LASTEXITCODE }

Write-Host ""
Write-Host "[3/4] 正在执行 vault:package 官方打包..." -ForegroundColor Green
npx --yes yarn@1.22.22 vault:package shielded-time-capsule
if ($LASTEXITCODE -ne 0) { pause; exit $LASTEXITCODE }

Write-Host ""
Write-Host "[4/4] 正在执行 vault:verify-package 包完整性校验..." -ForegroundColor Green
npx --yes yarn@1.22.22 vault:verify-package dist/shielded-time-capsule.zip
if ($LASTEXITCODE -ne 0) { pause; exit $LASTEXITCODE }

Write-Host ""
Write-Host "全部完成！可直接上传至 Flap Workbench 的正式压缩包位于：" -ForegroundColor Green
Write-Host "$uiRoot\dist\shielded-time-capsule.zip" -ForegroundColor Cyan
pause