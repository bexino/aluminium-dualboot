@echo off
rem ============================================================
rem  gbOS86 双系统安装 —— 双击我
rem  会以管理员权限打开交互菜单（UAC 弹窗点「是」）
rem ============================================================
cd /d "%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','%~dp0gbos86.ps1','ui'"
