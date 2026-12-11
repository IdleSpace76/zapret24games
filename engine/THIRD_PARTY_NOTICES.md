# Сторонние компоненты

Здесь перечислены лицензии файлов, входящих в комплект zapret24games, и точные версии их исходников.

## Zapret 2

`winws2.exe`, `zapret-lib.lua` и `zapret-antidpi.lua` из выпуска **v1.0.8**, коммит `93fbe9af8110107f44b70dba1ee956a0902f65b6`. Copyright © 2016–2026 bol-van. [Лицензия MIT](Zapret2-LICENSE.txt). [Исходный код](https://github.com/bol-van/zapret2/tree/93fbe9af8110107f44b70dba1ee956a0902f65b6) · [Выпуск](https://github.com/bol-van/zapret2/releases/tag/v1.0.8)

## Cygwin

`cygwin1.dll` из пакета **Cygwin 3.4.10-1 для x86-64**. Copyright © Cygwin Authors 1996–2023. Библиотека Cygwin распространяется по [GNU LGPL v3 или более поздней версии](licenses/LGPL-3.0.txt). [GNU GPL v3](licenses/GPL-3.0.txt) · [Уведомление и исключение для линковки Cygwin](licenses/Cygwin.txt) · [Уведомления newlib](licenses/newlib-COPYING.txt) · [Полный архив исходников пакета](https://ftp.cvut.cz/mirrors/cygwin.com/x86_64/release/cygwin/cygwin-3.4.10-1-src.tar.xz)

## WinDivert

`WinDivert.dll` и `WinDivert64.sys` из комплекта **WinDivert 2.2.2-A для x64**, включённого в Zapret 2 v1.0.8. Для этих файлов применяется [GNU LGPL v3](licenses/LGPL-3.0.txt). [GNU GPL v3](licenses/GPL-3.0.txt) · [Условия двойного лицензирования](https://github.com/basil00/WinDivert/blob/v2.2.2/LICENSE) · [Полный архив исходников WinDivert 2.2.2](https://github.com/basil00/WinDivert/archive/refs/tags/v2.2.2.zip)

Драйвер `WinDivert64.sys` совпадает с исходным выпуском. В `WinDivert.dll` сборка Zapret 2 включает флаг Dynamic Base командой `peflags --dynamicbase=true output/WinDivert.dll`. [Скрипт сборки Windows с этим изменением](https://github.com/bol-van/zapret2/blob/v1.0.8/.github/workflows/build.yml#L2224-L2230)

## LuaJIT и zlib

- В `winws2.exe` включён **LuaJIT 2.1-20250826** из OpenResty. [Лицензионное уведомление LuaJIT](licenses/LuaJIT-COPYRIGHT.txt) · [Исходный код](https://github.com/openresty/luajit2/tree/v2.1-20250826)
- В `winws2.exe` включена **zlib 1.3.1**. [Лицензия zlib](licenses/zlib-LICENSE.txt) · [Исходный код](https://github.com/madler/zlib/tree/v1.3.1)

## STUN-образец

`stun.bin` из **Flowseal/zapret-discord-youtube**. [Лицензия MIT и уведомления об авторстве](licenses/Flowseal-MIT.txt) · [Версия файла в исходном репозитории](https://github.com/Flowseal/zapret-discord-youtube/blob/8551542b1f9988dae52c3ab24a6a14b4341da477/bin/stun.bin)
