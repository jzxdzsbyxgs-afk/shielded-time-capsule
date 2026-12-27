@echo off
chcp 65001 >nul
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp02b_Buy_Tokens_And_Generate_Tax.ps1"