@echo off
cd /d "%~dp0"
if not exist iPadTollPortable.exe (
    echo Compiling single-file portable iPadTollPortable.exe...
    C:\Windows\Microsoft.NET\Framework64\v4.0.30319\csc.exe /nologo /optimize+ /platform:x64 /r:System.Drawing.dll /resource:public\ipad.html,ipad.html /resource:public\sender.html,sender.html /resource:public\manifest.json,manifest.json /out:iPadTollPortable.exe host\iPadTollHost.cs
    if errorlevel 1 exit /b 1
)
iPadTollPortable.exe 8080
pause
