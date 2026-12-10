// SPDX-License-Identifier: Apache-2.0
// 第三方依赖冒烟测试：确认依赖能在当前工具链、triplet 下编译链接，
// 并且核心要用到的那部分能力可用。
//   pugixml    —— 带命名空间前缀的 OPF 解析；不展开 DTD 实体
//   minizip-ng —— 完全在内存中写入、读取 ZIP（stored + deflate），书不解压到磁盘
//   HarfBuzz   —— 版本、按字体单位设置 scale（字体验证的约束 2）
//   SQLite     —— 内存库、事务、参数绑定、JSON 函数（Locator 存成 JSON）；确认关闭了加载扩展
//   lexbor     —— 容错解析不规范的 XHTML、取文本、CSS 选择器、样式表解析、GBK 解码
//   ICU        —— 用裁剪后的数据完成：中日文和泰文断行、字形簇、选词、NFKC_Casefold、
//                 双向文字、竖排方向属性；确认被裁掉的功能会明确报错而不是崩溃
#include <hb.h>
#include <lexbor/css/css.h>
#include <lexbor/encoding/encoding.h>
#include <lexbor/html/html.h>
#include <lexbor/selectors/selectors.h>
#include <mz.h>
#include <mz_strm.h>
#include <mz_strm_mem.h>
#include <mz_zip.h>
#include <mz_zip_rw.h>
#include <pugixml.hpp>
#include <sqlite3.h>
#include <unicode/brkiter.h>
#include <unicode/normalizer2.h>
#include <unicode/ubidi.h>
#include <unicode/uchar.h>
#include <unicode/unistr.h>
#include <unicode/uversion.h>

#include <cstdint>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <memory>
#include <string>
#include <vector>

namespace {

int failures = 0;

#define CHECK(cond)                                                                     \
    do {                                                                                \
        if (!(cond)) {                                                                  \
            std::fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__, __LINE__, #cond); \
            failures++;                                                                 \
        }                                                                               \
    } while (0)

void test_pugixml() {
    const char* opf =
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        "<!DOCTYPE package [<!ENTITY xxe SYSTEM \"file:///etc/passwd\">]>"
        "<package xmlns=\"http://www.idpf.org/2007/opf\" version=\"3.0\">"
        "<metadata xmlns:dc=\"http://purl.org/dc/elements/1.1/\">"
        "<dc:title>小王子</dc:title><dc:creator>&xxe;</dc:creator>"
        "</metadata></package>";
    pugi::xml_document doc;
    pugi::xml_parse_result r = doc.load_string(opf);
    CHECK(r);
    CHECK(std::strcmp(doc.child("package").child("metadata").child_value("dc:title"), "小王子") == 0);
    // pugixml 不支持 DTD 实体展开：外部实体不会被读取（XXE 安全）
    std::string creator = doc.child("package").child("metadata").child_value("dc:creator");
    CHECK(creator.find("root") == std::string::npos);
}

struct ZipEntry {
    const char* name;
    std::string data;
    uint16_t method;
};

std::vector<uint8_t> write_zip(const std::vector<ZipEntry>& entries) {
    void* mem = mz_stream_mem_create();
    mz_stream_mem_set_grow_size(mem, 64 * 1024);
    mz_stream_open(mem, nullptr, MZ_OPEN_MODE_CREATE);

    void* writer = mz_zip_writer_create();
    CHECK(mz_zip_writer_open(writer, mem, 0) == MZ_OK);
    for (const ZipEntry& e : entries) {
        mz_zip_file info{};
        info.filename = e.name;
        info.compression_method = e.method;
        info.modified_date = std::time(nullptr);
        info.flag = MZ_ZIP_FLAG_UTF8;
        mz_zip_writer_set_compress_method(writer, e.method);
        CHECK(mz_zip_writer_add_buffer(writer, const_cast<char*>(e.data.data()),
                                       int32_t(e.data.size()), &info) == MZ_OK);
    }
    CHECK(mz_zip_writer_close(writer) == MZ_OK);
    mz_zip_writer_delete(&writer);

    const void* buf = nullptr;
    mz_stream_mem_get_buffer(mem, &buf);
    int32_t len = 0;
    mz_stream_mem_get_buffer_length(mem, &len);
    std::vector<uint8_t> out(static_cast<const uint8_t*>(buf), static_cast<const uint8_t*>(buf) + len);
    mz_stream_mem_delete(&mem);
    return out;
}

void test_minizip() {
    std::string chapter;
    for (int i = 0; i < 2000; ++i) chapter += "<p>小王子没有回答。</p>\n";
    std::vector<ZipEntry> entries = {
        {"mimetype", "application/epub+zip", MZ_COMPRESS_METHOD_STORE},
        {"OEBPS/chapter1.xhtml", chapter, MZ_COMPRESS_METHOD_DEFLATE},
    };
    std::vector<uint8_t> zip = write_zip(entries);
    CHECK(!zip.empty());
    CHECK(zip.size() < chapter.size());  // deflate 确实压缩了

    // 从内存读取：模拟平台通过 rc_stream 提供整本书的字节
    void* mem = mz_stream_mem_create();
    mz_stream_mem_set_buffer(mem, zip.data(), int32_t(zip.size()));
    mz_stream_open(mem, nullptr, MZ_OPEN_MODE_READ);
    void* reader = mz_zip_reader_create();
    CHECK(mz_zip_reader_open(reader, mem) == MZ_OK);

    int count = 0;
    for (int32_t err = mz_zip_reader_goto_first_entry(reader); err == MZ_OK;
         err = mz_zip_reader_goto_next_entry(reader)) {
        mz_zip_file* info = nullptr;
        CHECK(mz_zip_reader_entry_get_info(reader, &info) == MZ_OK);
        const ZipEntry& expect = entries[size_t(count)];
        CHECK(std::strcmp(info->filename, expect.name) == 0);
        CHECK(info->compression_method == expect.method);
        int32_t len = mz_zip_reader_entry_save_buffer_length(reader);
        CHECK(len == int32_t(expect.data.size()));
        std::string data(size_t(len), '\0');
        CHECK(mz_zip_reader_entry_save_buffer(reader, data.data(), len) == MZ_OK);
        CHECK(data == expect.data);
        count++;
    }
    CHECK(count == 2);
    mz_zip_reader_close(reader);
    mz_zip_reader_delete(&reader);
    mz_stream_mem_delete(&mem);
}

void test_harfbuzz() {
    CHECK(hb_version_atleast(15, 0, 0));
    // 空字体也必须能完成整形（缺字时得到 .notdef），不能崩溃
    hb_face_t* face = hb_face_create(hb_blob_get_empty(), 0);
    hb_font_t* font = hb_font_create(face);
    unsigned upem = hb_face_get_upem(face);
    hb_font_set_scale(font, int(upem), int(upem));
    hb_buffer_t* buf = hb_buffer_create();
    hb_buffer_add_utf8(buf, "小王子", -1, 0, -1);
    hb_buffer_guess_segment_properties(buf);
    CHECK(hb_buffer_get_script(buf) == HB_SCRIPT_HAN);
    hb_shape(font, buf, nullptr, 0);
    CHECK(hb_buffer_get_length(buf) == 3);
    hb_buffer_destroy(buf);
    hb_font_destroy(font);
    hb_face_destroy(face);
}

int sqlite_exec(sqlite3* db, const char* sql) {
    char* err = nullptr;
    int rc = sqlite3_exec(db, sql, nullptr, nullptr, &err);
    if (rc != SQLITE_OK) {
        std::fprintf(stderr, "sqlite: %s\n  in: %s\n", err ? err : "?", sql);
        sqlite3_free(err);
    }
    return rc;
}

void test_sqlite() {
    CHECK(sqlite3_libversion_number() >= 3054000);
    CHECK(sqlite3_threadsafe() != 0);
    CHECK(sqlite3_compileoption_used("OMIT_LOAD_EXTENSION") == 1);

    sqlite3* db = nullptr;
    CHECK(sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nullptr) ==
          SQLITE_OK);
    if (db == nullptr) return;

    // 表结构是方案 4.13 节的简化版，只验证要用到的 SQL 能力
    CHECK(sqlite_exec(db,
                      "PRAGMA foreign_keys = ON;"
                      "CREATE TABLE book (id INTEGER PRIMARY KEY, file_hash TEXT UNIQUE NOT NULL,"
                      "                   title TEXT);"
                      "CREATE TABLE highlight (id INTEGER PRIMARY KEY,"
                      "  book_id INTEGER NOT NULL REFERENCES book(id) ON DELETE CASCADE,"
                      "  locator TEXT NOT NULL CHECK (json_valid(locator)), note TEXT);") ==
          SQLITE_OK);

    CHECK(sqlite_exec(db, "BEGIN") == SQLITE_OK);
    CHECK(sqlite_exec(db, "INSERT INTO book (file_hash, title) VALUES ('sha256:abc', '小王子')") ==
          SQLITE_OK);
    sqlite3_int64 book_id = sqlite3_last_insert_rowid(db);

    sqlite3_stmt* ins = nullptr;
    CHECK(sqlite3_prepare_v2(db, "INSERT INTO highlight (book_id, locator, note) VALUES (?, ?, ?)",
                             -1, &ins, nullptr) == SQLITE_OK);
    const char* locators[] = {
        R"({"href":"OEBPS/chapter1.xhtml","progression":0.25,"text":{"highlight":"小王子"}})",
        R"({"href":"OEBPS/chapter2.xhtml","progression":0.5})",
    };
    for (const char* loc : locators) {
        sqlite3_bind_int64(ins, 1, book_id);
        sqlite3_bind_text(ins, 2, loc, -1, SQLITE_STATIC);
        sqlite3_bind_text(ins, 3, "笔记", -1, SQLITE_STATIC);
        CHECK(sqlite3_step(ins) == SQLITE_DONE);
        sqlite3_reset(ins);
    }
    sqlite3_finalize(ins);
    CHECK(sqlite_exec(db, "COMMIT") == SQLITE_OK);

    // 非法 JSON 被 CHECK 约束拒绝
    CHECK(sqlite3_exec(db, "INSERT INTO highlight (book_id, locator) VALUES (1, '{broken')", nullptr,
                       nullptr, nullptr) == SQLITE_CONSTRAINT);

    sqlite3_stmt* q = nullptr;
    CHECK(sqlite3_prepare_v2(db,
                             "SELECT json_extract(locator, '$.text.highlight') FROM highlight "
                             "WHERE json_extract(locator, '$.href') = ?",
                             -1, &q, nullptr) == SQLITE_OK);
    sqlite3_bind_text(q, 1, "OEBPS/chapter1.xhtml", -1, SQLITE_STATIC);
    CHECK(sqlite3_step(q) == SQLITE_ROW);
    const unsigned char* text = sqlite3_column_text(q, 0);
    CHECK(text != nullptr && std::strcmp(reinterpret_cast<const char*>(text), "小王子") == 0);
    CHECK(sqlite3_step(q) == SQLITE_DONE);
    sqlite3_finalize(q);

    // 外键级联删除
    CHECK(sqlite_exec(db, "DELETE FROM book") == SQLITE_OK);
    sqlite3_stmt* c = nullptr;
    CHECK(sqlite3_prepare_v2(db, "SELECT count(*) FROM highlight", -1, &c, nullptr) == SQLITE_OK);
    CHECK(sqlite3_step(c) == SQLITE_ROW && sqlite3_column_int(c, 0) == 0);
    sqlite3_finalize(c);

    CHECK(sqlite3_close(db) == SQLITE_OK);
}

lxb_status_t count_match(lxb_dom_node_t*, lxb_css_selector_specificity_t, void* ctx) {
    ++*static_cast<int*>(ctx);
    return LXB_STATUS_OK;
}

std::string node_text(lxb_dom_node_t* node) {
    size_t len = 0;
    lxb_char_t* t = lxb_dom_node_text_content(node, &len);
    std::string out = t ? std::string(reinterpret_cast<const char*>(t), len) : std::string();
    if (t) lxb_dom_document_destroy_text(node->owner_document, t);
    return out;
}

void test_lexbor_html_and_selectors() {
    // 真实书里常见的不规范写法：p 不闭合、b 跨越 p 的结束标签、多余的 </div>
    const std::string xhtml =
        "<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
        "<html xmlns=\"http://www.w3.org/1999/xhtml\"><head><title>第一章</title></head>"
        "<body><section class=\"chapter\"><p class=\"first\">第一段<p>第二段<b>粗体</p>"
        "<p class=\"note\">注释</p></div></section></body></html>";

    lxb_html_document_t* doc = lxb_html_document_create();
    CHECK(doc != nullptr);
    if (doc == nullptr) return;
    CHECK(lxb_html_document_parse(doc, reinterpret_cast<const lxb_char_t*>(xhtml.data()),
                                  xhtml.size()) == LXB_STATUS_OK);

    lxb_dom_node_t* root = lxb_dom_interface_node(doc);
    // 解析出的选择器列表都分配在 memory 里，由调用方持有、最后一起释放。
    // 不能对单个列表调用 lxb_css_selector_list_destroy_memory：它会清掉解析器共用的内存，
    // 下一次解析就会访问空指针（实测崩溃）。
    lxb_css_memory_t* memory = lxb_css_memory_create();
    CHECK(lxb_css_memory_init(memory, 128) == LXB_STATUS_OK);
    lxb_css_parser_t* parser = lxb_css_parser_create();
    CHECK(lxb_css_parser_init(parser, nullptr) == LXB_STATUS_OK);
    lxb_css_parser_memory_set(parser, memory);
    lxb_css_selectors_t* css_selectors = lxb_css_selectors_create();
    CHECK(lxb_css_selectors_init(css_selectors) == LXB_STATUS_OK);
    lxb_css_parser_selectors_set(parser, css_selectors);
    lxb_selectors_t* selectors = lxb_selectors_create();
    CHECK(lxb_selectors_init(selectors) == LXB_STATUS_OK);

    struct Case {
        const char* selector;
        int expect;
    } cases[] = {
        {"p", 3},
        {"section.chapter > p:first-child", 1},
        // 没闭合的 <b> 按 HTML5 规则（与浏览器一致）会在下一段里重新打开，
        // 所以有两个 b：第二段里一个，p.note 里一个。排版时要按这个结果处理，不要当成 bug
        {"p.note, b", 3},
        {"p.note > b", 1},
        {"p:not(.first):not(.note)", 1},
    };
    for (const Case& c : cases) {
        lxb_css_selector_list_t* list = lxb_css_selectors_parse(
            parser, reinterpret_cast<const lxb_char_t*>(c.selector), std::strlen(c.selector));
        CHECK(list != nullptr);
        if (list == nullptr) continue;
        int count = 0;
        CHECK(lxb_selectors_find(selectors, root, list, count_match, &count) == LXB_STATUS_OK);
        if (count != c.expect) {
            std::fprintf(stderr, "selector '%s': %d matches, expected %d\n", c.selector, count,
                         c.expect);
        }
        CHECK(count == c.expect);
    }

    // 第二段的文字包含嵌套的 <b>
    const char* second = "section > p:nth-child(2)";
    lxb_css_selector_list_t* list = lxb_css_selectors_parse(
        parser, reinterpret_cast<const lxb_char_t*>(second), std::strlen(second));
    CHECK(list != nullptr);
    if (list != nullptr) {
        struct Found {
            lxb_dom_node_t* node = nullptr;
        } found;
        auto first_match = [](lxb_dom_node_t* node, lxb_css_selector_specificity_t,
                              void* ctx) -> lxb_status_t {
            static_cast<Found*>(ctx)->node = node;
            return LXB_STATUS_STOP;
        };
        lxb_selectors_find(selectors, root, list, first_match, &found);
        CHECK(found.node != nullptr && node_text(found.node) == "第二段粗体");
    }

    lxb_selectors_destroy(selectors, true);
    lxb_css_parser_destroy(parser, true);
    lxb_css_memory_destroy(memory, true);
    lxb_css_selectors_destroy(css_selectors, true);
    lxb_html_document_destroy(doc);
}

void test_lexbor_stylesheet() {
    // 包含一条语法错误的规则：解析器应跳过它，继续解析后面的规则
    const std::string css =
        "@charset \"utf-8\";\n"
        "@font-face { font-family: \"Kai\"; src: url(../fonts/kai.ttf); }\n"
        "p { text-indent: 2em; line-height: 1.6; }\n"
        "h1 { color: red; ; ; }\n"
        "p.note { font-size: 0.8em }\n";
    lxb_css_parser_t* parser = lxb_css_parser_create();
    CHECK(lxb_css_parser_init(parser, nullptr) == LXB_STATUS_OK);
    lxb_css_stylesheet_t* sst = lxb_css_stylesheet_create(nullptr);
    CHECK(lxb_css_stylesheet_parse(sst, parser, reinterpret_cast<const lxb_char_t*>(css.data()),
                                   css.size()) == LXB_STATUS_OK);
    int styles = 0, at_rules = 0;
    if (sst->root != nullptr && sst->root->type == LXB_CSS_RULE_LIST) {
        for (lxb_css_rule_t* r = lxb_css_rule_list(sst->root)->first; r != nullptr; r = r->next) {
            if (r->type == LXB_CSS_RULE_STYLE) styles++;
            if (r->type == LXB_CSS_RULE_AT_RULE) at_rules++;
        }
    }
    if (styles != 3 || at_rules != 2) {
        std::fprintf(stderr, "stylesheet: %d style rules, %d at-rules\n", styles, at_rules);
    }
    CHECK(styles == 3);
    CHECK(at_rules == 2);
    lxb_css_stylesheet_destroy(sst, true);
    lxb_css_parser_destroy(parser, true);
}

void test_lexbor_encoding() {
    // "小王子" 的 GBK 编码；TXT 导入时要靠它识别老的中文文本
    const lxb_char_t gbk[] = {0xD0, 0xA1, 0xCD, 0xF5, 0xD7, 0xD3};
    const char* name = "gbk";
    const lxb_encoding_data_t* enc =
        lxb_encoding_data_by_name(reinterpret_cast<const lxb_char_t*>(name), std::strlen(name));
    CHECK(enc != nullptr);
    if (enc == nullptr) return;

    lxb_codepoint_t cps[8];
    lxb_encoding_decode_t dec;
    CHECK(lxb_encoding_decode_init(&dec, enc, cps, 8) == LXB_STATUS_OK);
    const lxb_char_t* p = gbk;
    CHECK(enc->decode(&dec, &p, gbk + sizeof gbk) == LXB_STATUS_OK);
    CHECK(lxb_encoding_decode_finish(&dec) == LXB_STATUS_OK);
    CHECK(lxb_encoding_decode_buf_used(&dec) == 3);
    CHECK(cps[0] == 0x5C0F && cps[1] == 0x738B && cps[2] == 0x5B50);
}

// 用 "|" 连接断点切出的各段，便于整体比较
std::string segments(icu::BreakIterator& bi, const icu::UnicodeString& text) {
    bi.setText(text);
    std::string out;
    int32_t prev = bi.first();
    for (int32_t p = bi.next(); p != icu::BreakIterator::DONE; prev = p, p = bi.next()) {
        std::string seg;
        text.tempSubStringBetween(prev, p).toUTF8String(seg);
        if (!out.empty()) out += "|";
        out += seg;
    }
    return out;
}

std::string line_breaks(const char* locale, const char* utf8) {
    UErrorCode err = U_ZERO_ERROR;
    std::unique_ptr<icu::BreakIterator> bi(
        icu::BreakIterator::createLineInstance(icu::Locale(locale), err));
    if (U_FAILURE(err)) {
        std::fprintf(stderr, "line break iterator for %s: %s\n", locale, u_errorName(err));
        return "<error>";
    }
    std::string out = segments(*bi, icu::UnicodeString::fromUTF8(utf8));
    return out;
}

void check_eq(const std::string& got, const char* expect, int line) {
    if (got != expect) {
        std::fprintf(stderr, "%s:%d: got \"%s\"\n  expected \"%s\"\n", __FILE__, line, got.c_str(),
                     expect);
        failures++;
    }
}
#define CHECK_EQ(got, expect) check_eq((got), (expect), __LINE__)

void test_icu() {
    CHECK(std::strcmp(U_ICU_VERSION, "79.1") == 0);

    // 中文断行：标点不出现在行首（“好，”“界。”” 不拆开），英文按词，泰文靠词典切词
    const char* mixed = "“你好，世界。”Hello world-wide ภาษาไทยง่ายนิดเดียว";
    CHECK_EQ(line_breaks("zh", mixed),
             "“你|好，|世|界。”|Hello |world-|wide |ภาษา|ไทย|ง่าย|นิด|เดียว");
    CHECK_EQ(line_breaks("zh_Hant", "「你好」"), "「你|好」");
    // 严格模式下小假名和长音符不能出现在行首，宽松模式下可以
    CHECK_EQ(line_breaks("ja@lb=strict", "ちょっとチョコレート"), "ちょっ|と|チョ|コ|レー|ト");
    CHECK_EQ(line_breaks("ja@lb=loose", "ちょっとチョコレート"), "ち|ょ|っ|と|チ|ョ|コ|レ|ー|ト");

    UErrorCode err = U_ZERO_ERROR;
    std::unique_ptr<icu::BreakIterator> chars(
        icu::BreakIterator::createCharacterInstance(icu::Locale("zh"), err));
    CHECK(U_SUCCESS(err));
    if (chars) {
        // 家庭 emoji（ZWJ 序列）、e + 组合重音符各算一个字形簇
        CHECK_EQ(segments(*chars, icu::UnicodeString::fromUTF8("👨‍👩‍👧é字")),
                 "👨‍👩‍👧|é|字");
    }
    err = U_ZERO_ERROR;
    std::unique_ptr<icu::BreakIterator> words(
        icu::BreakIterator::createWordInstance(icu::Locale("zh"), err));
    CHECK(U_SUCCESS(err));
    if (words) {
        // 没带中日文词典：连续的汉字整段当作一个词
        CHECK_EQ(segments(*words, icu::UnicodeString::fromUTF8("Hello, 小王子 world")),
                 "Hello|,| |小王子| |world");
    }

    // 被裁掉的功能：明确返回错误
    err = U_ZERO_ERROR;
    std::unique_ptr<icu::BreakIterator> sentences(
        icu::BreakIterator::createSentenceInstance(icu::Locale("zh"), err));
    CHECK(U_FAILURE(err) && sentences == nullptr);

    // 搜索用的规范化：全角转半角、大小写折叠、ß → ss、罗马数字 Ⅻ → xii
    err = U_ZERO_ERROR;
    const icu::Normalizer2* fold = icu::Normalizer2::getNFKCCasefoldInstance(err);
    CHECK(U_SUCCESS(err) && fold != nullptr);
    if (fold) {
        std::string out;
        fold->normalize(icu::UnicodeString::fromUTF8("ＡＢＣ Straße Ⅻ"), err).toUTF8String(out);
        CHECK(U_SUCCESS(err));
        CHECK_EQ(out, "abc strasse xii");
    }
    err = U_ZERO_ERROR;
    const icu::Normalizer2* nfc = icu::Normalizer2::getNFCInstance(err);
    CHECK(U_SUCCESS(err) && nfc != nullptr);
    if (nfc) {
        icu::UnicodeString composed = nfc->normalize(icu::UnicodeString::fromUTF8("é"), err);
        CHECK(composed.length() == 1 && composed.charAt(0) == 0xE9);
    }

    // 双向文字：左到右段落里夹一段希伯来文，得到 3 个方向段
    err = U_ZERO_ERROR;
    UBiDi* bidi = ubidi_open();
    icu::UnicodeString para = icu::UnicodeString::fromUTF8("abc עברית def");
    ubidi_setPara(bidi, para.getBuffer(), para.length(), UBIDI_DEFAULT_LTR, nullptr, &err);
    CHECK(U_SUCCESS(err));
    CHECK(ubidi_countRuns(bidi, &err) == 3);
    CHECK(ubidi_getParaLevel(bidi) == 0);
    ubidi_close(bidi);

    // 字符属性：竖排方向（数据在 ulayout.icu）、emoji、断行类别
    CHECK(u_getIntPropertyValue(0x4E2D, UCHAR_VERTICAL_ORIENTATION) == U_VO_UPRIGHT);
    CHECK(u_getIntPropertyValue('A', UCHAR_VERTICAL_ORIENTATION) == U_VO_ROTATED);
    CHECK(u_getIntPropertyValue(0x3002, UCHAR_VERTICAL_ORIENTATION) == U_VO_TRANSFORMED_UPRIGHT);
    CHECK(u_hasBinaryProperty(0x1F600, UCHAR_EMOJI));
    CHECK(u_getIntPropertyValue(0x3002, UCHAR_LINE_BREAK) == U_LB_CLOSE_PUNCTUATION);
    CHECK(u_foldCase(0x3A3, U_FOLD_CASE_DEFAULT) == 0x3C3);
}

}  // namespace

int main() {
    test_pugixml();
    test_minizip();
    test_harfbuzz();
    test_sqlite();
    test_lexbor_html_and_selectors();
    test_lexbor_stylesheet();
    test_lexbor_encoding();
    test_icu();
    std::printf("deps: harfbuzz %s, pugixml %d.%d, minizip-ng %s, sqlite %s, lexbor %s, icu %s\n",
                hb_version_string(), PUGIXML_VERSION / 1000, PUGIXML_VERSION % 1000 / 10,
                MZ_VERSION, sqlite3_libversion(), LEXBOR_VERSION_STRING, U_ICU_VERSION);
    if (failures != 0) {
        std::fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    std::puts("deps_smoke_test: all checks passed");
    return 0;
}
