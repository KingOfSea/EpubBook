# EpubBook 技术调研：现状问题与优化方案

本文盘点 EpubBook（2017 年用 Objective-C 写的 iOS EPUB 阅读器 Demo）在技术选型、架构和代码实现上的问题，并给出优化路线。结论是：项目在当前的 Xcode 27.1 下已经无法直接编译；更根本的问题有两个，一是解析器把书的 XHTML 当成纯文本处理，二是阅读位置和高亮都记成"自定义纯文本里的第几个字符"。这两个早期设计决定了它很难靠局部修补变成可用的阅读器。建议先花 1～2 天让项目重新跑起来，顺手修掉几个确定的 bug；然后根据项目目标，在"接入开源阅读引擎 Readium"和"用 Swift 重写自研排版"之间二选一。不管选哪条路，第一步都是把位置模型换成与排版无关的定位方式（下文称 Locator）。只想快速了解结论的话，看第 2 节开头的总览表和第 3 节的路线对比即可。

## 1. 现状：这个阅读器是怎么工作的

要看懂后面的问题，先要知道一本书从文件变成屏幕上的一页经过了哪些步骤。本节按这个顺序介绍各模块，并引入一个贯穿全文的例子。

### 1.1 EPUB 文件长什么样

EPUB 本质上是一个 zip 压缩包，里面是若干 XHTML 网页、CSS 样式表、图片，以及几个描述书结构的文件：

- `META-INF/container.xml`：告诉阅读器 OPF 文件在哪里。
- OPF 文件（Open Packaging Format，本书里是 `OPS/epb.opf`）：列出书里的所有文件（manifest，文件清单）和正文的阅读顺序（spine，书脊）。
- NCX 文件（Navigation Control file for XML，本书里是 `OPS/epb.ncx`）：EPUB 2 的目录。EPUB 3 改用一个叫 `nav.xhtml` 的网页来写目录，NCX 变成可选。

项目自带的样书 `小王子.epub` 是一本 EPUB 2 格式的书，有 29 个章节文件和一个 `css/book.css` 样式表。

### 1.2 从文件到屏幕的流程

打开书时，代码依次做下面几件事（入口在 `EpubReaderViewController`）：

1. 把 App 内置的 `小王子.epub` 复制到 `Documents/books/123.epub`（书 ID 写死为 `123`），再用 SSZipArchive 整本解压到 `Documents/EpubSDK/EpubDirectory/123/`。
2. `EpubParser` 依次读取 container.xml、OPF、NCX，得到章节列表和目录树。
3. 翻到某一章时，`EpubContent` 遍历这一章 XHTML 的节点，把文字拼接成**一个纯文本字符串**，同时记下标题、链接、图片在字符串里的位置区间。图片用一个占位字符 `\1` 代替。
4. 按全局样式单例 `EpubReadStyle` 里的字体和颜色，把纯文本变成带样式的富文本（NSAttributedString）。
5. 用 CoreText（苹果的底层文字排版框架）把富文本按屏幕大小切成一页一页。每一页是一个 `EpubPage` 对象，里面保存着 CoreText 排好的这一页（`CTFrameRef`）。
6. `UIPageViewController` 负责翻页，每页对应一个 `EpubRenderViewController`，里面的 `EpubView` 在 `drawRect` 中把这一页画出来。
7. 阅读进度和高亮（代码里叫"想法"）、书签存进 SQLite，位置记为"第几章 + 在这一章纯文本里的第几个字符"。

### 1.3 贯穿全文的例子

下面是样书 `chapter-7.xhtml` 中的一个段落，后文会多次用到它：

```html
<p class="s11">　　小王子没有回答。<br style="clear:both;"/></p>
```

第 3 步之后，它会变成纯文本 `"　　小王子没有回答。\n\n"`。文字节点产生第一个换行，`<br/>` 节点内容为空，又产生一个换行。`class="s11"` 对应的 CSS 规则完全被忽略。

### 1.4 模块一览

| 目录 | 负责什么 |
| --- | --- |
| `EpubParser/` | 解析 OPF、NCX 和章节 XHTML；把章节转成纯文本加样式区间；用 CoreText 分页 |
| `EpubParser/EpubParserEx/EpubView` | 画出一页（文字、图片、高亮下划线），处理长按选词 |
| `Business/EpubViewModel` | 高亮和书签的逻辑：找出一页里有哪些高亮、合并重叠的高亮、生成 ID |
| `DataBase/EpubDataBase` | 用 FMDB 操作 SQLite。图书表存阅读进度和购买状态，标记表存书签和高亮 |
| `ViewControllers/` | 各个页面。其中 `EpubManagerViewController`（约 740 行）负责翻页、控制栏、笔记、进度和付费判断 |
| `EpubControlPanel/` | 底部控制栏：进度、字号、夜间模式 |
| `vendors/` | 直接拷贝进来的第三方源码：Masonry、FMDB、GDataXML、SSZipArchive |

项目自己的代码约 6,900 行（含头文件，不含 vendors）。

## 2. 问题：哪里不好

本节列出调研中发现的问题，按类别分成七组。先给总览表，再逐组说明位置、影响和验证情况。"已验证"表示实际编译或运行确认过；"代码推断"表示通过阅读代码得出，逻辑上可以确定，但没有在设备上复现。

优先级的含义：**P0** 表示不改就无法运行、会丢数据或可能崩溃；**P1** 表示明显影响阅读体验，或者是后续重构的前提；**P2** 表示代码质量问题或影响较小的 bug。

### 2.1 总览

| 类别 | 最关键的问题 | 优先级 |
| --- | --- | --- |
| 构建 | 部署目标为 iOS 10.2，Xcode 27.1 拒绝编译；另有一个 Info.plist 冲突 | P0 |
| 解析与排版 | CSS 全部忽略，行内标签被拆成独立段落，`<br>` 变空行；只支持 EPUB 2 目录 | P0 |
| 位置模型 | 进度和高亮记成"自定义纯文本里的字符偏移"，改解析规则就会全部错位 | P0（架构前提） |
| 性能与内存 | 分页缓存永远不命中，每次取页都重新排版整章；CoreText 对象泄漏；通知观察者无限增长 | P0 |
| 数据库 | SQL 用字符串拼接，笔记里有英文单引号就保存失败；没有主键、索引和迁移 | P0 |
| 线程 | 后台线程修改数组的同时主线程在遍历，可能崩溃 | P1 |
| 架构与选型 | 全局单例加十几个全局通知做通信；布局写死屏幕尺寸；业务逻辑混进阅读核心；依赖已停止维护 | P1 |

### 2.2 构建：当前无法编译

项目在 Xcode 27.1（iOS 27.1 SDK）下直接构建失败。修掉 B1、B2 之后可以编译通过，但仍有 30 条警告；在模拟器里运行还会因为 B4 启动即崩溃。完整命令见附录 A。

| 编号 | 问题 | 位置 | 验证 |
| --- | --- | --- | --- |
| B1 | 部署目标 `IPHONEOS_DEPLOYMENT_TARGET = 10.2`，当前 Xcode 支持的最低版本是 15.0 | `project.pbxproj` | 已验证 |
| B2 | `vendors/fmdb/Info.plist` 被加进了 Copy Bundle Resources，和 App 自己的 Info.plist 冲突，报错 "Multiple commands produce Info.plist" | `project.pbxproj` | 已验证 |
| B4 | App 没有采用 UIScene 生命周期（窗口在 AppDelegate 里创建）。用 iOS 27 SDK 编译后，启动即崩溃（`EXC_BREAKPOINT`，崩溃栈在 `_UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption`） | `AppDelegate.m`、`Info.plist` | 已验证（模拟器崩溃日志） |
| B5 | `Info.plist` 的 `UIRequiredDeviceCapabilities` 写的是 `armv7`（32 位），现在的设备都是 64 位 | `Info.plist` | 代码推断 |
| B3 | 30 条警告，主要是已废弃的 API：`NSKeyedArchiver` 旧接口（iOS 12 废弃）、`keyWindow`（iOS 13）、`topLayoutGuide`（iOS 11）、`CC_MD5`（iOS 13）、旧的 URL 编码接口（iOS 9） | 多处 | 已验证 |

### 2.3 解析与排版：把网页当纯文本处理

这是对阅读体验影响最大的一组问题。根源在于解析器的做法：它不理解 HTML 和 CSS，只认识标题、链接、图片三种元素，把其余内容的文字逐个节点抠出来，每个节点后面加一个换行。

回到 1.3 节的例子，这种做法会产生三个可见的问题：

- **每段后面多一个空行**：`<br/>` 被当成一个内容为空的节点，也加了一个换行。样书里有 29 处 `<br`。
- **首行缩进变成双倍**：原文段首已经有两个全角空格，排版样式又统一加了约两个字宽的首行缩进（`EpubReadStyle.m` 中 `firstLineHeadIndent`）。
- **书的样式全部丢失**：`class="s11"` 和 `book.css` 里的所有规则都不生效，所有书看起来都一样。

还有一个样书没有暴露出来的问题：如果段落里有行内标签，比如 `<p>他说：<b>你好</b>。</p>`，三个节点会各自加换行，变成三个独立段落。样书里一个行内标签（`<b>`、`<i>`、`<em>`、`<span>` 等）都没有，所以这个问题在 Demo 里看不出来。这也说明只用一本样书测试是不够的。

| 编号 | 问题 | 位置 | 验证 |
| --- | --- | --- | --- |
| C3 | 上面描述的 XHTML 转纯文本问题。另外，判断标题用的是 `hasPrefix:@"h"`，`<hr>`、`<header>`、`<html>` 也会命中；正文节点用 `rootElement.children.lastObject` 取，默认 `<body>` 是最后一个子节点 | `EpubParser.m:246, 260, 323` | 代码推断 |
| C4 | 目录只读 NCX。只有 `nav.xhtml` 的 EPUB 3 书目录为空；书名取自 NCX 的 `docTitle`，没有读 OPF 里的 `dc:title` | `EpubParser.m:557` | 代码推断 |
| C5 | 链接跳转不支持 `#锚点`（如脚注）；章节查找表用 `NSString.hash` 的数值做 key，存在哈希冲突的可能；相对路径只处理一层 `../` | `EpubParser.m:693`、`absolutePath()` | 代码推断 |
| C9 | 排版能力有限：不支持表格、列表、竖排、注音、从右到左书写、自定义字体、固定版式（fixed layout） | `EpubParser.m` | 代码推断 |

### 2.4 位置模型：字符偏移会随解析规则漂移

这是架构层面最需要先解决的问题，因为它决定了其他问题能不能安全地修。

目前阅读进度存的是"第几章 + 第几个字符"（图书表的 `BOOK_CURCHAP`、`BOOK_CURINDEX`），高亮存的是"章节 ID + 起止字符位置"（标记表的 `INDEX_START`、`INDEX_END`）。这里的"字符"指的是第 1.2 节第 3 步拼出来的那个纯文本字符串里的位置，而这个字符串的内容完全由解析器的规则决定。

还是用 1.3 节的例子。假设用户在第 7 章后半部分高亮了一句话，存下的位置是第 1,200 到 1,210 个字符（示例值）。现在修复 C3，让 `<br/>` 不再产生空行。这一章前面每一段都少了一个换行，这句话在纯文本里的实际位置往前移了几十个字符。数据库里的 1,200～1,210 指向的就变成了别的文字。也就是说，**修复解析 bug 本身就会让所有用户已有的进度和高亮错位**。

同样的原因，这种位置也无法和其他阅读器、服务端或其他设备同步，因为别人的解析规则不同。

业界的做法是用与排版无关的方式描述位置。EPUB 官方有 CFI（Canonical Fragment Identifier，用 XHTML 节点路径表示位置）；开源阅读引擎 Readium 用的是 Locator：记下"哪个文件 + 在文件中的相对进度（0～1）+ 前后文字片段"。第 4.2 节会给出具体设计。

### 2.5 性能、内存与线程

本组问题中，C1 影响最大：它让分页缓存完全失效，又放大了 M1 的泄漏。

**C1 分页缓存永远不命中。** `EpubContent` 想在字体和颜色不变时复用分好的页，判断条件是"当前字体和颜色是否与上次排版时相同"。但用来记录上次字体和颜色的两个成员变量 `_font`、`_textColor` 声明后从来没有被赋值（`EpubParser.m:128-129`），一直是 nil，所以判断永远为"不同"（`EpubParser.m:171, 182`）。结果是每次访问 `pages` 都要重新排版整章。更糟的是，分页函数 `parsePages` 的循环条件和循环体里各访问了一次 `self.attributedText`，而这个属性也走同样的判断。所以一章有 N 页，就要把整章富文本重建约 2N 次。

这个 bug 还有一个副作用。页与页之间用 weak 指针 `nextPage`、`lastPage` 串起来，页数组被新数组替换后，旧页上的指针会变成 nil，翻页逻辑会以为已经到了章末，从而跳到下一章。这一点是代码推断，尚未复现。

| 编号 | 问题 | 位置 | 验证 |
| --- | --- | --- | --- |
| C1 | 分页缓存永远不命中，见上文 | `EpubParser.m:128-182, 329` | 代码推断 |
| M1 | 每张图片创建一个 `CTRunDelegate`，创建后没有释放。叠加 C1 后，每次重建富文本都会泄漏一批 | `EpubParser.m:223` | 代码推断 |
| M2 | 每页保存一个 `CTFrameRef` 和一份该页的富文本副本，整章常驻内存 | `parsePages` | 代码推断 |
| M3 | `drawRect` 每次重绘都从磁盘读图片；解析阶段为了取图片尺寸，用 `UIImage` 加载整张图 | `EpubView.m:282`、`EpubParser.m:80` | 代码推断 |
| M4 | 每次打开书，后台都把全部章节完整解析一遍，只为算总字数（用于进度条）；结果不缓存，解析出的内容也不复用 | `EpubParser.m:752` | 代码推断 |
| M5 | 20 处用 block 方式注册通知观察者，返回值全部丢弃，因此没有一处能被移除。每翻一页都会新建 `EpubRenderViewController`，并注册 3 个观察者，观察者数量随翻页无限增长 | `EpubRenderViewController.m:117` 等 | 代码推断 |
| T1 | `EpubView` 在后台串行队列里清空、填充高亮线条数组，主线程的 `drawRect` 同时在遍历同一个数组，可能触发 "Collection was mutated while being enumerated" 崩溃 | `EpubView.m:308, 342` | 代码推断 |
| T2 | `drawRect` 里创建并添加子视图（高亮旁的数字角标按钮）。`drawRect` 只应负责绘制，在里面增删视图会引发额外的布局和重绘 | `EpubView.m:303` | 代码推断 |
| T3 | 为了从几条数据里筛选，使用 `dispatch_apply` 加信号量并发处理，结果是在多个线程上访问懒加载、非线程安全的 `EpubContent` | `EpubViewModel.m:78, 101` | 代码推断 |
| T4 | 每次翻页都在主线程同步写数据库（保存进度） | `EpubManagerViewController.m:528` | 代码推断 |

### 2.6 数据库与数据模型

数据层的主要问题是 SQL 靠字符串拼接。除插入外，所有查询、更新、删除都把值直接拼进 SQL 字符串。用户在笔记里写了带英文单引号的内容（比如 `don't`），更新语句的语法就被破坏，`executeUpdate` 返回失败，界面上没有任何提示，笔记就这样丢了。这同时也是 SQL 注入漏洞。

| 编号 | 问题 | 位置 | 验证 |
| --- | --- | --- | --- |
| C2 | SQL 字符串拼接，见上文 | `EpubDataBase.m` 中的 update、delete、select 方法，如 `:306` | 代码推断（SQL 语法层面可以确定） |
| C6 | 插入标记前的去重查询用错了列：拿 `markId` 去比较 `BOOK_ID` 列，去重永远不生效 | `EpubDataBase.m:239` | 代码推断 |
| C7 | 建图书表前检查的是标记表是否存在。首次安装时因为调用顺序凑巧没出问题 | `EpubDataBase.m:144` | 代码推断 |
| C8 | 标记 ID 的生成方式：先算 MD5，只保留中间 8 个字节，再把十六进制里的 A～F 替换成 1～6，输入里的时间戳精确到秒。同一秒在同一章创建的两条标记 ID 相同，删除其中一条会把两条都删掉 | `EpubViewModel.m:40`、`NSString+MD5.m` | 代码推断 |
| D1 | 表结构：所有列都是 TEXT，没有主键、外键和索引，也没有版本号和迁移机制 | `EpubDataBase.m` | 代码推断 |
| D2 | 设置项（字体）用 `NSKeyedArchiver` 把整个 `UIFont` 对象序列化后存进 NSUserDefaults，只存字号就够了 | `EpubDefaultUtil.m` | 已验证（产生废弃警告） |

### 2.7 架构与技术选型

这组问题单独看都不致命，但它们叠加起来，让代码很难修改和测试。

**全局状态加全局通知。** 排版样式存在 `EpubReadStyle` 单例里，解析器、视图、ViewModel 都直接读它。模块之间的通信混用了十几个全局通知（`Epub_FontChanged`、`EpubMarkChoosed`、`EpubDataBaseMarkTableUpdate`，以及抽屉的 5 个通知等）、KVO、block 回调和 weak 的 `fatherController` 反向引用。想知道"修改字号后发生了什么"，只能全局搜索通知名。

**视图控制器层级不完整。** `EpubManagerViewController` 的 view 被直接塞进抽屉视图，`addChildViewController` 那一行被注释掉了（`EpubReaderViewController.m:116`）。因此系统不会把生命周期、状态栏、尺寸变化等事件传给它。代码靠 `fatherController` 弱引用找导航控制器，靠 `keyWindow.rootViewController` 弹出笔记编辑页（`EpubManagerViewController.m:692`），以此绕过这个问题。

**布局写死屏幕尺寸。** 排版区域在 `EpubReadStyle` 初始化时按 `UIScreen` 的尺寸算一次（`EpubReadStyle.m:19-20`），之后不再更新。16、40、64、80 这类魔法数字散落在解析器、ViewModel 和视图里，比如把触摸点换算成字符位置时的 `touchPoint.x -= 16`（`EpubViewModel.m:224`）。导航栏高度写死为 64（`EpubManagerViewController.m:219`），没有考虑安全区（刘海、灵动岛）。横屏、iPad 分屏，以及运行中窗口尺寸变化（例如折叠屏展开）都不支持，因为页面尺寸变了也不会重新分页。

**阅读核心混进了业务逻辑。** 翻页控制器里有"未购买且超出免费章节就不能翻"的判断（`isBookHasBuyedWithChapter`，`EpubManagerViewController.m:713`）；用户 ID 是一个写死的宏 `@"XXXXXX"`（`EpubDataBase.h:16`）；还残留着 `serveId`、"从服务器获取的想法列表"等没做完的线上功能。从被注释的 `BKShareHandle`、`BKTipoffsViewController` 等引用看，这个阅读器是从一个商业 App 里拆出来的。

**分层名不副实。** `EpubViewModel` 全是类方法，不持有任何状态，实际上是一个工具类。解析模型 `EpubPage` 里放着只有绘制才用到的 `CTFrameRef`，解析层和渲染层绑在了一起。

**夜间模式和字号没有用系统机制。** 夜间模式是自己在 NSUserDefaults 里存一个开关，然后发通知让各处改颜色，不跟随系统深色模式。字号固定在 11～20，不支持系统的动态字体（Dynamic Type）。

技术选型方面的问题如下：

| 编号 | 现状 | 问题 | 建议 |
| --- | --- | --- | --- |
| S1 | Objective-C | 新的系统能力和社区库以 Swift 为主；没有编译期并发检查 | 新代码用 Swift，并发用 Swift Concurrency（async/await、actor） |
| S2 | GDataXML 解析 XML | Google 早年对 libxml2 的封装，只支持手动内存管理（项目给它单独加了 `-fno-objc-arc`），已多年无人维护 | 交给阅读引擎处理；自研时改用维护中的 XML/HTML 解析库 |
| S3 | 旧版 SSZipArchive 源码，整本解压到磁盘 | 代码里没有找到对压缩包内 `../` 路径的检查。这类漏洞叫 Zip Slip：恶意 EPUB 可以把文件写到解压目录之外。另外，解压中断后目录已经存在，下次会被当作"已解压"，这本书就再也打不开了（`EpubReaderViewController.m:88`） | 不解压，直接从 zip 里按需读取文件；必须解压时用带路径校验的新版库 |
| S4 | FMDB 加手写 SQL | 见 2.6 节 | GRDB（Swift 的 SQLite 库，支持参数绑定和迁移），或在最低版本 ≥ iOS 17 时考虑 SwiftData |
| S5 | Masonry | 系统的 Auto Layout 锚点 API 已经足够；该库已停止活跃维护 | 系统 API 或 SwiftUI |
| S6 | 第三方库以源码拷贝的方式放在 `vendors/` | 无法升级，安全修复也拿不到 | Swift Package Manager |
| S7 | CoreText 手写分页和选择 | 可控，但所有能力（CSS、选择、放大镜、无障碍）都要自己实现 | 见第 3 节的路线对比 |

### 2.8 工程化

工程化方面的问题不影响功能，但会让后续的修改缺少保障，也给仓库公开带来隐患。

| 编号 | 问题 |
| --- | --- |
| E1 | 没有任何测试。唯一的样书结构简单（EPUB 2、没有行内标签），掩盖了 C3 这类解析问题 |
| E2 | 没有 `.gitignore`，3 个 `xcuserdata` 个人配置文件被提交进了仓库 |
| E3 | 大量注释掉的代码和调试日志（如 `dealloc` 里的 `NSLog(@"000000000")`）；拼写错误较多，如 `menifestItems`、`Ralative`、`Insection`、`fisrtIndex`、`dateBase`、`EpunControlProgressBtnType` |
| E4 | 入口是 Demo 写法：书 ID 写死为 `"123"`，每次打开都把内置书重新写一遍；没有导入书的功能（"文件" App、分享菜单） |
| E5 | 解压后的书放在 `Documents` 目录，会被 iCloud 备份。缓存性质的数据应该放在 Application Support 并排除备份，或者放在 Caches |
| E6 | 样书 `小王子.epub` 内含 `iTunesMetadata.plist`。【待确认：样书的来源和版权】如果仓库公开，需要注意 |

## 3. 解决思路：先定目标，再选渲染路线

第 2 节的问题中，构建、SQL、缓存这类可以就地修；解析和位置模型的问题则需要换掉核心实现。本节先说明哪些事无论如何都要做，再对比四条渲染路线，给出推荐。

### 3.1 先回答：这个项目的目标是什么

选哪条路线，取决于项目要做成什么。【待补充：项目目标是"做一个自己或别人真正会用的阅读器"，还是"作为练习排版技术的作品"】这个问题决定了渲染引擎是用现成的还是自己写，下面的推荐按这两种目标分别给出。

### 3.2 无论选哪条路线都要做的三件事

1. **位置模型换成 Locator。** 进度、高亮、书签一律用"文件路径 + 文件内相对进度 + 前后文字"表示，不再依赖解析器的输出。这是安全修改解析规则、跨设备同步、更换渲染引擎的前提。
2. **按职责分层，数据单向流动。** 分成解析（得到书的结构）、渲染（把一页显示出来）、存储（进度和笔记）、界面四层。阅读状态集中放在一个对象里，用明确的依赖关系代替全局通知。
3. **新代码用 Swift，依赖用 SPM 管理。** 项目自己的代码只有约 6,900 行，而且核心部分要换掉，所以直接用 Swift 重写，比 Objective-C 和 Swift 混编逐步迁移更省事。

### 3.3 渲染路线对比

| 路线 | 做法 | EPUB/CSS 兼容性 | 排版可控程度 | 工作量（粗估，未拆任务） | 主要风险 |
| --- | --- | --- | --- | --- | --- |
| A. 原地修补 | 保留 Objective-C 和 CoreText，修 bug，补 CSS 子集 | 低，补一种标签或样式就要写一段代码 | 高 | 修 bug 3～5 人天；补齐常用 CSS 难以估计 | 越补越复杂；位置模型问题仍在 |
| B. WKWebView 自己分页 | 用 WKWebView 加载章节网页，注入 CSS 多栏布局（column）切成页，高亮和选择通过 JavaScript 实现 | 高，浏览器原生支持 | 中 | 4～8 人周 | 本质上是在重新造一个 Readium，分页定位、选区、跨章翻页都要自己处理 |
| C. 接入 Readium | 使用开源的 Readium Swift Toolkit（BSD 协议），它负责解析、分页、定位、高亮绘制 | 高，支持 EPUB 2/3、固定版式、PDF | 中，可调整字体、主题、边距等设置，深度定制要改源码 | 3～6 人周 | 需要学习它的 API；中文排版细节是否满意需要先验证 |
| D. Swift 加 TextKit 自研 | 自己把 XHTML 和 CSS 子集转成富文本，用系统的 TextKit 分页 | 中，取决于实现了多少 CSS | 高 | 6～10 人周 | 工作量大；CSS 只能覆盖一部分 |

这里没有列"用系统的 `NSAttributedString(html:)` 转换"，原因是它内部依赖 WebKit，只能在主线程执行，而且速度慢，不适合大量章节的分页。

**推荐：**

- **目标是可用的阅读器，选 C（Readium）。** EPUB 兼容性是阅读器最难、最没有差异化的部分，Readium 已经解决了它，Locator 也是现成的。省下的时间可以用来做书架、同步、笔记导出这些真正面向用户的功能。以下情况不适用 C：需要精细控制中文排版（例如标点挤压、竖排的细节）而 Readium 的设置项满足不了；或者不能接受依赖 WebView。
- **目标是练习排版技术，选 D。** 原来 CoreText 方案的学习价值在于"自己做排版"，D 保留了这一点，又借助 TextKit 省去了选区、放大镜等底层细节。
- **B 不推荐。** 它的工作量和难点与 C 接近，最后得到的是一个功能更少的 Readium。
- **A 只作为第 4.1 节的过渡**，让项目先能跑起来，不建议在它上面继续加功能。

## 4. 具体做法：分四个阶段

下面按依赖顺序排了四个阶段。阶段 0 让项目恢复可运行；阶段 1 定下位置模型和存储，因为后面的工作都依赖它；阶段 2 更换渲染引擎；阶段 3 整理架构、界面和工程配套。

### 4.1 阶段 0：让项目重新跑起来（2026-12-07 已完成）

这一阶段的目标是在不改架构的前提下，让项目能编译运行，并修掉会丢数据或崩溃的问题。下面 1～8 步已全部完成，另外还修了 B4（改用 SceneDelegate 创建窗口）、B5、C6、C7。验证结果：在 iOS 27.1 模拟器上走完了"打开书 → 翻页 → 调字号 → 长按高亮 → 写一条带英文单引号的笔记"整个流程，App 没有崩溃，数据库里查到了这条笔记和阅读进度。B3 的废弃 API 警告没有处理。

1. 在 Build Settings 中把 `IPHONEOS_DEPLOYMENT_TARGET` 改为 15.0 或更高（B1）。
2. 在 Build Phases → Copy Bundle Resources 中删除 `vendors/fmdb/Info.plist`（B2）。
3. 添加 `.gitignore`，忽略 `xcuserdata/`、`DerivedData/` 等，并把已提交的 `xcuserdata` 从仓库里删掉（E2）。
4. 修 C1：排版完成后把当前的字体和颜色记到 `_font`、`_textColor`；`parsePages` 开头先把 `self.attributedText` 取到一个局部变量，循环里只用这个变量。
5. 修 C2：所有 SQL 改成参数绑定，例如：

   ```objc
   [db executeUpdate:@"UPDATE TABLE_MARK SET MARK_INFO = ?, MARK_TIMESTAMP = ? WHERE MARK_ID = ?",
       markModel.markInfo, @(markModel.timeStamp), markModel.markId];
   ```

6. 修 M1：`CTRunDelegateCreate` 之后，把它放进属性字典，然后调用 `CFRelease(delegate)`。
7. 修 M5：保存 `addObserverForName:` 返回的对象，在 `dealloc` 里移除。
8. 修 T1：在后台算好线条矩形数组后，回到主线程再整体赋值，后台不要直接修改 `drawRect` 正在读的数组。

完成后，在模拟器里打开样书，翻页、改字号、添加并编辑一条带英文单引号的笔记，确认笔记能保存。

### 4.2 阶段 1：位置模型与存储（粗估 1～2 人周）

这一阶段定义 Locator 和新的数据库结构，并决定旧数据怎么处理。

**Locator 的结构。** 以 1.3 节那句"小王子没有回答。"的高亮为例，新方案下存成：

```json
{
  "href": "OPS/chapter-7.xhtml",
  "type": "application/xhtml+xml",
  "locations": { "progression": 0.42, "totalProgression": 0.18 },
  "text": { "before": "……", "highlight": "小王子没有回答。", "after": "……" }
}
```

（数值是示例。）`href` 说明在哪个文件；`progression` 是在该文件中的相对位置，`totalProgression` 是在全书中的相对位置；`text` 保存选中文字和前后片段。即使解析规则或字号变了，也能靠这段文字重新找到准确位置。选路线 C 时直接使用 Readium 自带的 `Locator` 类型；选路线 D 时按这个结构自己定义。

**数据库结构。** 推荐用 GRDB，三张表：

| 表 | 主要字段 | 说明 |
| --- | --- | --- |
| `book` | `id`（主键）、`title`、`author`、`file_path`、`added_at`、`last_opened_at`、`progress_locator`（JSON） | 书和阅读进度 |
| `highlight` | `id`（UUID 主键）、`book_id`（外键，加索引）、`locator`（JSON）、`selected_text`、`note`、`color`、`created_at`、`updated_at` | 高亮和笔记 |
| `bookmark` | `id`（UUID 主键）、`book_id`（外键，加索引）、`locator`（JSON）、`created_at` | 书签 |

ID 用 UUID，不再用截断的 MD5（C8）。所有 SQL 使用参数绑定（C2）。从第一版起就用迁移（migration）管理表结构变化（D1）。数据库访问放在后台的 actor 里，不阻塞主线程（T4）。

**旧数据。** 【待补充：是否有真实用户在使用旧版本，需要迁移数据】如果有，旧标记表里存了被选中的文字（`MARK_CONTENT`），迁移时可以在对应章节里搜索这段文字，生成新的 Locator。找不到的标记放进"未定位的笔记"列表，不要直接丢弃。如果没有真实用户，直接放弃旧数据。

### 4.3 阶段 2：更换渲染引擎

**路线 C（Readium，粗估 3～6 人周）的主要步骤：**

1. 先做 1～2 天的技术验证：用 SPM 引入 Readium Swift Toolkit，打开样书，再找 3～5 本有行内样式、脚注、EPUB 3 目录的中文书，检查排版（标点、两端对齐、首行缩进）和高亮效果是否能接受。【待确认：Readium 当前版本要求的最低 iOS 版本，以及当前的 API 名称】
2. 打开书时让 Readium 直接读取 EPUB 文件，不再整本解压（S3、E5）。
3. 用它的 EPUB 阅读视图控制器显示内容；在位置变化的回调里把 Locator 写入 `book.progress_locator`。
4. 高亮使用它的装饰（Decoration）机制绘制，点击高亮时打开笔记编辑。
5. 字号、主题、行距等用它的偏好设置接口实现，替换原来的 `EpubReadStyle` 和夜间模式通知（A7）。

**路线 D（自研，粗估 6～10 人周）的主要步骤：**

1. 用维护中的库读取 zip，按需取文件，不解压。
2. 解析 OPF、NCX 和 `nav.xhtml`，兼容 EPUB 2 和 EPUB 3（C4）。
3. 写一个 XHTML 加 CSS 子集到富文本的转换器：正确处理行内元素、`<br>`、列表、脚注链接；CSS 先支持字体、字号、粗斜体、对齐、缩进、边距。每支持一种，就加一本测试书。
4. 用 TextKit 分页。TextKit 1 可以用多个 `NSTextContainer` 自然地实现分页；TextKit 2 只有一个文本容器，需要按布局片段自己切页。分页在后台进行，结果按"章节 + 页面尺寸 + 样式"缓存。窗口尺寸变化时重新分页。
5. 选区、放大镜、无障碍尽量复用系统能力，例如 `UITextInteraction`。

### 4.4 阶段 3：架构、界面和工程配套（粗估 2～3 人周）

这一阶段把 3.2 节的分层落到代码上，并补齐工程基础设施。目标结构如下：

```
App（书架、阅读器、笔记等页面，UIKit 或 SwiftUI）
  │  只和 ReaderViewModel 打交道
ReaderViewModel（@MainActor，集中保存当前位置、设置、选区，是阅读状态的唯一来源）
  │
  ├── Publication：读取 EPUB，得到书的结构（路线 C 由 Readium 提供）
  ├── Navigator：分页、翻页、绘制高亮，只认 Publication 和 Locator
  └── Persistence：book / highlight / bookmark 三张表，只认 Locator（actor，后台执行）
```

具体工作：

- 用本地 SPM 包拆分模块：`ReaderCore`（模型和 Locator）、`Persistence`、`ReaderFeature`、`LibraryFeature`，用编译期依赖保证分层不被打破。
- 删除全局通知，模块之间通过构造函数注入依赖，数据变化用 `@Observable` 或 `AsyncStream` 传递（A2）。
- 用标准的子视图控制器容器重做抽屉和阅读页，去掉 `fatherController` 和 `keyWindow` 的写法（A3）。
- 布局使用安全区和 Auto Layout（或 SwiftUI）；颜色使用动态颜色，跟随系统深色模式；支持动态字体；窗口尺寸变化时重新分页（A4、A7）。
- 把付费、用户账号等业务逻辑从阅读器里拿出来，通过接口注入（A5）。
- 增加导入书籍的入口：文件选择器（`UIDocumentPickerViewController`）和"用其他应用打开"（E4）。
- 测试：建立测试书库，覆盖 EPUB 2、EPUB 3、行内样式、脚注、图片、大体积书；为解析、Locator 的存取、数据库迁移写单元测试；用 `xcodebuild test` 接入 CI（E1）。

## 5. 成本与风险

总工作量粗估：路线 C 约 6～11 人周，路线 D 约 9～15 人周（四个阶段相加，未拆细任务，仅供量级参考）。主要风险和应对如下：

| 风险 | 什么情况下发生 | 应对 |
| --- | --- | --- |
| 旧的进度和高亮迁移后位置不准 | 有真实用户数据，且解析规则已经改变 | 按 4.2 节用保存的选中文字重新定位，定位失败的放进"未定位的笔记"，不删除 |
| Readium 的中文排版或定制能力不满足需求 | 选了路线 C，但对标点、竖排等有特殊要求 | 阶段 2 的第 1 步先用多本真实中文书做验证，不满意再改走 D |
| WebView 方案内存占用或首屏速度不理想 | 路线 C 遇到超大章节或图片很多的书 | 验证阶段准备大体积样书，在旧设备上测量打开时间和内存 |
| 自研排版的工作量失控 | 路线 D 想一次覆盖所有 CSS | 只支持常用 CSS 子集，每加一项能力都配一本测试书，按测试书库验收 |
| 重写期间功能缺失 | 新版本上线时漏掉了旧功能 | 以旧版功能做对照清单：目录跳转、进度拖动、字号、夜间模式、书签、高亮加笔记、链接跳转 |
| 放弃旧系统版本的设备 | 最低版本提升到 iOS 15 或更高 | 【待确认：目标最低 iOS 版本】按用户设备分布决定 |

## 附录 A：构建验证记录

以下命令在 Xcode 27.1（Build 27A9275）、iOS 27.1 模拟器 SDK 下执行。

直接构建原项目，因为部署目标失败：

```bash
cd /path/to/EpubBook
xcodebuild -project EpubBook.xcodeproj -scheme EpubBook -sdk iphonesimulator \
  -configuration Debug build CODE_SIGNING_ALLOWED=NO
# error: The iOS Simulator deployment target 'IPHONEOS_DEPLOYMENT_TARGET' is set to 10.2,
#        but the range of supported deployment target versions is 15.0 to 27.1.x.
```

在命令行里临时把部署目标改为 15.0（不修改项目文件），继续失败：

```bash
xcodebuild ... build CODE_SIGNING_ALLOWED=NO IPHONEOS_DEPLOYMENT_TARGET=15.0
# error: Multiple commands produce '.../EpubBook.app/Info.plist'
```

把项目复制到 `/tmp`，从 Copy Bundle Resources 中删掉 `vendors/fmdb/Info.plist` 后，构建成功（`BUILD SUCCEEDED`），共 30 条警告。

## 附录 B：本次调研没有覆盖的内容

- 没有在模拟器或真机上运行 App。第 2 节中标为"代码推断"的问题都没有复现过，修复时建议先写一个能复现的测试。
- 没有测量性能数据（打开时间、翻页耗时、内存占用）。C1 和 M1 的实际影响需要用 Instruments 测量。
- 没有核实 Readium Swift Toolkit 当前版本的最低系统要求和具体 API 名称。
- 只检查了项目自己的代码，没有逐行审查 `vendors/` 中的第三方源码；S3 的结论来自在 SSZipArchive 源码中搜索路径校验逻辑而没有找到。
