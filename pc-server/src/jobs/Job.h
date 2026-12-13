#pragma once
#include <string>
#include <vector>
#include <chrono>
#include "../validation/SchemaValidator.h"

namespace pcserver {

enum class JobStatus { Queued, Processing, Completed, Failed };

std::string jobStatusToString(JobStatus s);

struct Job {
    std::string id;
    std::string protocolVersion = "1.0.0";
    // The authenticated identity that submitted this job (device_id, or
    // "shared-token" if the shared dev token was used — see Auth.h).
    // Every job has exactly one owner; job status/result lookups must
    // check this before returning anything to a caller. Never empty for
    // a job created through the normal API path.
    std::string ownerId;
    std::string requestDigest;
    // Captured at submit() time, before the raw NormalizedRequest is ever
    // dropped from memory (see JobStore.h) — these are the only thing the
    // admin dashboard shows about a job's input size; never the source
    // content itself.
    int telegramSourceCount = 0;
    int websiteSourceCount = 0;
    JobStatus status = JobStatus::Queued;
    // Note: the raw/normalized request is NOT a field here — it lives only
    // in JobManager's in-memory map while processing, and is dropped once
    // the job reaches a terminal state. See JobStore.h for why.
    std::vector<ExtractedTask> resultTasks;
    std::string failureCode;             // set when status == Failed (matches error.schema.json "code")
    std::string failureMessage;
    std::chrono::system_clock::time_point createdAt;
    std::chrono::system_clock::time_point updatedAt;
};

} // namespace pcserver
