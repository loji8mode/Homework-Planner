add_executable(pc_server_tests
  test_main.cpp
  test_date_resolver.cpp
  test_request_validation.cpp
  test_schema_validation.cpp
  test_academic_recognition.cpp
  test_auth.cpp
  test_installations.cpp
  test_job_lifecycle.cpp
  test_session_isolation.cpp
  test_http_server.cpp
  test_http_client.cpp
  test_llama_server_client.cpp
  test_task_post_processor.cpp
  test_service_controller.cpp
)

target_link_libraries(pc_server_tests PRIVATE pc_server_core)
target_include_directories(pc_server_tests PRIVATE ${CMAKE_SOURCE_DIR})

add_test(NAME pc_server_tests COMMAND pc_server_tests)

# Copy the sample dataset next to the test binary and expose the schemas dir
# so tests/docs/README examples using relative paths behave consistently.
file(COPY ${CMAKE_CURRENT_SOURCE_DIR}/data DESTINATION ${CMAKE_CURRENT_BINARY_DIR})
