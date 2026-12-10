# 跨平台阅读引擎技术方案（方案 B：C++ 核心 + 自研排版 + PDFium）

本文是新阅读引擎的技术方案。目标是用 C++ 写一个可在 iOS、Android 等平台复用的核心，先支持 EPUB 和 PDF，以后能继续加格式，渲染部分可以按平台替换。方案的核心思路是：各格式各自解析，在**输出端**统一成"页面显示列表"（一页上要画的文字、图片、图形及其位置），平台只负责把显示列表画出来。EPUB 的排版引擎自己写，PDF 的解析和绘制交给 Google 开源的 PDFium。阅读位置统一用与排版无关的 Locator 记录，这是旧项目最大的教训。按单人全职估算，做出 iOS 和 Android 两端可用的版本约需 6～8 人月；加上 Web 端和竖排、表格等二期功能，约 10～12 人月。

只想了解整体设计的读者，看第 2、3 节；准备动手实现的读者，从第 4 节开始；关心排期和风险，看第 6、7 节。

## 1. 背景与目标

旧项目 EpubBook 的问题和重做原因已在《EpubBook 技术调研 现状问题与优化方案》中说明，这里只列出新方案要达到的目标和边界。

### 1.1 目标

| 目标 | 说明 |
| --- | --- |
| 跨平台 | 解析、排版、位置计算、搜索等逻辑全部在 C++ 核心里，各平台只写界面和绘制 |
| 多格式 | 一期支持 EPUB 2/3（可重排）和 PDF；架构上为 CBZ（漫画压缩包）、TXT、FB2 等格式预留接口 |
| 渲染可替换 | 平台绘制只依赖显示列表，换绘制方式（如从 CoreGraphics 换成 Metal）不需要改解析和排版 |
| 位置稳定 | 进度、高亮、书签在改字号、换设备、升级排版引擎后仍指向同一段文字 |
| 中文阅读体验 | 横排中文的断行（避头尾）、两端对齐、首行缩进达到主流阅读器的水平 |

### 1.2 一期不做的内容

下面这些不在一期范围内，但架构不会阻碍以后加入：

- EPUB 竖排（`writing-mode: vertical-rl`）、表格、浮动（`float`）、注音（ruby）。
- EPUB 固定版式（fixed layout，常见于绘本）、媒体叠加（有声书同步）、书内 JavaScript。
- MOBI/AZW 等私有格式，以及任何 DRM（数字版权保护）。
- Web 端。PDFium 的 WebAssembly 预编译版本目前标为实验性，放在最后评估。

### 1.3 本方案的前提假设

以下几点已于 2026-12-07 确认：

- **项目目标：做一个开源、可直接集成的 SDK。** 交付物以核心库和各平台包装（XCFramework、AAR）为主，示例 App 只用于演示和测试。因此对外接口的稳定性、文档和许可证合规优先级更高。
- **首批平台**：先做 iOS，第二个平台是 Android。
- **最低系统版本**：iOS 17、Android 8（API 26）。会影响第 4.10 节 Android 的字形绘制方式。iOS 原定 15，因预编译 PDFium 要求 iOS 17，于 2026-12-08 改为 17（见第 5.2 节），不再支持 iPhone 8、iPhone X 及更早机型。
- **默认中文字体**：使用系统字体，不打包。iOS 已在 M0 验证可行（见第 4.9 节）。
- **测试书**：开发阶段暂时使用手头的书做本地测试，**不提交到公开仓库**；正式发布前替换为有合法授权或自制的测试书（见第 5.4 节）。
- **旧版用户数据**：不迁移（见第 8 节）。
- **SDK 许可证**：Apache-2.0（2026-12-07 确认）。与所有依赖的许可证兼容，并带专利授权条款；`reader-core/LICENSE` 和 `NOTICE` 已加入。

## 2. 核心问题：两种本质不同的内容

在讲架构之前，需要先理解为什么"把 EPUB 和 PDF 转成同一种数据"行不通。后面所有设计都建立在这个判断上。

用旧项目里的那句话做例子。"小王子没有回答。"在两种格式里的样子完全不同：

- **在 EPUB 里**，它是网页中的一个段落：`<p class="s11">　　小王子没有回答。<br/></p>`，再加上 CSS 样式。它显示在第几行、在哪里断行、在第几页，取决于屏幕大小和用户选的字号。这类内容叫**可重排内容**，每次改字号都要重新排版。
- **在 PDF 里**，它是一串已经定好位置的字形（glyph，字体里某个字的图形）：第 12 页，"小"在坐标 (72, 540)，"王"在 (89, 540)……页面大小固定，文件里没有"段落"这个概念。这类内容叫**固定版式内容**。

所以，统一的位置只能选在"排版之后"：EPUB 经过排版、PDF 经过绘制准备之后，都变成"一页上画什么、画在哪"。这就是本方案的**页面显示列表**。如果在排版之前统一，要么得把 PDF 反推成段落（多栏、表格、扫描件都做不可靠），要么得让渲染层自己排版（换渲染层就等于重写排版），两条路都违背"渲染可替换"的目标。

## 3. 总体架构

本节先给出分层，再用"小王子没有回答。"把两种格式的处理流程各走一遍，最后列出几个关键设计决定及其理由。

### 3.1 分层

```
┌──────────────── 平台层（每个平台各写一份）────────────────┐
│  界面、手势、翻页动画、书架                                 │
│  绘制后端：把显示列表画到屏幕（CoreGraphics / Android Canvas）│
│  平台服务：字体提供、文件读取、图片解码                     │
└───────────────────────┬────────────────────────────────────┘
                        │  C 接口（唯一的跨语言边界）
┌───────────────────────┴──── 核心层（C++，各平台共用）──────┐
│  ① 资源访问   ZIP / 文件 / 内存，按需读取，不解压到磁盘      │
│  ② 格式适配   EPUB 适配器、PDF 适配器……（"解析层"）          │
│  ③ 内容模型   可重排内容树 ｜ 固定版式页面（两种，不强行合并） │
│  ④ 排版引擎   只处理可重排内容：样式计算 → 整形 → 断行 → 分页 │
│  ⑤ 统一输出   页面显示列表 + 文字映射                        │
│  ⑥ 交互服务   命中测试、选区、高亮、搜索、朗读文本           │
│  ⑦ Locator    各格式位置 ↔ 统一位置                         │
│  ⑧ 笔记存储   进度、高亮、书签（SQLite，可选）               │
└────────────────────────────────────────────────────────────┘
```

和最初"解析层 → 转换层 → 渲染层"的设想相比，这里有三处不同：

- 统一点从"内容"挪到了"输出"（⑤）。
- 原来隐含在"转换层"里的排版被单独拿出来（④）。EPUB 的工作量主要在这里。
- 补上了反向通路（⑥）和位置模型（⑦）。选词、点链接、画高亮都需要从"屏幕上的点"反查回"源文件里的位置"，单向的流水线覆盖不到。

### 3.2 各层职责

| 层 | 负责什么 | 不负责什么 |
| --- | --- | --- |
| ① 资源访问 | 打开 ZIP、读取其中某个文件、限制解压大小 | 理解文件内容 |
| ② 格式适配 | 读出书的元数据、目录、阅读顺序；把单个资源转成内容模型 | 排版、绘制 |
| ③ 内容模型 | 定义两种中间数据：可重排内容树、固定版式页面 | 任何与屏幕尺寸有关的计算 |
| ④ 排版引擎 | 按屏幕尺寸和用户设置，把内容树切成一页一页 | 格式细节（它不知道数据来自 EPUB 还是 FB2） |
| ⑤ 统一输出 | 生成显示列表，以及"屏幕上每个字对应源文件哪里"的文字映射 | 真正把像素画出来 |
| ⑥ 交互服务 | 根据文字映射做命中测试、选区计算、搜索、生成高亮矩形 | 手势识别（平台层做） |
| ⑦ Locator | 定义位置格式，提供"位置 → 页"和"页内范围 → 位置"的转换 | 存储 |
| ⑧ 笔记存储 | 用统一的表结构保存进度和笔记，保证多端一致 | 云同步（以后在平台层或服务端做） |
| 平台层 | 界面、手势、绘制后端、字体和文件等平台服务 | 任何排版和格式逻辑 |

### 3.3 以一句话为例，走一遍两条流程

**EPUB 流程**（以 `OPS/chapter-7.xhtml` 中那一段为例）：

1. 资源访问层从 ZIP 中读出 `chapter-7.xhtml` 的字节，不写磁盘。
2. EPUB 适配器用 HTML 解析器得到 DOM（文档对象树）。结合 `book.css` 和默认样式表，计算出这个 `<p>` 的样式：字号、颜色、`text-indent` 等。
3. 适配器把 DOM 转成内容树：一个段落节点，里面有一段文字"　　小王子没有回答。"。每段文字都记着它在源文件中的位置（DOM 路径和字符偏移）。段末的 `<br/>` 按 CSS 规则不会产生空行。旧项目里"每段多一个空行"和"首行缩进变双倍"的问题，在这一步自然消失。
4. 排版引擎按当前屏幕宽度和字号，用 HarfBuzz 把文字转成字形，用 ICU 找出可以断行的位置，再排成行、分成页。这句话落在第 3 页第 7 行。
5. 输出层生成第 3 页的显示列表，其中一条命令是"用字体 F1、字号 18，在这些坐标画这 8 个字形"。同时生成文字映射："第 3 页第 120～127 个字符，对应 chapter-7.xhtml 中某个文本节点的第 2～9 个字符"。
6. iOS 绘制后端拿到显示列表，用 CoreText 把这 8 个字形画到屏幕上。

**PDF 流程**（假设同一本书有 PDF 版，这句话在第 12 页）：

1. 资源访问层把 PDF 文件交给 PDF 适配器。适配器通过 PDFium 的自定义读取接口按需读取，不需要整个载入内存。
2. 适配器生成固定版式页面：页面尺寸，以及 PDFium 提取出的文字层（每个字符的 Unicode 和外框）。
3. 不经过排版引擎，直接生成显示列表：一条"栅格瓦片"命令，表示"这一页的画面由核心按需栅格化（把矢量内容画成位图）"。
4. 文字映射来自 PDFium 的文字层："第 12 页第 140～147 个字符就是这句话，外框分别是……"。
5. iOS 绘制后端请求核心把当前可见区域按当前缩放比例渲染成位图，再贴到屏幕上。

在高亮、搜索、选词这些操作上，两条流程用的是同一套文字映射和交互服务，平台层看不出区别。

### 3.4 关键设计决定

| 决定 | 选择 | 理由 | 放弃的方案及原因 |
| --- | --- | --- | --- |
| 统一在哪一层 | 输出端：显示列表加文字映射 | 见第 2 节 | 统一内容树：PDF 无法可靠反推段落 |
| PDF 怎么画 | PDFium 栅格化成位图瓦片，平台贴图 | PDF 的透明组、混合模式、各类渐变等特性很多，PDFium 已完整实现；把它们拆成矢量命令交给各平台重画，等于重写一个 PDF 渲染器 | 把 PDF 拆成矢量显示列表：工作量巨大，而且各平台画出来会不一致 |
| 字形由谁画 | 核心给出"字体 + 字形编号 + 坐标"，平台用原生字体接口绘制；不支持字形编号的平台，由核心通过 HarfBuzz 导出字形轮廓 | 原生绘制质量最好（抗锯齿、次像素定位）；核心与平台用同一个字体文件，字形编号一致 | 核心用 FreeType 把字画成位图：失去平台的显示质量，还要自己管理字形缓存 |
| EPUB 的 HTML 解析 | lexbor（纯 C99，Apache-2.0） | 完整实现了 HTML5 解析规则，能容错处理不规范的 XHTML；同时提供 CSS 解析和选择器 | libxml2：遇到不规范文件直接失败，真实书里这种情况很常见；gumbo：已停止维护 |
| 断行和双向文字 | ICU4C，并裁剪数据 | 一个库覆盖断行（UAX #14）、双向文字（UAX #9）、规范化和大小写折叠（搜索要用）、泰文等需要词典的断行 | libunibreak 加 SheenBidi：体积更小，但搜索需要的规范化还得另找库。体积成为问题时再换 |
| 跨语言边界 | 纯 C 接口，复杂结构用 JSON 或 C 结构体传递 | Swift、Kotlin（JNI）、WebAssembly 都能直接调用 C；C++ 类无法跨这些语言使用 | 直接暴露 C++ 类：每个平台都要写复杂的绑定 |
| 位置模型 | 源文件位置（DOM 路径或页码字符）加前后文字 | 与排版设置和排版引擎版本无关 | 旧项目的"排版结果字符偏移"：改任何规则都会漂移 |

## 4. 详细设计

本节按第 3.1 节的层次，从下往上逐层说明。每小节先说这层要解决什么，再给出数据结构和关键做法。

### 4.1 资源访问层

这一层的作用，是让上层用同一种方式读取"书里的某个文件"，不管书放在本地文件、内存还是网络缓存里。它也是第一道安全防线。

- **流接口**：平台提供一个"按偏移读取"的回调（见第 4.11 节的 `rc_stream`），核心不直接调用文件系统。这样 iOS 的安全作用域文件、Android 的 `content://` 地址都能接入。
- **ZIP 读取**：使用 minizip-ng，按需解压单个条目到内存，**不解压到磁盘**。旧项目的路径穿越问题（Zip Slip）和"半解压的书再也打不开"的问题，都随之消失。
- **安全限制**：每个条目设置解压后大小上限（默认 64 MB）、整本书设置条目数上限，并检测压缩比异常（防止压缩炸弹）。具体数值可以配置。
- **PDF 不走 ZIP**：PDF 适配器直接拿到流，再包装成 PDFium 的 `FPDF_FILEACCESS` 回调。

### 4.2 格式适配层（解析层）

格式适配层把各种格式转成统一的"出版物"描述。每种格式写一个适配器，都实现同一个 C++ 接口。新增格式只需要加一个适配器，其他层不用改。

**出版物（Publication）包含：**

- 元数据：书名、作者、语言、标识符、封面。
- 阅读顺序：资源列表，每项包含路径、媒体类型，以及它是可重排还是固定版式。
- 目录树：标题加 Locator。
- 资源读取入口。

**适配器接口（简化）：**

```cpp
class FormatAdapter {
public:
    virtual ~FormatAdapter() = default;
    // 判断能否处理这个文件（看扩展名、魔数、mimetype 条目）
    virtual bool canOpen(const Container& c) const = 0;
    // 读取元数据、阅读顺序、目录
    virtual Result<Publication> open(Container& c, const OpenOptions& opt) = 0;
    // 可重排资源 → 内容树（固定版式资源不实现）
    virtual Result<ContentTree> loadReflowable(const Publication& p, size_t resourceIndex) = 0;
    // 固定版式资源 → 页面（可重排资源不实现）
    virtual Result<FixedPageSource*> loadFixed(const Publication& p, size_t resourceIndex) = 0;
};
```

**EPUB 适配器要做的事：**

1. 读取 `META-INF/container.xml`，找到 OPF 文件。
2. 用 pugixml 解析 OPF，得到元数据、manifest（文件清单）和 spine（阅读顺序）。书名取 `dc:title`，不再从 NCX 里取。
3. 目录优先读 EPUB 3 的 `nav.xhtml`，没有时再读 EPUB 2 的 NCX。旧项目只认 NCX，EPUB 3 书的目录会是空的。
4. 处理字体混淆。很多 EPUB 会用 `META-INF/encryption.xml` 声明内嵌字体被"混淆"过：IDPF 算法用书的唯一标识符的 SHA-1 值，与字体前 1040 字节异或；Adobe 算法用 UUID 派生的密钥，与前 1024 字节异或。不先还原，内嵌字体就无法使用。
5. 把章节 XHTML 交给 lexbor 解析成 DOM，再按第 4.4 节计算样式，按第 4.3 节转成内容树。
6. 链接解析：把 `href="chapter-8.xhtml#note3"` 这类链接解析成目标 Locator，支持文件内锚点（脚注依赖这一点）。

**PDF 适配器要做的事：**

1. 用 `FPDF_LoadCustomDocument` 打开文档，处理密码（`FPDF_GetLastError` 返回需要密码时，提示平台层输入）。
2. 元数据从文档信息字典读取；目录用书签接口（`FPDFBookmark_*`）读取并转成 Locator。
3. 每一页是一个固定版式资源：页面尺寸、旋转角度，以及按需加载的文字层（`FPDFText_LoadPage`）。
4. 链接分两类：文档内跳转和外部网址，取自页面的链接注解，转成 Locator 或网址。

**以后要加的格式：**

| 格式 | 类型 | 做法 |
| --- | --- | --- |
| CBZ | 固定版式 | ZIP 里按文件名排序的图片，每张一页，绘制后端直接画图 |
| TXT | 可重排 | 检测编码（lexbor 自带 40 多种编码转换）、按空行分段、识别"第 X 章"生成目录 |
| FB2 | 可重排 | XML 格式，转成内容树的方式与 EPUB 类似 |

### 4.3 内容模型

内容模型是格式适配层的输出、排版引擎的输入。它有两种，分别对应第 2 节说的两种内容。

**可重排内容树**由块级节点和行内节点组成：

| 节点 | 说明 |
| --- | --- |
| `Block` | 通用块容器，对应 `div`、`section` 等 |
| `Paragraph` | 段落，里面只有行内节点 |
| `Heading` | 标题，带级别 1～6 |
| `ListItem` | 列表项，带编号或符号 |
| `Image` | 块级图片：资源路径、固有尺寸（只读取文件头，不解码） |
| `Rule` | 分隔线 |
| `Table` | 表格（二期） |
| `TextRun` | 一段样式相同的文字 |
| `InlineImage` | 行内图片 |
| `LineBreak` | 强制换行（`<br>`） |
| `Link` | 链接范围，记录目标 Locator 或网址 |
| `Anchor` | 锚点，供文件内跳转定位 |

每个节点都带两样东西：

- **计算后样式**（`ComputedStyle`）：CSS 层叠之后的最终值，如字号已经从 `1.2em` 换算成像素值。用户设置（比如全局字号放大 120%）在这一步合并进去。
- **源位置**（`SourceRef`）：节点在源 DOM 中的路径，文本节点还记录字符偏移。这是 Locator 不漂移的基础，见第 4.8 节。

**固定版式页面**只包含页面尺寸，以及两个按需调用的接口："把某个区域按某个比例栅格化"和"取文字层"。

### 4.4 样式计算

样式计算的任务，是为 DOM 中每个元素算出最终样式。lexbor 负责 CSS 的词法、语法解析和选择器匹配；层叠（按优先级合并多条规则）、继承和单位换算由我们自己实现。lexbor 的样式模块目前没有明确的层叠功能，M2 阶段会再评估能否复用。

**样式来源与优先级**（从低到高）：

1. 默认样式表：定义 `p`、`h1` 等元素的默认外观，内置在核心里。
2. 出版社样式：书里的 CSS 文件、`<style>` 标签、`style` 属性。
3. 用户设置：字号、行距、页边距、主题颜色。用户可以选择"使用出版社样式"或"统一样式"；后者会忽略书里的字体和颜色设置。

**一期支持的 CSS 子集：**

| 类别 | 属性 |
| --- | --- |
| 文字 | `font-family`、`font-size`、`font-weight`、`font-style`、`color`、`line-height`、`letter-spacing`、`text-decoration`（下划线、删除线）、`vertical-align`（上标、下标） |
| 段落 | `text-align`、`text-indent`、`white-space`（`normal`、`pre`、`pre-wrap`） |
| 盒模型 | `display`（`block`、`inline`、`none`、`list-item`）、`margin`、`padding`、`border`（实线）、`width` 和 `max-width`（主要用于图片） |
| 列表 | `list-style-type` 的常见取值 |
| 分页 | `page-break-before/after`、`break-before/after`、`orphans`、`widows` |
| 字体 | `@font-face`（内嵌字体） |
| 单位 | `px`、`pt`、`em`、`rem`、`%` |
| 选择器 | 类型、类、ID、属性、后代、子代、`:first-child`；按 CSS 规范计算优先级 |

**二期**：`float`、表格、`writing-mode`（竖排）、ruby、`@media`、背景图。不支持的属性会被忽略，并在调试模式下记录日志，便于统计真实书里哪些属性最常见、该优先支持。

### 4.5 排版引擎

排版引擎把内容树和排版设置变成一页一页的页面。它只依赖内容树，不知道数据来自哪种格式。它是整个项目工作量最大、最影响阅读体验的部分。

**输入**：内容树、视口大小（屏幕宽高）、排版设置（字号倍率、行距、页边距、是否两端对齐等）、字体服务。

**处理步骤**（以一个段落为例）：

1. **分段（itemize）**：按书写方向、文字种类和字体可用性，把段落文字切成若干小段。例如中英混排时，英文部分用西文字体，中文部分用中文字体；当前字体里缺少的字，按回退链换字体。方向分析用 ICU 的双向算法。
2. **整形（shaping）**：用 HarfBuzz 把每一小段文字转成字形编号和每个字形的前进宽度。连字、阿拉伯文变形等复杂情况都在这一步处理。
3. **找断行机会**：用 ICU 的断行规则（UAX #14）找出所有可以断行的位置，再叠加中文避头尾规则：句号、逗号、右引号等不能出现在行首，左引号、左括号不能出现在行尾。规则表可以配置。
4. **断行**：一期用贪心算法逐行填满，遇到避头尾冲突时向前回溯一个字。二期可以考虑全段最优断行（Knuth-Plass 算法），让每行字距更均匀。
5. **对齐**：两端对齐时，中文把剩余宽度均匀分配到字间，西文分配到词间。二期加入标点挤压（例如连续标点占半个字宽）。
6. **块布局**：按 `margin`、`padding` 从上往下排列块。图片按可用宽高等比缩放，单页放不下时缩到能放下为止。
7. **分页**：沿页面高度切分。规则包括：标题不留在页底（标题和下一段至少一行要在同一页）、遵守 `break-before`、`orphans` 和 `widows`（段落在页首或页尾至少保留的行数，默认 2）。
8. **输出**：每页是一组定好位置的行，交给第 4.6 节生成显示列表。

**分页单位与缓存**：以一个资源（通常是一章）为单位排版，按"资源 + 排版设置的哈希值"缓存结果。打开书时只排当前章；相邻章节在后台预排，所以翻到下一章时不用等待。

**中文排版的细节要求：**

- 首行缩进只来自 CSS 的 `text-indent`，不再额外添加。如果原文段首已经有全角空格，而用户选择了"统一样式"，就去掉段首的全角空格，改用 `text-indent: 2em`，避免缩进变双倍。
- 行高按字号倍数计算，而不是按字体自带的行距，避免中西文字体混排时行距忽大忽小。

### 4.6 页面显示列表

显示列表是核心层和绘制后端之间的约定。设计原则是：命令尽量少、尽量简单，平台实现一个绘制后端只需要几百行代码。

**坐标系**：单位是点（pt），原点在页面左上角，y 轴向下。文字坐标指每个字形的基线原点。

**命令集：**

| 命令 | 参数 | 用途 |
| --- | --- | --- |
| `FillRect` | 矩形、颜色 | 背景、分隔线、表格底色 |
| `FillPath` / `StrokePath` | 路径编号、颜色、线宽 | 边框、下划线、列表符号 |
| `DrawGlyphRun` | 字体编号、字号、颜色、字形编号数组、坐标数组 | 绘制一组字形 |
| `DrawImage` | 图片编号、目标矩形 | EPUB 里的图片，由平台解码 |
| `DrawRasterTile` | 页面编号、页面区域、缩放比例 | PDF 页面画面，平台向核心请求像素 |
| `PushClip` / `PopClip` | 矩形 | 裁剪 |
| `PushTransform` / `PopTransform` | 2×3 矩阵 | 平移、缩放 |

**资源引用**：字体和图片在显示列表里只用编号表示，实际数据通过接口按编号获取。平台可以按编号缓存解码后的图片和字体对象，相同的字体不会重复创建。

**以"小王子没有回答。"为例**，第 3 页显示列表中的一条命令（JSON 只是为了方便阅读，实际以 C 结构体数组传递）：

```json
{ "cmd": "DrawGlyphRun", "font": 3, "size": 18.0, "color": "#333333",
  "glyphs": [10342, 8812, 11275, 9001, 8766, 10220, 7741, 312],
  "positions": [[56.0, 233.5], [74.0, 233.5], [92.0, 233.5], "……"] }
```

（字形编号和坐标是示例值。）

显示列表本身是纯数据，可以序列化成 JSON 做快照测试（见第 5.4 节），也可以转成 SVG 方便查看。核心自带的 SVG 输出同时也是一个"参考绘制后端"，可以直接用来证明渲染层确实可以替换。

### 4.7 文字映射与交互服务

本节说明如何从屏幕反查回源文件。选词、点链接、画高亮、搜索、朗读都依赖这条反向通路。

**文字映射**：每页生成一个数组，按显示顺序列出页面上每个字符的 Unicode、外框矩形和源位置（`SourceRef`）。EPUB 的文字映射由排版引擎在生成行时顺带记录；PDF 的来自 PDFium 文字层（`FPDFText_GetUnicode`、`FPDFText_GetCharBox`）。

**基于文字映射提供的能力：**

| 能力 | 做法 |
| --- | --- |
| 命中测试 | 给定页面坐标，返回最近的字符索引，以及那里有没有链接 |
| 选区 | 给定起止字符索引，返回要高亮的矩形（同一行相邻的字符合并成一个矩形） |
| 页内范围转 Locator | 给定起止字符索引，生成 Locator（含前后文字） |
| Locator 转矩形 | 给定一条高亮的 Locator，返回它在当前页上的矩形，平台据此画高亮 |
| 搜索 | EPUB 在源文本上搜索（不依赖排版，不用先排完全书）；PDF 用 `FPDFText_FindStart` 逐页搜索。结果都是 Locator 列表，支持取消 |
| 朗读文本 | 从某个 Locator 开始，按句子输出文本及每句的 Locator，平台交给系统的语音合成 |

高亮不画进页面显示列表，而是单独返回矩形，由平台画在文字上层或下层。这样页面显示列表可以缓存，增删高亮不会让缓存失效。

### 4.8 Locator 位置模型

Locator 是"书里某个位置"的统一描述，用于进度、高亮、书签、目录项、搜索结果和链接目标。设计要求是：只要书的文件不变，Locator 就不变，与字号、屏幕大小、排版引擎版本都无关。

**结构**（以 JSON 表示）：

```json
{
  "href": "OPS/chapter-7.xhtml",
  "type": "application/xhtml+xml",
  "locations": {
    "domPath": "/4/74/1:2",
    "progression": 0.42,
    "position": 118,
    "totalProgression": 0.18
  },
  "text": { "before": "……", "highlight": "小王子没有回答。", "after": "……" }
}
```

（数值是示例。）

各字段的含义：

- `href`：资源路径。PDF 只有一个资源，所以留空，改用 `page`。
- `domPath`：EPUB 的精确位置。采用 EPUB CFI（EPUB 官方位置标准）的路径规则：元素用偶数步、文本节点用奇数步，冒号后面是字符偏移。它只依赖源 DOM，所以改字号、改排版规则都不会变化。
- `page` 和 `charIndex`：PDF 的精确位置，即页码和 PDFium 文字层中的字符序号。
- `progression`：在当前资源中的相对位置（0～1），精确位置失效时作为后备。
- `position`：全书的位置序号，用来显示"第 118 / 共 960"和进度条（见下文）。
- `totalProgression`：在全书中的相对位置（0～1）。
- `text`：选中的文字及前后各约 32 个字。文件被替换（比如出版社修订后的新版本），或 PDFium 升级导致文字层编号变化时，用这段文字重新定位。

**全书位置序号**：为了在不排版全书的情况下显示进度，EPUB 每个资源按源文本长度每 1,024 个字符算一个位置，PDF 每页算一个位置。打开书时扫描一遍源文本即可得出，结果按"文件哈希值"缓存到数据库，第二次打开不用重算。旧项目每次打开都要完整解析全书来算总字数，这个问题由此解决。

**重新定位的顺序**：先用精确位置（`domPath` 或 `page` 加 `charIndex`）定位，再检查该处文字是否等于 `text.highlight`。不相等时，在 `progression` 附近搜索 `before + highlight + after`。仍然找不到，就把这条笔记标记为"未定位"，在笔记列表里单独显示，不删除。

### 4.9 字体管理

排版和绘制必须使用同一份字体数据，否则字形编号对不上。字体管理负责找到字体、交给 HarfBuzz 测量，并把同一份字体交给平台绘制。

**字体来源**，按优先级：

1. 书内嵌字体（`@font-face`，先按第 4.2 节还原混淆）。
2. 用户在设置里选的阅读字体。
3. 平台提供的系统字体或随应用打包的字体。
4. 回退链：当前字体缺字时，按书写系统依次尝试。例如中文是"用户字体 → 默认中文字体 → 任意含该字的字体"。

**平台字体提供接口**：平台实现一个回调，输入"字体族名、粗细、是否斜体、需要的文字"，返回以下两种之一：

- 字体文件的字节或路径。随应用打包的字体用这种。
- 一个"按表名读取字体表"的回调。系统字体用这种：HarfBuzz 的 `hb_face_create_for_tables` 只需要按表读取，iOS 可以用 `CTFontCopyTable` 实现，不需要拿到整个字体文件。

**已验证可行（2026-12-07，macOS 27 和 iOS 27.1 模拟器）**：苹方简体、繁体、常规和中粗体经 `CTFontCopyTable` 交给 HarfBuzz 后，字形编号和字宽都与 CoreText 完全一致；创建字体约 1～3 ms，整形 1 万字约 0.2 ms。iOS 不需要打包中文字体。实现时必须遵守以下约束，详见 `reader-core/spikes/font-tables/README.md`：

- 不把 AAT `trak` 表交给 HarfBuzz（CoreText 默认不应用它）。
- 按字体单位（upem）整形后再换算成 pt，不用 26.6 定点。
- 可变字体要把 `CTFontCopyVariation` 取出的轴坐标传给 HarfBuzz。
- 字体提供方不能返回名字以 `.` 开头的隐藏系统 UI 字体，中文回退要映射到 `PingFangSC-Regular` 等正式命名的字体。
- 新版系统的苹方轮廓存放在 Apple 私有的 `hvgl` 表里，HarfBuzz 读不了，所以 iOS 端只能按字形编号绘制（本来就是这么设计的）。另外，不要通过读表的方式向 HarfBuzz 要轮廓，因为 `CTFontCopyTable` 会把整张 `glyf` 表复制出来。

**一期不引入 FreeType**：HarfBuzz 能完成整形、字形度量，还能导出字形轮廓（`hb_font_draw_glyph`），一期需要的能力它都具备。这样还避开了 PDFium 内置 FreeType 可能带来的符号冲突。只有以后需要在核心里把字形画成位图时（比如 Web 端的字形图集），才考虑引入 FreeType。

### 4.10 平台绘制后端

绘制后端把显示列表画到屏幕上。它是唯一需要在每个平台各写一份的绘制代码，也是"渲染层可替换"的具体体现。

| 命令 | iOS（CoreGraphics + CoreText） | Android（Canvas） | Web（Canvas 2D，后期） |
| --- | --- | --- | --- |
| `FillRect`、路径 | `CGContextFillRect`、`CGPath` | `drawRect`、`Path` | `fillRect`、`Path2D` |
| `DrawGlyphRun` | `CTFontDrawGlyphs`，字体由同一份数据创建 | Android 12（API 31）起可用 `Canvas.drawGlyphs`；更低版本改画核心导出的字形轮廓 | 画核心导出的字形轮廓（`Path2D`） |
| `DrawImage` | `UIImage`/`CGImageSource` 解码 | `BitmapFactory` 解码 | `createImageBitmap` |
| `DrawRasterTile` | 调用核心的栅格化接口拿 RGBA 像素，生成 `CGImage` | 同左，生成 `Bitmap` | 同左，生成 `ImageData` |

【待确认：`Canvas.drawGlyphs` 的最低 API 级别，在 M5 阶段核对；如果最低版本定为 API 26，低版本设备上走字形轮廓的方式。】

**平台层还要负责**：手势识别（翻页、长按选词、缩放）、翻页动画、位图缓存（按内存压力淘汰），以及把命中测试的结果变成界面反馈（弹出菜单、跳转链接）。

### 4.11 C 接口

C 接口是核心层唯一对外的边界，所有平台都只通过它调用核心。它的设计决定了多端集成的难度。

**约定：**

- 所有对象都是不透明句柄（`rc_document*` 等），由对应的 `create`/`open` 和 `release` 函数管理生命周期。
- 所有函数都返回状态码 `rc_status`，结果通过出参返回。C++ 异常一律在 C 接口内部捕获并转成状态码，绝不传出边界。
- 字符串统一使用 UTF-8。核心分配的字符串和缓冲区，由调用方用 `rc_free` 释放。
- 结构复杂、变化频繁的数据（元数据、目录、Locator）用 JSON 字符串传递，方便兼容不同版本；数量大、调用频繁的数据（显示列表、文字映射）用 C 结构体数组传递，避免序列化开销。
- 结构体第一个字段是 `struct_size`，以后加字段不会破坏二进制兼容。
- 接口版本号用 `rc_version()` 查询。

**接口草案（节选，完整草案见附录 B）：**

```c
// 打开一本书：stream 由平台实现按偏移读取
rc_status rc_document_open(rc_engine* engine, const rc_stream* stream,
                           const char* password, rc_document** out_doc);

// 用一套排版设置创建"排版会话"，对固定版式内容同样适用
rc_status rc_layout_create(rc_document* doc, const rc_layout_settings* settings,
                           rc_layout** out_layout);

// 找到某个 Locator 所在的页；翻页用 rc_page_next / rc_page_prev
rc_status rc_layout_page_at(rc_layout* layout, const char* locator_json,
                            rc_page** out_page);

// 取页面显示列表和文字映射（指针在 rc_page 释放前有效）
rc_status rc_page_display_list(rc_page* page, const rc_display_list** out_list);
rc_status rc_page_text_map(rc_page* page, const rc_text_map** out_map);

// 反向通路：坐标 → 字符；字符范围 → Locator
rc_status rc_page_hit_test(rc_page* page, float x, float y, rc_hit_result* out);
rc_status rc_page_locator_for_range(rc_page* page, int32_t start, int32_t end,
                                    char** out_locator_json);
```

各平台在 C 接口之上再包一层符合本平台习惯的接口：iOS 用 Swift 包装成类和 `async` 方法；Android 用 JNI 加 Kotlin 包装。

### 4.12 线程模型与缓存

核心层不创建自己的界面线程，也不假设调用方在哪个线程。规则如下：

- **所有 C 接口都是同步调用**，可以从任意线程调用。耗时操作（打开书、排版、栅格化、搜索）由平台层放到后台线程执行，不能在主线程调用。
- **同一个文档内部串行**：每个 `rc_document` 有一把锁，同一本书的操作排队执行，不同的书可以并行。
- **PDFium 全局串行**：PDFium 官方说明它的接口都不是线程安全的，要求调用方保证同一时刻只有一个 PDFium 调用。因此核心用一把全局锁包住所有 PDFium 调用。代价是 PDF 栅格化无法并行，应对办法是：栅格化请求按"当前可见优先"排队；用 PDFium 的渐进式渲染接口，在用户快速翻页时取消过期的请求。
- **取消**：耗时接口接受一个取消令牌（`rc_cancel_token`），平台在用户翻走时调用取消。

**缓存一览：**

| 缓存 | 位置 | 淘汰方式 |
| --- | --- | --- |
| 内容树 | 核心，按资源 | LRU（最近最少使用），按内存预算 |
| 排版结果 | 核心，按"资源 + 设置哈希值" | LRU；设置变化后旧结果自然不再命中 |
| 字形整形结果 | 核心，按"文字 + 字体 + 字号" | LRU |
| 字体对象 | 核心和平台各一份，按字体编号 | 文档关闭时释放 |
| 栅格瓦片位图、解码后的图片 | 平台 | 收到系统内存警告时清理 |
| 全书位置序号 | 数据库，按文件哈希值 | 永久保存 |

### 4.13 笔记与进度存储

笔记存储放在核心层，用 SQLite 实现，这样各端的表结构和读写逻辑只写一份。表结构沿用调研文档第 4.2 节的设计（`book`、`highlight`、`bookmark` 三张表，Locator 以 JSON 保存）。此外补充三点：

- `book` 表增加 `file_hash` 列，用于识别"同一本书"（换设备、重新导入后仍能对上笔记）。
- 增加 `positions_cache` 表，保存全书位置序号的缓存。
- 用 `schema_version` 表管理迁移，每次表结构变更都写一段迁移脚本。

如果以后要做云同步，同步层直接读写这几张表即可。Locator 与设备无关，所以同步过去就能用。

## 5. 工程与质量

本节说明代码怎么组织、怎么构建发布、怎么保证质量。

### 5.1 目录结构

```
reader-core/
  CMakeLists.txt
  include/rc/rc.h          # 唯一对外头文件（C 接口）
  src/
    container/             # 流、ZIP
    formats/epub/          # EPUB 适配器
    formats/pdf/           # PDF 适配器（PDFium 封装与全局锁）
    model/                 # Publication、内容树、固定版式页面
    style/                 # CSS 层叠、继承、单位换算
    text/                  # ICU 封装：断行、双向、搜索规范化
    font/                  # 字体管理、HarfBuzz 封装、反混淆
    layout/                # 分段、整形、断行、分页
    render/                # 显示列表、文字映射、SVG 参考后端
    interact/              # 命中测试、选区、搜索、朗读文本
    locator/
    store/                 # SQLite 笔记存储
    capi/                  # C 接口实现：参数检查、异常转状态码
  third_party/             # 依赖的版本锁定与构建脚本
  tools/rc-dump/           # 命令行工具：打开书，输出元数据、显示列表 JSON、SVG
  tests/                   # 单元测试、快照测试、模糊测试、测试书库
platforms/
  apple/                   # XCFramework 打包、Swift 包装、CoreGraphics 后端、iOS App
  android/                 # AAR 打包、JNI、Canvas 后端、Android App
```

`rc-dump` 很重要：开发排版引擎时，不需要启动 App，就能在电脑上直接看到某一章排出来的效果（SVG），调试效率高很多。

### 5.2 构建与依赖

- **语言标准**：C++20。核心内部可以使用异常，但不能穿过 C 接口。
- **构建系统**：CMake 加 Ninja。依赖用 vcpkg 锁定版本。
- **PDFium**：自己从源码构建需要 Google 的 depot_tools 和 GN 工具链，成本较高。一期使用社区项目 pdfium-binaries 的预编译版本。它每周自动构建，覆盖 Android、iOS（含模拟器和 Mac Catalyst）、macOS、Windows、Linux，但**只提供动态库**（iOS 上是 `pdfium.framework`），WebAssembly 版本标为实验性。如果以后必须静态链接，或者需要裁剪体积，再评估自建 PDFium。

  **M0 接入结果（2026-12-07）**：锁定 `chromium/8193`（PDFium 160.0.8193.0），各平台包的 SHA-256 写在 `reader-core/cmake/Pdfium.cmake`。在 macOS、iOS 27.1 模拟器上实际运行通过（从内存打开、页面尺寸、文字层、栅格化、损坏输入报错），Android 三个 ABI 编译链接通过。发现两个问题：
  - **预编译的 iOS 包最低系统版本是 iOS 17.0**（`ios_deployment_target = "17.0"`，二进制里 `minos 17.0`），而 SDK 原定 iOS 15。**结论（2026-12-08）：SDK 的 iOS 最低版本提到 17**，继续用预编译包，不自建 PDFium。CMake 里部署目标低于 17.0 会直接报错。以后如果要支持更低版本，或者需要裁剪体积、隐藏 FreeType 符号，再评估自建 PDFium。
  - PDFium 动态库除了 FPDF 接口，还导出了它内置的 FreeType 符号（`FT_*`、`TT_*`，约 160 个；Android 上还有 `_Unwind_*`）。它**没有**导出 HarfBuzz 和 ICU 的符号，所以不会和核心静态链接的 HarfBuzz 冲突。如果宿主 App 自己也带 FreeType，在 Android（ELF 平坦命名空间）上可能发生符号冲突；Apple 平台使用两级命名空间，不受影响。

**依赖与许可证**（都是宽松许可证，可以随开源 SDK 再分发，也不限制集成方闭源使用；发布时需要附带各依赖的许可证文本。接入前需在 M0 阶段逐个核对实际版本的 LICENSE 文件，以及 PDFium 自带的第三方库）：

| 依赖 | 用途 | 许可证 |
| --- | --- | --- |
| PDFium | PDF 解析、栅格化、文字层 | BSD-3-Clause（LICENSE 文件中同时附有 Apache-2.0 文本） |
| lexbor | HTML 解析、CSS 解析、选择器、编码转换 | Apache-2.0 |
| pugixml | OPF、NCX、container.xml 等 XML | MIT |
| minizip-ng | ZIP 读取 | zlib |
| HarfBuzz | 整形、字形度量、字形轮廓 | MIT（"Old MIT"） |
| ICU4C | 断行、双向文字、规范化 | Unicode License V3 |
| SQLite | 笔记存储 | 公有领域 |

### 5.3 各平台打包

| 平台 | 产物 | 说明 |
| --- | --- | --- |
| iOS | `ReaderCore.xcframework` 加 Swift Package | 核心编译为静态库，PDFium 以 `pdfium.framework` 嵌入（App Store 不接受独立的 `.dylib` 文件） |
| Android | AAR | 用 NDK 编译 `arm64-v8a`、`armeabi-v7a`、`x86_64` 三种架构，JNI 加 Kotlin 包装 |
| macOS、Linux | 动态库加 `rc-dump` | 主要用于开发和 CI |
| Web | WebAssembly | 最后阶段评估 |

ICU 的数据文件要用官方的数据构建工具裁剪，只保留断行、双向、规范化和需要的语言。

**M0 接入结果（2026-12-08）**：ICU 79.1，只链接 common 库（`libicuuc`），不链接 i18n。完整数据库约 32 MB，裁剪后约 490 KB，做法和保留清单见 `reader-core/cmake/IcuData.cmake`、`cmake/icu-data-keep.txt`：

- **保留**：断行规则（默认、严格、普通、宽松，以及中日文变体）、字形簇、按词切分、泰文词典、NFKC 和 NFKC_Casefold、竖排方向等排版属性、emoji 属性。NFC/NFD、双向文字、大小写和一般字符属性的数据本来就编在 `libicuuc` 里，不占数据文件。
- **裁掉**：中日文分词词典 cjdict（约 2 MB）、老挝文、高棉文、缅甸文词典（合计约 860 KB）、句子和标题断句、日文按词组断行、各语言本地化、排序、编码转换、音译、时区。请求被裁掉的功能时 ICU 会明确返回错误，不会崩溃（已有测试）。
- **影响**：没有 cjdict，按词切分时连续的汉字整段算一个词。这只影响「双击选词」和按词搜索，**不影响断行**（中文断行按字，不需要词典）。如果以后要做中文选词，再评估把 cjdict 加回来，或者在平台层用系统分词。
- **交叉编译的两个坑**：ICU 用 autotools 构建。iOS 上它的 configure 不认识 `aarch64-apple-ios`，要在 triplet 里指定 `icu_cv_host_frag=mh-darwin`；Android 上，vcpkg 在 Apple Silicon 上编 arm64 时不会自动加 `--host`，要在 triplet 里显式指定。都只对 ICU 生效，已写在 `cmake/triplets/` 里。

**安装包体积（M0 实测，2026-12-08 更新）**：用 `reader-core/scripts/measure-size.sh` 测量。ReaderCore 一项用测量探针构建，包含核心将会用到的全部依赖代码：HarfBuzz、pugixml、minizip-ng、zlib、lexbor、SQLite、ICU（含裁剪后的数据），Android 上还有静态链接的 libc++。括号里是 2026-12-07 只有前四个依赖时的数字。

| 平台 | ReaderCore（含依赖） | PDFium | 合计：安装大小 | 合计：压缩后（下载大小估算） |
| --- | ---: | ---: | ---: | ---: |
| iOS arm64 | 5,365 KB（969） | 5,708 KB | 11,073 KB（6,678） | 4,963 KB（3,377） |
| Android arm64-v8a | 6,211 KB（1,214） | 6,620 KB | 12,831 KB（7,835） | 5,556 KB（3,831） |
| Android armeabi-v7a | 4,445 KB（858） | 4,380 KB | 8,825 KB（5,238） | 4,772 KB（3,206） |
| Android x86_64 | 6,199 KB（1,223） | 6,953 KB | 13,152 KB（8,176） | 5,786 KB（4,035） |

ReaderCore 在 iOS 上的构成（用链接器 map 文件按库统计，strip 前）：

| 依赖 | 大小 | 说明 |
| --- | ---: | --- |
| lexbor | 约 1,900 KB | 多字节编码表约 710 KB，HTML 字符实体表约 460 KB，单字节编码表约 280 KB |
| SQLite | 约 1,090 KB | |
| ICU 代码（libicuuc） | 约 880 KB | |
| HarfBuzz | 约 855 KB | |
| ICU 数据（裁剪后） | 约 490 KB | 完整数据约 32 MB |
| 其余 | 不到 70 KB | pugixml、minizip-ng、zlib、核心代码 |

lexbor 的实体表是解析 HTML 必需的；编码表只在 TXT 导入和少数非 UTF-8 的 EPUB 上用到。

可以考虑的瘦身办法（都还没做，【待确认：体积目标和是否需要瘦身】）：

- **iOS 用系统自带的 SQLite**（`libsqlite3.dylib`），可以省掉约 1 MB。Android 的 NDK 不提供 SQLite，只能自带。代价是两端的 SQLite 版本不一致，要以较老的 iOS 17 系统版本为准来写 SQL。
- **旧编码改用平台转换接口**（iOS 用 CoreFoundation，Android 用 Java 的 Charset），lexbor 只用 UTF-8 和 UTF-16，可以省掉约 1 MB。代价是 TXT 导入要多一层平台回调。
- **依赖改用 `-Os` 编译**：vcpkg 默认用 `-O3`，换成 `-Os` 估计能小 20% 左右，需要实测对排版速度的影响。

说明：

- 「安装大小」是按打包工具的做法 strip 之后的大小（iOS 用 `strip -x`，Android 用 `llvm-strip --strip-unneeded`）。Android Gradle 插件在 minSdk ≥ 23 时默认不压缩 `.so`，所以安装后占用的空间就是这个数。
- 「压缩后」用 gzip -9 估算，接近 Google Play 按 ABI 分发时的下载大小。iOS 的实际下载大小以 Xcode 的 App Thinning Size Report 为准，App Store 的加密和压缩方式可能让实际数字和这个估算有出入。
- 一个应用只会下发一种架构。用户实际下载的是其中一行，不是几行相加。x86_64 只用于模拟器和少量设备。
- **只有前四个依赖时，PDFium 占了约 85%，现在约占一半。** 如果体积成为问题，首选的办法是自建 PDFium 并关掉用不到的功能（例如表单、注释编辑、JPEG2000），自建还能顺便隐藏 FreeType 符号，也能让 iOS 支持 17 以下的版本。

### 5.4 测试策略

排版引擎很容易"改了这里，坏了那里"，所以测试以数据快照为主，尽量不依赖人工看图。

| 测试类型 | 内容 | 何时运行 |
| --- | --- | --- |
| 单元测试 | 断行规则、CSS 层叠、Locator 解析、字体反混淆等 | 每次提交 |
| 显示列表快照 | 对测试书库中的每本书，用固定设置排版前 N 页，把显示列表 JSON 和上次结果比较；有差异就需要人工确认是改进还是退步 | 每次提交 |
| Locator 往返 | 同一个 Locator 在 3 种字号、2 种屏幕尺寸下定位，检查都指向同一段文字。例如"小王子没有回答。"这条高亮，字号从 16 改到 22 后，取出的文字仍然是这句话 | 每次提交 |
| 多端一致性 | 同一本书、同一设置、**同一个打包的测试字体**下，iOS 和 Android 拿到的显示列表必须完全相同。像素允许有抗锯齿差异。两端使用各自的系统字体时，字宽和断行必然不同，这种情况只比较 Locator | 每日 |
| 模糊测试 | 用 libFuzzer 对 ZIP、OPF、HTML、CSS、PDF 入口持续输入随机变形的文件，检查崩溃和内存错误 | 每日，持续进行 |
| 内存检查 | 所有测试在 AddressSanitizer 和 UndefinedBehaviorSanitizer 下再跑一遍 | 每次提交 |
| 性能基准 | 打开时间、排版耗时、翻页耗时、内存峰值，记录趋势 | 每日 |

**测试书库**至少要包含：EPUB 2 和 EPUB 3、只有 NCX 和只有 nav 的书、行内样式密集的书、带脚注的书、带混淆字体的书、超长章节（单章 50 万字以上）、图片很多的书、中英混排的书、不规范的 XHTML；PDF 包括扫描件、带密码的文件、多栏排版、大文件（1,000 页以上）、损坏的文件。

测试书来源（已确认）：开发阶段暂时使用手头的书，放在本地目录 `reader-core/tests/books-local/`，该目录被 `.gitignore` 忽略，**不进入公开仓库**；正式发布前替换为有合法授权的书或自制的测试文件，CI 只使用可公开的测试书。

### 5.5 安全

核心解析的是用户从外部导入的文件，而且是用 C/C++ 写的，必须把它当作不可信输入处理：

- 第 4.1 节的大小、数量和压缩比限制。
- DOM 和内容树设置深度上限（默认 256 层），防止深层嵌套耗尽栈空间。
- 不加载任何外部资源（网络 URL、`file://`），书内引用只能指向本书内的文件。
- XML 解析关闭外部实体，HTML 中的脚本一律不执行。
- 图片尺寸设置上限，超过的按上限缩放读取，防止解码时内存爆炸。
- 持续的模糊测试和内存检查（见第 5.4 节）。

### 5.6 性能目标

以下是目标值，尚未验证。基准设备按默认：发布时两三年前的中端机型。

| 指标 | 目标 |
| --- | --- |
| 打开 10 MB 的 EPUB 到显示第一页 | 小于 500 ms |
| 改字号后重新显示当前页 | 小于 300 ms |
| 翻页（已缓存）：从手势结束到新页显示 | 小于 16 ms（不掉帧） |
| 打开 PDF 到第一页清晰显示（A4，屏幕分辨率） | 小于 300 ms |
| 核心常驻内存（不含平台持有的位图） | 小于 50 MB |

## 6. 实施计划

计划按"先打通一条完整链路，再逐步加厚"的原则排序：先做 PDF，因为它不需要排版，能最快验证 C 接口、显示列表、绘制后端和 Locator 这套边界是否合理；然后做 EPUB 的解析和排版；尽早接入第二个平台，因为只在一个平台上验证过的跨端边界，基本都会有遗漏。

| 里程碑 | 内容 | 验收标准 | 粗估（单人全职） |
| --- | --- | --- | --- |
| M0 基础与技术验证 | CMake 骨架；接入所有依赖；C 接口骨架；写定显示列表和 Locator 的规格；`rc-dump`；CI。技术验证：iOS 系统字体读表、安装包体积 | iOS、Android、Linux 都能编译并调用 `rc_engine_create`（Android 在 M0 只验证编译和导出符号，实际运行推迟到 M5，2026-12-07 决定）；许可证核对完毕；给出体积数字 | 2～3 周 |
| M1 PDF 全链路 | PDF 适配器、瓦片栅格化、文字层、目录、链接、搜索；iOS 最小阅读器：翻页、缩放、选词、高亮 | 测试书库中的 PDF 全部能打开或给出明确错误；高亮在缩放和重新打开后位置不变 | 3～4 周 |
| M2 EPUB 解析 | 容器、OPF、NCX、nav、字体反混淆、lexbor DOM、一期 CSS 子集的层叠、内容树 | 测试书库中的 EPUB 全部能生成内容树；内容树快照测试建立 | 3～4 周 |
| M3 排版引擎 | 字体回退、整形、断行（含避头尾）、两端对齐、块布局、图片、列表、分页规则、用户设置 | 中文样书人工评审通过；Locator 往返测试全部通过；达到第 5.6 节的排版耗时目标 | 8～12 周 |
| M4 EPUB 交互 | 命中测试、选区、高亮、搜索、朗读文本、链接和脚注跳转 | iOS 上的 EPUB 功能对齐旧版：目录、进度、字号、夜间模式、书签、高亮加笔记 | 3～4 周 |
| M5 第二平台与应用 | Android 绘制后端与 JNI；两端书架、导入、笔记存储 | 两端显示列表完全一致；同一笔记库在两端都能正确定位 | 4～6 周 |
| 合计 | | | 约 23～33 周（6～8 人月） |

M1 结束时就已经有一个可用的 PDF 阅读器。即使后面的工作延期，每个里程碑也都留下可用的成果。二期（竖排、表格、浮动、标点挤压、Web 端）另行排期，预计再加 3～4 人月。

## 7. 成本与风险

| 风险 | 什么情况下发生 | 应对 |
| --- | --- | --- |
| 排版引擎工作量失控 | 想一次覆盖所有 CSS，或者被个别排版奇特的书拖住 | 只做第 4.4 节的子集；每加一项能力都配一本测试书；用调试日志统计不支持的属性，按出现频率排优先级 |
| 中文排版效果达不到预期 | 避头尾、对齐、行距细节没处理好 | M3 前半段就做样张人工评审，与主流阅读器对比截图；规则表做成可配置，方便调整 |
| PDF 栅格化成为瓶颈 | PDFium 只能串行调用，用户快速翻页或缩放 | 可见区域优先、过期请求取消、渐进式渲染；必要时在平台层先显示低分辨率瓦片 |
| 依赖预编译 PDFium 带来的限制 | 需要静态链接、裁剪体积，或社区项目停止维护；**已确认**预编译 iOS 包要求 iOS 17，已据此把 SDK 的 iOS 最低版本定为 17 | M0 记录自建 PDFium 的步骤并试跑一次，作为后备方案 |
| PDFium 导出的 FreeType 符号与宿主 App 冲突 | 宿主 App 在 Android 上也带 FreeType 且符号可见 | 写进集成文档；自建 PDFium 时可以隐藏这些符号 |
| 安装包体积过大 | ICU 数据、PDFium、打包的中文字体加在一起太大 | ICU 数据裁剪；优先用系统字体；打包字体改为按需下载 |
| 系统字体无法交给 HarfBuzz | iOS 上 `CTFontCopyTable` 读不到或速度太慢 | 已在 M0 验证可行（模拟器）；仍需在真机上确认一次 |
| 跨端显示不一致 | 两端字体或字形编号不一致 | 显示列表快照必须两端一致，作为 CI 检查项；像素层面的抗锯齿差异可以接受 |
| C++ 内存安全问题 | 恶意或损坏的文件触发越界读写 | 第 5.5 节的限制，加上持续模糊测试和内存检查 |
| 单人开发周期长 | 总周期半年以上，中途优先级变化 | 里程碑按"每步都有可用产物"切分（见第 6 节） |

## 8. 与现有 iOS 项目的关系

新引擎不复用旧项目的代码，只继承以下经验：位置必须与排版无关；SQL 必须用参数绑定；不能把书解压到磁盘；不能只用一本简单的样书做测试。

iOS 端的界面层用 Swift 重写，通过 Swift 包装调用核心。旧项目在阶段 0 修好之后，可以在新引擎完成前继续作为演示使用。已确认不迁移旧版用户数据。（以后如果需要，可以按调研文档第 4.2 节的思路，用旧标记表中保存的选中文字，在新引擎里重新定位，生成新的 Locator。）

## 附录 A：参考资料

- PDFium 接口头文件：`public/fpdfview.h`（线程安全说明、文档加载、栅格化）、`public/fpdf_text.h`（文字层、搜索）、`public/fpdf_progressive.h`（渐进式渲染）。
- pdfium-binaries：https://github.com/bblanchon/pdfium-binaries
- lexbor：https://github.com/lexbor/lexbor
- EPUB 3 规范（含 nav 文档与字体混淆）与 EPUB CFI 规范：W3C/IDPF 官方网站。
- Unicode 标准附录：UAX #14（断行）、UAX #9（双向文字）。
- 中文排版需求：W3C《中文排版需求》（clreq）。

## 附录 B：C 接口草案

以下草案用于在 M0 阶段讨论，具体签名会在实现中调整。

```c
#ifndef RC_H
#define RC_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif

/* ---------- 基础 ---------- */
typedef enum {
    RC_OK = 0,
    RC_ERR_INVALID_ARG,
    RC_ERR_IO,
    RC_ERR_UNSUPPORTED_FORMAT,
    RC_ERR_CORRUPT,
    RC_ERR_PASSWORD_REQUIRED,
    RC_ERR_LIMIT_EXCEEDED,      /* 触发安全限制 */
    RC_ERR_CANCELLED,
    RC_ERR_NOT_FOUND,
    RC_ERR_INTERNAL
} rc_status;

typedef struct rc_engine     rc_engine;
typedef struct rc_document   rc_document;
typedef struct rc_layout     rc_layout;
typedef struct rc_page       rc_page;
typedef struct rc_cancel_token rc_cancel_token;

uint32_t rc_version(void);
void     rc_free(void* ptr);                 /* 释放核心分配的字符串和缓冲区 */
const char* rc_status_message(rc_status s);

/* ---------- 平台提供的服务 ---------- */
typedef struct {
    size_t struct_size;
    void*  ctx;
    int64_t (*size)(void* ctx);
    /* 从 offset 读取 len 字节到 buf，返回实际读取的字节数，出错返回 -1 */
    int64_t (*read_at)(void* ctx, int64_t offset, void* buf, int64_t len);
    void    (*close)(void* ctx);
} rc_stream;

typedef struct {
    size_t      struct_size;
    const char* family;      /* UTF-8，可能为空，表示只按文字找回退字体 */
    int32_t     weight;      /* 100～900 */
    int32_t     italic;      /* 0 或 1 */
    const char* sample_text; /* 需要覆盖的文字，用于回退选择 */
    const char* language;    /* BCP 47，如 "zh-Hans" */
} rc_font_request;

/* 平台返回的字体：data 和 get_table 二选一 */
typedef struct {
    size_t      struct_size;
    const void* data;         /* 整个字体文件；用 get_table 时为 NULL */
    size_t      size;
    uint32_t    face_index;   /* 字体集合（.ttc）中的序号 */
    /* 按表读取：tag 是 OpenType 表名（如 'cmap'），返回的数据在 release 前有效 */
    const void* (*get_table)(void* table_ctx, uint32_t tag, size_t* out_len);
    void*       table_ctx;
    void        (*release)(void* table_ctx);  /* 核心不再使用这个字体时调用 */
    const char* font_key;     /* 平台据此在绘制时重建同一个字体，如 PostScript 名 */
} rc_font_result;

typedef struct {
    size_t struct_size;
    void*  ctx;
    /* 找不到合适字体时返回 RC_ERR_NOT_FOUND */
    rc_status (*match)(void* ctx, const rc_font_request* req, rc_font_result* out);
} rc_font_provider;

typedef struct {
    size_t           struct_size;
    rc_font_provider fonts;
    size_t           memory_budget_bytes;   /* 核心缓存预算 */
    const char*      database_path;         /* 笔记库路径，可为空表示不启用存储 */
    void (*log)(void* ctx, int level, const char* message);
    void* log_ctx;
} rc_engine_config;

rc_status rc_engine_create(const rc_engine_config* config, rc_engine** out_engine);
void      rc_engine_release(rc_engine* engine);

/* ---------- 文档 ---------- */
rc_status rc_document_open(rc_engine* engine, const rc_stream* stream,
                           const char* password, rc_cancel_token* cancel,
                           rc_document** out_doc);
void      rc_document_release(rc_document* doc);
rc_status rc_document_metadata_json(rc_document* doc, char** out_json);
rc_status rc_document_toc_json(rc_document* doc, char** out_json);
rc_status rc_document_positions_count(rc_document* doc, int64_t* out_count);

/* ---------- 排版与页面 ---------- */
typedef struct {
    size_t struct_size;
    float  viewport_width, viewport_height;   /* pt */
    float  font_scale;                        /* 1.0 表示出版社原始字号 */
    float  line_height;                       /* 0 表示使用书中设置 */
    float  margin_top, margin_right, margin_bottom, margin_left;
    int32_t publisher_styles;                 /* 1 使用出版社样式，0 统一样式 */
    uint32_t text_color, background_color;    /* RGBA */
    const char* font_family;                  /* 用户选择的阅读字体，可为空 */
} rc_layout_settings;

rc_status rc_layout_create(rc_document* doc, const rc_layout_settings* settings,
                           rc_layout** out_layout);
void      rc_layout_release(rc_layout* layout);

rc_status rc_layout_page_at(rc_layout* layout, const char* locator_json,
                            rc_cancel_token* cancel, rc_page** out_page);
rc_status rc_page_next(rc_page* page, rc_cancel_token* cancel, rc_page** out_next);
rc_status rc_page_prev(rc_page* page, rc_cancel_token* cancel, rc_page** out_prev);
void      rc_page_release(rc_page* page);
rc_status rc_page_locator(rc_page* page, char** out_locator_json); /* 本页起点，用于保存进度 */

/* ---------- 显示列表 ---------- */
typedef enum {
    RC_CMD_FILL_RECT, RC_CMD_FILL_PATH, RC_CMD_STROKE_PATH,
    RC_CMD_GLYPH_RUN, RC_CMD_IMAGE, RC_CMD_RASTER_TILE,
    RC_CMD_PUSH_CLIP, RC_CMD_POP_CLIP, RC_CMD_PUSH_TRANSFORM, RC_CMD_POP_TRANSFORM
} rc_cmd_type;

typedef struct { float x, y, w, h; } rc_rect;

typedef struct {
    rc_cmd_type type;
    union {
        struct { rc_rect rect; uint32_t color; } fill_rect;
        struct { uint32_t path_id; uint32_t color; float line_width; } path;
        struct { uint32_t font_id; float size; uint32_t color;
                 uint32_t count; const uint16_t* glyphs; const float* positions; } glyph_run;
        struct { uint32_t image_id; rc_rect dest; } image;
        struct { uint32_t page_index; rc_rect source; float scale; } raster_tile;
        struct { rc_rect rect; } clip;
        struct { float m[6]; } transform;
    } u;
} rc_cmd;

typedef struct {
    float         page_width, page_height;
    uint32_t      count;
    const rc_cmd* cmds;
} rc_display_list;

rc_status rc_page_display_list(rc_page* page, const rc_display_list** out_list);
rc_status rc_engine_font_data(rc_engine* engine, uint32_t font_id,
                              const void** out_data, size_t* out_size, char** out_font_key);
rc_status rc_document_image_data(rc_document* doc, uint32_t image_id,
                                 const void** out_data, size_t* out_size);
rc_status rc_document_path(rc_document* doc, uint32_t path_id, char** out_svg_path);
/* 字形轮廓（SVG path 语法，单位为 1/字号），供不能按字形编号绘制的平台使用 */
rc_status rc_engine_glyph_outline(rc_engine* engine, uint32_t font_id, uint16_t glyph,
                                  char** out_svg_path);
/* 栅格化：输出 RGBA8888，调用方提供缓冲区 */
rc_status rc_document_render_tile(rc_document* doc, uint32_t page_index, rc_rect source,
                                  float scale, void* rgba, int32_t stride,
                                  rc_cancel_token* cancel);

/* ---------- 文字映射与交互 ---------- */
typedef struct { uint32_t codepoint; rc_rect box; } rc_text_char;
typedef struct { uint32_t count; const rc_text_char* chars; } rc_text_map;
typedef struct { int32_t char_index; int32_t link_index; } rc_hit_result; /* 没有命中为 -1 */

rc_status rc_page_text_map(rc_page* page, const rc_text_map** out_map);
rc_status rc_page_hit_test(rc_page* page, float x, float y, rc_hit_result* out);
rc_status rc_page_link_target(rc_page* page, int32_t link_index, char** out_locator_or_url);
rc_status rc_page_locator_for_range(rc_page* page, int32_t start, int32_t end,
                                    char** out_locator_json);
rc_status rc_page_rects_for_locator(rc_page* page, const char* locator_json,
                                    rc_rect** out_rects, uint32_t* out_count);

typedef void (*rc_search_result_fn)(void* ctx, const char* locator_json);
rc_status rc_document_search(rc_document* doc, const char* query, int32_t flags,
                             rc_search_result_fn on_result, void* ctx,
                             rc_cancel_token* cancel);

/* ---------- 取消 ---------- */
rc_cancel_token* rc_cancel_token_create(void);
void             rc_cancel_token_cancel(rc_cancel_token* token);
void             rc_cancel_token_release(rc_cancel_token* token);

#ifdef __cplusplus
}
#endif
#endif /* RC_H */
```

## 附录 C：待确认事项汇总

| 事项 | 影响 | 建议的确认时间 | 结论（2026-12-07） |
| --- | --- | --- | --- |
| 项目目标：产品还是技术练习 | 排期松紧、性能目标、是否做云同步 | 立项前 | 开源、可直接集成的 SDK |
| 首批平台和最低系统版本 | Android 字形绘制方式、可用的系统接口 | 立项前 | iOS 先做，Android 8（API 26）第二；iOS 最低版本 2026-12-08 由 15 改为 17（预编译 PDFium 的要求） |
| 默认中文字体：系统字体还是随应用打包 | 安装包体积、字体技术验证 | M0 | iOS 用系统字体（苹方），已在模拟器上验证可行 |
| 基准设备 | 性能目标 | M0 | 发布时两三年前的中端机型 |
| 测试书来源（版权） | 测试书库 | M0 | 开发期本地使用、不入库；发布前替换 |
| SDK 本身的开源许可证 | 仓库 LICENSE、依赖兼容性 | M0 | Apache-2.0 |
| 依赖许可证逐项核对 | 能否作为开源 SDK 发布、NOTICE 文件内容 | M0 | 待核对 |
| 竖排、表格是否必须一期上线 | M3 工作量 | M2 结束前 | 待确认 |
| 是否需要迁移旧版用户数据 | 是否要写迁移工具 | M4 | 不迁移 |
| Web 端优先级 | 二期范围 | M5 结束前 | 待确认 |
