cmake_minimum_required(VERSION 3.24)

project(ReaderCore
    VERSION 0.1.0
    DESCRIPTION "Cross-platform EPUB/PDF reading engine with a C API"
    LANGUAGES C CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)
set(CMAKE_C_STANDARD 99)
set(CMAKE_EXPORT_COMPILE_COMMANDS ON)

# 交叉编译（iOS、Android）时测试默认不构建；预设可以显式打开：
# iOS 模拟器通过 CMAKE_CROSSCOMPILING_EMULATOR 在模拟器里运行，Android 只验证能否链接。
if(CMAKE_CROSSCOMPILING)
    set(_rc_tests_default OFF)
else()
    set(_rc_tests_default ON)
endif()
option(RC_BUILD_TOOLS "Build rc-dump and other developer tools" ON)
option(RC_BUILD_TESTS "Build tests" ${_rc_tests_default})
option(RC_SANITIZE "Build with AddressSanitizer and UndefinedBehaviorSanitizer" OFF)
option(RC_WARNINGS_AS_ERRORS "Treat compiler warnings as errors" OFF)
option(RC_SIZE_PROBE "Compile the size-measurement probe into the library (scripts/measure-size.sh only)" OFF)

# 开发工具只在主机上构建
if(CMAKE_CROSSCOMPILING)
    set(RC_BUILD_TOOLS OFF CACHE BOOL "" FORCE)
endif()

# ---------- 公共编译选项 ----------
add_library(rc_options INTERFACE)
if(MSVC)
    target_compile_options(rc_options INTERFACE /W4 /utf-8)
    if(RC_WARNINGS_AS_ERRORS)
        target_compile_options(rc_options INTERFACE /WX)
    endif()
else()
    target_compile_options(rc_options INTERFACE -Wall -Wextra -Wpedantic)
    if(RC_WARNINGS_AS_ERRORS)
        target_compile_options(rc_options INTERFACE -Werror)
    endif()
    if(RC_SANITIZE)
        target_compile_options(rc_options INTERFACE
            -fsanitize=address,undefined -fno-omit-frame-pointer -fno-sanitize-recover=all)
        target_link_options(rc_options INTERFACE -fsanitize=address,undefined)
    endif()
endif()

# ---------- 第三方依赖（版本由 vcpkg.json 的 builtin-baseline 锁定） ----------
find_package(pugixml CONFIG REQUIRED)
find_package(minizip-ng CONFIG REQUIRED)
find_package(harfbuzz CONFIG REQUIRED)
find_package(unofficial-sqlite3 CONFIG REQUIRED)
find_package(lexbor CONFIG REQUIRED)
set(RC_THIRD_PARTY pugixml::pugixml MINIZIP::minizip-ng harfbuzz::harfbuzz
    unofficial::sqlite3::sqlite3 lexbor::lexbor_static)

# PDFium：预编译动态库，版本与哈希见 cmake/Pdfium.cmake
include(cmake/Pdfium.cmake)

# ICU：vcpkg 编译的 libicuuc + 裁剪过的数据（保留项见 cmake/icu-data-keep.txt）
include(cmake/IcuData.cmake)
list(APPEND RC_THIRD_PARTY rc::icuuc rc_icudata)

# ---------- 核心库 ----------
add_library(reader_core
    src/capi/rc_capi.cpp
    src/core/engine.cpp
)
add_library(ReaderCore::reader_core ALIAS reader_core)
if(RC_SIZE_PROBE)
    target_sources(reader_core PRIVATE tools/size-probe/size_probe.cpp)
endif()

target_include_directories(reader_core
    PUBLIC
        $<BUILD_INTERFACE:${CMAKE_CURRENT_SOURCE_DIR}/include>
        $<INSTALL_INTERFACE:include>
    PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/src
)
target_link_libraries(reader_core PRIVATE rc_options ${RC_THIRD_PARTY} rc::pdfium)
set_target_properties(reader_core PROPERTIES
    OUTPUT_NAME readercore
    CXX_VISIBILITY_PRESET hidden
    VISIBILITY_INLINES_HIDDEN ON
)

get_target_property(_rc_type reader_core TYPE)
if(_rc_type STREQUAL "STATIC_LIBRARY")
    target_compile_definitions(reader_core PUBLIC RC_STATIC)
else()
    target_compile_definitions(reader_core PRIVATE RC_BUILDING)
    # 动态库只导出 rc_* 符号（含静态链接进来的 C++ 运行时在内，其余全部隐藏）
    # 同时去掉没有被引用的代码（静态链接进来的依赖里用不到的部分）
    if(APPLE)
        set(_rc_exports ${CMAKE_CURRENT_SOURCE_DIR}/src/capi/exports.apple.txt)
        target_link_options(reader_core PRIVATE "LINKER:-exported_symbols_list,${_rc_exports}"
                                                "LINKER:-dead_strip")
    elseif(NOT WIN32)
        set(_rc_exports ${CMAKE_CURRENT_SOURCE_DIR}/src/capi/exports.map)
        target_compile_options(reader_core PRIVATE -ffunction-sections -fdata-sections)
        target_link_options(reader_core PRIVATE "LINKER:--version-script=${_rc_exports}"
                                                "LINKER:--gc-sections")
    endif()
    if(DEFINED _rc_exports)
        set_property(TARGET reader_core APPEND PROPERTY LINK_DEPENDS ${_rc_exports})
    endif()
endif()

# ---------- 工具 ----------
if(RC_BUILD_TOOLS)
    add_executable(rc-dump tools/rc-dump/main.cpp)
    target_link_libraries(rc-dump PRIVATE reader_core rc_options)
endif()

# ---------- 测试 ----------
if(RC_BUILD_TESTS)
    enable_testing()
    add_executable(capi_smoke_test tests/capi_smoke_test.c)
    target_link_libraries(capi_smoke_test PRIVATE reader_core rc_options)
    # 静态库里有 C++ 代码，用 C++ 链接器链接，带上标准库
    set_target_properties(capi_smoke_test PROPERTIES LINKER_LANGUAGE CXX)
    add_test(NAME capi_smoke_test COMMAND capi_smoke_test)

    add_executable(deps_smoke_test tests/deps_smoke_test.cpp)
    target_link_libraries(deps_smoke_test PRIVATE rc_options ${RC_THIRD_PARTY})
    add_test(NAME deps_smoke_test COMMAND deps_smoke_test)

    add_executable(pdfium_smoke_test tests/pdfium_smoke_test.cpp)
    target_link_libraries(pdfium_smoke_test PRIVATE rc_options rc::pdfium)
    set_target_properties(pdfium_smoke_test PROPERTIES BUILD_RPATH "${RC_PDFIUM_RUNTIME_DIR}")
    add_test(NAME pdfium_smoke_test COMMAND pdfium_smoke_test)

    if(RC_BUILD_TOOLS)
        add_test(NAME rc_dump_version COMMAND rc-dump --version)
        set_tests_properties(rc_dump_version PROPERTIES PASS_REGULAR_EXPRESSION "reader-core 0\\.1\\.0")
    endif()
endif()

# ---------- 安装 ----------
include(GNUInstallDirs)
install(TARGETS reader_core
    ARCHIVE DESTINATION ${CMAKE_INSTALL_LIBDIR}
    LIBRARY DESTINATION ${CMAKE_INSTALL_LIBDIR}
    RUNTIME DESTINATION ${CMAKE_INSTALL_BINDIR})
install(DIRECTORY include/rc DESTINATION ${CMAKE_INSTALL_INCLUDEDIR})
install(FILES LICENSE NOTICE DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/ReaderCore)

# 第三方许可证原文：直接取自 vcpkg 安装的依赖，保证与锁定的版本一致。
# 新增依赖时同时加到这里和 NOTICE。PDFium 的许可证（含它内置的第三方库）单独处理，见下方。
set(RC_THIRD_PARTY_PORTS harfbuzz pugixml minizip-ng zlib sqlite3 lexbor icu)
if(DEFINED VCPKG_INSTALLED_DIR AND DEFINED VCPKG_TARGET_TRIPLET)
    foreach(_port IN LISTS RC_THIRD_PARTY_PORTS)
        set(_copyright "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}/share/${_port}/copyright")
        if(NOT EXISTS "${_copyright}")
            message(FATAL_ERROR "License file for ${_port} not found: ${_copyright}")
        endif()
        install(FILES "${_copyright}" RENAME "${_port}.txt"
                DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/ReaderCore/third_party)
    endforeach()
endif()

# PDFium 运行时库与许可证（预编译包自带 licenses/ 目录，覆盖它内置的 FreeType、libjpeg-turbo 等）
if(CMAKE_SYSTEM_NAME STREQUAL "iOS")
    install(DIRECTORY "${RC_PDFIUM_RUNTIME}" DESTINATION ${CMAKE_INSTALL_LIBDIR} USE_SOURCE_PERMISSIONS)
else()
    install(FILES "${RC_PDFIUM_RUNTIME}" DESTINATION ${CMAKE_INSTALL_LIBDIR})
endif()
install(DIRECTORY "${RC_PDFIUM_ROOT}/licenses/"
        DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/ReaderCore/third_party/pdfium)
install(FILES "${RC_PDFIUM_ROOT}/LICENSE" RENAME "pdfium-binaries.txt"
        DESTINATION ${CMAKE_INSTALL_DATADIR}/licenses/ReaderCore/third_party)
