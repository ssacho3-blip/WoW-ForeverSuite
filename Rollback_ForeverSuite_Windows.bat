@echo off
setlocal DisableDelayedExpansion
pushd "%~dp0"
set "PS_SCRIPT=%~dp0scripts\install_windows.ps1"
if not exist "%PS_SCRIPT%" (
    echo [ERROR] scripts\install_windows.ps1 not found.
    popd
    pause
    exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%PS_SCRIPT%" -Rollback -PauseOnExit %*
set "RC=%ERRORLEVEL%"
popd
exit /b %RC%
