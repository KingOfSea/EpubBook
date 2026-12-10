# ReaderCore

跨平台阅读引擎核心（C++20，对外只暴露纯 C 接口 `include/rc/rc.h`）。设计见仓库根目录 `docs/跨平台阅读引擎技术方案 方案B.md`。

当前状态：**M0 骨架**，全部依赖已接入。已能在 macOS（主机）、iOS（模拟器和真机）、Android（arm64-v8a、armeabi-v7a、x86_64）上编译；C 接口里只有版本、状态码、引擎、取消令牌已实现，其余接口返回 `RC_ERR_NOT_IMPLEMENTED`。

## 构建

需要 CMake 3.24 以上、Ninja（`brew install cmake ninja`）和 vcpkg。

依赖由 vcpkg 的 manifest 模式管理（`vcpkg.json`），版本由 `builtin-baseline` 锁定。第一次配置时会自动从源码编译依赖，之后命中 vcpkg 的二进制缓存，速度很快。vcpkg 必须是**完整克隆**，浅克隆无法按 baseline 解析版本：

```bash
git clone https://github.com/microsoft/vcpkg.git ~/vcpkg
~/vcpkg/bootstrap-vcpkg.sh -disableMetrics
export VCPKG_ROOT=~/vcpkg
```

| 依赖 | 版本 | 选用的特性 | 用途 |
| --- | --- | --- | --- |
| HarfBuzz | 15.1.0 | 不含 FreeType 等任何可选特性 | 文字整形 |
| pugixml | 1.16 | — | OPF、NCX、container.xml |
| minizip-ng | 4.1.0 | 只保留 zlib（不要 bzip2、lzma、zstd 和 ZIP 加密） | 读 EPUB 压缩包 |
| zlib | 1.4 | — | minizip-ng 依赖 |
| SQLite | 3.54.1 | 只保留 JSON 函数（Locator 存成 JSON），关闭加载扩展 | 笔记、进度存储 |
| lexbor | 3.0.1 | — | HTML 解析、CSS 解析、选择器、编码转换 |
| ICU | 79.1 | 只链接 common（`libicuuc`），数据单独裁剪，见下文 | 断行、双向文字、规范化、字符属性 |

**PDFium** 不走 vcpkg，用 pdfium-binaries 的预编译动态库（`chromium/8193`，PDFium 160.0.8193.0）。版本和各平台包的 SHA-256 固定在 `cmake/Pdfium.cmake`。配置时会自动下载到 `.cache/downloads/`，文件已存在且哈希一致就不会重新下载。预编译的 iOS 包要求 iOS 17，这也是 SDK 的 iOS 最低版本；部署目标低于 17.0 时 CMake 会直接报错（见方案 B 第 5.2 节）。

**ICU 数据**不用 vcpkg 自带的完整数据库（约 32 MB），由 `cmake/IcuData.cmake` 在构建时生成裁剪版：从 ICU 源码包取出完整数据，用 `icupkg` 只抽出 `cmake/icu-data-keep.txt` 里列出的项（约 490 KB），再用 `genccode` 编进静态库 `rc_icudata`。要增减数据项，改这个清单后重新构建即可。注意：不要用 `find_package(ICU)`，vcpkg 的封装会把完整数据库也链接进来。

iOS 和 Android 的依赖使用 `cmake/triplets/` 下的自定义 triplet 构建，最低系统版本与核心一致（iOS 17、API 26）。

```bash
cmake --preset dev            # 主机 Debug，警告视为错误
cmake --build --preset dev
ctest --preset dev

cmake --preset asan && cmake --build --preset asan && ctest --preset asan   # ASan + UBSan

cmake --preset ios-sim && cmake --build --preset ios-sim                    # iOS 模拟器静态库和测试
ctest --preset ios-sim        # 在已启动的模拟器里运行测试（xcrun simctl spawn booted）
cmake --preset ios-device && cmake --build --preset ios-device              # iOS 真机静态库

./build/dev/rc-dump --version
```

构建产物都在 `build/<预设名>/` 下。

### Android

需要 Android NDK。本机用的是 NDK r30（`30.0.16248370`，`brew install --cask android-ndk`）。CI 里要用 `sdkmanager "ndk;30.0.16248370"` 固定到同一版本。

```bash
export ANDROID_NDK_HOME=/opt/homebrew/share/android-ndk
cmake --preset android-arm64 && cmake --build --preset android-arm64   # 还有 android-armv7、android-x64
scripts/check-android.sh   # 构建三个 ABI 并检查导出符号、16 KB 对齐和依赖库
```

### 体积测量

```bash
scripts/measure-size.sh   # 输出 iOS 和 Android 各 ABI 上 ReaderCore 与 PDFium 的安装大小、压缩后大小
```

测量用的是专门的探针构建（`-DRC_SIZE_PROBE=ON`，`tools/size-probe/`），它会让链接器保留核心将会用到的依赖代码；正式产物里不包含探针。最近一次的结果记在方案 B 第 5.3 节。

Android 产物是 `libreadercore.so`（最低 API 26，C++ 运行时静态链接）。动态库通过 `src/capi/exports.map`（Apple 平台用 `exports.apple.txt`）只导出 `rc_*`。静态链接进来的 libc++ 符号会被隐藏，以免和宿主 App 的 C++ 运行时冲突。**在头文件里新增函数时，函数名必须以 `rc_` 开头，否则不会被导出。**

## 目录

| 目录 | 内容 |
| --- | --- |
| `include/rc/` | 唯一对外头文件 `rc.h` |
| `src/capi/` | C 接口实现：参数检查、异常转状态码（`guard.h`） |
| `src/core/` | 引擎对象、取消令牌 |
| `tools/rc-dump/` | 开发用命令行工具 |
| `tests/` | 测试。`capi_smoke_test.c` 用纯 C 编译，顺带保证 `rc.h` 是合法的 C 头文件 |
| `spikes/` | 一次性技术验证程序，不参与构建，结论写在各自的 README 里 |

## 许可证

Apache License 2.0，见 `LICENSE`。所有源文件开头都有 `SPDX-License-Identifier: Apache-2.0`，新建文件时也要加上。

第三方依赖登记在 `NOTICE` 里。`cmake --install` 会把各依赖的许可证原文从 vcpkg 安装目录复制到 `share/licenses/ReaderCore/third_party/`。**新增依赖时，要同时改三处：`vcpkg.json`、`CMakeLists.txt` 里的 `RC_THIRD_PARTY_PORTS`、`NOTICE`。**

## 测试书

本地测试书放在 `tests/books-local/`（已被 `.gitignore` 忽略）。**版权不明的书不要提交**；公开仓库和 CI 只使用有合法授权或自制的测试书。

## 相对方案 B 附录 B 草案的调整

- `rc_status` 末尾新增 `RC_ERR_OUT_OF_MEMORY`、`RC_ERR_NOT_IMPLEMENTED`（只在末尾追加，已有值不变）。
- 新增 `rc_log_level` 枚举、`rc_cancel_token_is_cancelled`、版本宏 `RC_VERSION_*` 与 `RC_MAKE_VERSION`。
- `rc_engine_create` 的 `config` 可以传 `NULL`，表示全部使用默认值。
- 所有导出函数带 `RC_API`（默认隐藏其余符号）；链接静态库时会自动定义 `RC_STATIC`。
