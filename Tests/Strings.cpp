#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <sstream>
#include <string>
#include <string_view>

namespace {

void require(bool condition, const char *operation) {
    if (!condition) {
        std::fprintf(stderr, "FAIL: %s\n", operation);
        std::exit(EXIT_FAILURE);
    }
}

void expect_string(const char *operation, const std::string &actual, std::string_view expected) {
    if (actual.size() != expected.size()) {
        std::fprintf(stderr, "FAIL: %s gave %zu bytes, expected %zu\n",
                     operation, actual.size(), expected.size());
        std::exit(EXIT_FAILURE);
    }
    require(std::memcmp(actual.data(), expected.data(), expected.size()) == 0, operation);
    require(actual.c_str()[actual.size()] == '\0', "std::string is NUL-terminated");
}

void test_strings() {
    std::string short_text("arm");
    short_text.append(2, '+').append("64");
    expect_string("short append", short_text, "arm++64");

    std::string short_copy(short_text);
    expect_string("short copy construction", short_copy, "arm++64");
    short_copy.assign(short_copy.data() + 2, 4);
    expect_string("short overlapping assign", short_copy, "m++6");

    std::string growing("0123456789abcdefghij");
    growing.append(growing.data() + 12, 5);
    expect_string("overlapping append across short capacity", growing, "0123456789abcdefghijcdefg");

    std::string long_text("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ");
    long_text.reserve(128);
    require(long_text.capacity() >= 128, "long reserve sets requested capacity");
    expect_string("long reserve preserves contents", long_text, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ");
    long_text.append(long_text.data() + 10, 5);
    expect_string("long overlapping append", long_text, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZABCDE");

    std::string long_copy(long_text);
    expect_string("long copy construction", long_copy, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZABCDE");
    long_text.replace(10, 4, "abcd");
    expect_string("long replace", long_text, "0123456789abcdEFGHIJKLMNOPQRSTUVWXYZABCDE");
    long_text.insert(0, "[");
    expect_string("long insert", long_text, "[0123456789abcdEFGHIJKLMNOPQRSTUVWXYZABCDE");
    long_text.erase(0, 1);
    expect_string("long erase", long_text, "0123456789abcdEFGHIJKLMNOPQRSTUVWXYZABCDE");
    expect_string("long copy has independent storage", long_copy, "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZABCDE");

    std::string assigned("x");
    assigned.assign(long_text.data(), long_text.size());
    expect_string("long assign", assigned, "0123456789abcdEFGHIJKLMNOPQRSTUVWXYZABCDE");
    assigned.assign(assigned.data() + 10, 26);
    expect_string("long overlapping assign", assigned, "abcdEFGHIJKLMNOPQRSTUVWXYZ");
    char copied[5] = {};
    require(assigned.copy(copied, 4, 4) == 4 && std::memcmp(copied, "EFGH", 4) == 0,
            "copy into caller buffer");

    expect_string("to_string signed", std::to_string(-123456789), "-123456789");
    expect_string("to_string unsigned", std::to_string(12345678901234567890ULL), "12345678901234567890");
    std::puts("PASS: std::string");
}

void test_streams() {
    std::ostringstream output;
    output << "item:" << 42;
    require(output.good(), "ostringstream short write");
    expect_string("ostringstream short output", output.str(), "item:42");

    const std::string payload("abcdefghijklmnopqrstuvwxyz0123456789");
    output << ':' << payload << ':' << -123456;
    require(output.good(), "ostringstream long write");
    expect_string("ostringstream long output", output.str(), "item:42:abcdefghijklmnopqrstuvwxyz0123456789:-123456");
    std::puts("PASS: std::ostringstream");

    std::stringstream combined;
    combined << 27 << ' ' << payload << ' ' << -5;
    require(combined.good(), "stringstream write");
    expect_string("stringstream output", combined.str(), "27 abcdefghijklmnopqrstuvwxyz0123456789 -5");

    combined.seekg(0);
    int first = 0;
    int last = 0;
    std::string readback;
    combined >> first >> readback >> last;
    require(!combined.fail() && first == 27 && last == -5, "stringstream integer readback");
    expect_string("stringstream string readback", readback, "abcdefghijklmnopqrstuvwxyz0123456789");
    std::puts("PASS: std::stringstream output and readback");
}

}  // namespace

int main(int argc, char **argv) {
    const std::string_view mode = argc == 2 ? argv[1] : "all";
    if (argc > 2 || (mode != "all" && mode != "string-only" && mode != "stream-only")) {
        std::fprintf(stderr, "Usage: %s [all|string-only|stream-only]\n", argv[0]);
        return 64;
    }
    if (mode != "stream-only") {
        test_strings();
    }
    if (mode != "string-only") {
        test_streams();
    }
    return EXIT_SUCCESS;
}
