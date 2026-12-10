#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# 测量 ReaderCore（含静态链接的依赖）和 PDFium 在 iOS、Android 产物中的体积。
#
# ReaderCore 用测量专用的探针构建（-DRC_SIZE_PROBE=ON，见 tools/size-probe/），
# 让链接器保留核心将会用到的依赖代码；正式产物不含探针。
# 每个文件按打包工具的做法 strip（iOS：strip -x；Android：llvm-strip --strip-unneeded），
# 再用 gzip -9 估算压缩后（下载）大小。
#
# 用法：VCPKG_ROOT=<vcpkg> ANDROID_NDK_HOME=<NDK> scripts/measure-size.sh
# 注意：macOS 自带 bash 3.2，本脚本不使用关联数组等新语法。
set -euo pipefail
cd "$(dirname "$0")/.."
: "${VCPKG_ROOT:?请设置 VCPKG_ROOT}"
: "${ANDROID_NDK_HOME:?请设置 ANDROID_NDK_HOME}"
NDK_BIN=$(echo "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin)

kb() { awk -v b="$1" 'BEGIN { printf "%.0f", b / 1024 }'; }
size_of() { stat -f%z "$1" 2>/dev/null || stat -c%s "$1"; }

# 输出：原始字节 strip后字节 gzip后字节
measure() {
    local file=$1 kind=$2 tmp
    tmp=$(mktemp)
    cp "$file" "$tmp"
    chmod u+w "$tmp"
    if [ "$kind" = macho ]; then strip -x "$tmp" 2>/dev/null; else "$NDK_BIN/llvm-strip" --strip-unneeded "$tmp"; fi
    echo "$(size_of "$file") $(size_of "$tmp") $(gzip -9 -c "$tmp" | wc -c | tr -d ' ')"
    rm -f "$tmp"
}

echo "| 平台 | 组件 | 原始 | strip 后（安装大小） | gzip -9（下载大小估算） |"
echo "| --- | --- | ---: | ---: | ---: |"
for preset in ios-device android-arm64 android-armv7 android-x64; do
    dir=build/size-$preset
    cmake --preset "$preset" -B "$dir" -DRC_SIZE_PROBE=ON -DBUILD_SHARED_LIBS=ON \
          -DRC_BUILD_TESTS=OFF >"$dir.log" 2>&1 || { echo "configure failed: $dir.log" >&2; exit 1; }
    cmake --build "$dir" >>"$dir.log" 2>&1 || { echo "build failed: $dir.log" >&2; exit 1; }
    if [ "$preset" = ios-device ]; then
        kind=macho; core=$dir/libreadercore.dylib
        pdfium=$(find "$dir/_deps" -path '*pdfium.framework/pdfium' | head -1)
    else
        kind=elf; core=$dir/libreadercore.so
        pdfium=$(find "$dir/_deps" -name libpdfium.so | head -1)
    fi
    total_s=0; total_gz=0
    for item in "ReaderCore（含依赖）|$core" "PDFium|$pdfium"; do
        name=${item%%|*}; file=${item#*|}
        read -r raw stripped gz <<<"$(measure "$file" "$kind")"
        total_s=$((total_s + stripped)); total_gz=$((total_gz + gz))
        echo "| $preset | $name | $(kb "$raw") KB | $(kb "$stripped") KB | $(kb "$gz") KB |"
    done
    echo "| $preset | **合计** | | **$(kb $total_s) KB** | **$(kb $total_gz) KB** |"
done
