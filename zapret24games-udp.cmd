@echo off
setlocal

set "game_mode=UDP"
set "udp_ports=1024-65535"
set "tcp_ports=443,1024-65535"
set "tcp_capture="
set "tcp_profile="
if /I "%~1"=="--tcp" (
    set "game_mode=UDP + TCP"
    set "tcp_capture=--wf-tcp-out=%tcp_ports%"
    set "tcp_profile=--new=gaming_tcp --filter-l3=ipv4 --filter-tcp=%tcp_ports% --payload=all --out-range=-d1 --lua-desync=multisplit:pos=2:payload=all"
    shift /1
)

set "engine_options="
if /I "%~1"=="--check" (
    set "engine_options=--dry-run --wf-dup-check=0"
    rem Configuration validation can run without elevation.
    set "__COMPAT_LAYER=RunAsInvoker"
)
if /I "%~1"=="--diagnose" set "engine_options=--debug"
if not "%~1"=="" if not defined engine_options goto :usage
if not "%~2"=="" goto :usage

pushd "%~dp0" || exit /b 1
if not defined engine_options (
    echo zapret24games [%game_mode%].
    echo Run as administrator and keep this window open while playing.
    echo Press Ctrl+C or close the window to stop Zapret.
)

"engine\winws2.exe" %engine_options% %tcp_capture% ^
    --wf-udp-out=%udp_ports% ^
    --wf-raw-filter=ip ^
    --lua-init=@engine/zapret-lib.lua ^
    --lua-init=@engine/zapret-antidpi.lua ^
    --blob=game_stun:@engine/stun.bin ^
    --name=gaming ^
    --filter-l3=ipv4 ^
    --filter-udp=%udp_ports% ^
    --payload=all ^
    --out-range=-n1 ^
    --lua-desync=fake:blob=game_stun:payload=all:repeats=10 %tcp_profile%

set "result=%errorlevel%"
popd
if not "%result%"=="0" if not defined engine_options pause
exit /b %result%

:usage
echo Usage: zapret24games-udp.cmd [--tcp] [--check or --diagnose]
exit /b 2
