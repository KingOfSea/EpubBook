// SPDX-License-Identifier: Apache-2.0
// C 接口实现：参数检查、异常转状态码。业务逻辑放在各模块里，这里只做边界转换。
#include "rc/rc.h"

#include "capi/guard.h"
#include "core/engine.h"

#include <cstdlib>
#include <cstring>
#include <new>

using rc::guard;

namespace {

template <typename T>
void clear_out(T** out) {
    if (out != nullptr) {
        *out = nullptr;
    }
}

}  // namespace

extern "C" {

/* ---------- 基础 ---------- */

uint32_t rc_version(void) {
    return RC_MAKE_VERSION(RC_VERSION_MAJOR, RC_VERSION_MINOR, RC_VERSION_PATCH);
}

void rc_free(void* ptr) {
    std::free(ptr);  // 核心分配给调用方的内存统一用 malloc 系列分配
}

const char* rc_status_message(rc_status s) {
    // C 调用方可能传入枚举之外的整数；在 C++ 里按枚举类型读取越界值是未定义行为，
    // 所以先按原始比特取出 int 再比较。
    static_assert(sizeof(rc_status) == sizeof(int), "rc_status must be int-sized");
    int code = 0;
    std::memcpy(&code, &s, sizeof(code));
    switch (code) {
        case RC_OK: return "ok";
        case RC_ERR_INVALID_ARG: return "invalid argument";
        case RC_ERR_IO: return "I/O error";
        case RC_ERR_UNSUPPORTED_FORMAT: return "unsupported format";
        case RC_ERR_CORRUPT: return "corrupt file";
        case RC_ERR_PASSWORD_REQUIRED: return "password required";
        case RC_ERR_LIMIT_EXCEEDED: return "safety limit exceeded";
        case RC_ERR_CANCELLED: return "cancelled";
        case RC_ERR_NOT_FOUND: return "not found";
        case RC_ERR_INTERNAL: return "internal error";
        case RC_ERR_OUT_OF_MEMORY: return "out of memory";
        case RC_ERR_NOT_IMPLEMENTED: return "not implemented";
    }
    return "unknown status";
}

/* ---------- 引擎 ---------- */

rc_status rc_engine_create(const rc_engine_config* config, rc_engine** out_engine) {
    if (out_engine == nullptr) {
        return RC_ERR_INVALID_ARG;
    }
    *out_engine = nullptr;
    if (config != nullptr && config->struct_size == 0) {
        return RC_ERR_INVALID_ARG;  // 调用方忘了填 struct_size
    }
    return guard([&] {
        rc_engine_config defaults{};
        defaults.struct_size = sizeof(defaults);
        *out_engine = new rc_engine(config != nullptr ? *config : defaults);
        (*out_engine)->log(RC_LOG_DEBUG, "engine created");
        return RC_OK;
    });
}

void rc_engine_release(rc_engine* engine) {
    delete engine;
}

/* ---------- 取消 ---------- */

rc_cancel_token* rc_cancel_token_create(void) {
    return new (std::nothrow) rc_cancel_token();
}

void rc_cancel_token_cancel(rc_cancel_token* token) {
    if (token != nullptr) {
        token->cancel();
    }
}

int32_t rc_cancel_token_is_cancelled(const rc_cancel_token* token) {
    return (token != nullptr && token->cancelled()) ? 1 : 0;
}

void rc_cancel_token_release(rc_cancel_token* token) {
    delete token;
}

/* ---------- 尚未实现的接口（M1 起逐步实现） ---------- */

rc_status rc_document_open(rc_engine* engine, const rc_stream* stream, const char*,
                           rc_cancel_token*, rc_document** out_doc) {
    clear_out(out_doc);
    if (engine == nullptr || stream == nullptr || out_doc == nullptr) {
        return RC_ERR_INVALID_ARG;
    }
    return RC_ERR_NOT_IMPLEMENTED;
}

void rc_document_release(rc_document*) {}

rc_status rc_document_metadata_json(rc_document*, char** out_json) {
    clear_out(out_json);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_document_toc_json(rc_document*, char** out_json) {
    clear_out(out_json);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_document_positions_count(rc_document*, int64_t* out_count) {
    if (out_count != nullptr) {
        *out_count = 0;
    }
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_layout_create(rc_document*, const rc_layout_settings*, rc_layout** out_layout) {
    clear_out(out_layout);
    return RC_ERR_NOT_IMPLEMENTED;
}

void rc_layout_release(rc_layout*) {}

rc_status rc_layout_page_at(rc_layout*, const char*, rc_cancel_token*, rc_page** out_page) {
    clear_out(out_page);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_page_next(rc_page*, rc_cancel_token*, rc_page** out_next) {
    clear_out(out_next);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_page_prev(rc_page*, rc_cancel_token*, rc_page** out_prev) {
    clear_out(out_prev);
    return RC_ERR_NOT_IMPLEMENTED;
}

void rc_page_release(rc_page*) {}

rc_status rc_page_locator(rc_page*, char** out_locator_json) {
    clear_out(out_locator_json);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_page_display_list(rc_page*, const rc_display_list** out_list) {
    if (out_list != nullptr) {
        *out_list = nullptr;
    }
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_engine_font_data(rc_engine*, uint32_t, const void** out_data, size_t* out_size,
                              char** out_font_key) {
    if (out_data != nullptr) *out_data = nullptr;
    if (out_size != nullptr) *out_size = 0;
    clear_out(out_font_key);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_document_image_data(rc_document*, uint32_t, const void** out_data,
                                 size_t* out_size) {
    if (out_data != nullptr) *out_data = nullptr;
    if (out_size != nullptr) *out_size = 0;
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_document_path(rc_document*, uint32_t, char** out_svg_path) {
    clear_out(out_svg_path);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_engine_glyph_outline(rc_engine*, uint32_t, uint16_t, char** out_svg_path) {
    clear_out(out_svg_path);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_document_render_tile(rc_document*, uint32_t, rc_rect, float, void*, int32_t,
                                  rc_cancel_token*) {
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_page_text_map(rc_page*, const rc_text_map** out_map) {
    if (out_map != nullptr) {
        *out_map = nullptr;
    }
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_page_hit_test(rc_page*, float, float, rc_hit_result* out) {
    if (out != nullptr) {
        out->char_index = -1;
        out->link_index = -1;
    }
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_page_link_target(rc_page*, int32_t, char** out_locator_or_url) {
    clear_out(out_locator_or_url);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_page_locator_for_range(rc_page*, int32_t, int32_t, char** out_locator_json) {
    clear_out(out_locator_json);
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_page_rects_for_locator(rc_page*, const char*, rc_rect** out_rects,
                                    uint32_t* out_count) {
    clear_out(out_rects);
    if (out_count != nullptr) {
        *out_count = 0;
    }
    return RC_ERR_NOT_IMPLEMENTED;
}

rc_status rc_document_search(rc_document*, const char*, int32_t, rc_search_result_fn, void*,
                             rc_cancel_token*) {
    return RC_ERR_NOT_IMPLEMENTED;
}

}  // extern "C"
