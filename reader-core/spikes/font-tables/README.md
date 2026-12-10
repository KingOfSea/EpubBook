# M0 技术验证：系统字体经 CTFontCopyTable 交给 HarfBuzz

对应方案 B 第 4.9 节的待验证项：iOS 上能否不打包字体，直接用系统中文字体（苹方等）做排版。

## 验证方法

`font_tables_spike.cpp`：用 `hb_face_create_for_tables` 加 `CTFontCopyTable` 按表读取系统字体，交给 HarfBuzz 整形，然后和 CoreText 自己排出的字形编号、字宽逐个比较。核心排版用 HarfBuzz，iOS 绘制用 `CTFontDrawGlyphs`，两边一致才能保证「排出来的就是画出来的」。

样例文字包含中文、全角标点（。「」！——“”《》：，……）、西文、数字和 fi/fl/ffi 连字。

```bash
# macOS（用 Homebrew 的 HarfBuzz）
clang++ -std=c++20 -O2 font_tables_spike.cpp $(pkg-config --cflags --libs harfbuzz) \
  -framework CoreText -framework CoreFoundation -framework CoreGraphics -o /tmp/font_tables_macos
/tmp/font_tables_macos
```

iOS 模拟器的构建方法见下文「iOS 模拟器结果」。

## 结论（macOS 27.0.1，HarfBuzz 14.6.0）

| 字体 | 字形编号 | 字宽 | HarfBuzz 导出轮廓 | 按 PostScript 名重建 |
| --- | --- | --- | --- | --- |
| PingFangSC-Regular | 一致 | 一致 | 不能（`hvgl` 表） | 可以 |
| PingFangSC-Semibold | 一致 | 一致 | 不能 | 可以 |
| PingFangTC-Regular | 一致 | 一致 | 不能 | 可以 |
| STSongti-SC-Regular | 一致 | 一致 | 可以（`glyf`） | 可以 |
| Helvetica | 一致 | 一致 | 可以 | 可以 |
| `.PingFangUITextSC-Regular`（系统 UI 回退字体） | 标点不一致 | 不一致 | 不能 | **不能**（会变成 Times） |

**结论：可行。** 只要满足下面几条约束，系统字体的整形结果和 CoreText 完全一致，不需要为 iOS 打包中文字体。

## 实现核心时必须遵守的约束

1. **不把 `trak` 表交给 HarfBuzz。** PingFang 带 AAT `trak` 表（按字号调整字距）。HarfBuzz 会应用它（18pt 时每字多出 0.344pt），用 `-trak` 特性也关不掉；CoreText 的 `CTLine` 默认不应用。读表回调遇到 `trak` 时直接返回空。
2. **按字体单位整形，再用浮点换算成 pt。** 也就是 `hb_font_set_scale(font, upem, upem)`。如果用 26.6 定点（1/64pt），会和 CoreText 产生约 0.014pt 的误差。
3. **可变字体要传轴坐标。** PingFang 是可变字体，`CTFontCopyVariation` 取出的轴值（如 `wght=400`）要用 `hb_font_set_variations` 设置，否则用的是默认实例。
4. **语言要一致。** 整形时的语言（`zh-Hans`/`zh-Hant`）会通过 `locl` 特性改变标点字形；核心传给 HarfBuzz 的语言，要和平台的设置一致。
5. **字体提供方不能返回隐藏的系统 UI 字体**（名字以 `.` 开头，例如 `CTFontCreateForString` 对系统 UI 字体做中文回退时得到的 `.PingFangUITextSC-Regular`）。CoreText 会对它自动应用字距和比例标点，而且它不能按名字重建。中文回退应该映射到正式命名的字体（`PingFangSC-Regular` 等），`font_key` 用 PostScript 名即可。
6. **iOS 端不要向 HarfBuzz 要轮廓或墨迹范围。** 一方面 PingFang 的轮廓在 Apple 私有的 `hvgl` 表里，HarfBuzz 读不了；另一方面对 `glyf` 字体，`CTFontCopyTable` 会把整张表复制出来（宋体的 `glyf` 有 19 MB）。iOS 用 `CTFontDrawGlyphs` 按字形编号绘制，本来就不需要轮廓；需要墨迹范围时，由平台用 `CTFontGetBoundingRectsForGlyphs` 提供。

## 对方案的影响

- **默认中文字体**：iOS 用系统字体（苹方），不打包。
- **轮廓导出**（`rc_engine_glyph_outline`）：只对能读到 `glyf`/`CFF` 的字体可用，例如打包字体和书内嵌字体。iOS 不依赖它。Android 低版本走轮廓绘制时，用的是 Android 自己的系统字体（Noto CJK，`CFF` 轮廓），到 M5 再验证。
- **多端显示列表一致**（第 5.4 节）：iOS 和 Android 的系统中文字体不同，字宽和断行必然不同。因此「两端显示列表完全一致」只能在两端都使用同一个打包测试字体时成立。CI 的一致性测试要固定使用一个开源字体（例如思源宋体的子集），Locator 的稳定性不受影响。
- **性能**：创建字体约 1 ms，冷启动首次整形约 0.6 ms，整形 1 万字约 0.2 ms（热缓存），读表开销可以忽略。PingFang 整形时实际读取的表约 0.7 MB（`cmap` 400 KB、`GSUB` 130 KB、`hmtx`/`vmtx` 各 90 KB）。

## 复测：HarfBuzz 15.1.0（vcpkg 锁定版本）

2026-12-07 在 macOS 上用 vcpkg 构建的 HarfBuzz 15.1.0（核心实际使用的版本）重新运行，结果与 14.6.0 完全相同：五个正式命名的字体全部通过，隐藏 UI 字体仍然不一致（符合预期）。

```bash
V=../../build/dev/vcpkg_installed/arm64-osx
clang++ -std=c++20 -O2 font_tables_spike.cpp -I$V/include/harfbuzz $V/lib/libharfbuzz.a \
  -framework CoreText -framework CoreFoundation -framework CoreGraphics -o /tmp/font_tables_hb15
```

## iOS 模拟器结果（iOS 27.1 模拟器，HarfBuzz 14.6.0 源码编译）

```bash
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
HB=<harfbuzz-14.6.0 源码目录>/src
xcrun clang++ -std=c++17 -O2 -target arm64-apple-ios15.0-simulator -isysroot "$SDK" \
  -fno-exceptions -fno-rtti -c $HB/harfbuzz.cc -o /tmp/harfbuzz.o
xcrun clang++ -std=c++20 -O2 -target arm64-apple-ios15.0-simulator -isysroot "$SDK" -I$HB \
  font_tables_spike.cpp /tmp/harfbuzz.o -framework CoreText -framework CoreFoundation \
  -framework CoreGraphics -o /tmp/font_tables_iossim
xcrun simctl spawn booted /tmp/font_tables_iossim
```

- PingFangSC-Regular、PingFangSC-Semibold、PingFangTC-Regular、Helvetica：字形编号和字宽**全部与 CoreText 一致**，结论和 macOS 相同。
- iOS 上的 PingFang 同样只有 `hvgl` 轮廓表（文件位于 `FontServices.framework/CorePrivate/PingFangUI.ttc`），HarfBuzz 14.6.0 的源码里没有 `hvgl` 支持。
- 宋体（STSongti）在 iOS 上不是预装字体，需要通过系统接口下载，CoreText 用 Helvetica 代替了它。如果以后要提供宋体阅读，需要走 iOS 的可下载字体接口，或者打包开源宋体。
- 隐藏的 UI 回退字体与 macOS 表现相同，不能交给核心使用。
- 耗时：冷启动时创建字体约 3 ms，首次整形约 5 ms；之后整形 1 万字约 0.2 ms。**模拟器的耗时不代表真机**，真机数据等 M0 有 iOS 示例 App 后再测。
- 尚未在真机上验证。真机上 App 处于沙盒中，但 `CTFontCopyTable` 是公开接口，不需要读取字体文件，预计不受影响。
