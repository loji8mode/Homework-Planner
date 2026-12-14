# Independent deployment

1. Build the backend and work from `pc-server/` so relative schema and web directories resolve. Copy `config/server.env.example` to your private environment file. Generate independent credentials. Keep the service user’s private state directory and installation database readable only by that user.
2. Set `PCSERVER_LLAMA_URL` to your independently hosted model endpoint. If you use an OpenAI-compatible profile proxy, set `PCSERVER_LLAMA_MODEL` to its configured alias and set `PCSERVER_LLAMA_API_KEY` in the private environment. Start the model before checking readiness.
3. For TLS access, run a dedicated loopback-bound instance with `PCSERVER_PUBLIC_API=1` and `PCSERVER_INSTALLATIONS_FILE` set to the private SQLite registry path. Publish only its mobile API through a TLS reverse proxy. Preserve `Cache-Control: private, no-store` and apply cache bypass. Keep administrative and inference endpoints private.
4. Start the installed Android app built with your HTTPS origin. Match its displayed installation code to the requester, then use `python3 scripts/manage_installations.py approve CODE --database /path/to/installations.sqlite`. The same script supports `pending`, `extend` and `revoke`. Verify the backend status from the app.
5. The LCloud adapter restricts WebView navigation to a single institution. In a local deployment copy, replace every occurrence of the reserved `college.example.com` adapter host with the approved institution hostname, including the Dart origin, SQL literals, Android WebView allowlist and fixtures. Validate the institution pages against the adapters. Back up the database before changing an institution on an existing installation.
6. Use a synthetic account and dedicated test package for first-run demonstrations. The optional Android TDLib DLL replacement is supplied independently. The standard Android build uses the dependency provided through pub and Gradle. Debug APKs are for development.

A private Telegram setup uses the separate authenticated ephemeral routes on the private backend. Verify the required permissions before building an internal APK that enables transfer. Public API mode intentionally excludes these routes.

For an in-place Test update, keep the existing application ID and signing
certificate. If that installation used the optional rebuilt TDLib, supply
the same native library through `HOMEWORK_PLANNER_REBUILT_TDLIB_JNI` and
build with `--dart-define=HOMEWORK_PLANNER_REBUILT_TDLIB=true`. The flag
selects the existing TDLib session directory. Test this in isolation
before replacing the persistent Test installation. The native library and
existing user sessions are private deployment inputs.
