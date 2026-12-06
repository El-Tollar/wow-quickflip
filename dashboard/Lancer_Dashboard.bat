@echo off
chcp 65001 >nul
title QuickFlip — Gold Dashboard

cd /d "%~dp0"

where py >nul 2>nul
if %ERRORLEVEL% EQU 0 (
    py -3 -u server.py %*
    goto :end
)

where python >nul 2>nul
if %ERRORLEVEL% EQU 0 (
    python -u server.py %*
    goto :end
)

for /d %%D in ("%LOCALAPPDATA%\Programs\Python\Python3*") do (
    if exist "%%~fD\python.exe" (
        "%%~fD\python.exe" -u server.py %*
        goto :end
    )
)

echo [ERREUR] Python 3 est introuvable. Installe Python 3 depuis https://www.python.org/downloads/
:end
pause
