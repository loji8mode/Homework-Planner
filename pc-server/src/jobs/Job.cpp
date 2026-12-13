#include "Job.h"

namespace pcserver {

std::string jobStatusToString(JobStatus s) {
    switch (s) {
        case JobStatus::Queued: return "queued";
        case JobStatus::Processing: return "processing";
        case JobStatus::Completed: return "completed";
        case JobStatus::Failed: return "failed";
    }
    return "failed";
}

} // namespace pcserver
