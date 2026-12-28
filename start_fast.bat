@echo off
cd /d "%~dp0"
taskkill /F /IM iPadTollPortable.exe >nul 2>&1
taskkill /F /IM iPadTollHost.exe >nul 2>&1

where ffmpeg >nul 2>&1
if errorlevel 1 (
    if not exist "%LOCALAPPDATA%\Microsoft\WinGet\Links\ffmpeg.exe" (
        if not exist "ffmpeg.exe" (
            where winget >nul 2>&1
            if not errorlevel 1 (
                echo ffmpeg nem talalhato, automatikus telepites winget-tel...
                winget install -e --id Gyan.FFmpeg --accept-package-agreements --accept-source-agreements
                if errorlevel 1 (
                    echo [Figyelmeztetes] A winget telepites nem sikerult, beepitett BitBlt+JPEG tartalek mod lesz hasznalva.
                )
            ) else (
                echo [Info] ffmpeg es winget nem talalhato, beepitett BitBlt+JPEG tartalek mod lesz hasznalva.
            )
        )
    )
)

if exist "host\iPadTollHost.cs" (
    if exist "%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" (
        echo Compiling iPadTollPortable.exe...
        "%SystemRoot%\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /optimize+ /platform:x64 /r:System.Drawing.dll /out:iPadTollPortable.exe host\iPadTollHost.cs
        if errorlevel 1 (
            echo [HIBA] A forditas sikertelen!
            pause
            exit /b 1
        )
    ) else (
        echo [Figyelmeztetes] .NET Framework 4 csc.exe nem talalhato, meglevo iPadTollPortable.exe inditasa...
    )
)

if not exist "iPadTollPortable.exe" (
    echo [HIBA] iPadTollPortable.exe nem talalhato!
    pause
    exit /b 1
)

iPadTollPortable.exe %*
pause
