@echo off
REM analysis-and-descriptors — Windows Launcher
REM Starts the headless SuperCollider engine + Python 3 WS<->OSC bridge + default browser.
REM Options: launch.bat [--no-browser] [--headless]

setlocal enabledelayedexpansion
cd /d "%~dp0"

set "HEADLESS=0"
set "OPEN_BROWSER=1"
for %%A in (%*) do (
  if /I "%%A"=="--headless" (
    set "HEADLESS=1"
    set "OPEN_BROWSER=0"
  )
  if /I "%%A"=="--no-browser" (
    set "OPEN_BROWSER=0"
  )
  if /I "%%A"=="--help" (
    echo Usage: launch.bat [--no-browser] [--headless]
    exit /b 0
  )
)

set "SCLANG="
where sclang.exe >nul 2>&1 && for /f "delims=" %%P in ('where sclang.exe') do if not defined SCLANG set "SCLANG=%%P"
if not defined SCLANG (
  for /d %%D in ("%ProgramFiles%\SuperCollider*") do (
    if exist "%%~D\sclang.exe" set "SCLANG=%%~D\sclang.exe"
  )
)
if not defined SCLANG (
  echo ERROR: SuperCollider ^(sclang.exe^) not found.
  echo        Install SuperCollider from https://supercollider.github.io/downloads
  pause
  exit /b 1
)

set "PYTHON_CMD="
where python >nul 2>&1 && set "PYTHON_CMD=python"
if not defined PYTHON_CMD (
  where py >nul 2>&1 && set "PYTHON_CMD=py -3"
)
if not defined PYTHON_CMD (
  echo ERROR: Python 3 not found in PATH.
  echo        Install Python 3 from https://www.python.org/downloads/ ^(check "Add Python to PATH"^).
  pause
  exit /b 1
)

REM Preflight check for FluCoMa SuperCollider extension
set "FLUCOMA_FOUND=0"
if exist "%LOCALAPPDATA%\SuperCollider\Extensions\FluidCorpusManipulation" set "FLUCOMA_FOUND=1"
if "%FLUCOMA_FOUND%"=="0" (
  for /d %%D in ("%LOCALAPPDATA%\SuperCollider\Extensions\*FluCoMa*" "%LOCALAPPDATA%\SuperCollider\Extensions\*Fluid*") do set "FLUCOMA_FOUND=1"
)
if "%FLUCOMA_FOUND%"=="0" (
  echo WARNING: FluCoMa extension was not detected in %LOCALAPPDATA%\SuperCollider\Extensions\
  echo          Download FluCoMa for SuperCollider from https://www.flucoma.org/download/
  echo          and copy the FluidCorpusManipulation folder into:
  echo          %LOCALAPPDATA%\SuperCollider\Extensions\
)

set "WEB_HOST=127.0.0.1"
set "WEB_PORT=8080"
set "SC_UI_PORT=57121"
set "BRIDGE_OSC_PORT=57122"

for /f "tokens=1-4" %%a in ('%PYTHON_CMD% -c "import json; d={}; exec('try:\n d=json.load(open(\"config/machine.json\")).get(\"network\",{})\nexcept Exception: pass'); print(d.get('webHost','127.0.0.1') or '127.0.0.1', d.get('webPort',8080), d.get('uiRecvPort',57121), d.get('uiPushPort',57122))"') do (
  set "WEB_HOST=%%a"
  set "WEB_PORT=%%b"
  set "SC_UI_PORT=%%c"
  set "BRIDGE_OSC_PORT=%%d"
)

echo ==================================================================
echo   analysis-and-descriptors — 16-Strip Engine + WS^<^-^>OSC Bridge
echo   Dir    : %CD%
echo   Config : config\machine.json ^(machine-local, outside Cues^)
echo ==================================================================

if "%HEADLESS%"=="0" (
  start "AD-Bridge" /B %PYTHON_CMD% "ui\bridge\ws_osc_bridge.py" --host %WEB_HOST% --port %WEB_PORT% --sc-port %SC_UI_PORT% --osc-port %BRIDGE_OSC_PORT%
)

if "%OPEN_BROWSER%"=="1" (
  start "" "http://127.0.0.1:%WEB_PORT%"
)

"%SCLANG%" "sc\main.scd"
endlocal
