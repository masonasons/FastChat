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

// A client signed in as the settings say; this computer is one of the
// account's devices when it lets the others in.
BrynifyClient MakeRemoteClient();
// What the account's other computers call this one.
std::string RemoteDeviceName();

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
    json BuildWatch(int64_t conv, const remote::WatchFrom& from);
    void CheckWatches();
    json ListConversations();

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
