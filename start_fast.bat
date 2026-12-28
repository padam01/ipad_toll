@echo off
cd /d "%~dp0"
if not exist iPadTollHost.exe (
    echo Compiling native C# x64 host...
    C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /optimize+ /platform:x64 /out:iPadTollHost.exe host\iPadTollHost.cs
    if errorlevel 1 exit /b 1
)
iPadTollHost.exe 8080
pause
