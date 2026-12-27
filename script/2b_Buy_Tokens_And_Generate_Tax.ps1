# 隐私时间胶囊 V1 — 辅助步：免费领测试 USD + 买演示代币 + 产生真实交易税
$ErrorActionPreference = "Stop"
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "  隐私时间胶囊 V1 — 辅助步：买演示币 + 造真实测试网交易税分红     " -ForegroundColor Cyan
Write-Host "==================================================================" -ForegroundColor Cyan
Write-Host "说明：本脚本会自动免费领 5,000 测试 USD，在 PancakeSwap 买卖演示币，" -ForegroundColor Green
Write-Host "      让你钱包立刻有几百万枚 STCAP 可亲手存胶囊，并产生真实分红税款。" -ForegroundColor Green
Write-Host ""

$token = "0x32458bFD557b9AC217b214880B9C2Ad2CFFa7777"
$vault = "0x3e20Fcd8AC03879b0BdfBB5Afd535AdCb718D52E"
$user = "0x4d3f25cbd412e5240c24f99f9bcda5d90f21adcf"
Write-Host "已自动填入 7777 测试币地址 (STCAP)：$token" -ForegroundColor Cyan
Write-Host "已自动填入专属隐私金库地址 (Vault)：$vault" -ForegroundColor Cyan
Write-Host "已自动填入你的测试网钱包地址：$user" -ForegroundColor Cyan

$rpc = "https://bsc-testnet-rpc.publicnode.com"
Write-Host "已自动连接 BSC 测试网默认节点：$rpc" -ForegroundColor Cyan

$env:TOKEN_ADDRESS = $token
$env:VAULT_ADDRESS = $vault
$env:USER_ADDRESS = $user

$projectRoot = Split-Path -Parent $PSScriptRoot
Set-Location $projectRoot

Write-Host ""
Write-Host "正在执行买币与造税脚本..." -ForegroundColor Green
Write-Host "稍后提示 Enter private key 时粘贴测试网钱包私钥（输入不会显示）。" -ForegroundColor Yellow
forge script script/FundAndGenerateTax.s.sol --rpc-url $rpc --sender $user --broadcast --interactive --legacy --with-gas-price 500000000 --slow --start-fresh

if ($LASTEXITCODE -ne 0) {
    Write-Host ""
    Write-Host "执行未完成，请核对地址、网络与少量 tBNB Gas。" -ForegroundColor Red
    pause
    exit $LASTEXITCODE
}

Write-Host ""
Write-Host "完成！请把上方打印的金库当前分红和你的 STCAP 余额截图/发给 AI，" -ForegroundColor Green
Write-Host "即可打开浏览器连钱包亲手体验：存胶囊 -> 领分红 -> 重复领拦截 -> 到期取本！" -ForegroundColor Cyan
pause