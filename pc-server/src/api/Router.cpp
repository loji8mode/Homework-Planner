#include "Router.h"
#include <sstream>

namespace pcserver {

namespace {
std::vector<std::string> splitPath(const std::string& path) {
    std::vector<std::string> segs;
    std::istringstream iss(path);
    std::string seg;
    while (std::getline(iss, seg, '/')) {
        if (!seg.empty()) segs.push_back(seg);
    }
    return segs;
}
}

void Router::add(const std::string& method, const std::string& pattern, RouteHandler handler) {
    Route r;
    r.method = method;
    r.segments = splitPath(pattern);
    r.handler = std::move(handler);
    routes_.push_back(std::move(r));
}

bool Router::matchAndExtract(const Route& route, const std::string& path,
                              std::map<std::string, std::string>& params) {
    auto pathSegs = splitPath(path);
    if (pathSegs.size() != route.segments.size()) return false;
    for (size_t i = 0; i < pathSegs.size(); ++i) {
        const std::string& pat = route.segments[i];
        if (pat.size() >= 2 && pat.front() == '{' && pat.back() == '}') {
            params[pat.substr(1, pat.size() - 2)] = pathSegs[i];
        } else if (pat != pathSegs[i]) {
            return false;
        }
    }
    return true;
}

HttpResponse Router::dispatch(const HttpRequest& req) const {
    bool pathMatchedAnyMethod = false;
    for (const auto& route : routes_) {
        std::map<std::string, std::string> params;
        if (!matchAndExtract(route, req.path, params)) continue;
        pathMatchedAnyMethod = true;
        if (route.method == req.method) {
            return route.handler(req, params);
        }
    }
    if (pathMatchedAnyMethod) {
        return HttpResponse::json(405,
            R"({"protocol_version":"1.0.0","error":{"code":"invalid_request","message":"Method not allowed for this path."}})");
    }
    return HttpResponse::json(404,
        R"({"protocol_version":"1.0.0","error":{"code":"not_found","message":"No such endpoint."}})");
}

} // namespace pcserver
