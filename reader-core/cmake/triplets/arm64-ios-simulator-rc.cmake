# SPDX-License-Identifier: Apache-2.0
# ReaderCore 依赖构建用 triplet：与核心使用相同的最低系统版本，依赖一律静态链接。
set(VCPKG_TARGET_ARCHITECTURE arm64)
set(VCPKG_CRT_LINKAGE dynamic)
set(VCPKG_LIBRARY_LINKAGE static)
set(VCPKG_CMAKE_SYSTEM_NAME iOS)
set(VCPKG_OSX_SYSROOT iphonesimulator)
set(VCPKG_OSX_DEPLOYMENT_TARGET 17.0)

# ICU 的 configure 只认识 *-apple-darwin*，遇到 aarch64-apple-ios 会报 "could not detect your platform"。
# 指定使用 Darwin 的平台配置（vcpkg 的 icu port 对 Emscripten 也是这样处理的）。
if(PORT STREQUAL "icu")
    set(VCPKG_MAKE_CONFIGURE_OPTIONS icu_cv_host_frag=mh-darwin)
endif()
