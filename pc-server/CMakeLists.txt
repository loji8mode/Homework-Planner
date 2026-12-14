cmake_minimum_required(VERSION 3.16)
project(pc_server CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

if(NOT CMAKE_BUILD_TYPE)
  set(CMAKE_BUILD_TYPE RelWithDebInfo)
endif()

add_compile_options(-Wall -Wextra -Wpedantic)

find_package(nlohmann_json 3.9 REQUIRED)
find_package(Threads REQUIRED)
find_package(OpenSSL REQUIRED)
find_package(SQLite3 REQUIRED)

if(TARGET SQLite3::SQLite3)
  set(SQLITE_TARGET SQLite3::SQLite3)
else()
  set(SQLITE_TARGET SQLite::SQLite3)
endif()

set(CORE_SOURCES
  src/util/Logger.cpp
  src/util/IdGen.cpp
  src/config/Config.cpp
  src/api/HttpServer.cpp
  src/api/Router.cpp
  src/api/Handlers.cpp
  src/auth/Auth.cpp
  src/auth/Installations.cpp
  src/jobs/EphemeralJobs.cpp
  src/jobs/Job.cpp
  src/jobs/JobStore.cpp
  src/jobs/JobManager.cpp
  src/processing/DateResolver.cpp
  src/processing/RequestValidator.cpp
  src/processing/ContextBuilder.cpp
  src/processing/AcademicRecognition.cpp
  src/processing/TaskPostProcessor.cpp
  src/llm/HttpClient.cpp
  src/llm/LlamaServerClient.cpp
  src/validation/SchemaValidator.cpp
  src/admin/ServiceController.cpp
  src/admin/AdminHandlers.cpp
)

add_library(pc_server_core STATIC ${CORE_SOURCES})
target_include_directories(pc_server_core PUBLIC
  ${CMAKE_SOURCE_DIR}/src
)
target_link_libraries(pc_server_core PUBLIC
  nlohmann_json::nlohmann_json
  Threads::Threads
  OpenSSL::Crypto
  ${SQLITE_TARGET}
)

add_executable(pc_server src/main.cpp)
target_link_libraries(pc_server PRIVATE pc_server_core)

enable_testing()
add_subdirectory(tests)
