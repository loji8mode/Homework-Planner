"""Run fictional website fixtures through an isolated localhost PC server."""

import json
import os
from pathlib import Path
import sys
import time
from urllib.request import Request, urlopen


def request(path, payload=None):
    data = None if payload is None else json.dumps(payload, ensure_ascii=False).encode()
    req = Request(
        f"http://127.0.0.1:38162/api/v1/{path}",
        data=data,
        headers={"Authorization": f"Bearer {os.environ['HP_BENCHMARK_FIXTURE_TOKEN']}",
                 "Content-Type": "application/json"},
    )
    with urlopen(req, timeout=15) as response:
        return json.load(response)


def run(cases):
    body = {"protocol_version": "1.1.0", "current_datetime": "2026-11-10T17:00:00",
            "timezone": "Europe/Kyiv", "telegram_messages": [], "website_pages": []}
    for case in cases:
        content = f"Предмет: {case['subject']}\nТема: {case['title']}\n{case['body']}"
        if case["kind"] == "card":
            content = f"Призначене завдання: {case['title']}\n{content}"
            if case["deadline"]:
                content += f"\nЯвний термін: {case['deadline']}"
        page = {"website_id": case["id"], "content": content}
        if case.get("file"):
            page["attachments"] = [{"id": "a1", "filename": case["file"],
                                    "mime_type": "application/pdf"}]
        body["website_pages"].append(page)
    start = time.monotonic()
    job = request("jobs", body)["job_id"]
    while time.monotonic() - start < 400:
        status = request(f"jobs/{job}")
        if status["status"] == "completed":
            result = request(f"jobs/{job}/result")
            return {"seconds": round(time.monotonic() - start, 3), "tasks": result["tasks"]}
        if status["status"] == "failed":
            return {"seconds": round(time.monotonic() - start, 3), "failure": status.get("error", {}),
                    "tasks": []}
        time.sleep(1)
    return {"seconds": round(time.monotonic() - start, 3), "failure": "deadline", "tasks": []}


def score(cases, tasks):
    by_case = {}
    extra = 0
    for task in tasks:
        sources = {s["website_id"] for s in task["sources"] if s["source_type"] == "website"}
        if len(sources) == 1:
            by_case.setdefault(sources.pop(), []).append(task)
        else:
            extra += 1
    tp = fp = fn = subject = due = files = duplicates = 0
    errors = []
    for case in cases:
        found = by_case.get(case["id"], [])
        if not case["assigned"]:
            fp += len(found)
            if found:
                errors.append([case["id"], "false positive"])
        elif not found:
            fn += 1
            errors.append([case["id"], "missed assignment"])
        else:
            tp += 1
            duplicates += len(found) - 1
            fp += len(found) - 1
            subject += found[0].get("subject") == case["subject"]
            due += found[0].get("deadline") == case["deadline"]
            files += sorted(found[0].get("attachment_ids", [])) == (["a1"] if case.get("file") else [])
    fp += extra
    return {"tp": tp, "fp": fp, "fn": fn, "duplicates": duplicates,
            "f1": (2 * tp / (2 * tp + fp + fn)) if tp else 0,
            "subject_exact": [subject, tp], "deadline_exact": [due, tp],
            "attachments_exact": [files, tp], "errors": errors}


def main():
    root = Path(__file__).resolve().parent.parent
    cases = json.loads((root / "test/fixtures/stage6_website_comparison.json").read_text())
    # Exported classifications from the same pure Dart engine, keyed by case.
    classifications = json.loads(Path(sys.argv[1]).read_text())
    routes = {case["id"] for case in cases if classifications[case["id"]] == "medium"}
    structured = [
        {"sources": [{"source_type": "website", "website_id": c["id"]}],
         "subject": c["subject"], "deadline": c["deadline"],
         "attachment_ids": ["a1"] if c.get("file") else []}
        for c in cases if classifications[c["id"]] == "high"
    ]
    print(json.dumps({"mode": "deterministic automatic", **score(cases, structured)}, ensure_ascii=False), flush=True)
    qwen = run(cases)
    print(json.dumps({"mode": "raw Qwen", **score(cases, qwen["tasks"]), **qwen}, ensure_ascii=False), flush=True)
    hybrid = run([case for case in cases if case["id"] in routes])
    print(json.dumps({"mode": "hybrid", **score(cases, structured + hybrid["tasks"]),
                      "routed": sorted(routes), **hybrid}, ensure_ascii=False), flush=True)


if __name__ == "__main__":
    main()
