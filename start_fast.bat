@echo off
setlocal
cd /d "%~dp0"

taskkill /F /IM iPadTollPortable.exe >nul 2>&1
taskkill /F /IM iPadTollHost.exe >nul 2>&1

if exist "iPadTollPortable.exe" (
    echo iPad Toll v2.0 inditasa (rendszertalca)...
    start "" "iPadTollPortable.exe" %*
    exit /b 0
)

if exist "publish\iPadTollPortable.exe" (
    echo iPad Toll v2.0 inditasa (publish\iPadTollPortable.exe)...
    start "" "publish\iPadTollPortable.exe" %*
    exit /b 0
)

if exist "host\iPadTollHost\iPadTollHost.csproj" (
    where dotnet >nul 2>&1
    if not errorlevel 1 (
        echo iPadTollPortable.exe forditasa .NET 8 SDK-val...
        dotnet publish host\iPadTollHost\iPadTollHost.csproj -c Release -r win-x64 --self-contained true -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true -p:EnableCompressionInSingleFile=true -o publish
        if errorlevel 1 (
            echo.
            echo [HIBA] A .NET 8 forditas sikertelen! Ellenorizd, hogy a .NET 8 SDK telepítve van-e.
            pause
            exit /b 1
        )
        copy /Y "publish\iPadTollPortable.exe" "iPadTollPortable.exe" >nul
        echo iPad Toll v2.0 inditasa (rendszertalca)...
        start "" "iPadTollPortable.exe" %*
        exit /b 0
    ) else (
        echo.
        echo [HIBA] Sem a kesz iPadTollPortable.exe, sem a .NET 8 SDK nem talalhato!
        echo.
        echo Valassz az alabbi ket lehetoseg kozul:
        echo   1. AJANLOTT: Toltsd le az elore leforditott iPadTollPortable.exe fajlt a GitHub Releases oldalrol:
        echo      https://github.com/padam01/ipad_toll/releases/latest
        echo      (masold ebbe a mappaba, majd inditsd ujra a start_fast.bat-ot)
        echo.
        echo   2. Fejlesztoi forditashoz telepitsd a .NET 8 SDK-t winget-tel:
        echo      winget install -e --id Microsoft.DotNet.SDK.8
        echo.
        pause
        exit /b 1
    )
)

echo.
echo [HIBA] Az iPadTollPortable.exe nem talalhato ebben a mappaban!
echo Toltsd le a legfrissebb kiadast innen:
echo   https://github.com/padam01/ipad_toll/releases/latest
echo.
pause
exit /b 1
