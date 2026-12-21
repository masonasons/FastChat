#include "ui/remote_host.h"
#include "ui/conversation_frame.h"
#include "ui/main_frame.h"
#include "ui/ui_util.h"
#include "core/database.h"
#include "core/settings.h"
#include "core/util.h"
#include "version.h"

#include <wx/utils.h>

#include <chrono>

namespace {

// Wait up to `seconds`, waking early when `cancel` is set.
void Pause(int seconds, const std::atomic<bool>& cancel) {
    for (int i = 0; i < seconds * 4 && !cancel.load(); i++) std::this_thread::sleep_for(std::chrono::milliseconds(250));
}

std::string AssistantNameOf(const Message& m) {
    std::string name = ModelDisplayName(m.providerId, m.model);
    return name.empty() ? std::string("Assistant") : name;
}

std::string DbRev(const Conversation& c) {
    return "db:" + std::to_string(c.messageCount) + ":" + std::to_string(c.updatedAt) + ":" + c.title;
}

}  // namespace

BrynifyClient MakeRemoteClient() {
    const RemoteSettings& r = AppSettings().remote;
    return BrynifyClient(r.token, r.host ? r.deviceId : std::string());
}

std::string RemoteDeviceName() {
    const RemoteSettings& r = AppSettings().remote;
    if (!Trim(r.deviceName).empty()) return Trim(r.deviceName);
    std::string host = Trim(S(wxGetHostName()));
    return host.empty() ? std::string("FastChat computer") : host;
}

RemoteHost& AppRemoteHost() {
    static RemoteHost* host = new RemoteHost();  // lives until FastChat ends (Shutdown stops it)
    return *host;
}

RemoteHost::RemoteHost() {
    m_timer.SetOwner(this);
    Bind(wxEVT_TIMER, [this](wxTimerEvent&) { CheckWatches(); });
}

RemoteHost::~RemoteHost() {
    Stop();
}

void RemoteHost::SetState(const std::string& state) {
    if (state == m_state) return;
    m_state = state;
    if (onStateChanged) onStateChanged();
}

void RemoteHost::Apply() {
    RemoteSettings& r = AppSettings().remote;
    if (r.deviceId.empty()) {
        r.deviceId = NewId();
        AppSettings().Save();
    }
    bool want = r.SignedIn() && r.host;
    if (Listening() && (!want || m_listeningAs != RemoteDeviceName())) Stop();
    if (want && !Listening()) Start();
    if (!want) SetState(r.SignedIn() ? "This computer's conversations are not shared with your other computers"
                                     : "Not signed in");
}

void RemoteHost::Shutdown() {
    onStateChanged = nullptr;
    Stop();
}

void RemoteHost::Start() {
    m_cancel = false;
    m_listeningAs = RemoteDeviceName();
    BrynifyClient client = MakeRemoteClient();
    SetState("Connecting to Brynify");
    m_replier = std::thread([this, client]() { SendReplies(client); });
    m_thread = std::thread([this, client, name = m_listeningAs]() { Listen(client, name); });
}

void RemoteHost::Stop() {
    m_cancel = true;
    m_cv.notify_all();
    if (m_thread.joinable()) m_thread.join();
    if (m_replier.joinable()) m_replier.join();
    {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_replies.clear();
    }
    m_watches.clear();
    m_timer.Stop();
}

void RemoteHost::Listen(BrynifyClient client, std::string name) {
    // Say this computer is here, then listen until told to stop.
    int failures = 0;
    while (!m_cancel) {
        BrynifyResult r = client.RegisterDevice(name, APP_VERSION, &m_cancel);
        if (r.ok) break;
        if (m_cancel) return;
        if (r.SignedOut()) {
            PostToUi([this, e = r.error]() { SignedOut(e); });
            return;
        }
        failures++;
        PostToUi([this, e = r.error]() { SetState("Cannot reach Brynify: " + e); });
        Pause(std::min(60, 5 * failures), m_cancel);
    }
    PostToUi([this]() { SetState("Your other computers can reach this one"); });
    failures = 0;
    while (!m_cancel) {
        BrynifyResult r = client.Inbox(25, &m_cancel);
        if (m_cancel) return;
        if (!r.ok) {
            if (r.SignedOut()) {
                PostToUi([this, e = r.error]() { SignedOut(e); });
                return;
            }
            failures++;
            PostToUi([this, e = r.error]() { SetState("Lost touch with Brynify: " + e); });
            Pause(std::min(60, 3 * failures), m_cancel);
            continue;
        }
        if (failures) {
            failures = 0;
            PostToUi([this]() { SetState("Your other computers can reach this one"); });
        }
        if (auto it = r.data.find("requests"); it != r.data.end() && it->is_array()) {
            for (const auto& request : *it) {
                PostToUi([this, request]() {
                    if (!m_cancel) Handle(request);
                });
            }
        }
    }
}

void RemoteHost::SendReplies(BrynifyClient client) {
    while (true) {
        Reply reply;
        {
            std::unique_lock<std::mutex> lock(m_mutex);
            m_cv.wait(lock, [this]() { return m_cancel.load() || !m_replies.empty(); });
            if (m_cancel) return;
            reply = std::move(m_replies.front());
            m_replies.pop_front();
        }
        BrynifyResult r = client.Reply(reply.id, reply.data, reply.ok, reply.error, &m_cancel);
        if (!r.ok && !m_cancel && r.code != "conflict") AppendLog("Remote sessions: a reply was not sent: " + r.error);
    }
}

void RemoteHost::SignedOut(const std::string& why) {
    if (m_thread.joinable()) {
        m_cancel = true;
        m_cv.notify_all();
        // The listener has ended (it posted this on its way out); the replier ends now.
        m_thread.join();
        if (m_replier.joinable()) m_replier.join();
    }
    AppSettings().remote.token.clear();
    AppSettings().Save();
    m_watches.clear();
    m_timer.Stop();
    SetState(why.empty() ? std::string("Signed out of Brynify") : why);
}

void RemoteHost::Answer(const std::string& id, json data) {
    {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_replies.push_back({id, std::move(data), true, {}});
    }
    m_cv.notify_all();
}

void RemoteHost::Refuse(const std::string& id, const std::string& error) {
    {
        std::lock_guard<std::mutex> lock(m_mutex);
        m_replies.push_back({id, json::object(), false, error});
    }
    m_cv.notify_all();
}

// ---------------------------------------------------------------------------
// Requests
// ---------------------------------------------------------------------------

void RemoteHost::Handle(const json& request) {
    std::string id = JsonStr(request, "id");
    std::string action = JsonStr(request, "action");
    json data = request.contains("data") && request["data"].is_object() ? request["data"] : json::object();
    if (id.empty()) return;
    MainFrame* main = GetMainFrame();
    if (!main) {
        Refuse(id, "FastChat is closing there.");
        return;
    }
    int64_t conv = JsonInt(data, "conv");
    std::string gone = "That conversation is not on " + RemoteDeviceName() + " any more.";

    if (action == remote::kList) {
        Answer(id, ListConversations());
        return;
    }
    if (action == remote::kWatch) {
        remote::WatchFrom from = remote::WatchFromJson(data);
        std::string rev;
        if (!CurrentRev(conv, rev)) {
            Refuse(id, gone);
            return;
        }
        if (from.initial || from.rev != rev || from.wait <= 0) {
            Answer(id, BuildWatch(conv, from));
            return;
        }
        // Nothing new: answer when something is, or when the wait is up.
        m_watches.push_back({id, conv, from, NowMillis() + from.wait * 1000LL});
        if (!m_timer.IsRunning()) m_timer.Start(300);
        return;
    }
    if (action == remote::kSend) {
        std::string text = JsonStr(data, "text");
        if (Trim(text).empty()) {
            Refuse(id, "There was nothing to send.");
            return;
        }
        ConversationFrame* frame = main->OpenConversationQuietly(conv);
        if (!frame) {
            Refuse(id, gone);
            return;
        }
        bool queued = false;
        std::string error;
        if (!frame->RemoteSend(text, queued, error)) {
            Refuse(id, error);
            return;
        }
        Answer(id, {{"sent", true}, {"queued", queued}});
        return;
    }
    if (action == remote::kStop) {
        if (ConversationFrame* frame = main->FindOpen(conv); frame && frame->IsBusy()) frame->RemoteStop();
        Answer(id, {{"stopping", true}});
        return;
    }
    if (action == remote::kAnswer) {
        ConversationFrame* frame = main->FindOpen(conv);
        std::string error = "That was already answered.";
        json answer = data.contains("answer") ? data["answer"] : json::object();
        if (frame && frame->RemoteAnswer(JsonStr(data, "prompt"), answer, error)) Answer(id, {{"answered", true}});
        else Refuse(id, error);
        return;
    }
    if (action == remote::kMessage) {
        int64_t messageId = JsonInt(data, "id");
        size_t offset = static_cast<size_t>(std::max<int64_t>(0, JsonInt(data, "offset")));
        std::vector<Message> loaded;
        const std::vector<Message>* messages = nullptr;
        remote::HostView view;
        if (ConversationFrame* frame = main->FindOpen(conv)) {
            view = frame->RemoteView();
            messages = view.messages;
        } else {
            loaded = AppDatabase().LoadMessages(conv);
            messages = &loaded;
        }
        for (const auto& m : *messages) {
            if (m.id != messageId) continue;
            std::string whole = JsonDump(remote::MessageToJson(m, m.role == Role::Assistant ? AssistantNameOf(m) : std::string(), true));
            Answer(id, remote::TextChunk(whole, offset));
            return;
        }
        Refuse(id, "That message is not there any more.");
        return;
    }
    Refuse(id, "FastChat on " + RemoteDeviceName() + " does not know how to do that (" + action +
                   "). It may need updating.");
}

json RemoteHost::ListConversations() {
    json list = json::array();
    size_t used = 256;
    MainFrame* main = GetMainFrame();
    for (const auto& c : AppDatabase().ListConversations()) {
        ConversationFrame* frame = main ? main->FindOpen(c.id) : nullptr;
        std::string model = c.settings.model.empty() ? std::string("default") : ModelDisplayName(c.settings.providerId, c.settings.model);
        bool waiting = false;
        if (frame) {
            remote::HostView v = frame->RemoteView();
            waiting = v.prompt.is_object();
            if (!v.model.empty()) model = v.model;
        }
        json e = {{"id", c.id},           {"title", c.title},
                  {"type", ConversationTypeKey(c.type)},
                  {"folder", c.folder},   {"model", model},
                  {"updated", c.updatedAt}, {"count", c.messageCount},
                  {"pinned", c.pinned},   {"cost", c.totalCost},
                  {"open", frame != nullptr}, {"busy", frame && frame->IsBusy()},
                  {"waiting", waiting}};
        size_t size = JsonDump(e).size() + 1;
        if (used + size > remote::kReplyBudget) break;
        used += size;
        list.push_back(std::move(e));
    }
    return {{"protocol", remote::kProtocol}, {"device", RemoteDeviceName()}, {"version", APP_VERSION},
            {"conversations", list}};
}

// ---------------------------------------------------------------------------
// Watches
// ---------------------------------------------------------------------------

bool RemoteHost::CurrentRev(int64_t conv, std::string& rev) {
    MainFrame* main = GetMainFrame();
    if (ConversationFrame* frame = main ? main->FindOpen(conv) : nullptr) {
        rev = frame->RemoteView().rev;
        return true;
    }
    Conversation c;
    if (!AppDatabase().GetConversation(conv, c)) return false;
    rev = DbRev(c);
    return true;
}

json RemoteHost::BuildWatch(int64_t conv, const remote::WatchFrom& from) {
    MainFrame* main = GetMainFrame();
    if (ConversationFrame* frame = main ? main->FindOpen(conv) : nullptr) {
        remote::HostView v = frame->RemoteView();
        return remote::BuildWatchReply(v, from, AssistantNameOf);
    }
    // Not open here: as it was saved.
    Conversation c;
    AppDatabase().GetConversation(conv, c);
    std::vector<Message> messages = AppDatabase().LoadMessages(conv);
    remote::HostView v;
    v.rev = DbRev(c);
    v.title = c.title;
    v.type = c.type;
    v.folder = c.folder;
    v.messages = &messages;
    const ProviderConfig* p = c.settings.providerId.empty() ? AppSettings().DefaultProvider()
                                                            : AppSettings().FindProvider(c.settings.providerId);
    if (p) {
        std::string model = c.settings.model;
        if (model.empty() && c.settings.providerId.empty()) model = AppSettings().general.defaultModel;
        v.model = model.empty() ? std::string("its default model") : ModelDisplayName(p->id, model);
        v.provider = p->name;
        v.providerKind = p->kind;
    } else {
        v.model = "no model";
    }
    v.status = "Ready";
    return remote::BuildWatchReply(v, from, AssistantNameOf);
}

void RemoteHost::CheckWatches() {
    int64_t now = NowMillis();
    std::vector<Watch> keep;
    for (auto& w : m_watches) {
        std::string rev;
        if (!CurrentRev(w.conv, rev)) {
            Refuse(w.requestId, "That conversation is not on " + RemoteDeviceName() + " any more.");
            continue;
        }
        if (rev != w.from.rev || now >= w.deadlineMs) {
            Answer(w.requestId, BuildWatch(w.conv, w.from));
            continue;
        }
        keep.push_back(std::move(w));
    }
    m_watches = std::move(keep);
    if (m_watches.empty()) m_timer.Stop();
}
