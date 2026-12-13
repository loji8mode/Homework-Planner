# Third-party components

- Flutter scaffolding and core tooling are derived from [Flutter](https://github.com/flutter/flutter), distributed under BSD-3-Clause. See [Flutter's license notice](FLUTTER-LICENSE.txt).
- The Gradle Wrapper is distributed by [Gradle](https://github.com/gradle/gradle) under Apache-2.0. See [Apache License 2.0](APACHE-2.0.txt). Its release JAR was checked against the official [Gradle wrapper checksums](https://gradle.org/release-checksums/).
- Pub packages are resolved from their upstream sources using `pubspec.lock`. Android native dependencies are resolved separately by the build. TDLib is an external dependency. [TDLib licensing](https://github.com/tdlib/td/blob/master/LICENSE_1_0.txt)
- The C++ build uses system-provided SQLite, OpenSSL and nlohmann/json. The inference adapter speaks to external llama.cpp or an independently operated compatible proxy. This repository distributes neither those binaries nor Qwen weights.
- Publication of the project source does not assign an open-source license to project-owned code. Third-party components retain their own copyright and license terms.
