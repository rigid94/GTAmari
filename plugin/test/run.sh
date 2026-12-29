#!/bin/sh
# Builds the plugin and its test in WSL (see build-ps5-pc.sh) and runs both ways on Windows.
cd "$(dirname "$0")" && mkdir -p out || exit 1
MSVC=${MSVC:-"/mnt/c/Program Files (x86)/Microsoft Visual Studio/2019/Community/VC/Tools/MSVC/14.29.30133"}
KIT="/mnt/c/Program Files (x86)/Windows Kits/10"
SDK=${SDK:-10.0.26100.0}
cc() { clang++ --target=x86_64-pc-windows-msvc -std=c++17 -O2 -fuse-ld=lld -Wno-everything -Werror=return-type -D_CRT_SECURE_NO_WARNINGS -D_MT -nostdlib \
  -isystem "$MSVC/include" -isystem "$KIT/Include/$SDK/ucrt" -isystem "$KIT/Include/$SDK/um" -isystem "$KIT/Include/$SDK/shared" \
  -L"$MSVC/lib/x64" -L"$KIT/Lib/$SDK/ucrt/x64" -L"$KIT/Lib/$SDK/um/x64" "$@" -llibcmt -llibvcruntime -llibucrt -llibcpmt -lkernel32 -luser32; }
cc -shared -o out/ViceHook.dll fakehook.cpp -Wl,/implib:out/fake.lib && cc -mavx2 -o out/host.exe host.cpp out/fake.lib && cp ../GTAmariMap.asi out/ || exit 1
cd out && ./host.exe GTAmariMap.asi && ./host.exe GTAmariMap.asi 38 && ./host.exe GTAmariMap.asi pc
