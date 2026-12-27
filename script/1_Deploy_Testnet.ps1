# 隐私时间胶囊 V1 — 第 1 步：部署合约到 BSC 测试网（Chain ID 97）
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "  隐私时间胶囊 V1 — 第 1 步：部署到 BSC 测试网 (97)  " -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host "说明：本步骤仅需约 0.01 tBNB Gas，0.1 tBNB 绰绰有余！" -ForegroundColor Green
Write-Host "      本向导使用 Foundry 官方 --interactive 隐藏私钥输入，" -ForegroundColor Yellow
Write-Host "      私钥不会写入任何文件，也不会发送给任何人。" -ForegroundColor Yellow
Write-Host ""

$rpc = "https://bsc-testnet-rpc.publicnode.com"
Write-Host "已自动连接 BSC 测试网默认节点：$rpc" -ForegroundColor Cyan

$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

Write-Host ""
Write-Host "正在部署 BN254RingVerifier 与 ShieldedCapsuleFactory ..." -ForegroundColor Green
Write-Host "稍后黑框出现 Enter private key: 时，右键粘贴测试网钱包私钥并直接按回车（安全保护不会显示任何字符，粘贴完直接回车即可）。" -ForegroundColor Yellow
forge script script/DeployTestnet.s.sol --rpc-url $rpc --broadcast --interactive --legacy --with-gas-price 500000000 --start-fresh

if ($LASTEXITCODE -ne 0) {
    Write-Host ""
    Write-Host "部署未完成，请检查网络或测试网 tBNB 余额是否足够后重试。" -ForegroundColor Red
    pause
    exit $LASTEXITCODE
}

Write-Host ""
Write-Host "部署完成！请把上方打印的 BN254RingVerifier 和 ShieldedCapsuleFactory 地址复制保存。" -ForegroundColor Green
Write-Host "然后双击运行 2_Launch_Demo_Token.bat（默认免费铸造 Flap 测试 USD 建池，只需 Gas！）。" -ForegroundColor Cyan
pause