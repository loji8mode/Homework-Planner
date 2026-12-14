# Homework Planner

Homework Planner is an academic Android application for organizing assignments, subjects and a college timetable. It supports offline homework editing, regular and alternating lesson slots, free periods, a shortened bell schedule, date exceptions and source evidence.

The Flutter client stores assignments and an outbox in SQLite. It collects data through TDLib and an approved LCloud WebView. A C++17 Linux service authenticates installations, queues work asynchronously and calls an independently hosted OpenAI-compatible Qwen server. Extracted material normally goes to Found Assignments for review. Structured assignments from LCloud can be imported directly. Telegram proposals require exact quotations, with one additional Qwen check when the original response lacks valid evidence.

| Directory | Contents |
| --- | --- |
| `android-client/` | Flutter, Android bindings, SQLite schema and migrations, test fixtures |
| `pc-server/` | C++ HTTP service, JSON schemas, administrative page, configuration examples and tests |
| `docs/` | Deployment, API and third-party information |

## Build

Install Flutter with Dart, Android SDK, a supported JDK, CMake, a C++17 compiler, OpenSSL, SQLite and nlohmann/json development packages.

```sh
cd android-client
flutter pub get
flutter test
flutter build apk --debug --target-platform android-arm64
```

The default build leaves remote backend access disabled. To build for your own TLS endpoint, pass `--dart-define=HOMEWORK_PLANNER_BACKEND_URL=https://api.example.org` with the real HTTPS origin you operate. Install the app and approve its installation code on that service. See [deployment](docs/DEPLOYMENT.md).

```sh
cmake -S pc-server -B /tmp/homework-planner-build
cmake --build /tmp/homework-planner-build
ctest --test-dir /tmp/homework-planner-build --output-on-failure
```

The unit and widget tests use synthetic data. Third-party login and model access require independent configuration. The publication contains no service credentials, model weights, accounts or deployable APK.

## Source permissions and limits

Only use educational data covered by the relevant participants’ authorization and platform terms. The Telegram inference routes are available only on a separately configured private service and are absent from public API mode. An internal USB test build requires a trusted loopback route and a separate transfer opt-in. LCloud collection and AI processing require an authorized session and explicit processing consent. The included college host is a reserved example.

Qwen can miss work, confuse announcements with assignments or misread a deadline. Confirm each proposal against its source. See [API](docs/API.md) and [third-party information](docs/THIRD_PARTY.md).

## Recognition 7.6.3

The website workflow supports recognition v2 with source evidence and review. On 200 paired cases, assignment F1 rose from 71.7% to 86.1%; P95 rose from 9.96 s to 20.56 s. The public profile accepts authorized website jobs and denies Telegram routes.
