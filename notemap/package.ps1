# NoteMap 绿色免安装版一键打包脚本（无需目标电脑安装仓颉 SDK）
$ErrorActionPreference = 'Stop'

$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$exePath = Join-Path $root 'build\notemap.exe'
if (-not (Test-Path $exePath)) {
    Write-Host "[Package] build\notemap.exe 不存在，先执行编译..."
    & powershell -ExecutionPolicy Bypass -File (Join-Path $root 'build.ps1')
    if ($LASTEXITCODE -ne 0) { throw "Build failed" }
}

$cangjieHome = $env:CANGJIE_HOME
if (-not $cangjieHome) { $cangjieHome = 'D:\仓颉课程\Cangjie' }
$rtDir = Join-Path $cangjieHome 'runtime\lib\windows_x86_64_cjnative'
$dll1 = Join-Path $rtDir 'libcangjie-runtime.dll'
$dll2 = Join-Path $rtDir 'libboundscheck.dll'
if (-not (Test-Path $dll1) -or -not (Test-Path $dll2)) {
    throw "未找到仓颉运行库 DLL：$rtDir"
}

$releaseRoot = Join-Path $root 'release'
$pkgDir = Join-Path $releaseRoot 'NoteMap-Win64'
$zipPath = Join-Path $releaseRoot 'NoteMap-Win64.zip'

if (Test-Path $pkgDir) { Remove-Item -Recurse -Force $pkgDir }
if (Test-Path $zipPath) { Remove-Item -Force $zipPath }
New-Item -ItemType Directory -Force -Path $pkgDir | Out-Null

# 1. 复制主程序与 2 个仓颉运行库 DLL
Copy-Item $exePath (Join-Path $pkgDir 'notemap.exe')
Copy-Item $dll1 (Join-Path $pkgDir 'libcangjie-runtime.dll')
Copy-Item $dll2 (Join-Path $pkgDir 'libboundscheck.dll')

# 2. 复制前端资源与说明文档（不复制本机 data/，让接收方首次运行自动生成干净示例库）
Copy-Item -Recurse (Join-Path $root 'web') (Join-Path $pkgDir 'web')
Copy-Item (Join-Path $root 'USER_MANUAL.md') (Join-Path $pkgDir 'USER_MANUAL.md')
if (Test-Path (Join-Path $root 'FEATURE_LIST.md')) {
    Copy-Item (Join-Path $root 'FEATURE_LIST.md') (Join-Path $pkgDir '功能清单.md')
}

# 3. 生成双击启动脚本（自动打开浏览器）
$launchCmd = @'
@echo off
chcp 65001 >nul
title NoteMap 本地结构化笔记与思维导图
cd /d "%~dp0"
echo ======================================================
echo  正在启动 NoteMap（纯本地运行，无需联网）...
echo  1 秒后将自动打开浏览器：http://127.0.0.1:8777
echo  使用期间请勿关闭本窗口，退出请直接关闭或按 Ctrl+C
echo ======================================================
start "" cmd /c "timeout /t 1 /nobreak >nul && start http://127.0.0.1:8777"
notemap.exe --port 8777
pause
'@
[System.IO.File]::WriteAllText((Join-Path $pkgDir '启动NoteMap.cmd'), $launchCmd, (New-Object System.Text.UTF8Encoding($false)))

$lanCmd = @'
@echo off
chcp 65001 >nul
title NoteMap 局域网共享模式
cd /d "%~dp0"
echo ======================================================
echo  正在以局域网共享模式启动 NoteMap...
echo  本机访问：http://127.0.0.1:8777
echo  同 Wi-Fi 其他设备请用下方 IPv4 地址 + :8777 访问
echo ======================================================
ipconfig | findstr /i "IPv4"
echo.
start "" cmd /c "timeout /t 1 /nobreak >nul && start http://127.0.0.1:8777"
notemap.exe --lan --port 8777
pause
'@
[System.IO.File]::WriteAllText((Join-Path $pkgDir '局域网共享启动.cmd'), $lanCmd, (New-Object System.Text.UTF8Encoding($false)))

# 4. 压缩为可直接分发的 ZIP
Compress-Archive -Path $pkgDir -DestinationPath $zipPath -CompressionLevel Optimal
$zipInfo = Get-Item $zipPath
Write-Host ("打包成功！")
Write-Host ("  绿色文件夹 -> {0}" -f $pkgDir)
Write-Host ("  分发压缩包 -> {0} ({1:N2} MB)" -f $zipPath, ($zipInfo.Length / 1MB))
