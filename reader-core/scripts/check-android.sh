#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
# 构建三个 Android ABI 的 libreadercore.so 并检查：
#   1. 只导出 rc_* 符号；
#   2. 64 位 ABI 的 LOAD 段按 16 KB 对齐（Google Play 对 Android 15+ 的要求）；
#   3. 只依赖系统库（libc、libm、libdl）和随 SDK 分发的 libpdfium.so。
# 用法：ANDROID_NDK_HOME=<NDK 目录> scripts/check-android.sh
set -euo pipefail
cd "$(dirname "$0")/.."
: "${ANDROID_NDK_HOME:?请设置 ANDROID_NDK_HOME}"
BIN=$(echo "$ANDROID_NDK_HOME"/toolchains/llvm/prebuilt/*/bin)
[[ -x "$BIN/llvm-nm" && -x "$BIN/llvm-readelf" ]] || { echo "NDK LLVM tools not found under $BIN"; exit 2; }
fail=0
for abi in arm64 armv7 x64; do
  preset=android-$abi
  cmake --preset "$preset" >/dev/null
  cmake --build --preset "$preset" >/dev/null
  so=build/$preset/libreadercore.so
  exports=$("$BIN/llvm-nm" -D --defined-only "$so" | awk '{print $3}')
  bad=$(grep -v '^rc_' <<<"$exports" || true)
  count=$(grep -c '^rc_' <<<"$exports" || true)
  align=$("$BIN/llvm-readelf" -lW "$so" | awk '/LOAD/{print $NF}' | sort -u | tr '\n' ' ')
  needed=$("$BIN/llvm-readelf" -dW "$so" | awk '/NEEDED/{print $NF}' | tr -d '[]' | sort | tr '\n' ' ')
  echo "$preset: rc_exports=$count align=[$align] needed=[$needed] size=$(stat -f%z "$so" 2>/dev/null || stat -c%s "$so")"
  if [[ -n "$bad" ]]; then echo "  FAIL: non-rc exports: $(head -5 <<<"$bad" | tr '\n' ' ')..."; fail=1; fi
  if [[ "$abi" != armv7 && "$align" != "0x4000 " ]]; then echo "  FAIL: 64-bit LOAD alignment is not 16 KB"; fail=1; fi
  for lib in $needed; do
    case $lib in libc.so|libm.so|libdl.so|liblog.so|libpdfium.so) ;; *) echo "  FAIL: unexpected dependency $lib"; fail=1;; esac
  done
done
[[ $fail == 0 ]] && echo "all Android checks passed"
exit $fail
