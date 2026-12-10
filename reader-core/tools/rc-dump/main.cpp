// SPDX-License-Identifier: Apache-2.0
// rc-dump：开发用命令行工具。M0 只输出版本信息并创建引擎；
// 之后会支持：打开书，输出元数据、目录、显示列表 JSON 和 SVG。
#include "rc/rc.h"

#include <cstdio>
#include <cstring>

namespace {

void log_to_stderr(void*, int level, const char* message) {
    static const char* const kNames[] = {"debug", "info", "warn", "error"};
    const char* name = (level >= 0 && level <= 3) ? kNames[level] : "?";
    std::fprintf(stderr, "[rc:%s] %s\n", name, message);
}

void print_usage() {
    std::puts(
        "usage: rc-dump --version\n"
        "       rc-dump <book.epub|book.pdf>   (not implemented yet)");
}

}  // namespace

int main(int argc, char** argv) {
    if (argc < 2 || std::strcmp(argv[1], "-h") == 0 || std::strcmp(argv[1], "--help") == 0) {
        print_usage();
        return argc < 2 ? 1 : 0;
    }

    uint32_t v = rc_version();
    if (std::strcmp(argv[1], "--version") == 0) {
        std::printf("reader-core %u.%u.%u\n", (v >> 16) & 0xff, (v >> 8) & 0xff, v & 0xff);
        return 0;
    }

    rc_engine_config config{};
    config.struct_size = sizeof(config);
    config.log = log_to_stderr;

    rc_engine* engine = nullptr;
    rc_status s = rc_engine_create(&config, &engine);
    if (s != RC_OK) {
        std::fprintf(stderr, "rc_engine_create failed: %s\n", rc_status_message(s));
        return 2;
    }

    std::fprintf(stderr, "opening %s: %s\n", argv[1], rc_status_message(RC_ERR_NOT_IMPLEMENTED));
    rc_engine_release(engine);
    return 3;
}
