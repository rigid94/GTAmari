#!/bin/sh
# Builds GTAmariMap.asi in WSL with clang and the headers and libraries of Visual Studio 2019 and the Windows SDK on C:.
# MSVC and SDK: other versions of those.
cd "$(dirname "$0")" && mkdir -p out || exit 1
MSVC=${MSVC:-"/mnt/c/Program Files (x86)/Microsoft Visual Studio/2019/Community/VC/Tools/MSVC/14.29.30133"}
KIT="/mnt/c/Program Files (x86)/Windows Kits/10"
SDK=${SDK:-10.0.26100.0}
clang++ --target=x86_64-pc-windows-msvc -std=c++17 -O2 -shared -fuse-ld=lld -fno-exceptions -fno-rtti -fno-threadsafe-statics -Wall \
  -D_HAS_EXCEPTIONS=0 -D_CRT_SECURE_NO_WARNINGS -D_MT -nostdlib \
  -isystem "$MSVC/include" -isystem "$KIT/Include/$SDK/ucrt" -isystem "$KIT/Include/$SDK/um" -isystem "$KIT/Include/$SDK/shared" \
  -L"$MSVC/lib/x64" -L"$KIT/Lib/$SDK/ucrt/x64" -L"$KIT/Lib/$SDK/um/x64" \
  -o out/GTAmariMap.dll map.cpp sdk/ViceHook.lib -llibcmt -llibvcruntime -llibucrt -llibcpmt -lkernel32 -luser32 \
  && mv out/GTAmariMap.dll GTAmariMap.asi && ls -l GTAmariMap.asi
