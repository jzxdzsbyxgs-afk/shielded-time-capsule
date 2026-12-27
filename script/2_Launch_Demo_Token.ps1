# 隐私时间胶囊 V1 — 第 2 步：在 Flap Pool Launch 发射演示 7777 税币（省 tBNB 版）
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "  隐私时间胶囊 V1 — 第 2 步：免费测试 USD 建池发射 7777 税币    " -ForegroundColor Cyan
Write-Host "================================================================" -ForegroundColor Cyan
Write-Host "省钱模式说明：默认使用 Flap 官方 BSC 测试网可免费铸造的 USD 计价币" -ForegroundColor Green
Write-Host "              (0x190c989d5665a0e404b444b53cae9abcfb600157)，" -ForegroundColor Green
Write-Host "              自动免费铸造 1,000 USD 入池，整步只需约 0.01 tBNB Gas！" -ForegroundColor Green
Write-Host ""

$factory = "0x312cfDa3DE1431fa8159461c3436Cf7Ac1Dc9B5E"
$deployer = "0x4d3f25cbd412e5240c24f99f9bcda5d90f21adcf"
Write-Host "已自动填入第 1 步工厂地址：$factory" -ForegroundColor Cyan
Write-Host "已自动填入你的测试网钱包地址：$deployer" -ForegroundColor Cyan

$rpc = "https://bsc-testnet-rpc.publicnode.com"
Write-Host "已自动连接 BSC 测试网默认节点：$rpc" -ForegroundColor Cyan

$env:FACTORY_ADDRESS = $factory
$env:DEPLOYER_ADDRESS = $deployer
$env:QUOTE_TOKEN = "0x190c989d5665a0e404b444b53cae9abcfb600157"
$env:POOL_QUOTE_WEI = "1000000000000000000000"
$env:TICKET_AMOUNT = "100000000000000000000000"
$env:EPOCH_DURATION = "300"
$env:LOCK_EPOCHS = "3"
$env:SALT_SEED = "shielded-time-capsule-testnet-usd-v2"

$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

Write-Host ""
Write-Host "正在自动免费领 1,000 测试 USD 并调用 Flap Pool Launch 发射演示税币..." -ForegroundColor Green
Write-Host "稍后提示 Enter private key 时粘贴测试网钱包私钥（输入不会显示）。" -ForegroundColor Yellow
forge script script/LaunchDemoToken.s.sol --rpc-url $rpc --sender $deployer --broadcast --interactive --legacy --with-gas-price 500000000 --slow --start-fresh

if ($LASTEXITCODE -ne 0) {
    Write-Host ""
    Write-Host "发射未完成，请核对工厂地址、钱包公开地址与少量 tBNB Gas。" -ForegroundColor Red
    pause
    exit $LASTEXITCODE
}

Write-Host ""
Write-Host "发射成功！请记下上方打印的 Token (7777) 与 Vault 地址。" -ForegroundColor Green
Write-Host "然后双击运行 3_Bind_UI_And_Repackage.bat 绑定官方 UI 并生成上传 ZIP。" -ForegroundColor Cyan
pause