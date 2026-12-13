#include "testing.h"
#include "../src/llm/HttpClient.h"

using namespace pcserver;

TEST_CASE("dechunkHttpBody concatenates multiple chunks correctly") {
    std::string chunked = "5\r\nHello\r\n6\r\n World\r\n0\r\n\r\n";
    auto out = dechunkHttpBody(chunked);
    REQUIRE(out.has_value());
    REQUIRE_EQ(*out, std::string("Hello World"));
}

TEST_CASE("dechunkHttpBody ignores chunk extensions after ';'") {
    std::string chunked = "5;ext=foo\r\nHello\r\n0\r\n\r\n";
    auto out = dechunkHttpBody(chunked);
    REQUIRE(out.has_value());
    REQUIRE_EQ(*out, std::string("Hello"));
}

TEST_CASE("dechunkHttpBody handles a single terminating zero chunk (empty body)") {
    std::string chunked = "0\r\n\r\n";
    auto out = dechunkHttpBody(chunked);
    REQUIRE(out.has_value());
    REQUIRE_EQ(*out, std::string(""));
}

TEST_CASE("dechunkHttpBody rejects a size line that is not valid hex") {
    std::string chunked = "notahexsize\r\nHello\r\n0\r\n\r\n";
    auto out = dechunkHttpBody(chunked);
    REQUIRE(!out.has_value());
}

TEST_CASE("dechunkHttpBody rejects a body with no terminating zero chunk") {
    std::string chunked = "5\r\nHello\r\n"; // truncated, no "0\r\n\r\n"
    auto out = dechunkHttpBody(chunked);
    REQUIRE(!out.has_value());
}

TEST_CASE("dechunkHttpBody rejects a declared size larger than the remaining data") {
    std::string chunked = "ff\r\nHello\r\n0\r\n\r\n"; // says 255 bytes, only has 5
    auto out = dechunkHttpBody(chunked);
    REQUIRE(!out.has_value());
}

TEST_CASE("dechunkHttpBody rejects a chunk missing its trailing CRLF") {
    std::string chunked = "5\r\nHelloXX0\r\n\r\n"; // no \r\n right after "Hello"
    auto out = dechunkHttpBody(chunked);
    REQUIRE(!out.has_value());
}
