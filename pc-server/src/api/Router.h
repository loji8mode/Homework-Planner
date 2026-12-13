#pragma once
#include "HttpServer.h"
#include <vector>
#include <string>

namespace pcserver {

// Handler that also receives path params extracted from a pattern like
// "/api/v1/jobs/{id}".
using RouteHandler = std::function<HttpResponse(const HttpRequest&, const std::map<std::string, std::string>&)>;

class Router {
public:
    void add(const std::string& method, const std::string& pattern, RouteHandler handler);

    // Suitable to pass directly to HttpServer::setHandler.
    HttpResponse dispatch(const HttpRequest& req) const;

private:
    struct Route {
        std::string method;
        std::vector<std::string> segments; // pattern split by '/', "{x}" = param
        RouteHandler handler;
    };
    std::vector<Route> routes_;

    static bool matchAndExtract(const Route& route, const std::string& path,
                                 std::map<std::string, std::string>& params);
};

} // namespace pcserver
