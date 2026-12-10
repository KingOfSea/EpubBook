/* SPDX-License-Identifier: Apache-2.0 */
/*
 * ReaderCore 对外 C 接口（唯一对外头文件）
 *
 * 约定（详见 docs/跨平台阅读引擎技术方案 方案B.md 第 4.11 节）：
 *   - 所有对象都是不透明句柄，由 create/open 与 release 管理生命周期。
 *   - 函数返回 rc_status，结果通过出参返回；C++ 异常不会穿过本接口。
 *   - 字符串一律 UTF-8；核心分配的字符串和缓冲区由调用方用 rc_free 释放。
 *   - 结构体第一个字段是 struct_size，调用方填 sizeof(结构体)，用于二进制兼容。
 *
 * 状态：M0 骨架。带「未实现」注释的函数目前返回 RC_ERR_NOT_IMPLEMENTED。
 */
#ifndef RC_H
#define RC_H
#include <stddef.h>
#include <stdint.h>

#if defined(RC_STATIC)
#  define RC_API
#elif defined(_WIN32)
#  if defined(RC_BUILDING)
#    define RC_API __declspec(dllexport)
#  else
#    define RC_API __declspec(dllimport)
#  endif
#else
#  define RC_API __attribute__((visibility("default")))
#endif

#ifdef __cplusplus
extern "C" {
#endif

/* ---------- 基础 ---------- */
#define RC_VERSION_MAJOR 0
#define RC_VERSION_MINOR 1
#define RC_VERSION_PATCH 0
/* rc_version() 的返回值：(major << 16) | (minor << 8) | patch */
#define RC_MAKE_VERSION(ma, mi, pa) (((uint32_t)(ma) << 16) | ((uint32_t)(mi) << 8) | (uint32_t)(pa))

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
    RC_ERR_INTERNAL,
    RC_ERR_OUT_OF_MEMORY,
    RC_ERR_NOT_IMPLEMENTED      /* 接口已声明但尚未实现（开发期） */
} rc_status;

typedef struct rc_engine       rc_engine;
typedef struct rc_document     rc_document;
typedef struct rc_layout       rc_layout;
typedef struct rc_page         rc_page;
typedef struct rc_cancel_token rc_cancel_token;

RC_API uint32_t    rc_version(void);
RC_API void        rc_free(void* ptr);            /* 释放核心分配的字符串和缓冲区，可传 NULL */
RC_API const char* rc_status_message(rc_status s); /* 返回静态字符串，不需要释放 */

/* ---------- 平台提供的服务 ---------- */
typedef struct {
    size_t   struct_size;
    void*    ctx;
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

typedef enum {
    RC_LOG_DEBUG = 0,
    RC_LOG_INFO  = 1,
    RC_LOG_WARN  = 2,
    RC_LOG_ERROR = 3
} rc_log_level;

typedef struct {
    size_t           struct_size;
    rc_font_provider fonts;
    size_t           memory_budget_bytes;   /* 核心缓存预算，0 表示使用默认值 */
    const char*      database_path;         /* 笔记库路径，可为空表示不启用存储 */
    void (*log)(void* ctx, int level, const char* message);  /* level 取 rc_log_level */
    void* log_ctx;
} rc_engine_config;

/* config 可以为 NULL，表示全部使用默认值 */
RC_API rc_status rc_engine_create(const rc_engine_config* config, rc_engine** out_engine);
RC_API void      rc_engine_release(rc_engine* engine);

/* ---------- 文档 ---------- */
/* 未实现 */
RC_API rc_status rc_document_open(rc_engine* engine, const rc_stream* stream,
                                  const char* password, rc_cancel_token* cancel,
                                  rc_document** out_doc);
RC_API void      rc_document_release(rc_document* doc);
RC_API rc_status rc_document_metadata_json(rc_document* doc, char** out_json);   /* 未实现 */
RC_API rc_status rc_document_toc_json(rc_document* doc, char** out_json);        /* 未实现 */
RC_API rc_status rc_document_positions_count(rc_document* doc, int64_t* out_count); /* 未实现 */

/* ---------- 排版与页面 ---------- */
typedef struct {
    size_t   struct_size;
    float    viewport_width, viewport_height;   /* pt */
    float    font_scale;                        /* 1.0 表示出版社原始字号 */
    float    line_height;                       /* 0 表示使用书中设置 */
    float    margin_top, margin_right, margin_bottom, margin_left;
    int32_t  publisher_styles;                  /* 1 使用出版社样式，0 统一样式 */
    uint32_t text_color, background_color;      /* RGBA */
    const char* font_family;                    /* 用户选择的阅读字体，可为空 */
} rc_layout_settings;

/* 以下排版、页面、显示列表、交互接口均未实现 */
RC_API rc_status rc_layout_create(rc_document* doc, const rc_layout_settings* settings,
                                  rc_layout** out_layout);
RC_API void      rc_layout_release(rc_layout* layout);

RC_API rc_status rc_layout_page_at(rc_layout* layout, const char* locator_json,
                                   rc_cancel_token* cancel, rc_page** out_page);
RC_API rc_status rc_page_next(rc_page* page, rc_cancel_token* cancel, rc_page** out_next);
RC_API rc_status rc_page_prev(rc_page* page, rc_cancel_token* cancel, rc_page** out_prev);
RC_API void      rc_page_release(rc_page* page);
RC_API rc_status rc_page_locator(rc_page* page, char** out_locator_json); /* 本页起点，用于保存进度 */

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

RC_API rc_status rc_page_display_list(rc_page* page, const rc_display_list** out_list);
RC_API rc_status rc_engine_font_data(rc_engine* engine, uint32_t font_id,
                                     const void** out_data, size_t* out_size, char** out_font_key);
RC_API rc_status rc_document_image_data(rc_document* doc, uint32_t image_id,
                                        const void** out_data, size_t* out_size);
RC_API rc_status rc_document_path(rc_document* doc, uint32_t path_id, char** out_svg_path);
/* 字形轮廓（SVG path 语法，单位为 1/字号），供不能按字形编号绘制的平台使用 */
RC_API rc_status rc_engine_glyph_outline(rc_engine* engine, uint32_t font_id, uint16_t glyph,
                                         char** out_svg_path);
/* 栅格化：输出 RGBA8888，调用方提供缓冲区 */
RC_API rc_status rc_document_render_tile(rc_document* doc, uint32_t page_index, rc_rect source,
                                         float scale, void* rgba, int32_t stride,
                                         rc_cancel_token* cancel);

/* ---------- 文字映射与交互 ---------- */
typedef struct { uint32_t codepoint; rc_rect box; } rc_text_char;
typedef struct { uint32_t count; const rc_text_char* chars; } rc_text_map;
typedef struct { int32_t char_index; int32_t link_index; } rc_hit_result; /* 没有命中为 -1 */

RC_API rc_status rc_page_text_map(rc_page* page, const rc_text_map** out_map);
RC_API rc_status rc_page_hit_test(rc_page* page, float x, float y, rc_hit_result* out);
RC_API rc_status rc_page_link_target(rc_page* page, int32_t link_index, char** out_locator_or_url);
RC_API rc_status rc_page_locator_for_range(rc_page* page, int32_t start, int32_t end,
                                           char** out_locator_json);
RC_API rc_status rc_page_rects_for_locator(rc_page* page, const char* locator_json,
                                           rc_rect** out_rects, uint32_t* out_count);

typedef void (*rc_search_result_fn)(void* ctx, const char* locator_json);
RC_API rc_status rc_document_search(rc_document* doc, const char* query, int32_t flags,
                                    rc_search_result_fn on_result, void* ctx,
                                    rc_cancel_token* cancel);

/* ---------- 取消 ---------- */
/* 令牌可在任意线程调用 cancel；内存不足时 create 返回 NULL */
RC_API rc_cancel_token* rc_cancel_token_create(void);
RC_API void             rc_cancel_token_cancel(rc_cancel_token* token);
RC_API int32_t          rc_cancel_token_is_cancelled(const rc_cancel_token* token); /* 1 已取消；NULL 返回 0 */
RC_API void             rc_cancel_token_release(rc_cancel_token* token);

#ifdef __cplusplus
}
#endif
#endif /* RC_H */
