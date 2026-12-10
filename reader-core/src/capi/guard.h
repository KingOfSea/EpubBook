// SPDX-License-Identifier: Apache-2.0
// C 接口边界的异常防护：任何 C++ 异常都转换成 rc_status，绝不传出边界。
#pragma once

#include "rc/rc.h"

#include <exception>
#include <new>

namespace rc {

// 核心内部用于携带状态码的异常
class Error : public std::exception {
public:
    explicit Error(rc_status status) : status_(status) {}
    rc_status status() const { return status_; }
    const char* what() const noexcept override { return rc_status_message(status_); }

private:
    rc_status status_;
};

template <typename Fn>
rc_status guard(Fn&& fn) noexcept {
    try {
        return fn();
    } catch (const Error& e) {
        return e.status();
    } catch (const std::bad_alloc&) {
        return RC_ERR_OUT_OF_MEMORY;
    } catch (...) {
        return RC_ERR_INTERNAL;
    }
}

}  // namespace rc
