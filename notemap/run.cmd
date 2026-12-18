@echo off
chcp 65001 >nul
cd /d "%~dp0"
if not exist "build\notemap.exe" (
    echo [NoteMap] First launch: compiling...
    powershell -ExecutionPolicy Bypass -File build.ps1
    if errorlevel 1 (
        echo [NoteMap] Build failed!
        pause
        exit /b 1
    )
)
echo [NoteMap] Starting server at http://127.0.0.1:8777
build\notemap.exe %*
pause
