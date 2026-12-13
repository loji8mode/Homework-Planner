#include "testing.h"
#include "../src/llm/LlamaServerClient.h"

using namespace pcserver;

TEST_CASE("accumulateSseDeltaContent concatenates delta.content across chunks in order") {
    std::string sse =
        "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n"
        "data: {\"choices\":[{\"delta\":{\"content\":\"{\\\"tasks\\\":\"}}]}\n\n"
        "data: {\"choices\":[{\"delta\":{\"content\":\"[]}\"}}]}\n\n"
        "data: [DONE]\n\n";
    auto out = accumulateSseDeltaContent(sse);
    REQUIRE(out.has_value());
    REQUIRE_EQ(*out, std::string("{\"tasks\":[]}"));
}

TEST_CASE("accumulateSseDeltaContent returns nullopt for a body with no data: lines") {
    std::string notSse = "{\"error\": \"some plain JSON error body, not a stream\"}";
    auto out = accumulateSseDeltaContent(notSse);
    REQUIRE(!out.has_value());
}

TEST_CASE("accumulateSseDeltaContent tolerates a malformed chunk without discarding the rest") {
    std::string sse =
        "data: {\"choices\":[{\"delta\":{\"content\":\"good-1\"}}]}\n\n"
        "data: {this is not valid json at all\n\n"
        "data: {\"choices\":[{\"delta\":{\"content\":\"-good-2\"}}]}\n\n"
        "data: [DONE]\n\n";
    auto out = accumulateSseDeltaContent(sse);
    REQUIRE(out.has_value());
    REQUIRE_EQ(*out, std::string("good-1-good-2"));
}

TEST_CASE("accumulateSseDeltaContent returns accumulated content even without a terminating [DONE]") {
    // Simulates a stream that was still in progress when the connection
    // closed (e.g. server crash mid-generation) — this is surfaced as
    // content for SchemaValidator to reject on its own merits, not masked
    // as a stream-parsing failure.
    std::string sse =
        "data: {\"choices\":[{\"delta\":{\"content\":\"partial\"}}]}\n\n";
    auto out = accumulateSseDeltaContent(sse);
    REQUIRE(out.has_value());
    REQUIRE_EQ(*out, std::string("partial"));
}

TEST_CASE("accumulateSseDeltaContent handles CRLF line endings") {
    std::string sse =
        "data: {\"choices\":[{\"delta\":{\"content\":\"a\"}}]}\r\n\r\n"
        "data: [DONE]\r\n\r\n";
    auto out = accumulateSseDeltaContent(sse);
    REQUIRE(out.has_value());
    REQUIRE_EQ(*out, std::string("a"));
}

TEST_CASE("accumulateSseDeltaContent skips chunks with no delta.content (role-only first chunk)") {
    std::string sse =
        "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n"
        "data: {\"choices\":[{\"delta\":{\"content\":\"x\"}}]}\n\n"
        "data: [DONE]\n\n";
    auto out = accumulateSseDeltaContent(sse);
    REQUIRE(out.has_value());
    REQUIRE_EQ(*out, std::string("x"));
}
