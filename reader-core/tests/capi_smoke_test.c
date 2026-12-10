/* SPDX-License-Identifier: Apache-2.0 */
/* 用纯 C 编译，确保 rc.h 是合法的 C 头文件，并检查 C 接口的基本约定。 */
#include "rc/rc.h"

#include <stdio.h>
#include <string.h>

static int failures = 0;

#define CHECK(cond)                                                    \
    do {                                                               \
        if (!(cond)) {                                                 \
            fprintf(stderr, "%s:%d: CHECK failed: %s\n", __FILE__,     \
                    __LINE__, #cond);                                  \
            failures++;                                                \
        }                                                              \
    } while (0)

static int log_calls = 0;
static void count_log(void* ctx, int level, const char* message) {
    (void)level;
    (void)message;
    (*(int*)ctx)++;
}

static void test_version(void) {
    CHECK(rc_version() == RC_MAKE_VERSION(RC_VERSION_MAJOR, RC_VERSION_MINOR, RC_VERSION_PATCH));
}

static void test_status_messages(void) {
    int s;
    for (s = RC_OK; s <= RC_ERR_NOT_IMPLEMENTED; s++) {
        const char* m = rc_status_message((rc_status)s);
        CHECK(m != NULL && strcmp(m, "unknown status") != 0);
    }
    CHECK(strcmp(rc_status_message((rc_status)9999), "unknown status") == 0);
}

static void test_engine_lifecycle(void) {
    rc_engine* engine = (rc_engine*)1;
    rc_engine_config config;

    /* 不传配置：全部默认 */
    CHECK(rc_engine_create(NULL, &engine) == RC_OK);
    CHECK(engine != NULL);
    rc_engine_release(engine);

    /* 出参为空 */
    CHECK(rc_engine_create(NULL, NULL) == RC_ERR_INVALID_ARG);

    /* 忘了填 struct_size */
    memset(&config, 0, sizeof(config));
    engine = (rc_engine*)1;
    CHECK(rc_engine_create(&config, &engine) == RC_ERR_INVALID_ARG);
    CHECK(engine == NULL);

    /* 日志回调 */
    config.struct_size = sizeof(config);
    config.log = count_log;
    config.log_ctx = &log_calls;
    CHECK(rc_engine_create(&config, &engine) == RC_OK);
    CHECK(log_calls > 0);
    rc_engine_release(engine);

    /* 老版本调用方：结构体较短（只填到 fonts 为止） */
    config.struct_size = offsetof(rc_engine_config, memory_budget_bytes);
    CHECK(rc_engine_create(&config, &engine) == RC_OK);
    rc_engine_release(engine);

    rc_engine_release(NULL); /* 允许传 NULL */
}

static void test_cancel_token(void) {
    rc_cancel_token* t = rc_cancel_token_create();
    CHECK(t != NULL);
    CHECK(rc_cancel_token_is_cancelled(t) == 0);
    rc_cancel_token_cancel(t);
    CHECK(rc_cancel_token_is_cancelled(t) == 1);
    rc_cancel_token_release(t);
    CHECK(rc_cancel_token_is_cancelled(NULL) == 0);
    rc_cancel_token_cancel(NULL);
    rc_cancel_token_release(NULL);
}

static void test_unimplemented_clear_outputs(void) {
    rc_engine* engine = NULL;
    rc_document* doc = (rc_document*)1;
    rc_stream stream;
    char* json = (char*)1;

    memset(&stream, 0, sizeof(stream));
    stream.struct_size = sizeof(stream);
    CHECK(rc_engine_create(NULL, &engine) == RC_OK);
    CHECK(rc_document_open(engine, &stream, NULL, NULL, &doc) == RC_ERR_NOT_IMPLEMENTED);
    CHECK(doc == NULL);
    CHECK(rc_document_open(NULL, &stream, NULL, NULL, &doc) == RC_ERR_INVALID_ARG);
    CHECK(rc_document_metadata_json(NULL, &json) == RC_ERR_NOT_IMPLEMENTED);
    CHECK(json == NULL);
    rc_free(NULL);
    rc_engine_release(engine);
}

int main(void) {
    test_version();
    test_status_messages();
    test_engine_lifecycle();
    test_cancel_token();
    test_unimplemented_clear_outputs();
    if (failures != 0) {
        fprintf(stderr, "%d check(s) failed\n", failures);
        return 1;
    }
    puts("capi_smoke_test: all checks passed");
    return 0;
}
