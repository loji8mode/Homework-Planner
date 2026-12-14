#include "JobManager.h"
#include "../processing/AcademicRecognition.h"
#include "../util/Logger.h"
#include "../util/IdGen.h"
#include "../processing/TaskPostProcessor.h"
#include <sstream>
#include <nlohmann/json.hpp>
#include <algorithm>

namespace pcserver {

JobManager::JobManager(Config config, std::shared_ptr<ILLMClient> llmClient, std::string llmOutputSchemaJson)
    : config_(std::move(config)),
      llmClient_(std::move(llmClient)),
      llmOutputSchemaJson_(std::move(llmOutputSchemaJson)),
      store_(config_.jobsDir),
      contextBuilder_(config_.maxContextTokens) {}

JobManager::~JobManager() { stop(); }

void JobManager::recover() {
    auto persisted = store_.loadAll();
    int reconciled = 0;
    for (auto& job : persisted) {
        if (job.status == JobStatus::Queued || job.status == JobStatus::Processing) {
            job.status = JobStatus::Failed;
            job.failureCode = "internal_error";
            job.failureMessage = "Server restarted while this job was in progress; the original "
                                  "input was not persisted (by design — see docs/DEFERRED.md). "
                                  "Please resubmit.";
            job.updatedAt = std::chrono::system_clock::now();
            store_.save(job);
            ++reconciled;
        }
        jobs_[job.id] = job;
    }
    if (reconciled > 0) {
        Logger::instance().warn("JobManager", "marked " + std::to_string(reconciled) +
                                 " interrupted job(s) as failed after restart");
    }
    Logger::instance().info("JobManager", "loaded " + std::to_string(persisted.size()) +
                             " job record(s) from " + config_.jobsDir);
}

void JobManager::start() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        recover();
    }
    running_ = true;
    const int threadCount = config_.publicApi ? 1 : std::max(1, config_.workerThreads);
    for (int i = 0; i < threadCount; ++i) {
        workers_.emplace_back(&JobManager::workerLoop, this);
    }
    Logger::instance().info("JobManager", "started " + std::to_string(threadCount) + " worker thread(s)");
}

void JobManager::stop() {
    if (running_.exchange(false)) {
        cv_.notify_all();
        for (auto& t : workers_) {
            if (t.joinable()) t.join();
        }
        workers_.clear();
    }
}

std::optional<std::string> JobManager::submit(NormalizedRequest request, std::string ownerId,
                                              std::string requestDigest) {
    Job job;
    job.id = generateId("job");
    if (!request.protocolVersion.empty()) job.protocolVersion = request.protocolVersion;
    job.ownerId = std::move(ownerId);
    job.requestDigest = std::move(requestDigest);
    job.telegramSourceCount = static_cast<int>(request.telegramMessages.size());
    job.websiteSourceCount = static_cast<int>(request.websitePages.size());
    job.status = JobStatus::Queued;
    job.createdAt = std::chrono::system_clock::now();
    job.updatedAt = job.createdAt;

    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!job.requestDigest.empty()) {
            const auto repeat = std::find_if(jobs_.begin(), jobs_.end(), [&](const auto& entry) {
                const auto& existing = entry.second;
                return existing.ownerId == job.ownerId && existing.requestDigest == job.requestDigest &&
                    existing.status != JobStatus::Failed;
            });
            if (repeat != jobs_.end()) return repeat->first;
        }
        if (config_.publicApi) {
            // The phone's durable outbox holds the backlog. The origin holds
            // only the packet assigned to its single worker, including the
            // short hand-off from the HTTP handler to the worker.
            if (!inFlightRequests_.empty()) return std::nullopt;
        } else {
            if (static_cast<int>(queue_.size()) >= config_.maxQueuedJobs) {
                Logger::instance().warn("JobManager", "rejecting job submission: queue full");
                return std::nullopt;
            }
            const auto owned = std::count_if(jobs_.begin(), jobs_.end(), [&](const auto& entry) {
                const auto& existing = entry.second;
                return existing.ownerId == job.ownerId &&
                    (existing.status == JobStatus::Queued || existing.status == JobStatus::Processing);
            });
            if (owned >= 4) return std::nullopt;
        }
        store_.save(job);
        jobs_[job.id] = job;
        inFlightRequests_[job.id] = std::move(request);
        queue_.push(job.id);
    }
    cv_.notify_one();
    return job.id;
}

std::optional<Job> JobManager::getJob(const std::string& jobId) const {
    std::lock_guard<std::mutex> lock(mutex_);
    auto it = jobs_.find(jobId);
    if (it == jobs_.end()) return std::nullopt;
    return it->second;
}

std::optional<Job> JobManager::getJobForOwner(const std::string& jobId, const std::string& ownerId) const {
    auto job = getJob(jobId);
    if (!job) return std::nullopt;
    if (job->ownerId != ownerId) return std::nullopt; // deliberately identical to "not found"
    return job;
}

JobManager::Counts JobManager::getCounts() const {
    Counts c;
    std::lock_guard<std::mutex> lock(mutex_);
    for (const auto& [id, job] : jobs_) {
        (void)id;
        switch (job.status) {
            case JobStatus::Queued: ++c.queued; break;
            case JobStatus::Processing: ++c.processing; break;
            case JobStatus::Completed: ++c.completed; break;
            case JobStatus::Failed: ++c.failed; break;
        }
    }
    return c;
}

std::vector<Job> JobManager::listRecent(size_t limit) const {
    std::vector<Job> all;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        all.reserve(jobs_.size());
        for (const auto& [id, job] : jobs_) {
            (void)id;
            all.push_back(job);
        }
    }
    std::sort(all.begin(), all.end(), [](const Job& a, const Job& b) {
        return a.createdAt > b.createdAt;
    });
    if (all.size() > limit) all.resize(limit);
    return all;
}

void JobManager::setStatus(Job& job, JobStatus status) {
    job.status = status;
    job.updatedAt = std::chrono::system_clock::now();
}

void JobManager::workerLoop() {
    while (running_) {
        std::string jobId;
        {
            std::unique_lock<std::mutex> lock(mutex_);
            cv_.wait(lock, [this] { return !queue_.empty() || !running_; });
            if (!running_ && queue_.empty()) return;
            if (queue_.empty()) continue;
            jobId = queue_.front();
            queue_.pop();
        }
        processJob(jobId);
    }
}

void JobManager::processJob(const std::string& jobId) {
    NormalizedRequest request;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        auto reqIt = inFlightRequests_.find(jobId);
        if (reqIt == inFlightRequests_.end()) {
            Logger::instance().error("JobManager", "job " + jobId + " has no in-flight request (bug)");
            return;
        }
        request = reqIt->second;
        auto jobIt = jobs_.find(jobId);
        if (jobIt != jobs_.end()) setStatus(jobIt->second, JobStatus::Processing);
    }
    {
        auto snapshot = getJob(jobId);
        if (snapshot) store_.save(*snapshot);
    }

    Logger::instance().info("JobManager", "processing job " + jobId +
                             " (telegram=" + std::to_string(request.telegramMessages.size()) +
                             " website=" + std::to_string(request.websitePages.size()) + ")");

    std::string prompt = contextBuilder_.build(request);

    LlmCompletionRequest llmReq;
    llmReq.prompt = prompt;
    llmReq.jsonSchema = llmOutputSchemaJson_;
    if (request.protocolVersion == AttachmentProtocol || request.subjects) {
        auto schema = nlohmann::json::parse(llmOutputSchemaJson_);
        auto& item = schema["properties"]["tasks"]["items"];
        if (request.protocolVersion == AttachmentProtocol) {
            item["properties"]["attachment_ids"] = {
                {"type", "array"}, {"items", {{"type", "string"}}}
            };
            item["required"].push_back("attachment_ids");
        }
        if (request.subjects) {
            auto allowed = nlohmann::json::array({nullptr});
            for (const auto& subject : *request.subjects) allowed.push_back(subject.id);
            item["properties"].erase("subject");
            item["properties"]["subject_id"] = {{"enum", allowed}};
            for (auto& field : item["required"]) {
                if (field == "subject") field = "subject_id";
            }
        } else {
            item["properties"].erase("subject_id");
        }
        llmReq.jsonSchema = schema.dump();
    }
    llmReq.maxOutputTokens = config_.maxOutputTokens;

    auto attemptOnce = [&](const std::string& p) {
        LlmCompletionRequest r = llmReq;
        r.prompt = p;
        return llmClient_->complete(r);
    };

    auto finish = [&](JobStatus status, const std::string& code, const std::string& message,
                       std::vector<ExtractedTask> tasks) {
        std::lock_guard<std::mutex> lock(mutex_);
        auto jobIt = jobs_.find(jobId);
        if (jobIt == jobs_.end()) return;
        Job& job = jobIt->second;
        setStatus(job, status);
        job.failureCode = code;
        job.failureMessage = message;
        job.resultTasks = std::move(tasks);
        store_.save(job);
        inFlightRequests_.erase(jobId); // drop raw input from memory once done, per privacy design
    };

    if (request.academicRecognition) {
        auto recognized = recognizeWebsite(*llmClient_,request,config_.maxContextTokens,config_.maxOutputTokens);
        if (!recognized) {
            finish(JobStatus::Failed,"llm_invalid_output","The complete material could not be processed.",{});
            return;
        }
        for (auto& task : *recognized) task.taskId=generateId("task");
        finish(JobStatus::Completed,"","",std::move(*recognized));
        return;
    }

    LlmCompletionResult llmResult = attemptOnce(prompt);

    if (!llmResult.ok) {
        std::string code = llmResult.timedOut ? "llm_timeout" : "llm_unavailable";
        Logger::instance().warn("JobManager", "job " + jobId + " llm call failed: " + code);
        finish(JobStatus::Failed, code, config_.publicApi ? "The processing service did not return a result." : llmResult.errorMessage, {});
        return;
    }

    auto validation = schemaValidator_.validate(llmResult.rawOutputText, request);

    if (!validation.ok) {
        Logger::instance().warn("JobManager", "job " + jobId + " llm output invalid, attempting one repair retry");

        std::ostringstream repairPrompt;
        repairPrompt << prompt << "\n\nYour previous output failed validation for these reasons:\n";
        for (const auto& e : validation.errors) repairPrompt << "- " << e << "\n";
        repairPrompt << "Return corrected JSON only, following the schema exactly.\n";

        LlmCompletionResult repairResult = attemptOnce(repairPrompt.str());
        if (!repairResult.ok) {
            std::string code = repairResult.timedOut ? "llm_timeout" : "llm_unavailable";
            finish(JobStatus::Failed, code, config_.publicApi ? "The processing service did not return a result." : repairResult.errorMessage, {});
            return;
        }
        auto repairValidation = schemaValidator_.validate(repairResult.rawOutputText, request);
        if (!repairValidation.ok) {
            std::ostringstream msg;
            msg << "LLM output failed validation after one repair attempt: ";
            for (size_t i = 0; i < repairValidation.errors.size(); ++i) {
                if (i) msg << "; ";
                msg << repairValidation.errors[i];
            }
            finish(JobStatus::Failed, "llm_invalid_output", msg.str(), {});
            return;
        }
        validation = std::move(repairValidation);
    }

    auto finalTasks = postProcessTasks(std::move(validation.tasks), request.currentDatetime);
    for (auto& t : finalTasks) {
        t.taskId = generateId("task");
    }

    Logger::instance().info("JobManager", "job " + jobId + " completed with " +
                             std::to_string(finalTasks.size()) + " task(s)");
    finish(JobStatus::Completed, "", "", std::move(finalTasks));
}

} // namespace pcserver
