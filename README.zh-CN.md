# EpubBook

用 Objective-C 编写的 iOS EPUB / PDF 阅读器。

[English](README.md)

<img src="README_resource/1.png" width="200"> <img src="README_resource/2.png" width="200"> <img src="README_resource/3.png" width="200">

## 功能

- 用 CoreText 排版 EPUB，遵循书里的 CSS（字号、颜色、对齐、缩进、图片尺寸）
- 宽屏（iPad、横屏、折叠屏）左右两页显示，章节之间连续翻页
- 用 PDFKit 阅读 PDF，支持目录和左右两页
- 书架，支持从「文件」导入和 Wi-Fi 传书
- 日间 / 夜间模式、字号调节、划线、想法和书签

## 环境要求

- iOS 15.0+
- Xcode

## 快速开始

```bash
git clone https://github.com/KingOfSea/EpubBook.git
cd EpubBook
open EpubBook.xcodeproj
```

运行 `EpubBook` scheme，App 内置了一本示例书。

## 目录结构

| 路径 | 说明 |
| --- | --- |
| `EpubBook/` | iOS App |
| `reader-core/` | 开发中的跨平台阅读引擎（C++20，对外提供 C 接口），见[它的 README](reader-core/README.md) |
| `docs/` | 设计文档 |

## 许可证

本项目采用 [Apache License 2.0](LICENSE) 许可证。
