# API summary

- `GET /api/v1/health` returns basic service health. `GET /api/v1/service` requires an installation bearer and reports inference readiness.
- `POST /api/v1/installations/credential` returns pending approval or an installation-scoped short lived bearer. Registry approval, renewal and revocation are local administrative operations.
- `POST /api/v1/jobs` submits authorized website material. Follow the job status at `GET /api/v1/jobs/{id}` and fetch its structured output at `GET /api/v1/jobs/{id}/result`. A job belongs to the authenticated installation.
- The private Telegram routes are `POST /api/v1/telegram/jobs` and `GET /api/v1/telegram/jobs/{id}`. The request contains a focus message, bounded context and subject choices. The optional `recheck_titles` array enables a second check with indexed results. Successful proposals include a root, exact quote, evidence and any supported deadline wording.
- Durable jobs reject Telegram payloads. The private Telegram queue is ephemeral. Bearers, evidence and model requests must be kept out of logs and public documentation.

The JSON contracts for durable jobs are in `pc-server/schemas/`. HTTP 202 denotes asynchronous admission or a pending ephemeral result. HTTP 401 indicates expired, revoked or invalid credentials. HTTP 404 can indicate an unavailable route or a job outside the current owner’s scope. HTTP 429 indicates a capacity or admission limit.

## Recognition v2

Submit an ordinary authorized website job with `recognition_version: 2`.
Keep `telegram_messages` empty. The REST protocol version is still 1.1.0.
The service returns `academic_kind`, `evidence_text` and, when validated,
`deadline_phrase` with `deadline_evidence` on an extracted task. The
client checks the evidence against the source and resolves supported date
expressions, then puts an AI suggestion in the review list. No model
response is treated as a user confirmation.

The private Telegram job accepts its own version-2 envelope. Public API
mode omits the Telegram routes and refuses Telegram content in website jobs.
