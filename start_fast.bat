@echo off
cd /d "%~dp0"
taskkill /F /IM iPadTollPortable.exe >nul 2>&1

where ffmpeg >nul 2>&1
if errorlevel 1 (
    if not exist "%LOCALAPPDATA%\Microsoft\WinGet\Links\ffmpeg.exe" (
        if not exist "ffmpeg.exe" (
            echo ffmpeg nem talalhato, automatikus telepites winget-tel...
            winget install -e --id Gyan.FFmpeg --accept-package-agreements --accept-source-agreements
        )
    )
)

echo Compiling iPadTollPortable.exe...
C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /optimize+ /platform:x64 /r:System.Drawing.dll /out:iPadTollPortable.exe host\iPadTollHost.cs
if errorlevel 1 (
    pause
    exit /b 1
)
iPadTollPortable.exe 8080
pause
