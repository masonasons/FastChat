#pragma once

// Remote sessions, on the computer the conversations are on: while FastChat is
// signed in to a Brynify account and lets the account's other computers in, it
// listens for their requests (src/core/remote.h) and answers them from its
// conversations - open ones from their windows, the rest from the database.

#include "core/brynify.h"
#include "core/remote.h"

#include <wx/wx.h>

#include <atomic>
#include <condition_variable>
#include <deque>
#include <functional>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

// A conversation on another computer, shown and driven from this one (remote sessions).
struct RemoteTarget {
    std::string deviceId;
    std::string deviceName;
    std::string owner;                // the account it belongs to, when it is shared with this one
    std::string access = "owner";     // "owner", "control" or "view" (watch only)
    int64_t conversationId = 0;
    std::string title;
    ConversationType type = ConversationType::Chat;
};

// A client signed in as the settings say; this computer is one of the
// account's devices when it lets the others in.
BrynifyClient MakeRemoteClient();
// Ask that computer (blocking: a worker thread).
BrynifyResult AskRemote(const RemoteTarget& t, const std::string& action, const json& data,
                        int timeoutSec = remote::kAskTimeoutSec);
// What the account's other computers call this one.
std::string RemoteDeviceName();

struct Conversation;
// What can be set on a conversation, for another computer to offer: its
// reasoning effort levels, permission modes, and its own settings.
json RemoteDetailsOf(const Conversation& c);
// Change a conversation as another computer asked (`changes` as remote::kSet
// has them, without the pinned mark). False, with why, if something in it is not allowed.
bool ApplyRemoteSettings(Conversation& c, const json& changes, std::string& error);

class RemoteHost : public wxEvtHandler {
public:
    RemoteHost();
    ~RemoteHost() override;

    // Listen, or stop, as the settings now say (after signing in or out, or a
    // change of name or of letting others in).
    void Apply();
    // Stop for good (FastChat is closing).
    void Shutdown();
    bool Listening() const { return m_thread.joinable(); }
    // How it is going, to show: "Your other computers can reach this one", or what is wrong.
    const std::string& State() const { return m_state; }
    // Called on the UI thread whenever State() changes.
    std::function<void()> onStateChanged;

private:
    struct Reply {
        std::string id;
        json data;
        bool ok = true;
        std::string error;
    };
    struct Watch {
        std::string requestId;
        std::string access;
        int64_t conv = 0;
        remote::WatchFrom from;
        int64_t deadlineMs = 0;
    };

    void Start();
    void Stop();
    void Listen(BrynifyClient client, std::string name);   // worker thread
    void SendReplies(BrynifyClient client);                 // worker thread
    void SetState(const std::string& state);
    void SignedOut(const std::string& why);
    void Handle(const json& request);                       // UI thread
    void Answer(const std::string& id, json data);
    void Refuse(const std::string& id, const std::string& error);
    // Watches
    bool CurrentRev(int64_t conv, std::string& rev);
    json BuildWatch(int64_t conv, const remote::WatchFrom& from, const std::string& access);
    void CheckWatches();
    json ListConversations(const std::string& access);
    // The other requests, each answering (or refusing) `id`.
    void NewConversation(const std::string& id, const json& data);
    void Models(const std::string& id, const json& data);
    void SetConversation(const std::string& id, int64_t conv, const json& data);
    void EditConversation(const std::string& id, int64_t conv, const json& data);
    void Upload(const std::string& id, const json& data);
    void Account(const std::string& id, int64_t conv);
    // Where files sent for the next message wait (a folder in the data folder).
    static std::string UploadPath(const std::string& upload);

    std::thread m_thread;
    std::thread m_replier;
    std::atomic<bool> m_cancel{false};
    std::mutex m_mutex;
    std::condition_variable m_cv;
    std::deque<Reply> m_replies;   // under m_mutex
    std::vector<Watch> m_watches;
    wxTimer m_timer;
    std::string m_state = "Off";
    std::string m_listeningAs;     // the device name it registered with
};

RemoteHost& AppRemoteHost();
