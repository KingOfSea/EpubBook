// SPDX-License-Identifier: Apache-2.0
// 体积测量专用：调用核心将会用到的各依赖功能，让链接器保留相应代码，
// 从而测出「核心 + 静态链接的依赖」在最终产物里大约占多少字节。
// 只在 -DRC_SIZE_PROBE=ON 时编进 libreadercore（见 scripts/measure-size.sh），正式产物不包含。
//
// 覆盖的功能（与方案 B 第 4 节一致）：
//   minizip-ng + zlib —— 从内存流读取 ZIP 条目（stored + deflate）
//   pugixml          —— 解析 XML、遍历节点和属性
//   HarfBuzz         —— 按表读取字体、可变字体轴、整形、导出字形轮廓、字形范围
//   lexbor           —— HTML 解析、取文本、样式表解析、选择器匹配、按名称查编码并解码
//   SQLite           —— 建表、事务、参数绑定、JSON 函数
//   ICU              —— 断行、字形簇、选词、双向文字、NFKC_Casefold、字符属性（含裁剪后的数据）
#include "rc/rc.h"

#include <hb-ot.h>
#include <hb.h>
#include <mz.h>
#include <mz_strm.h>
#include <mz_strm_mem.h>
#include <mz_zip.h>
#include <mz_zip_rw.h>
#include <lexbor/css/css.h>
#include <lexbor/encoding/encoding.h>
#include <lexbor/html/html.h>
#include <lexbor/selectors/selectors.h>
#include <pugixml.hpp>
#include <sqlite3.h>
#include <unicode/brkiter.h>
#include <unicode/normalizer2.h>
#include <unicode/ubidi.h>
#include <unicode/uchar.h>
#include <unicode/unistr.h>
#include <unicode/uscript.h>

#include <cstddef>
#include <cstdint>
#include <string>

namespace {

struct TableSource {
    const char* data;
    size_t len;
};

hb_blob_t* reference_table(hb_face_t*, hb_tag_t, void* user_data) {
    auto* src = static_cast<TableSource*>(user_data);
    return hb_blob_create(src->data, unsigned(src->len), HB_MEMORY_MODE_READONLY, nullptr, nullptr);
}

void on_move(hb_draw_funcs_t*, void* d, hb_draw_state_t*, float x, float y, void*) {
    *static_cast<float*>(d) += x + y;
}
void on_line(hb_draw_funcs_t*, void* d, hb_draw_state_t*, float x, float y, void*) {
    *static_cast<float*>(d) += x - y;
}
void on_quad(hb_draw_funcs_t*, void* d, hb_draw_state_t*, float, float, float x, float y, void*) {
    *static_cast<float*>(d) += x * y;
}
void on_cubic(hb_draw_funcs_t*, void* d, hb_draw_state_t*, float, float, float, float, float x,
              float y, void*) {
    *static_cast<float*>(d) += x / (y + 1);
}

int64_t probe_xml(const char* data, size_t len) {
    pugi::xml_document doc;
    if (!doc.load_buffer(data, len)) return -1;
    int64_t n = 0;
    struct Walker : pugi::xml_tree_walker {
        int64_t* n;
        bool for_each(pugi::xml_node& node) override {
            for (pugi::xml_attribute a : node.attributes()) *n += std::string(a.value()).size();
            *n += std::string(node.name()).size();
            return true;
        }
    } walker;
    walker.n = &n;
    doc.traverse(walker);
    return n;
}

int64_t probe_shape(const char* font, size_t font_len, const char* text, size_t text_len) {
    TableSource src{font, font_len};
    hb_face_t* face = hb_face_create_for_tables(reference_table, &src, nullptr);
    hb_face_set_upem(face, 1000);
    hb_font_t* hb = hb_font_create(face);
    hb_variation_t wght{HB_TAG('w', 'g', 'h', 't'), 400};
    hb_font_set_variations(hb, &wght, 1);
    hb_font_set_scale(hb, 1000, 1000);

    hb_buffer_t* buf = hb_buffer_create();
    hb_buffer_add_utf8(buf, text, int(text_len), 0, int(text_len));
    hb_buffer_set_language(buf, hb_language_from_string("zh-Hans", -1));
    hb_buffer_guess_segment_properties(buf);
    hb_shape(hb, buf, nullptr, 0);

    unsigned n = 0;
    hb_glyph_info_t* info = hb_buffer_get_glyph_infos(buf, &n);
    hb_glyph_position_t* pos = hb_buffer_get_glyph_positions(buf, &n);
    int64_t sum = 0;
    float outline = 0;
    hb_draw_funcs_t* df = hb_draw_funcs_create();
    hb_draw_funcs_set_move_to_func(df, on_move, nullptr, nullptr);
    hb_draw_funcs_set_line_to_func(df, on_line, nullptr, nullptr);
    hb_draw_funcs_set_quadratic_to_func(df, on_quad, nullptr, nullptr);
    hb_draw_funcs_set_cubic_to_func(df, on_cubic, nullptr, nullptr);
    for (unsigned i = 0; i < n; ++i) {
        sum += pos[i].x_advance + info[i].cluster;
        hb_font_draw_glyph(hb, info[i].codepoint, df, &outline);
        hb_glyph_extents_t ext;
        if (hb_font_get_glyph_extents(hb, info[i].codepoint, &ext)) sum += ext.width;
    }
    sum += hb_ot_layout_has_substitution(face) + int64_t(outline);
    hb_draw_funcs_destroy(df);
    hb_buffer_destroy(buf);
    hb_font_destroy(hb);
    hb_face_destroy(face);
    return sum;
}

lxb_status_t on_match(lxb_dom_node_t* node, lxb_css_selector_specificity_t spec, void* ctx) {
    *static_cast<int64_t*>(ctx) += int64_t(node->local_name) + int64_t(spec);
    return LXB_STATUS_OK;
}

int64_t probe_html(const char* data, size_t len) {
    auto* bytes = reinterpret_cast<const lxb_char_t*>(data);
    int64_t n = 0;

    // TXT 导入：按名称查编码（会引用全部编码表）后解码
    const lxb_encoding_data_t* enc = lxb_encoding_data_by_name(bytes, len < 16 ? len : 16);
    if (enc == nullptr) enc = lxb_encoding_data(LXB_ENCODING_GB18030);
    lxb_codepoint_t cps[256];
    lxb_encoding_decode_t dec;
    if (lxb_encoding_decode_init(&dec, enc, cps, 256) == LXB_STATUS_OK) {
        const lxb_char_t* p = bytes;
        enc->decode(&dec, &p, bytes + len);
        lxb_encoding_decode_finish(&dec);
        n += int64_t(lxb_encoding_decode_buf_used(&dec));
    }

    lxb_html_document_t* doc = lxb_html_document_create();
    if (lxb_html_document_parse(doc, bytes, len) == LXB_STATUS_OK) {
        lxb_dom_node_t* root = lxb_dom_interface_node(doc);
        size_t text_len = 0;
        lxb_char_t* text = lxb_dom_node_text_content(root, &text_len);
        n += int64_t(text_len);
        if (text) lxb_dom_document_destroy_text(root->owner_document, text);

        lxb_css_memory_t* memory = lxb_css_memory_create();
        lxb_css_memory_init(memory, 128);
        lxb_css_parser_t* parser = lxb_css_parser_create();
        lxb_css_parser_init(parser, nullptr);
        lxb_css_parser_memory_set(parser, memory);
        lxb_css_selectors_t* css_selectors = lxb_css_selectors_create();
        lxb_css_selectors_init(css_selectors);
        lxb_css_parser_selectors_set(parser, css_selectors);

        lxb_css_stylesheet_t* sst = lxb_css_stylesheet_create(memory);
        if (lxb_css_stylesheet_parse(sst, parser, bytes, len) == LXB_STATUS_OK && sst->root) {
            n += int64_t(sst->root->type);
        }
        lxb_selectors_t* selectors = lxb_selectors_create();
        lxb_selectors_init(selectors);
        lxb_css_selector_list_t* list = lxb_css_selectors_parse(parser, bytes, len);
        if (list != nullptr) lxb_selectors_find(selectors, root, list, on_match, &n);

        lxb_selectors_destroy(selectors, true);
        lxb_css_stylesheet_destroy(sst, false);
        lxb_css_parser_destroy(parser, true);
        lxb_css_selectors_destroy(css_selectors, true);
        lxb_css_memory_destroy(memory, true);
    }
    lxb_html_document_destroy(doc);
    return n;
}

int64_t probe_store(const char* data, size_t len) {
    sqlite3* db = nullptr;
    if (sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) !=
        SQLITE_OK) {
        sqlite3_close(db);
        return -1;
    }
    sqlite3_exec(db,
                 "BEGIN;"
                 "CREATE TABLE IF NOT EXISTS highlight (id INTEGER PRIMARY KEY, locator TEXT "
                 "CHECK (json_valid(locator)));",
                 nullptr, nullptr, nullptr);
    int64_t n = 0;
    sqlite3_stmt* st = nullptr;
    if (sqlite3_prepare_v2(db, "INSERT INTO highlight (locator) VALUES (json_object('t', ?))", -1,
                           &st, nullptr) == SQLITE_OK) {
        sqlite3_bind_text(st, 1, data, int(len), SQLITE_STATIC);
        sqlite3_step(st);
        sqlite3_finalize(st);
    }
    if (sqlite3_prepare_v2(db, "SELECT length(json_extract(locator, '$.t')) FROM highlight", -1,
                           &st, nullptr) == SQLITE_OK) {
        while (sqlite3_step(st) == SQLITE_ROW) n += sqlite3_column_int64(st, 0);
        sqlite3_finalize(st);
    }
    sqlite3_exec(db, "COMMIT", nullptr, nullptr, nullptr);
    sqlite3_close(db);
    return n;
}

int64_t probe_text(const char* data, size_t len) {
    icu::UnicodeString text = icu::UnicodeString::fromUTF8(icu::StringPiece(data, int32_t(len)));
    int64_t n = 0;
    UErrorCode err = U_ZERO_ERROR;
    icu::BreakIterator* its[] = {
        icu::BreakIterator::createLineInstance(icu::Locale("zh@lb=strict"), err),
        icu::BreakIterator::createCharacterInstance(icu::Locale::getRoot(), err),
        icu::BreakIterator::createWordInstance(icu::Locale::getRoot(), err),
    };
    for (icu::BreakIterator* bi : its) {
        if (bi == nullptr) continue;
        bi->setText(text);
        for (int32_t p = bi->first(); p != icu::BreakIterator::DONE; p = bi->next()) n += p;
        delete bi;
    }

    err = U_ZERO_ERROR;
    UBiDi* bidi = ubidi_open();
    ubidi_setPara(bidi, text.getBuffer(), text.length(), UBIDI_DEFAULT_LTR, nullptr, &err);
    int32_t runs = ubidi_countRuns(bidi, &err);
    for (int32_t i = 0; i < runs; ++i) {
        int32_t start = 0, length = 0;
        n += ubidi_getVisualRun(bidi, i, &start, &length) + length;
    }
    ubidi_close(bidi);

    err = U_ZERO_ERROR;
    const icu::Normalizer2* fold = icu::Normalizer2::getNFKCCasefoldInstance(err);
    if (fold != nullptr) n += fold->normalize(text, err).length();
    const icu::Normalizer2* nfc = icu::Normalizer2::getNFCInstance(err);
    if (nfc != nullptr) n += nfc->normalize(text, err).length();

    for (int32_t i = 0; i < text.length(); ++i) {
        UChar32 c = text.char32At(i);
        n += u_getIntPropertyValue(c, UCHAR_VERTICAL_ORIENTATION) +
             u_getIntPropertyValue(c, UCHAR_LINE_BREAK) +
             u_getIntPropertyValue(c, UCHAR_EAST_ASIAN_WIDTH) + u_hasBinaryProperty(c, UCHAR_EMOJI) +
             uscript_getScript(c, &err);
    }
    return n;
}

}  // namespace

extern "C" RC_API int64_t rc_size_probe(const char* zip, size_t zip_len, const char* font,
                                        size_t font_len) {
    void* mem = mz_stream_mem_create();
    mz_stream_mem_set_buffer(mem, const_cast<char*>(zip), int32_t(zip_len));
    mz_stream_open(mem, nullptr, MZ_OPEN_MODE_READ);
    void* reader = mz_zip_reader_create();
    int64_t total = 0;
    if (mz_zip_reader_open(reader, mem) == MZ_OK) {
        for (int32_t err = mz_zip_reader_goto_first_entry(reader); err == MZ_OK;
             err = mz_zip_reader_goto_next_entry(reader)) {
            int32_t len = mz_zip_reader_entry_save_buffer_length(reader);
            if (len <= 0) continue;
            std::string data(size_t(len), '\0');
            if (mz_zip_reader_entry_save_buffer(reader, data.data(), len) != MZ_OK) continue;
            total += probe_xml(data.data(), data.size());
            total += probe_shape(font, font_len, data.data(), data.size());
            total += probe_html(data.data(), data.size());
            total += probe_store(data.data(), data.size());
            total += probe_text(data.data(), data.size());
        }
        mz_zip_reader_close(reader);
    }
    mz_zip_reader_delete(&reader);
    mz_stream_mem_delete(&mem);
    return total;
}
