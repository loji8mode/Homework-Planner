#include "JobStore.h"
#include "../util/Logger.h"
#include <nlohmann/json.hpp>
#include <filesystem>
#include <fstream>
#include <cstdint>

namespace pcserver {

using json = nlohmann::json;
namespace fs = std::filesystem;

namespace {

json taskToJson(const ExtractedTask& t) {
    json j;
    j["task_id"] = t.taskId;
    j["subject"] = t.subject.has_value() ? json(*t.subject) : json(nullptr);
    j["subject_id"] = t.subjectId ? json(*t.subjectId) : json(nullptr);
    j["title"] = t.title;
    j["description"] = t.description.has_value() ? json(*t.description) : json(nullptr);
    j["deadline"] = t.deadline.has_value() ? json(*t.deadline) : json(nullptr);
    j["priority"] = t.priority.has_value() ? json(*t.priority) : json(nullptr);
    j["status"] = t.status.has_value() ? json(*t.status) : json(nullptr);
    j["confidence"] = t.confidence;
    json sources = json::array();
    for (const auto& s : t.sources) {
        json sj;
        sj["source_type"] = s.sourceType;
        sj["chat_id"] = s.chatId.has_value() ? json(*s.chatId) : json(nullptr);
        sj["message_id"] = s.messageId.has_value() ? json(*s.messageId) : json(nullptr);
        sj["website_id"] = s.websiteId.has_value() ? json(*s.websiteId) : json(nullptr);
        sj["page_url"] = s.pageUrl.has_value() ? json(*s.pageUrl) : json(nullptr);
        sj["assignment_id"] = s.assignmentId.has_value() ? json(*s.assignmentId) : json(nullptr);
        sources.push_back(sj);
    }
    if (t.academicKind) {
        j["academic_kind"]=*t.academicKind;
        j["work_id"]=t.workId ? json(*t.workId) : json(nullptr);
        if (t.workType) j["work_type"]=*t.workType;
        j["evidence_text"]=t.evidenceText;
        j["deadline_phrase"]=t.deadlinePhrase ? json(*t.deadlinePhrase) : json(nullptr);
        j["deadline_evidence"]=t.deadlineEvidence ? json(*t.deadlineEvidence) : json(nullptr);
        j["uncertain_deadline"]=t.uncertainDeadline;
        if (t.existingAcademicId) j["existing_academic_id"]=*t.existingAcademicId;
    }
    j["sources"] = sources;
    if (!t.attachmentIds.empty()) j["attachment_ids"] = t.attachmentIds;
    return j;
}

ExtractedTask taskFromJson(const json& j) {
    ExtractedTask t;
    t.taskId = j.value("task_id", "");
    if (j.contains("subject_id") && j["subject_id"].is_string()) t.subjectId = j["subject_id"].get<std::string>();
    if (j.contains("subject") && !j["subject"].is_null()) t.subject = j["subject"].get<std::string>();
    t.title = j.value("title", "");
    if (j.contains("description") && !j["description"].is_null()) t.description = j["description"].get<std::string>();
    if (j.contains("deadline") && !j["deadline"].is_null()) t.deadline = j["deadline"].get<std::string>();
    if (j.contains("priority") && !j["priority"].is_null()) t.priority = j["priority"].get<std::string>();
    if (j.contains("status") && !j["status"].is_null()) t.status = j["status"].get<std::string>();
    t.confidence = j.value("confidence", 0.0);
    t.attachmentIds = j.value("attachment_ids", std::vector<std::string>{});
    if (j.contains("academic_kind")) {
        t.academicKind=j["academic_kind"].get<std::string>();
        if (j["work_id"].is_string()) t.workId=j["work_id"].get<std::string>();
        if (j.contains("work_type") && j["work_type"].is_string()) t.workType=j["work_type"].get<std::string>();
        if (j["deadline_phrase"].is_string()) t.deadlinePhrase=j["deadline_phrase"].get<std::string>();
        if (j["deadline_evidence"].is_string()) t.deadlineEvidence=j["deadline_evidence"].get<std::string>();
        t.evidenceText=j.value("evidence_text",std::vector<std::string>{});
        t.uncertainDeadline=j.value("uncertain_deadline",false);
        if (j.contains("existing_academic_id") && j["existing_academic_id"].is_string()) t.existingAcademicId=j["existing_academic_id"].get<std::string>();
    }
    if (j.contains("sources")) {
        for (const auto& sj : j["sources"]) {
            TaskSource s;
            s.sourceType = sj.value("source_type", "");
            if (sj.contains("chat_id") && !sj["chat_id"].is_null()) s.chatId = sj["chat_id"].get<std::string>();
            if (sj.contains("message_id") && !sj["message_id"].is_null()) s.messageId = sj["message_id"].get<std::string>();
            if (sj.contains("website_id") && !sj["website_id"].is_null()) s.websiteId = sj["website_id"].get<std::string>();
            if (sj.contains("page_url") && !sj["page_url"].is_null()) s.pageUrl = sj["page_url"].get<std::string>();
            if (sj.contains("assignment_id") && !sj["assignment_id"].is_null()) s.assignmentId = sj["assignment_id"].get<std::string>();
            t.sources.push_back(std::move(s));
        }
    }
    return t;
}

int64_t toEpochMs(std::chrono::system_clock::time_point tp) {
    return std::chrono::duration_cast<std::chrono::milliseconds>(tp.time_since_epoch()).count();
}

std::chrono::system_clock::time_point fromEpochMs(int64_t ms) {
    return std::chrono::system_clock::time_point(std::chrono::milliseconds(ms));
}

} // namespace

JobStore::JobStore(std::string jobsDir) : jobsDir_(std::move(jobsDir)) {
    std::error_code ec;
    fs::create_directories(jobsDir_, ec);
    if (ec) {
        Logger::instance().error("JobStore", "failed to create jobs dir '" + jobsDir_ + "': " + ec.message());
    }
}

std::string JobStore::pathFor(const std::string& jobId) const {
    return jobsDir_ + "/" + jobId + ".json";
}

void JobStore::save(const Job& job) const {
    json j;
    j["id"] = job.id;
    j["protocol_version"] = job.protocolVersion;
    j["owner_id"] = job.ownerId;
    if (!job.requestDigest.empty()) j["request_digest"] = job.requestDigest;
    j["telegram_source_count"] = job.telegramSourceCount;
    j["website_source_count"] = job.websiteSourceCount;
    j["status"] = jobStatusToString(job.status);
    j["failure_code"] = job.failureCode;
    j["failure_message"] = job.failureMessage;
    j["created_at_ms"] = toEpochMs(job.createdAt);
    j["updated_at_ms"] = toEpochMs(job.updatedAt);
    json tasks = json::array();
    for (const auto& t : job.resultTasks) tasks.push_back(taskToJson(t));
    j["result_tasks"] = tasks;

    std::string tmpPath = pathFor(job.id) + ".tmp";
    std::string finalPath = pathFor(job.id);
    {
        std::ofstream f(tmpPath, std::ios::trunc);
        if (!f.good()) {
            Logger::instance().error("JobStore", "failed to open " + tmpPath + " for writing");
            return;
        }
        f << j.dump();
    }
    std::error_code ec;
    fs::rename(tmpPath, finalPath, ec); // atomic-ish on same filesystem
    if (ec) {
        Logger::instance().error("JobStore", "failed to persist job " + job.id + ": " + ec.message());
    }
}

std::vector<Job> JobStore::loadAll() const {
    std::vector<Job> jobs;
    std::error_code ec;
    if (!fs::exists(jobsDir_, ec)) return jobs;

    for (const auto& entry : fs::directory_iterator(jobsDir_, ec)) {
        if (ec) break;
        if (entry.path().extension() != ".json") continue;

        std::ifstream f(entry.path());
        if (!f.good()) continue;
        json j;
        try {
            f >> j;
        } catch (const std::exception& e) {
            Logger::instance().warn("JobStore", "skipping unreadable job file " +
                                     entry.path().string() + ": " + e.what());
            continue;
        }

        Job job;
        job.id = j.value("id", "");
        job.protocolVersion = j.value("protocol_version", "1.0.0");
        job.ownerId = j.value("owner_id", "");
        job.requestDigest = j.value("request_digest", "");
        job.telegramSourceCount = j.value("telegram_source_count", 0);
        job.websiteSourceCount = j.value("website_source_count", 0);
        std::string statusStr = j.value("status", "failed");
        if (statusStr == "queued") job.status = JobStatus::Queued;
        else if (statusStr == "processing") job.status = JobStatus::Processing;
        else if (statusStr == "completed") job.status = JobStatus::Completed;
        else job.status = JobStatus::Failed;
        job.failureCode = j.value("failure_code", "");
        job.failureMessage = j.value("failure_message", "");
        job.createdAt = fromEpochMs(j.value("created_at_ms", int64_t{0}));
        job.updatedAt = fromEpochMs(j.value("updated_at_ms", int64_t{0}));
        if (j.contains("result_tasks")) {
            for (const auto& tj : j["result_tasks"]) job.resultTasks.push_back(taskFromJson(tj));
        }
        jobs.push_back(std::move(job));
    }
    return jobs;
}

void JobStore::remove(const std::string& jobId) const {
    std::error_code ec;
    fs::remove(pathFor(jobId), ec);
}

} // namespace pcserver
