# EpubBook

An EPUB and PDF reader for iOS, written in Objective-C.

[简体中文](README.zh-CN.md)

<img src="README_resource/1.png" width="200"> <img src="README_resource/2.png" width="200"> <img src="README_resource/3.png" width="200">

## Features

- EPUB rendering with CoreText, following the book's CSS (font size, color, alignment, indents, image sizes)
- Two-page spreads on wide screens (iPad, landscape, foldables), with continuous paging across chapters
- PDF reading with PDFKit, including outline and two-page spreads
- Bookshelf with import from Files and Wi-Fi transfer
- Day and night modes, adjustable font size, highlights, notes and bookmarks

## Requirements

- iOS 15.0+
- Xcode

## Getting Started

```bash
git clone https://github.com/KingOfSea/EpubBook.git
cd EpubBook
open EpubBook.xcodeproj
```

Run the `EpubBook` scheme. A sample book is bundled with the app.

## Project Structure

| Path | Description |
| --- | --- |
| `EpubBook/` | The iOS app |
| `reader-core/` | Work-in-progress cross-platform reading engine (C++20 with a C API). See [its README](reader-core/README.md). |
| `docs/` | Design notes (Chinese) |

## License

This project is licensed under the [Apache License 2.0](LICENSE).
