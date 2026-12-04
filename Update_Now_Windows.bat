@echo off
setlocal DisableDelayedExpansion
pushd "%~dp0"
set "PS_SCRIPT=%~dp0scripts\auto_update_windows.ps1"
if not exist "%PS_SCRIPT%" set "PS_SCRIPT=%USERPROFILE%\.foreversuite\updater\auto_update_windows.ps1"
if not exist "%PS_SCRIPT%" (
    echo [ERROR] auto_update_windows.ps1 not found. Run Install_ForeverSuite_Windows.bat first.
    popd
    pause
    exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -PauseOnExit %*
set "RC=%ERRORLEVEL%"
popd
exit /b %RC%
