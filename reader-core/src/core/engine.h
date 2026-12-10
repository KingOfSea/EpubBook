// SPDX-License-Identifier: Apache-2.0
// 引擎内部实现。rc_engine 句柄就是本类的指针。
#pragma once

#include "rc/rc.h"

#include <atomic>
#include <cstddef>
#include <string>
#include <string_view>

namespace rc {

class Engine {
public:
    explicit Engine(const rc_engine_config& config);

    Engine(const Engine&) = delete;
    Engine& operator=(const Engine&) = delete;

    void log(rc_log_level level, std::string_view message) const;

    size_t memory_budget() const { return memory_budget_; }
    const std::string& database_path() const { return database_path_; }
    const rc_font_provider& fonts() const { return fonts_; }

    static constexpr size_t kDefaultMemoryBudget = 64u * 1024u * 1024u;

private:
    rc_font_provider fonts_{};
    size_t memory_budget_ = kDefaultMemoryBudget;
    std::string database_path_;
    void (*log_fn_)(void*, int, const char*) = nullptr;
    void* log_ctx_ = nullptr;
};

class CancelToken {
public:
    void cancel() { cancelled_.store(true, std::memory_order_relaxed); }
    bool cancelled() const { return cancelled_.load(std::memory_order_relaxed); }

private:
    std::atomic<bool> cancelled_{false};
};

}  // namespace rc

// 不透明句柄与内部类型一一对应
struct rc_engine : rc::Engine {
    using rc::Engine::Engine;
};
struct rc_cancel_token : rc::CancelToken {};
