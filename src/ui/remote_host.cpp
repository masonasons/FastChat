#include "ui/remote_host.h"
#include "ui/conversation_frame.h"
#include "ui/dialogs.h"
#include "ui/main_frame.h"
#include "ui/ui_util.h"
#include "core/attachments.h"
#include "core/database.h"
#include "core/settings.h"
#include "core/util.h"
#include "version.h"

#include <wx/utils.h>

#include <chrono>
#include <filesystem>
#include <fstream>
#include <regex>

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
    return "db:" + std::to_string(c.messageCount) + ":" + std::to_string(c.updatedAt) + ":" + c.title + ":" +
           JsonDump(ConversationSettingsToJson(c.settings)) + (c.pinned ? ":p" : "");
}

// Run `work` on a worker thread, then `done` with its result here, on the UI thread.
template <typename T>
void InBackground(std::function<T()> work, std::function<void(T)> done) {
    std::thread([work = std::move(work), done = std::move(done)]() mutable {
        T result{};
        try {
            result = work();
        } catch (const std::exception& e) {
            AppendLog(std::string("Remote sessions: ") + e.what());
        }
        PostToUi([done = std::move(done), result = std::move(result)]() mutable { done(std::move(result)); });
    }).detach();
}

}  // namespace

BrynifyClient MakeRemoteClient() {
    const RemoteSettings& r = AppSettings().remote;
    return BrynifyClient(r.token, r.host ? r.deviceId : std::string());
}

BrynifyResult AskRemote(const RemoteTarget& t, const std::string& action, const json& data, int timeoutSec) {
    return MakeRemoteClient().Ask(t.deviceId, action, data, timeoutSec, nullptr, t.owner);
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
    // Files sent for messages that were never sent.
    std::error_code ec;
    std::filesystem::remove_all(PathFromUtf8(JoinPath(GetDataDir(), "remote-uploads")), ec);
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
    // Another account this computer is shared with: Brynify says how far
    // (requests from this computer's own account have none, or "owner").
    std::string access = JsonStr(request, "access", "owner");
    if (access.empty()) access = "owner";
    if (!remote::Allowed(access, action)) {
        Refuse(id, RemoteDeviceName() + " is shared with you to watch only.");
        return;
    }

    if (action == remote::kList) {
        Answer(id, ListConversations(access));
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
            Answer(id, BuildWatch(conv, from, access));
            return;
        }
        // Nothing new: answer when something is, or when the wait is up.
        m_watches.push_back({id, access, conv, from, NowMillis() + from.wait * 1000LL});
        if (!m_timer.IsRunning()) m_timer.Start(300);
        return;
    }
    if (action == remote::kSend) {
        std::string text = JsonStr(data, "text");
        // Files sent ahead (remote::kUpload), by the names they had there.
        std::vector<Attachment> attachments;
        std::vector<std::string> used;
        if (auto it = data.find("attachments"); it != data.end() && it->is_array()) {
            for (const auto& a : *it) {
                std::string path = UploadPath(JsonStr(a, "upload"));
                std::string bytes, error;
                Attachment att;
                if (path.empty() || !ReadFileText(path, bytes)) {
                    Refuse(id, "A file for this message did not arrive; send it again.");
                    return;
                }
                if (!MakeAttachment(JsonStr(a, "name", "file"), bytes, att, error)) {
                    Refuse(id, error);
                    return;
                }
                attachments.push_back(std::move(att));
                used.push_back(path);
            }
        }
        if (Trim(text).empty() && attachments.empty()) {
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
        bool sent = frame->RemoteSend(text, attachments, queued, error);
        for (const auto& path : used) {
            std::error_code ec;
            std::filesystem::remove(PathFromUtf8(path), ec);
        }
        if (!sent) {
            Refuse(id, error);
            return;
        }
        Answer(id, {{"sent", true}, {"queued", queued}});
        return;
    }
    if (action == remote::kNew) {
        NewConversation(id, data);
        return;
    }
    if (action == remote::kModels) {
        Models(id, data);
        return;
    }
    if (action == remote::kSet) {
        SetConversation(id, conv, data);
        return;
    }
    if (action == remote::kEdit) {
        EditConversation(id, conv, data);
        return;
    }
    if (action == remote::kUpload) {
        Upload(id, data);
        return;
    }
    if (action == remote::kDelete) {
        if (main->RemoveConversation(conv)) Answer(id, {{"deleted", true}});
        else Refuse(id, gone);
        return;
    }
    if (action == remote::kAccount) {
        Account(id, conv);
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

json RemoteHost::ListConversations(const std::string& access) {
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
            {"access", access}, {"conversations", list}};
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

json RemoteHost::BuildWatch(int64_t conv, const remote::WatchFrom& from, const std::string& access) {
    MainFrame* main = GetMainFrame();
    if (ConversationFrame* frame = main ? main->FindOpen(conv) : nullptr) {
        remote::HostView v = frame->RemoteView();
        json r = remote::BuildWatchReply(v, from, AssistantNameOf);
        r["access"] = access;
        return r;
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
    v.details = RemoteDetailsOf(c);
    json r = remote::BuildWatchReply(v, from, AssistantNameOf);
    r["access"] = access;
    return r;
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
            Answer(w.requestId, BuildWatch(w.conv, w.from, w.access));
            continue;
        }
        keep.push_back(std::move(w));
    }
    m_watches = std::move(keep);
    if (m_watches.empty()) m_timer.Stop();
}

// ---------------------------------------------------------------------------
// What can be set on a conversation, and setting it
// ---------------------------------------------------------------------------

json RemoteDetailsOf(const Conversation& c) {
    const GeneralSettings& g = AppSettings().general;
    json permissions = json::array();
    for (const auto& [key, label] : ConversationFrame::PermissionChoicesOf(c)) permissions.push_back({{"key", key}, {"label", S(label)}});
    const ConversationSettings& s = c.settings;
    std::string globalPrompt = c.type == ConversationType::Code ? g.codeSystemPrompt : g.chatSystemPrompt;
    return {{"effort", s.reasoningEffort},
            {"effort_levels", ConversationFrame::EffortLevelsOf(c)},
            {"effort_default", S(EffortName(g.reasoningEffort))},
            {"permission", ConversationFrame::CurrentPermissionOf(c)},
            {"permissions", permissions},
            {"approval", ConversationFrame::EffectiveApprovalOf(c)},
            {"pinned", c.pinned},
            {"provider_id", s.providerId},
            {"model_id", s.model},
            {"settings",
             {{"system_prompt", s.systemPrompt ? json(*s.systemPrompt) : json()},
              {"default_system_prompt", globalPrompt},
              {"temperature", s.temperature ? json(*s.temperature) : json()},
              {"max_tokens", s.maxTokens ? json(*s.maxTokens) : json()},
              {"web_tools", s.webTools ? json(*s.webTools) : json()},
              {"default_web_tools", g.webTools}}}};
}

bool ApplyRemoteSettings(Conversation& c, const json& changes, std::string& error) {
    ConversationSettings& s = c.settings;
    if (auto it = changes.find("title"); it != changes.end() && it->is_string()) c.title = Trim(it->get<std::string>());
    if (changes.contains("provider") || changes.contains("model")) {
        std::string provider = JsonStr(changes, "provider"), model = JsonStr(changes, "model");
        if (!provider.empty() && !AppSettings().FindProvider(provider)) {
            error = "That provider is not on " + RemoteDeviceName() + ".";
            return false;
        }
        s.providerId = provider;
        s.model = provider.empty() ? std::string() : model;
    }
    if (auto it = changes.find("effort"); it != changes.end() && it->is_string()) {
        std::string effort = it->get<std::string>();
        std::vector<std::string> levels = ConversationFrame::EffortLevelsOf(c);
        if (!effort.empty() && std::find(levels.begin(), levels.end(), effort) == levels.end()) {
            error = "This model has no reasoning effort \"" + effort + "\".";
            return false;
        }
        s.reasoningEffort = effort;
    }
    if (auto it = changes.find("permission"); it != changes.end() && it->is_string()) {
        std::string key = it->get<std::string>();
        bool known = false;
        for (const auto& [k, label] : ConversationFrame::PermissionChoicesOf(c)) known = known || k == key;
        if (!known) {
            error = "That is not a mode this conversation has.";
            return false;
        }
        if (ConversationFrame::UsesClaudeCodeFor(c) || ConversationFrame::UsesAntigravityFor(c)) s.agentMode = key;
        else s.commandApproval = key;
    }
    if (auto it = changes.find("system_prompt"); it != changes.end()) {
        if (it->is_string()) s.systemPrompt = it->get<std::string>();
        else s.systemPrompt.reset();
    }
    if (auto it = changes.find("temperature"); it != changes.end()) {
        if (it->is_number() && it->get<double>() >= 0 && it->get<double>() <= 2) s.temperature = it->get<double>();
        else s.temperature.reset();
    }
    if (auto it = changes.find("max_tokens"); it != changes.end()) {
        if (it->is_number_integer() && it->get<int64_t>() > 0) s.maxTokens = static_cast<int>(std::min<int64_t>(it->get<int64_t>(), 1000000));
        else s.maxTokens.reset();
    }
    if (auto it = changes.find("web_tools"); it != changes.end()) {
        if (it->is_boolean()) s.webTools = it->get<bool>();
        else s.webTools.reset();
    }
    return true;
}

// ---------------------------------------------------------------------------
// New conversations, models, changes, edits, files, accounts
// ---------------------------------------------------------------------------

void RemoteHost::NewConversation(const std::string& id, const json& data) {
    MainFrame* main = GetMainFrame();
    const GeneralSettings& g = AppSettings().general;
    Conversation c;
    c.title = Trim(JsonStr(data, "title"));
    c.type = ConversationTypeFromKey(JsonStr(data, "type", "chat"));
    if (c.type == ConversationType::Code) {
        std::string folder = ResolveFolder(Trim(JsonStr(data, "folder")), g.codeFolder, GetHomeDir());
        if (folder.empty()) {
            Refuse(id, "Say which folder on " + RemoteDeviceName() + " to work in.");
            return;
        }
        if (!PathFromUtf8(folder).is_absolute()) {
            Refuse(id, "Give the folder's full path: " + RemoteDeviceName() + " has no base folder for code conversations.");
            return;
        }
        std::error_code ec;
        std::filesystem::create_directories(PathFromUtf8(folder), ec);  // a new project: make its folder
        if (!std::filesystem::is_directory(PathFromUtf8(folder), ec)) {
            Refuse(id, "Could not make the folder " + folder + " on " + RemoteDeviceName() + ".");
            return;
        }
        c.folder = folder;
    }
    std::string provider = JsonStr(data, "provider");
    if (!provider.empty() && !AppSettings().FindProvider(provider)) {
        Refuse(id, "That provider is not on " + RemoteDeviceName() + ".");
        return;
    }
    c.settings.providerId = provider;
    c.settings.model = provider.empty() ? std::string() : JsonStr(data, "model");
    if (c.title.empty() && !g.autoTitle) {
        c.title = std::string(c.type == ConversationType::Code       ? "Code "
                              : c.type == ConversationType::Computer ? "Computer use "
                                                                     : "Chat ") +
                  FormatLocalTime(NowSeconds());
    }
    if (!AppDatabase().CreateConversation(c)) {
        Refuse(id, "The conversation could not be made: " + AppDatabase().LastError());
        return;
    }
    if (main) main->RefreshList();
    Answer(id, {{"conv", c.id}, {"title", c.title}, {"type", ConversationTypeKey(c.type)}, {"folder", c.folder}});
}

void RemoteHost::Models(const std::string& id, const json& data) {
    const Settings& settings = AppSettings();
    std::string providerId = JsonStr(data, "provider");
    if (providerId.empty()) {
        // The providers, and where code conversations start.
        json providers = json::array();
        for (const auto& p : settings.providers) {
            if (!p.enabled) continue;
            std::string model = p.defaultModel.empty() ? CreateProvider(p)->DefaultModel() : p.defaultModel;
            providers.push_back({{"id", p.id}, {"name", p.name}, {"kind", p.kind},
                                 {"default_model", model.empty() ? std::string() : ModelDisplayName(p.id, model)}});
        }
        const ProviderConfig* def = settings.DefaultProvider();
        std::string defModel;
        if (def) {
            defModel = settings.general.defaultModel.empty() ? CreateProvider(*def)->DefaultModel() : settings.general.defaultModel;
        }
        Answer(id, {{"providers", providers},
                    {"default", def ? ModelDisplayName(def->id, defModel) + " on " + def->name : std::string("none")},
                    {"code_folder", settings.general.codeFolder}});
        return;
    }
    const ProviderConfig* p = settings.FindProvider(providerId);
    if (!p) {
        Refuse(id, "That provider is not on " + RemoteDeviceName() + ".");
        return;
    }
    ProviderConfig config = *p;
    // The models it has listed before; asked for again when there are none yet.
    InBackground<json>(
        [config]() -> json {
          try {
            std::vector<ModelInfo> models;
            if (!AppProviderCache().GetModels(config.id, models) || models.empty()) {
                std::string error;
                if (CreateProvider(config)->ListModels(models, error, nullptr)) AppProviderCache().SetModels(config.id, models);
                else return json{{"error", error}};
            }
            json list = json::array();
            size_t used = 512;
            for (const auto& m : models) {
                json e = {{"id", m.id}, {"name", m.name.empty() ? m.id : m.name}};
                used += JsonDump(e).size() + 1;
                if (used > remote::kReplyBudget) break;
                list.push_back(std::move(e));
            }
            return json{{"models", list}};
          } catch (const std::exception& e) {
            return json{{"error", std::string(e.what())}};
          }
        },
        [this, id](json r) {
            if (!r.is_object() || r.contains("error")) Refuse(id, "Its models could not be listed: " + JsonStr(r, "error", "no answer"));
            else Answer(id, std::move(r));
        });
}

void RemoteHost::SetConversation(const std::string& id, int64_t conv, const json& data) {
    MainFrame* main = GetMainFrame();
    ConversationFrame* frame = main->FindOpen(conv);
    std::string error;
    Conversation c;
    if (!AppDatabase().GetConversation(conv, c)) {
        Refuse(id, "That conversation is not on " + RemoteDeviceName() + " any more.");
        return;
    }
    if (frame) {
        if (!frame->RemoteSet(data, error)) {
            Refuse(id, error);
            return;
        }
    } else {
        if (!ApplyRemoteSettings(c, data, error)) {
            Refuse(id, error);
            return;
        }
        AppDatabase().UpdateConversation(c);
    }
    if (auto it = data.find("pinned"); it != data.end() && it->is_boolean()) {
        Conversation fresh;
        if (AppDatabase().GetConversation(conv, fresh)) {
            fresh.pinned = it->get<bool>();
            AppDatabase().UpdateConversation(fresh);
            if (frame) frame->ConversationUpdated(fresh);
        }
    }
    main->RefreshList();
    Answer(id, {{"changed", true}});
}

void RemoteHost::EditConversation(const std::string& id, int64_t conv, const json& data) {
    ConversationFrame* frame = GetMainFrame()->OpenConversationQuietly(conv);
    if (!frame) {
        Refuse(id, "That conversation is not on " + RemoteDeviceName() + " any more.");
        return;
    }
    std::string error;
    if (frame->RemoteEdit(JsonStr(data, "op"), JsonInt(data, "id"), error)) Answer(id, {{"done", true}});
    else Refuse(id, error);
}

std::string RemoteHost::UploadPath(const std::string& upload) {
    static const std::regex valid("^[A-Za-z0-9]{16,64}$");
    if (!std::regex_match(upload, valid)) return std::string();
    std::string dir = JoinPath(GetDataDir(), "remote-uploads");
    std::error_code ec;
    std::filesystem::create_directories(PathFromUtf8(dir), ec);
    return JoinPath(dir, upload);
}

void RemoteHost::Upload(const std::string& id, const json& data) {
    std::string path = UploadPath(JsonStr(data, "upload"));
    if (path.empty()) {
        Refuse(id, "That is not a file being sent.");
        return;
    }
    std::string piece = Base64Decode(JsonStr(data, "data"));
    int64_t offset = JsonInt(data, "offset");
    std::error_code ec;
    int64_t have = std::filesystem::exists(PathFromUtf8(path), ec) ? static_cast<int64_t>(std::filesystem::file_size(PathFromUtf8(path), ec)) : 0;
    if (offset == 0) have = 0;
    if (offset != have) {
        Refuse(id, "A piece of the file went missing; send it again.");
        return;
    }
    if (static_cast<size_t>(offset) + piece.size() > remote::kMaxUpload) {
        std::filesystem::remove(PathFromUtf8(path), ec);
        Refuse(id, "That file is too large to send to another computer.");
        return;
    }
    std::ofstream out(PathFromUtf8(path), std::ios::binary | (offset == 0 ? std::ios::trunc : std::ios::app));
    out.write(piece.data(), static_cast<std::streamsize>(piece.size()));
    out.close();
    if (!out) {
        Refuse(id, "The file could not be saved on " + RemoteDeviceName() + ".");
        return;
    }
    Answer(id, {{"received", offset + static_cast<int64_t>(piece.size())}});
}

void RemoteHost::Account(const std::string& id, int64_t conv) {
    Conversation c;
    MainFrame* main = GetMainFrame();
    if (ConversationFrame* frame = main->FindOpen(conv)) c = frame->Conv();
    else if (!AppDatabase().GetConversation(conv, c)) {
        Refuse(id, "That conversation is not on " + RemoteDeviceName() + " any more.");
        return;
    }
    ProviderConfig provider;
    std::string model, error;
    if (!ConversationFrame::ResolveModelFor(c, provider, model, error)) {
        Refuse(id, error);
        return;
    }
    InBackground<json>(
        [provider]() {
            try {
                AccountInfo info = CreateProvider(provider)->GetAccountInfo(nullptr);
                AppProviderCache().SetAccount(provider.id, info);
                return json{{"title", "Account: " + provider.name}, {"text", AccountText(provider, info)}};
            } catch (const std::exception& e) {
                return json{{"error", std::string(e.what())}};
            }
        },
        [this, id](json r) {
            if (!r.is_object() || r.contains("error")) Refuse(id, "The account details could not be read: " + JsonStr(r, "error", "no answer"));
            else Answer(id, std::move(r));
        });
}
