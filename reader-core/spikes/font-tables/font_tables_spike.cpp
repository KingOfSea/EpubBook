// SPDX-License-Identifier: Apache-2.0
// M0 技术验证：iOS/macOS 系统字体能否通过 CTFontCopyTable 交给 HarfBuzz。
//
// 验证内容：
//   1. hb_face_create_for_tables + CTFontCopyTable 能否创建可用的 HarfBuzz 字体；
//   2. HarfBuzz 整形得到的字形编号、步进宽度，与 CoreText 自己的结果是否一致
//      （一致才能保证"核心排版 + 平台用 CTFontDrawGlyphs 绘制"画出来的就是排出来的）；
//   3. 用 PostScript 名能否在平台侧重建同一个字体（rc_font_result.font_key 的可行性）；
//   4. 系统回退字体（CTFontCreateForString）是什么、能否按名重建；
//   5. 字形轮廓导出（hb_font_draw_glyph）是否可用；
//   6. 耗时与表读取的内存开销。
//
// 这是一次性验证程序，不属于核心库。
#include <CoreFoundation/CoreFoundation.h>
#include <CoreText/CoreText.h>
#include <hb.h>

#include <chrono>
#include <cmath>
#include <cstdio>
#include <map>
#include <string>
#include <vector>

namespace {

using Clock = std::chrono::steady_clock;

double ms_since(Clock::time_point t0) {
    return std::chrono::duration<double, std::milli>(Clock::now() - t0).count();
}

std::string cf_to_string(CFStringRef s) {
    if (s == nullptr) return "(null)";
    char buf[512];
    if (CFStringGetCString(s, buf, sizeof(buf), kCFStringEncodingUTF8)) return buf;
    return "(unconvertible)";
}

std::string tag_to_string(hb_tag_t tag) {
    char t[5] = {char(tag >> 24), char(tag >> 16), char(tag >> 8), char(tag), 0};
    return t;
}

// ---------- CTFontCopyTable → HarfBuzz ----------

struct TableStats {
    std::map<std::string, size_t> bytes;  // 表名 → 字节数
    double copy_ms = 0;
};

struct FaceCtx {
    CTFontRef font;
    TableStats* stats;
};

hb_blob_t* reference_table(hb_face_t*, hb_tag_t tag, void* user_data) {
    auto* ctx = static_cast<FaceCtx*>(user_data);
    // 不把 AAT 'trak'（按字号的字距调整）交给 HarfBuzz：CoreText 的 CTLine 默认不应用它，
    // HarfBuzz 会应用且无法用 -trak 关掉；不提供该表才能与平台绘制结果一致。
    if (tag == HB_TAG('t', 'r', 'a', 'k')) {
        return nullptr;
    }
    auto t0 = Clock::now();
    CFDataRef data = CTFontCopyTable(ctx->font, tag, kCTFontTableOptionNoOptions);
    ctx->stats->copy_ms += ms_since(t0);
    if (data == nullptr) {
        return nullptr;  // HarfBuzz 把它当作空表
    }
    auto len = static_cast<unsigned>(CFDataGetLength(data));
    ctx->stats->bytes[tag_to_string(tag)] += len;
    return hb_blob_create(reinterpret_cast<const char*>(CFDataGetBytePtr(data)), len,
                          HB_MEMORY_MODE_READONLY, const_cast<__CFData*>(data),
                          [](void* p) { CFRelease(static_cast<CFDataRef>(p)); });
}

void destroy_face_ctx(void* p) {
    auto* ctx = static_cast<FaceCtx*>(p);
    CFRelease(ctx->font);
    delete ctx;
}

hb_font_t* make_hb_font(CTFontRef font, TableStats* stats) {
    auto* ctx = new FaceCtx{static_cast<CTFontRef>(CFRetain(font)), stats};
    hb_face_t* face = hb_face_create_for_tables(reference_table, ctx, destroy_face_ctx);
    hb_face_set_upem(face, CTFontGetUnitsPerEm(font));  // for_tables 方式下要显式告知
    hb_font_t* hb = hb_font_create(face);
    hb_face_destroy(face);

    // 可变字体（如 PingFang）：把 CoreText 当前实例的轴坐标交给 HarfBuzz，否则用的是默认实例
    std::vector<hb_variation_t> vars;
    if (CFDictionaryRef v = CTFontCopyVariation(font)) {
        CFIndex n = CFDictionaryGetCount(v);
        std::vector<const void*> keys(static_cast<size_t>(n)), vals(static_cast<size_t>(n));
        CFDictionaryGetKeysAndValues(v, keys.data(), vals.data());
        for (CFIndex i = 0; i < n; ++i) {
            long long tag = 0;
            double value = 0;
            CFNumberGetValue(static_cast<CFNumberRef>(keys[size_t(i)]), kCFNumberLongLongType, &tag);
            CFNumberGetValue(static_cast<CFNumberRef>(vals[size_t(i)]), kCFNumberDoubleType, &value);
            vars.push_back({hb_tag_t(tag), float(value)});
        }
        CFRelease(v);
    }
    hb_font_set_variations(hb, vars.data(), unsigned(vars.size()));
    // 字号：AAT 'trak'（按字号调整字距）等依赖 ptem
    hb_font_set_ptem(hb, float(CTFontGetSize(font)));
    std::printf("variations=%zu ptem=%.1f\n", vars.size(), CTFontGetSize(font));
    return hb;
}

// ---------- 用 CoreText 得到参考结果 ----------

struct CTGlyphs {
    std::vector<CGGlyph> glyphs;
    std::vector<double> advances;  // 单位：pt（按 font_size）
};

CTGlyphs coretext_shape(CTFontRef font, const std::u16string& text, CFStringRef lang) {
    CTGlyphs out;
    CFStringRef str = CFStringCreateWithCharacters(
        nullptr, reinterpret_cast<const UniChar*>(text.data()), CFIndex(text.size()));
    const void* keys[] = {kCTFontAttributeName, kCTLanguageAttributeName};
    const void* vals[] = {font, lang};
    CFDictionaryRef attrs = CFDictionaryCreate(nullptr, keys, vals, 2,
                                               &kCFTypeDictionaryKeyCallBacks,
                                               &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef astr = CFAttributedStringCreate(nullptr, str, attrs);
    CTLineRef line = CTLineCreateWithAttributedString(astr);
    CFArrayRef runs = CTLineGetGlyphRuns(line);
    for (CFIndex r = 0; r < CFArrayGetCount(runs); ++r) {
        auto run = static_cast<CTRunRef>(CFArrayGetValueAtIndex(runs, r));
        CFIndex n = CTRunGetGlyphCount(run);
        std::vector<CGGlyph> g(static_cast<size_t>(n));
        std::vector<CGSize> adv(static_cast<size_t>(n));
        CTRunGetGlyphs(run, CFRangeMake(0, n), g.data());
        CTRunGetAdvances(run, CFRangeMake(0, n), adv.data());
        // 只比较实际使用了目标字体的 run（回退字体的 run 另算）
        CFDictionaryRef ra = CTRunGetAttributes(run);
        auto rf = static_cast<CTFontRef>(CFDictionaryGetValue(ra, kCTFontAttributeName));
        CFStringRef a = CTFontCopyPostScriptName(rf);
        CFStringRef b = CTFontCopyPostScriptName(font);
        bool same = CFStringCompare(a, b, 0) == kCFCompareEqualTo;
        CFRelease(a);
        CFRelease(b);
        for (CFIndex i = 0; i < n; ++i) {
            out.glyphs.push_back(same ? g[size_t(i)] : 0xFFFF);
            out.advances.push_back(adv[size_t(i)].width);
        }
    }
    CFRelease(line);
    CFRelease(astr);
    CFRelease(attrs);
    CFRelease(str);
    return out;
}

// ---------- 轮廓导出 ----------

struct OutlineCounter {
    int move = 0, line = 0, quad = 0, cubic = 0, close = 0;
};

hb_draw_funcs_t* make_draw_funcs() {
    hb_draw_funcs_t* f = hb_draw_funcs_create();
    hb_draw_funcs_set_move_to_func(
        f, [](hb_draw_funcs_t*, void* d, hb_draw_state_t*, float, float, void*) {
            static_cast<OutlineCounter*>(d)->move++;
        }, nullptr, nullptr);
    hb_draw_funcs_set_line_to_func(
        f, [](hb_draw_funcs_t*, void* d, hb_draw_state_t*, float, float, void*) {
            static_cast<OutlineCounter*>(d)->line++;
        }, nullptr, nullptr);
    hb_draw_funcs_set_quadratic_to_func(
        f, [](hb_draw_funcs_t*, void* d, hb_draw_state_t*, float, float, float, float, void*) {
            static_cast<OutlineCounter*>(d)->quad++;
        }, nullptr, nullptr);
    hb_draw_funcs_set_cubic_to_func(
        f, [](hb_draw_funcs_t*, void* d, hb_draw_state_t*, float, float, float, float, float,
              float, void*) { static_cast<OutlineCounter*>(d)->cubic++; }, nullptr, nullptr);
    hb_draw_funcs_set_close_path_func(
        f, [](hb_draw_funcs_t*, void* d, hb_draw_state_t*, void*) {
            static_cast<OutlineCounter*>(d)->close++;
        }, nullptr, nullptr);
    hb_draw_funcs_make_immutable(f);
    return f;
}

// ---------- 单个字体的验证 ----------

const char16_t kSample[] =
    u"小王子没有回答。「你好！」他说——“这是一朵玫瑰花，ABC abc 123。”"
    u"《夜航西飞》第1章：fi fl ffi，……";

bool verify_font(CTFontRef font, const char* label, const char* lang) {
    const double size = 18.0;
    CTFontRef sized = CTFontCreateCopyWithAttributes(font, size, nullptr, nullptr);
    std::string ps = cf_to_string(CTFontCopyPostScriptName(sized));
    std::printf("\n=== %s: %s ===\n", label, ps.c_str());

    TableStats stats;
    auto t0 = Clock::now();
    hb_font_t* hb = make_hb_font(sized, &stats);
    // 按字体单位整形，再用浮点换算成 pt：26.6 定点（1/64pt）的精度不够，会产生 0.01pt 级误差
    const int upem = int(CTFontGetUnitsPerEm(sized));
    hb_font_set_scale(hb, upem, upem);
    const double to_pt = size / upem;
    double create_ms = ms_since(t0);

    hb_face_t* face = hb_font_get_face(hb);
    unsigned glyph_count = hb_face_get_glyph_count(face);
    std::printf("upem=%u  glyphs=%u (CoreText: %ld)\n", hb_face_get_upem(face), glyph_count,
                long(CTFontGetGlyphCount(sized)));
    bool ok = glyph_count == unsigned(CTFontGetGlyphCount(sized)) && glyph_count > 0;

    // 首次整形（冷启动：会触发 cmap/GSUB/GPOS/hmtx 等表的读取）
    std::u16string text(kSample);
    hb_buffer_t* buf = hb_buffer_create();
    t0 = Clock::now();
    hb_buffer_add_utf16(buf, reinterpret_cast<const uint16_t*>(text.data()), int(text.size()), 0,
                        int(text.size()));
    hb_buffer_set_direction(buf, HB_DIRECTION_LTR);
    hb_buffer_set_script(buf, HB_SCRIPT_HAN);
    hb_buffer_set_language(buf, hb_language_from_string(lang, -1));
    hb_shape(hb, buf, nullptr, 0);
    double first_shape_ms = ms_since(t0);

    unsigned n = 0;
    hb_glyph_info_t* info = hb_buffer_get_glyph_infos(buf, &n);
    hb_glyph_position_t* pos = hb_buffer_get_glyph_positions(buf, &n);

    CFStringRef cflang = CFStringCreateWithCString(nullptr, lang, kCFStringEncodingUTF8);
    CTGlyphs ct = coretext_shape(sized, text, cflang);
    CFRelease(cflang);
    int compared = 0, glyph_mismatch = 0, adv_mismatch = 0, notdef = 0;
    if (ct.glyphs.size() != n) {
        std::printf("glyph count differs: hb=%u ct=%zu (ligatures/fallback)\n", n,
                    ct.glyphs.size());
    }
    for (unsigned i = 0; i < n && i < ct.glyphs.size(); ++i) {
        if (ct.glyphs[i] == 0xFFFF) continue;  // CoreText 用了回退字体（本字体缺字）
        if (info[i].codepoint == 0) notdef++;
        compared++;
        if (info[i].codepoint != ct.glyphs[i]) {
            glyph_mismatch++;
            if (glyph_mismatch <= 5)
                std::printf("  glyph[%u] hb=%u ct=%u\n", i, info[i].codepoint, ct.glyphs[i]);
        }
        double hb_adv = pos[i].x_advance * to_pt;
        if (std::fabs(hb_adv - ct.advances[i]) > 0.01) {
            adv_mismatch++;
            if (adv_mismatch <= 5)
                std::printf("  advance[%u] hb=%.3f ct=%.3f\n", i, hb_adv, ct.advances[i]);
        }
    }
    std::printf("compared=%d glyph_mismatch=%d advance_mismatch=%d notdef=%d\n", compared,
                glyph_mismatch, adv_mismatch, notdef);
    ok = ok && compared > 0 && glyph_mismatch == 0 && adv_mismatch == 0 && notdef == 0;

    // 轮廓探测用的字形：在复用 buffer 之前取出（之后 info 指针失效）
    hb_codepoint_t probe = 0;
    for (unsigned i = 0; i < n && probe == 0; ++i) probe = info[i].codepoint;

    // 大段文字整形耗时（约 1 万字，热缓存）
    std::u16string big;
    while (big.size() < 10000) big += text;
    t0 = Clock::now();
    const int kRounds = 5;
    for (int r = 0; r < kRounds; ++r) {
        hb_buffer_clear_contents(buf);
        hb_buffer_add_utf16(buf, reinterpret_cast<const uint16_t*>(big.data()), int(big.size()),
                            0, int(big.size()));
        hb_buffer_set_language(buf, hb_language_from_string(lang, -1));
        hb_buffer_guess_segment_properties(buf);
        hb_shape(hb, buf, nullptr, 0);
    }
    double big_ms = ms_since(t0) / kRounds;

    // 轮廓导出
    OutlineCounter oc;
    hb_draw_funcs_t* df = make_draw_funcs();
    hb_font_draw_glyph(hb, probe, df, &oc);
    hb_draw_funcs_destroy(df);
    std::printf("outline of first glyph: move=%d line=%d quad=%d cubic=%d close=%d\n", oc.move,
                oc.line, oc.quad, oc.cubic, oc.close);
    std::printf("NOTE outline export via HarfBuzz: %s\n", oc.move > 0 ? "available" : "NOT available");

    // font_key 往返：用 PostScript 名重建字体，字形编号必须一致
    CFStringRef psname = CTFontCopyPostScriptName(sized);
    CTFontRef rebuilt = CTFontCreateWithName(psname, size, nullptr);
    CFStringRef rebuilt_ps = CTFontCopyPostScriptName(rebuilt);
    bool same_ps = CFStringCompare(psname, rebuilt_ps, 0) == kCFCompareEqualTo;
    UniChar ch[] = {0x738B, 0x5B50};  // 王子
    CGGlyph g1[2], g2[2];
    CTFontGetGlyphsForCharacters(sized, ch, g1, 2);
    CTFontGetGlyphsForCharacters(rebuilt, ch, g2, 2);
    bool roundtrip = same_ps && g1[0] == g2[0] && g1[1] == g2[1] &&
                     CTFontGetGlyphCount(sized) == CTFontGetGlyphCount(rebuilt);
    std::printf("NOTE font_key round-trip by PostScript name: %s (rebuilt=%s)\n",
                roundtrip ? "OK" : "FAILED", cf_to_string(rebuilt_ps).c_str());
    CFRelease(rebuilt_ps);
    CFRelease(rebuilt);
    CFRelease(psname);

    size_t total = 0;
    std::printf("tables read:");
    for (auto& [tag, bytes] : stats.bytes) {
        std::printf(" %s=%zuK", tag.c_str(), bytes / 1024);
        total += bytes;
    }
    std::printf("\ntiming: create=%.2fms first_shape=%.2fms (table copy %.2fms) "
                "shape_10k_chars=%.2fms; table bytes=%.1fMB\n",
                create_ms, first_shape_ms, stats.copy_ms, big_ms, total / 1048576.0);

    hb_buffer_destroy(buf);
    hb_font_destroy(hb);
    CFRelease(sized);
    std::printf("RESULT %s: %s\n", ps.c_str(), ok ? "PASS" : "FAIL");
    return ok;
}

}  // namespace

int main() {
    std::printf("HarfBuzz %s\n", hb_version_string());
    int failures = 0;

    // 1. 按名字取常见中文字体（有的字体在 iOS 上不存在，CoreText 会给替代字体，打印出来即可）
    struct { const char* name; const char* lang; } fonts[] = {
        {"PingFangSC-Regular", "zh-Hans"}, {"PingFangSC-Semibold", "zh-Hans"},
        {"PingFangTC-Regular", "zh-Hant"}, {"STSongti-SC-Regular", "zh-Hans"},
        {"Helvetica", "en"}};
    for (auto& fi : fonts) {
        CFStringRef n = CFStringCreateWithCString(nullptr, fi.name, kCFStringEncodingUTF8);
        CTFontRef f = CTFontCreateWithName(n, 18, nullptr);
        CFRelease(n);
        if (!verify_font(f, fi.name, fi.lang)) failures++;
        CFRelease(f);
    }

    // 2. 系统 UI 字体对中文的回退结果（就是 App 默认会用到的字体）
    CTFontRef ui = CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 18, nullptr);
    CFStringRef zh = CFSTR("小王子");
    CTFontRef fallback = CTFontCreateForString(ui, zh, CFRangeMake(0, 3));
    // 隐藏的系统 UI 字体（.PingFangUIText…）：CoreText 会对它自动应用字距、比例标点，
    // 且不能按名重建。预期不一致，只做记录；平台字体提供方应改用正式命名的字体。
    bool ui_ok = verify_font(fallback, "system fallback for Chinese (informational)", "zh-Hans");
    std::printf("NOTE hidden UI font consistent with HarfBuzz: %s (expected: no)\n", ui_ok ? "yes" : "no");
    CFRelease(fallback);
    CFRelease(ui);

    std::printf("\n%d font(s) failed\n", failures);
    return failures == 0 ? 0 : 1;
}
