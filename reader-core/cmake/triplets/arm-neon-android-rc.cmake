# SPDX-License-Identifier: Apache-2.0
# ReaderCore 依赖构建用 triplet：与核心使用相同的最低系统版本，依赖一律静态链接。
set(VCPKG_TARGET_ARCHITECTURE arm)
set(VCPKG_CRT_LINKAGE static)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_CMAKE_SYSTEM_NAME Android)
set(VCPKG_CMAKE_SYSTEM_VERSION 26)
set(VCPKG_CMAKE_CONFIGURE_OPTIONS -DANDROID_ABI=armeabi-v7a -DANDROID_PLATFORM=android-26 -DANDROID_STL=c++_static)
# 依赖会被静态链接进 libreadercore.so，必须是位置无关代码
set(VCPKG_C_FLAGS -fPIC)
set(VCPKG_CXX_FLAGS -fPIC)

# ICU 用 autotools 构建。vcpkg 只在 CPU 架构不同时才自动加 --host，在 Apple Silicon 上编 arm64
# 时会漏掉，configure 就会试图在本机运行 Android 程序而失败；这里显式指定目标平台。
if(PORT STREQUAL "icu")
    set(VCPKG_MAKE_BUILD_TRIPLET "--host=armv7a-linux-androideabi")
endif()
