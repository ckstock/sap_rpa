@echo off
setlocal
pushd "%~dp0"
"D:\software\Python314\python.exe" "%~dp0daily_alert.py" --manual
set "RESULT=%ERRORLEVEL%"
echo.
echo Exit code: %RESULT%. Logs: %~dp0logs
popd
pause
exit /b %RESULT%
