# SPDX-License-Identifier: Apache-2.0
#
# 预编译 PDFium（https://github.com/bblanchon/pdfium-binaries）。
# 版本和每个平台包的 SHA-256 固定在这里；升级时三处一起改：RC_PDFIUM_RELEASE、
# RC_PDFIUM_VERSION、下面的哈希表（取自 GitHub Release 页面每个附件的 sha256）。
#
# 下载的包缓存在 RC_DOWNLOAD_DIR（默认 <源码>/.cache/downloads，已被 .gitignore 忽略），
# 文件已存在且哈希一致时不会重新下载。网络不稳定时可以先用 curl -C - 手动下载到该目录。
#
# 结果：导入目标 rc::pdfium（动态库），以及变量
#   RC_PDFIUM_ROOT          解压目录（含 include/、lib/、licenses/）
#   RC_PDFIUM_RUNTIME       运行时要随应用分发的文件或目录（.so / .dylib / .framework）
#   RC_PDFIUM_RUNTIME_DIR   上面文件所在目录（用于 rpath）

set(RC_PDFIUM_RELEASE "chromium/8193")
set(RC_PDFIUM_VERSION "160.0.8193.0")
set(RC_DOWNLOAD_DIR "${CMAKE_CURRENT_SOURCE_DIR}/.cache/downloads" CACHE PATH
    "Cache directory for prebuilt third-party packages")

# ---------- 选择平台包 ----------
if(ANDROID)
    if(ANDROID_ABI STREQUAL "arm64-v8a")
        set(_rc_pdfium_pkg android-arm64)
        set(_rc_pdfium_sha 669a927863bb2b2d827ed928dee7badef7c3ee2d42693a3d6b19d7e170e78768)
    elseif(ANDROID_ABI STREQUAL "armeabi-v7a")
        set(_rc_pdfium_pkg android-arm)
        set(_rc_pdfium_sha 4212a157e52d0a436db4d70b6f67120a3f915013d73305bb50ee08032982b877)
    elseif(ANDROID_ABI STREQUAL "x86_64")
        set(_rc_pdfium_pkg android-x64)
        set(_rc_pdfium_sha a3e1089adbd6a2bf7ad2cd33335eb00699bd66ce39568515d1eba037b4c3cfcc)
    endif()
elseif(CMAKE_SYSTEM_NAME STREQUAL "iOS")
    if(NOT CMAKE_OSX_ARCHITECTURES STREQUAL "arm64")
        message(FATAL_ERROR "PDFium: only arm64 is configured for iOS (got '${CMAKE_OSX_ARCHITECTURES}')")
    endif()
    if(CMAKE_OSX_SYSROOT MATCHES "[Ss]imulator")
        set(_rc_pdfium_pkg ios-simulator-arm64)
        set(_rc_pdfium_sha 1ca4caef1d2d62df5f3743085745bee3bb4101d9643a14291755737e184f6d7e)
    else()
        set(_rc_pdfium_pkg ios-device-arm64)
        set(_rc_pdfium_sha 463c9e5bde4d57c5cb350633cc09e47f97ecdda7d426069cfa4c3e46359f91d8)
    endif()
elseif(APPLE)
    if(CMAKE_SYSTEM_PROCESSOR MATCHES "arm64|aarch64")
        set(_rc_pdfium_pkg mac-arm64)
        set(_rc_pdfium_sha c300f2e27aa33b08d68ca0170491a0d99197eea932f63b817d57745d0ab22ca0)
    else()
        set(_rc_pdfium_pkg mac-x64)
        set(_rc_pdfium_sha 01d8ffa1fb48a26ce0a397a10f2e2190be2dafeac66342521e57c9752a4e7cf0)
    endif()
elseif(CMAKE_SYSTEM_NAME STREQUAL "Linux" AND CMAKE_SYSTEM_PROCESSOR MATCHES "x86_64|AMD64")
    set(_rc_pdfium_pkg linux-x64)
    set(_rc_pdfium_sha 36c4e0662cd8189e43a67632dc39ed895ff80d68d51213058f17cc2d186845d3)
endif()
if(NOT DEFINED _rc_pdfium_pkg)
    message(FATAL_ERROR "PDFium: no prebuilt package configured for this platform "
                        "(${CMAKE_SYSTEM_NAME} ${CMAKE_SYSTEM_PROCESSOR} ${ANDROID_ABI})")
endif()

# ---------- 下载与解压 ----------
string(REPLACE "/" "-" _rc_pdfium_tag "${RC_PDFIUM_RELEASE}")
set(_rc_pdfium_file "pdfium-${_rc_pdfium_pkg}.tgz")
set(_rc_pdfium_archive "${RC_DOWNLOAD_DIR}/pdfium-${_rc_pdfium_tag}/${_rc_pdfium_file}")
string(REPLACE "/" "%2F" _rc_pdfium_url_tag "${RC_PDFIUM_RELEASE}")
set(_rc_pdfium_url
    "https://github.com/bblanchon/pdfium-binaries/releases/download/${_rc_pdfium_url_tag}/${_rc_pdfium_file}")

# 已存在且哈希一致时 file(DOWNLOAD) 不会重新下载
file(DOWNLOAD "${_rc_pdfium_url}" "${_rc_pdfium_archive}"
     EXPECTED_HASH SHA256=${_rc_pdfium_sha}
     TLS_VERIFY ON
     STATUS _rc_pdfium_status)
list(GET _rc_pdfium_status 0 _rc_pdfium_code)
if(NOT _rc_pdfium_code EQUAL 0)
    list(GET _rc_pdfium_status 1 _rc_pdfium_msg)
    message(FATAL_ERROR "PDFium: download failed (${_rc_pdfium_msg}).\n"
        "Download it manually and retry:\n"
        "  curl -L -C - -o \"${_rc_pdfium_archive}\" \"${_rc_pdfium_url}\"")
endif()

set(RC_PDFIUM_ROOT "${CMAKE_BINARY_DIR}/_deps/pdfium-${_rc_pdfium_tag}-${_rc_pdfium_pkg}")
set(_rc_pdfium_stamp "${RC_PDFIUM_ROOT}/.extracted-${_rc_pdfium_sha}")
if(NOT EXISTS "${_rc_pdfium_stamp}")
    file(REMOVE_RECURSE "${RC_PDFIUM_ROOT}")
    file(ARCHIVE_EXTRACT INPUT "${_rc_pdfium_archive}" DESTINATION "${RC_PDFIUM_ROOT}")
    file(TOUCH "${_rc_pdfium_stamp}")
endif()

# ---------- 导入目标 ----------
add_library(rc::pdfium SHARED IMPORTED GLOBAL)
if(CMAKE_SYSTEM_NAME STREQUAL "iOS")
    # App Store 不接受独立的 .dylib，iOS 必须用 framework 形式分发
    set(RC_PDFIUM_RUNTIME "${RC_PDFIUM_ROOT}/lib/pdfium.framework")
    set(_rc_pdfium_lib "${RC_PDFIUM_RUNTIME}/pdfium")
elseif(APPLE)
    set(RC_PDFIUM_RUNTIME "${RC_PDFIUM_ROOT}/lib/libpdfium.dylib")
    set(_rc_pdfium_lib "${RC_PDFIUM_RUNTIME}")
else()
    set(RC_PDFIUM_RUNTIME "${RC_PDFIUM_ROOT}/lib/libpdfium.so")
    set(_rc_pdfium_lib "${RC_PDFIUM_RUNTIME}")
endif()
get_filename_component(RC_PDFIUM_RUNTIME_DIR "${RC_PDFIUM_RUNTIME}" DIRECTORY)
if(NOT EXISTS "${_rc_pdfium_lib}")
    message(FATAL_ERROR "PDFium: library not found in package: ${_rc_pdfium_lib}")
endif()
set_target_properties(rc::pdfium PROPERTIES
    IMPORTED_LOCATION "${_rc_pdfium_lib}"
    INTERFACE_INCLUDE_DIRECTORIES "${RC_PDFIUM_ROOT}/include")

# 预编译 iOS 包的最低系统版本是 17.0（minos 17.0），SDK 的 iOS 最低版本因此定为 17.0
# （2026-12-08 确认）。部署目标低于 17.0 时，App 在旧系统上会加载不了 PDFium，直接报错。
# 想支持更低版本只能自建 PDFium，见方案 B 第 5.2 节。
if(CMAKE_SYSTEM_NAME STREQUAL "iOS" AND CMAKE_OSX_DEPLOYMENT_TARGET VERSION_LESS "17.0")
    message(FATAL_ERROR "PDFium ${RC_PDFIUM_VERSION} prebuilt for iOS requires iOS 17.0, but "
        "CMAKE_OSX_DEPLOYMENT_TARGET is '${CMAKE_OSX_DEPLOYMENT_TARGET}'. Set it to 17.0 or later "
        "(see CMakePresets.json and cmake/triplets/). See docs: 方案B 第 5.2 节.")
endif()

message(STATUS "PDFium ${RC_PDFIUM_VERSION} (${_rc_pdfium_pkg}): ${RC_PDFIUM_RUNTIME}")
