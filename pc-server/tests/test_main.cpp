#include "testing.h"
#include <iostream>

namespace testing {

int runAll() {
    int passed = 0, failed = 0;
    for (const auto& t : registry()) {
        try {
            t.fn();
            std::cout << "[PASS] " << t.name << std::endl;
            ++passed;
        } catch (const std::exception& e) {
            std::cout << "[FAIL] " << t.name << " — " << e.what() << std::endl;
            ++failed;
        }
    }
    std::cout << "----" << std::endl;
    std::cout << passed << " passed, " << failed << " failed, " << registry().size() << " total" << std::endl;
    return failed == 0 ? 0 : 1;
}

} // namespace testing

int main() {
    return testing::runAll();
}
