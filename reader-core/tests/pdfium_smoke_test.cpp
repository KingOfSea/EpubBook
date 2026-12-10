// SPDX-License-Identifier: Apache-2.0
// PDFium 冒烟测试：确认预编译的 PDFium 能在当前平台加载并完成核心要用的几件事——
// 从内存打开、读页面尺寸、取文字层、栅格化，以及对损坏输入返回错误而不是崩溃。
#include <fpdf_text.h>
#include <fpdfview.h>

#include <cstdint>
#include <cstdio>
#include <string>
#include <vector>

namespace {

int failures = 0;

#define CHECK(cond)                                                                       \
    do {                                                                                  \
        if (!(cond)) {                                                                    \
            std::fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                                   \
        }                                                                                 \
    } while (0)

// 生成一个最小 PDF：一页 200x100pt，左侧一个纯红色方块，右侧 "Hello PDF"（Helvetica 24pt）。
// xref 偏移按实际字节计算，保证是规范的 PDF，不依赖 PDFium 的修复能力。
std::string make_pdf() {
    const std::string content =
        "1 0 0 rg 10 10 30 30 re f\n"
        "0 g BT /F1 24 Tf 50 40 Td (Hello PDF) Tj ET\n";  // 填充色是图形状态，文字前要改回黑色
    std::vector<std::string> objects = {
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 100] "
        "/Resources << /Font << /F1 5 0 R >> >> /Contents 4 0 R >>",
        "<< /Length " + std::to_string(content.size()) + " >>\nstream\n" + content + "endstream",
        "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    };
    std::string pdf = "%PDF-1.4\n";
    std::vector<size_t> offsets;
    for (size_t i = 0; i < objects.size(); ++i) {
        offsets.push_back(pdf.size());
        pdf += std::to_string(i + 1) + " 0 obj\n" + objects[i] + "\nendobj\n";
    }
    size_t xref = pdf.size();
    pdf += "xref\n0 " + std::to_string(objects.size() + 1) + "\n0000000000 65535 f \n";
    for (size_t off : offsets) {
        char line[24];
        std::snprintf(line, sizeof(line), "%010zu 00000 n \n", off);
        pdf += line;
    }
    pdf += "trailer\n<< /Size " + std::to_string(objects.size() + 1) + " /Root 1 0 R >>\n";
    pdf += "startxref\n" + std::to_string(xref) + "\n%%EOF\n";
    return pdf;
}

// BGRA 位图中某个像素
struct Pixel {
    uint8_t b, g, r, a;
};
Pixel pixel_at(FPDF_BITMAP bmp, int x, int y) {
    auto* base = static_cast<const uint8_t*>(FPDFBitmap_GetBuffer(bmp));
    const uint8_t* p = base + y * FPDFBitmap_GetStride(bmp) + x * 4;
    return {p[0], p[1], p[2], p[3]};
}

void test_document(const std::string& pdf) {
    FPDF_DOCUMENT doc = FPDF_LoadMemDocument(pdf.data(), int(pdf.size()), nullptr);
    CHECK(doc != nullptr);
    if (doc == nullptr) {
        std::fprintf(stderr, "FPDF_GetLastError=%lu\n", FPDF_GetLastError());
        return;
    }
    CHECK(FPDF_GetPageCount(doc) == 1);

    FPDF_PAGE page = FPDF_LoadPage(doc, 0);
    CHECK(page != nullptr);
    CHECK(FPDF_GetPageWidthF(page) == 200.0f);
    CHECK(FPDF_GetPageHeightF(page) == 100.0f);

    // 文字层
    FPDF_TEXTPAGE text = FPDFText_LoadPage(page);
    CHECK(text != nullptr);
    CHECK(FPDFText_CountChars(text) == 9);
    std::u16string s;
    for (int i = 0; i < FPDFText_CountChars(text); ++i) {
        s.push_back(char16_t(FPDFText_GetUnicode(text, i)));
    }
    CHECK(s == u"Hello PDF");
    double left = 0, right = 0, bottom = 0, top = 0;
    CHECK(FPDFText_GetCharBox(text, 0, &left, &right, &bottom, &top));
    CHECK(left >= 49.0 && left < 60.0 && bottom >= 39.0 && top < 70.0);  // "H" 在 (50,40) 附近
    FPDFText_ClosePage(text);

    // 栅格化：2 倍分辨率（400x200 像素），白底
    const int w = 400, h = 200;
    FPDF_BITMAP bmp = FPDFBitmap_Create(w, h, 1);
    CHECK(bmp != nullptr);
    FPDFBitmap_FillRect(bmp, 0, 0, w, h, 0xFFFFFFFF);
    FPDF_RenderPageBitmap(bmp, page, 0, 0, w, h, 0, FPDF_ANNOT);
    // 红色方块：PDF 坐标 (10..40, 10..40) → 像素 x 20..80，y（自上而下）120..180
    Pixel red = pixel_at(bmp, 50, 150);
    CHECK(red.r > 240 && red.g < 20 && red.b < 20);
    // 方块之外的空白
    Pixel white = pixel_at(bmp, 5, 5);
    CHECK(white.r == 255 && white.g == 255 && white.b == 255);
    // 文字区域内应该有深色像素（说明内置 Helvetica 替代字体渲染出了字形）
    int dark = 0;
    for (int y = 80; y < 160; ++y)
        for (int x = 100; x < 380; ++x)
            if (pixel_at(bmp, x, y).r < 128) dark++;
    CHECK(dark > 100);
    FPDFBitmap_Destroy(bmp);

    FPDF_ClosePage(page);
    FPDF_CloseDocument(doc);
}

void test_corrupt_input() {
    const char garbage[] = "%PDF-1.4\nthis is not really a pdf";
    FPDF_DOCUMENT doc = FPDF_LoadMemDocument(garbage, int(sizeof(garbage) - 1), nullptr);
    CHECK(doc == nullptr);
    CHECK(FPDF_GetLastError() == FPDF_ERR_FORMAT);

    doc = FPDF_LoadMemDocument("", 0, nullptr);
    CHECK(doc == nullptr);
}

}  // namespace

int main() {
    FPDF_LIBRARY_CONFIG config{};
    config.version = 2;
    FPDF_InitLibraryWithConfig(&config);

    test_document(make_pdf());
    test_corrupt_input();

    FPDF_DestroyLibrary();
    if (failures != 0) {
        std::fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    std::puts("pdfium_smoke_test: all checks passed");
    return 0;
}
