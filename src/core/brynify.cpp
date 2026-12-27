#include "core/brynify.h"
#ifdef __APPLE__
#include <TargetConditionals.h>
#endif
#include "core/conversation.h"
#include "core/platform.h"
#include "core/util.h"
#include "version.h"

#include <algorithm>
#include <chrono>
#include <cstdlib>

namespace {

// FastChat's app key on account.brynify.me (project "fastchat"). App keys ship
// inside apps: it only names the app; what an account can reach needs its own sign-in.
const char* kAppKey = "bfy_g_Q3wFOPQG3dRcrE8usCUIvvYqeoB_HKB8";
const char* kServer = "https://account.brynify.me";

std::string Env(const char* name) {
    const char* v = std::getenv(name);
    return v && *v ? std::string(v) : std::string();
}

std::string WithoutTrailingSlash(std::string s) {
    while (!s.empty() && s.back() == '/') s.pop_back();
    return s;
}

}  // namespace

std::string JsonStr(const json& j, const char* key, const std::string& fallback) {
    if (!j.is_object()) return fallback;
    auto it = j.find(key);
    return it != j.end() && it->is_string() ? it->get<std::string>() : fallback;
}

bool JsonBool(const json& j, const char* key, bool fallback) {
    if (!j.is_object()) return fallback;
    auto it = j.find(key);
    return it != j.end() && it->is_boolean() ? it->get<bool>() : fallback;
}

int64_t JsonInt(const json& j, const char* key, int64_t fallback) {
    if (!j.is_object()) return fallback;
    auto it = j.find(key);
    if (it == j.end() || !it->is_number()) return fallback;
    return it->is_number_float() ? static_cast<int64_t>(it->get<double>()) : it->get<int64_t>();
}

std::string BrynifyServer() {
    std::string env = Env("FASTCHAT_BRYNIFY_URL");
    return WithoutTrailingSlash(env.empty() ? std::string(kServer) : env);
}

std::string BrynifyAppKey() {
    std::string env = Env("FASTCHAT_BRYNIFY_KEY");
    return env.empty() ? std::string(kAppKey) : env;
}

std::string BrynifyRegisterUrl() {
    return BrynifyServer() + "/register";
}

const char* BrynifyPlatform() {
#ifdef _WIN32
    return "windows";
#elif defined(__APPLE__) && TARGET_OS_IPHONE
    return "ios";
#elif defined(__APPLE__)
    return "mac";
#else
    return "linux";
#endif
}

BrynifyClient::BrynifyClient(std::string token, std::string deviceId)
    : m_token(std::move(token)), m_deviceId(std::move(deviceId)) {}

BrynifyResult BrynifyClient::Call(const std::string& method, const std::string& path, const json& body, int wait,
                                  const std::atomic<bool>* cancel) const {
    HttpRequest req;
    req.method = method;
    req.url = BrynifyServer() + "/api/v1/game" + path;
    req.headers.emplace_back("X-Game-Key", BrynifyAppKey());
    if (!m_token.empty()) req.headers.emplace_back("X-Player-Token", m_token);
    if (!m_deviceId.empty()) req.headers.emplace_back("X-Device-Id", m_deviceId);
    req.headers.emplace_back("Accept", "application/json");
    if (!body.is_null()) {
        req.headers.emplace_back("Content-Type", "application/json");
        req.body = JsonDump(body);
    }
    req.cancel = cancel;
    req.connectTimeoutMs = 15000;
    req.receiveTimeoutMs = static_cast<unsigned>(std::max(0, wait) + 25) * 1000;
    HttpResponse resp = HttpSend(req);

    BrynifyResult r;
    r.status = resp.status;
    if (resp.cancelled) {
        r.error = "Cancelled";
        return r;
    }
    if (!resp.completed) {
        r.error = "Could not reach " + BrynifyServer() + (resp.error.empty() ? std::string() : ": " + resp.error);
        return r;
    }
    json j = json::parse(resp.body, nullptr, false);
    if (resp.Ok()) {
        r.ok = true;
        r.data = j.is_discarded() ? json::object() : j;
        return r;
    }
    if (j.is_object()) {
        r.code = JsonStr(j, "error");
        r.error = JsonStr(j, "message");
    }
    if (r.error.empty()) r.error = "The account server answered " + std::to_string(resp.status);
    if (resp.status == 401 && r.code == "player_session_invalid") r.error = "Your Brynify sign-in has expired. Sign in again.";
    if (resp.status == 429) r.error = "The account server is getting too many requests from here. Wait a minute, then try again.";
    return r;
}

BrynifyResult BrynifyClient::Login(const std::string& user, const std::string& password) {
    BrynifyResult r = Call("POST", "/auth/login", {{"username", user}, {"password", password}});
    if (r.ok) {
        m_token = JsonStr(r.data, "player_token");
        if (m_token.empty()) {
            r.ok = false;
            r.error = "The account server did not sign you in.";
        }
    } else if (r.status == 401 || r.status == 403) {
        if (r.error.empty()) r.error = "That username or password is not right.";
    }
    return r;
}

BrynifyResult BrynifyClient::Me() const {
    return Call("GET", "/auth/me");
}

BrynifyResult BrynifyClient::Logout() const {
    return Call("POST", "/auth/logout", json::object());
}

BrynifyResult BrynifyClient::RegisterDevice(const std::string& name, const std::string& appVersion,
                                            const std::atomic<bool>* cancel) const {
    return Call("POST", "/devices", {{"name", name}, {"platform", BrynifyPlatform()}, {"app_version", appVersion}}, 0,
                cancel);
}

BrynifyResult BrynifyClient::ForgetDevice(const std::string& deviceId) const {
    return Call("DELETE", "/devices/" + UrlEncode(deviceId));
}

BrynifyResult BrynifyClient::RemoveDevice(const std::string& deviceId) const {
    BrynifyResult r = Call("DELETE", "/devices/" + UrlEncode(deviceId) + "?sign_out=true");
    if (!r.ok && r.code == "not_found") {  // already gone (removed from another computer, say)
        r.ok = true;
        r.error.clear();
    }
    return r;
}

BrynifyResult BrynifyClient::Devices() const {
    return Call("GET", "/devices");
}

BrynifyResult BrynifyClient::Shares(const std::string& deviceId) const {
    return Call("GET", "/devices/" + UrlEncode(deviceId) + "/shares");
}

BrynifyResult BrynifyClient::Share(const std::string& deviceId, const std::string& user, const std::string& access) const {
    return Call("POST", "/devices/" + UrlEncode(deviceId) + "/shares", {{"username", user}, {"access", access}});
}

BrynifyResult BrynifyClient::SetShareAccess(const std::string& deviceId, const std::string& user,
                                            const std::string& access) const {
    return Call("PATCH", "/devices/" + UrlEncode(deviceId) + "/shares/" + UrlEncode(user), {{"access", access}});
}

BrynifyResult BrynifyClient::Unshare(const std::string& deviceId, const std::string& user) const {
    return Call("DELETE", "/devices/" + UrlEncode(deviceId) + "/shares/" + UrlEncode(user));
}

BrynifyResult BrynifyClient::Inbox(int wait, const std::atomic<bool>* cancel) const {
    return Call("GET", "/inbox?wait=" + std::to_string(wait), nullptr, wait, cancel);
}

BrynifyResult BrynifyClient::Reply(const std::string& requestId, const json& data, bool ok, const std::string& error,
                                   const std::atomic<bool>* cancel) const {
    json body = {{"data", data}, {"ok", ok}};
    if (!ok) body["error"] = error;
    return Call("POST", "/requests/" + UrlEncode(requestId) + "/reply", body, 0, cancel);
}

BrynifyResult BrynifyClient::Ask(const std::string& toDevice, const std::string& action, const json& data,
                                 int timeoutSec, const std::atomic<bool>* cancel, const std::string& owner) const {
    using Clock = std::chrono::steady_clock;
    auto deadline = Clock::now() + std::chrono::seconds(std::max(1, timeoutSec));
    auto left = [&]() {
        return static_cast<int>(std::chrono::duration_cast<std::chrono::seconds>(deadline - Clock::now()).count());
    };
    json body = {{"to", toDevice},     {"action", action},
                 {"data", data},       {"want_reply", true},
                 {"ttl", std::max(30, timeoutSec + 10)},
                 {"wait", std::clamp(timeoutSec, 1, 25)}};
    if (!owner.empty()) body["owner"] = owner;
    BrynifyResult r = Call("POST", "/requests", body, std::clamp(timeoutSec, 1, 25), cancel);
    if (!r.ok) {
        if (r.code == "not_found") r.error = "That computer is not one of your devices any more.";
        return r;
    }
    json request = r.data.contains("requests") && r.data["requests"].is_array() && !r.data["requests"].empty()
                       ? r.data["requests"][0]
                       : json::object();
    std::string id = JsonStr(request, "id");
    while (JsonStr(request, "status") != "replied" && JsonStr(request, "status") != "expired") {
        int wait = std::min(left(), 25);
        if (wait <= 0 || id.empty()) break;
        BrynifyResult again = Call("GET", "/requests/" + UrlEncode(id) + "?wait=" + std::to_string(wait), nullptr, wait, cancel);
        if (!again.ok) return again;
        request = again.data;
    }
    BrynifyResult out;
    out.status = 200;
    if (JsonStr(request, "status") != "replied") {
        out.code = "no_answer";
        out.error = "It did not answer. Is FastChat running there, and signed in?";
        return out;
    }
    if (!JsonBool(request, "ok", true)) {
        out.code = "refused";
        out.error = JsonStr(request, "error", "It could not do that.");
        if (out.error.empty()) out.error = "It could not do that.";
        return out;
    }
    out.ok = true;
    out.data = request.contains("reply") ? request["reply"] : json();
    return out;
}
