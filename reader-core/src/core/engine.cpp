// SPDX-License-Identifier: Apache-2.0
#include "core/engine.h"

#include <cstring>

namespace rc {

namespace {

// 按调用方声明的 struct_size 拷贝配置：老版本调用方的结构体较短，缺的字段保持默认值。
rc_engine_config copy_config(const rc_engine_config& in) {
    rc_engine_config out{};
    size_t n = in.struct_size < sizeof(out) ? in.struct_size : sizeof(out);
    std::memcpy(&out, &in, n);
    out.struct_size = sizeof(out);
    return out;
}

}  // namespace

Engine::Engine(const rc_engine_config& raw) {
    rc_engine_config config = copy_config(raw);
    if (config.fonts.struct_size != 0) {
        fonts_ = config.fonts;
    }
    if (config.memory_budget_bytes != 0) {
        memory_budget_ = config.memory_budget_bytes;
    }
    if (config.database_path != nullptr) {
        database_path_ = config.database_path;
    }
    log_fn_ = config.log;
    log_ctx_ = config.log_ctx;
}

void Engine::log(rc_log_level level, std::string_view message) const {
    if (log_fn_ == nullptr) {
        return;
    }
    std::string text(message);  // 保证以 '\0' 结尾
    log_fn_(log_ctx_, static_cast<int>(level), text.c_str());
}

}  // namespace rc
