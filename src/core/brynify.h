#pragma once

// The Brynify account system (account.brynify.me): signing in with a Brynify
// account, this computer as one of the account's devices, and requests between
// the account's devices - what remote sessions are made of (src/core/remote.h).
// Every call blocks: call from a worker thread.

#include <nlohmann/json.hpp>

#include <atomic>
#include <string>

using json = nlohmann::json;

// Fields of JSON from elsewhere, without throwing: a missing field, null, or
// one of another type gives `fallback`.
std::string JsonStr(const json& j, const char* key, const std::string& fallback = {});
bool JsonBool(const json& j, const char* key, bool fallback = false);
int64_t JsonInt(const json& j, const char* key, int64_t fallback = 0);

// The server ("https://account.brynify.me"; FASTCHAT_BRYNIFY_URL for testing).
std::string BrynifyServer();
// FastChat's app key there (FASTCHAT_BRYNIFY_KEY for testing).
std::string BrynifyAppKey();
// Where to make an account.
std::string BrynifyRegisterUrl();
// "windows", "mac" or "linux", as Brynify names them.
const char* BrynifyPlatform();

struct BrynifyResult {
    bool ok = false;
    int status = 0;          // HTTP status (0: no answer)
    std::string error;       // what went wrong, readable
    std::string code;        // the server's error code ("player_session_invalid", "not_found"...)
    json data;               // the answer (an object), when ok
    // The sign-in is no longer good: sign in again.
    bool SignedOut() const { return status == 401; }
};

class BrynifyClient {
public:
    // `token`: the sign-in token (empty to sign in). `deviceId`: this computer
    // as one of the account's devices (empty: not one; it can still send requests).
    BrynifyClient(std::string token = {}, std::string deviceId = {});

    const std::string& Token() const { return m_token; }
    const std::string& DeviceId() const { return m_deviceId; }

    // `wait`: seconds the server may hold the request (long polling).
    BrynifyResult Call(const std::string& method, const std::string& path, const json& body = nullptr,
                       int wait = 0, const std::atomic<bool>* cancel = nullptr) const;

    // Sign in (username or email): data has player_token, username, display_name.
    BrynifyResult Login(const std::string& user, const std::string& password);
    BrynifyResult Me() const;
    BrynifyResult Logout() const;

    // This computer as one of the account's devices.
    BrynifyResult RegisterDevice(const std::string& name, const std::string& appVersion,
                                 const std::atomic<bool>* cancel = nullptr) const;
    // Off the account's list, until FastChat there checks in again.
    BrynifyResult ForgetDevice(const std::string& deviceId) const;
    // Off the list, and signed out there: it stays off until someone signs in
    // on it again. Never ends this client's own sign-in.
    BrynifyResult RemoveDevice(const std::string& deviceId) const;
    // data.devices: device_id, name, platform, online, last_seen_at, this_device;
    // devices other accounts share with this one also have shared (true),
    // owner (their account) and access ("view" or "control").
    BrynifyResult Devices() const;

    // Sharing one of this account's devices with other accounts.
    // data.shares: username, display_name, access, created_at.
    BrynifyResult Shares(const std::string& deviceId) const;
    // `user`: a username or email. `access`: "view" (watch only) or "control".
    BrynifyResult Share(const std::string& deviceId, const std::string& user, const std::string& access) const;
    BrynifyResult SetShareAccess(const std::string& deviceId, const std::string& user, const std::string& access) const;
    BrynifyResult Unshare(const std::string& deviceId, const std::string& user) const;

    // What this device listens on: data.requests (each with id, action, data,
    // from_device). Waits up to `wait` seconds for something to arrive.
    BrynifyResult Inbox(int wait, const std::atomic<bool>* cancel) const;
    BrynifyResult Reply(const std::string& requestId, const json& data, bool ok = true,
                        const std::string& error = {}, const std::atomic<bool>* cancel = nullptr) const;

    // Send `action` to one of the account's devices and wait for its answer,
    // up to `timeoutSec`: data is the answer. A device that answers with an
    // error (ok false) gives ok false and its error. `owner`: the account a
    // device shared with this one belongs to (empty: this account's own).
    BrynifyResult Ask(const std::string& toDevice, const std::string& action, const json& data, int timeoutSec,
                      const std::atomic<bool>* cancel = nullptr, const std::string& owner = {}) const;

private:
    std::string m_token;
    std::string m_deviceId;
};
