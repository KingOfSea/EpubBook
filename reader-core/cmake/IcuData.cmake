# SPDX-License-Identifier: Apache-2.0
#
# ICU：代码用 vcpkg 编译的 libicuuc，数据用裁剪过的小数据库代替 vcpkg 自带的 libicudata（约 32 MB）。
#
# 做法：从 ICU 官方源码包里取出完整数据 icudt<版本>l.dat，用 ICU 自带的 icupkg 只抽出
# cmake/icu-data-keep.txt 里列出的项，再用 genccode 转成 C 源文件编进静态库 rc_icudata。
# 源码包与 vcpkg 的 icu port 是同一个文件（同一个 SHA-512），如果 $VCPKG_ROOT/downloads 里已有，
# 直接复制，不再下载。
#
# 不用 find_package(ICU)：vcpkg 的 ICU 封装会强制把完整的 libicudata 链接进来。
# 只需要 common（icuuc）：断行、规范化、双向文字、字符属性都在里面，不需要 i18n。
#
# 结果：导入目标 rc::icuuc，静态库 rc_icudata（提供符号 icudt<版本>_dat）。

set(RC_ICU_VERSION "79.1")
set(RC_ICU_SOURCES_SHA512
    9098adf9ba7fbe11d92963415cc80bf09de39ce1372414dbc2561e5f8ef57479a9fe4b6f7abc61911e4659e5953be987c459297d29e61b064d1931a16195a973)
string(REGEX MATCH "^[0-9]+" RC_ICU_MAJOR "${RC_ICU_VERSION}")

if(NOT DEFINED VCPKG_INSTALLED_DIR OR NOT DEFINED VCPKG_TARGET_TRIPLET)
    message(FATAL_ERROR "ICU: this project expects the vcpkg toolchain (VCPKG_INSTALLED_DIR is not set)")
endif()
set(_rc_icu_prefix "${VCPKG_INSTALLED_DIR}/${VCPKG_TARGET_TRIPLET}")

# 版本必须与 vcpkg 安装的一致：数据格式和符号名（icudt79_dat）都跟着主版本走
file(STRINGS "${_rc_icu_prefix}/include/unicode/uvernum.h" _rc_icu_ver_line
     REGEX "^#define U_ICU_VERSION \"[0-9.]+\"")
string(REGEX MATCH "[0-9.]+" _rc_icu_installed "${_rc_icu_ver_line}")
if(NOT _rc_icu_installed STREQUAL RC_ICU_VERSION)
    message(FATAL_ERROR "ICU: vcpkg installed ${_rc_icu_installed}, but cmake/IcuData.cmake expects "
        "${RC_ICU_VERSION}. Update RC_ICU_VERSION and RC_ICU_SOURCES_SHA512 (from ports/icu/portfile.cmake).")
endif()

if(CMAKE_C_BYTE_ORDER STREQUAL "BIG_ENDIAN")
    message(FATAL_ERROR "ICU: only little-endian targets are supported by the trimmed data build")
endif()

# ---------- ICU 代码：只用 libicuuc ----------
find_library(RC_ICUUC_LIBRARY_RELEASE NAMES icuuc PATHS "${_rc_icu_prefix}/lib"
             NO_DEFAULT_PATH NO_CMAKE_FIND_ROOT_PATH REQUIRED)
find_library(RC_ICUUC_LIBRARY_DEBUG NAMES icuucd icuuc PATHS "${_rc_icu_prefix}/debug/lib"
             NO_DEFAULT_PATH NO_CMAKE_FIND_ROOT_PATH)
add_library(rc::icuuc STATIC IMPORTED GLOBAL)
set_target_properties(rc::icuuc PROPERTIES
    IMPORTED_LOCATION "${RC_ICUUC_LIBRARY_RELEASE}"
    IMPORTED_LOCATION_RELEASE "${RC_ICUUC_LIBRARY_RELEASE}"
    IMPORTED_LINK_INTERFACE_LANGUAGES "CXX"
    INTERFACE_INCLUDE_DIRECTORIES "${_rc_icu_prefix}/include")
if(RC_ICUUC_LIBRARY_DEBUG)
    set_target_properties(rc::icuuc PROPERTIES IMPORTED_LOCATION_DEBUG "${RC_ICUUC_LIBRARY_DEBUG}")
endif()
set_property(TARGET rc::icuuc APPEND PROPERTY IMPORTED_CONFIGURATIONS RELEASE DEBUG)
if(CMAKE_SYSTEM_NAME STREQUAL "Linux" OR ANDROID)
    # ICU 的 common 用到 dlopen（插件加载，默认关闭但仍有引用）
    set_property(TARGET rc::icuuc APPEND PROPERTY INTERFACE_LINK_LIBRARIES ${CMAKE_DL_LIBS})
endif()

# ---------- 主机工具（icupkg、genccode） ----------
# 交叉编译时由 vcpkg 以主机 triplet 安装（icu 的 port 依赖 icu[tools] 的主机版本）
set(_rc_icu_tool_hints)
if(DEFINED VCPKG_HOST_TRIPLET AND NOT VCPKG_HOST_TRIPLET STREQUAL "")
    list(APPEND _rc_icu_tool_hints "${VCPKG_INSTALLED_DIR}/${VCPKG_HOST_TRIPLET}/tools/icu/bin")
endif()
file(GLOB _rc_icu_tool_dirs LIST_DIRECTORIES true "${VCPKG_INSTALLED_DIR}/*/tools/icu/bin")
list(APPEND _rc_icu_tool_hints ${_rc_icu_tool_dirs})
find_program(RC_ICUPKG icupkg PATHS ${_rc_icu_tool_hints} NO_DEFAULT_PATH NO_CMAKE_FIND_ROOT_PATH REQUIRED)
find_program(RC_GENCCODE genccode PATHS ${_rc_icu_tool_hints} NO_DEFAULT_PATH NO_CMAKE_FIND_ROOT_PATH REQUIRED)

# ---------- 完整数据：从 ICU 源码包取出 ----------
set(_rc_icu_tgz_name "icu4c-${RC_ICU_VERSION}-sources.tgz")
set(_rc_icu_tgz "${RC_DOWNLOAD_DIR}/icu-${RC_ICU_VERSION}/${_rc_icu_tgz_name}")
file(MAKE_DIRECTORY "${RC_DOWNLOAD_DIR}/icu-${RC_ICU_VERSION}")
if(NOT EXISTS "${_rc_icu_tgz}" AND EXISTS "$ENV{VCPKG_ROOT}/downloads/${_rc_icu_tgz_name}")
    file(SHA512 "$ENV{VCPKG_ROOT}/downloads/${_rc_icu_tgz_name}" _rc_icu_vcpkg_sha)
    if(_rc_icu_vcpkg_sha STREQUAL RC_ICU_SOURCES_SHA512)
        file(COPY_FILE "$ENV{VCPKG_ROOT}/downloads/${_rc_icu_tgz_name}" "${_rc_icu_tgz}")
    endif()
endif()
set(_rc_icu_url
    "https://github.com/unicode-org/icu/releases/download/release-${RC_ICU_VERSION}/${_rc_icu_tgz_name}")
file(DOWNLOAD "${_rc_icu_url}" "${_rc_icu_tgz}"
     EXPECTED_HASH SHA512=${RC_ICU_SOURCES_SHA512}
     TLS_VERIFY ON
     STATUS _rc_icu_status)
list(GET _rc_icu_status 0 _rc_icu_code)
if(NOT _rc_icu_code EQUAL 0)
    list(GET _rc_icu_status 1 _rc_icu_msg)
    message(FATAL_ERROR "ICU: download failed (${_rc_icu_msg}).\n"
        "Download it manually and retry:\n"
        "  curl -L -C - -o \"${_rc_icu_tgz}\" \"${_rc_icu_url}\"")
endif()

set(_rc_icu_name "icudt${RC_ICU_MAJOR}l")
set(_rc_icu_work "${CMAKE_BINARY_DIR}/_deps/icu-data")
set(_rc_icu_full "${_rc_icu_work}/full/icu/source/data/in/${_rc_icu_name}.dat")
if(NOT EXISTS "${_rc_icu_full}")
    file(ARCHIVE_EXTRACT INPUT "${_rc_icu_tgz}" DESTINATION "${_rc_icu_work}/full"
         PATTERNS "icu/source/data/in/${_rc_icu_name}.dat")
endif()

# ---------- 裁剪并生成 C 源文件（保留清单改动后自动重建） ----------
set(RC_ICU_DATA_KEEP "${CMAKE_CURRENT_SOURCE_DIR}/cmake/icu-data-keep.txt")
set(_rc_icu_c "${_rc_icu_work}/${_rc_icu_name}_dat.c")
set(RC_ICU_DATA_FILE "${_rc_icu_work}/${_rc_icu_name}.dat")
add_custom_command(
    OUTPUT "${_rc_icu_c}" "${RC_ICU_DATA_FILE}"
    COMMAND "${CMAKE_COMMAND}" -E rm -rf "${_rc_icu_work}/items" "${RC_ICU_DATA_FILE}"
    COMMAND "${CMAKE_COMMAND}" -E make_directory "${_rc_icu_work}/items"
    COMMAND "${RC_ICUPKG}" -x "${RC_ICU_DATA_KEEP}" -d "${_rc_icu_work}/items" "${_rc_icu_full}"
    # --ignore-deps：root.res 等引用了故意不带的项（句子断句规则、中日文词典等），
    # 只有真正请求这些功能时才会报 U_FILE_ACCESS_ERROR / U_MISSING_RESOURCE_ERROR
    COMMAND "${RC_ICUPKG}" -tl --ignore-deps -s "${_rc_icu_work}/items" -a "${RC_ICU_DATA_KEEP}"
            new "${RC_ICU_DATA_FILE}"
    COMMAND "${RC_GENCCODE}" -q -e "icudt${RC_ICU_MAJOR}" -d "${_rc_icu_work}" "${RC_ICU_DATA_FILE}"
    DEPENDS "${RC_ICU_DATA_KEEP}" "${_rc_icu_full}"
    COMMENT "Building trimmed ICU data ${_rc_icu_name}.dat"
    VERBATIM)
add_library(rc_icudata STATIC "${_rc_icu_c}")
set_source_files_properties("${_rc_icu_c}" PROPERTIES LANGUAGE C)
target_include_directories(rc_icudata PRIVATE "${_rc_icu_prefix}/include")

message(STATUS "ICU ${RC_ICU_VERSION}: libicuuc + trimmed data (${RC_ICU_DATA_KEEP})")
