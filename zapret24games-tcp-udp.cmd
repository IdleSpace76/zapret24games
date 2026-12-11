@echo off
if "%~1"=="" goto :run
if /I "%~1"=="--check" if "%~2"=="" goto :check
echo Usage: zapret24games-tcp-udp.cmd [--check]
exit /b 2

:run
call "%~dp0zapret24games-udp.cmd" --tcp
exit /b %errorlevel%

:check
call "%~dp0zapret24games-udp.cmd" --tcp --check
exit /b %errorlevel%
