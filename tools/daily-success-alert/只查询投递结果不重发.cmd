@echo off
setlocal
pushd "%~dp0"
"D:\software\Python314\python.exe" "%~dp0daily_alert.py" --verify-delivery
set "RESULT=%ERRORLEVEL%"
popd
pause
exit /b %RESULT%
