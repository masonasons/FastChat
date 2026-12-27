#import "FCRemote.h"
#import "FCBridgeUtil.h"

#include "core/brynify.h"
#include "core/notify.h"
#include "core/remote.h"
#include "core/settings.h"
#include "core/util.h"

#include <atomic>
#include <memory>
#include <thread>

namespace {

// The phone asks; it is not one of the devices the others can reach.
BrynifyClient Client() {
    return BrynifyClient(AppSettings().remote.token);
}

// "2026-12-20T10:00:00Z" as seconds since 1970 (0 if it is not that).
int64_t ParseUtc(const std::string& iso) {
    int y, mo, d, h, mi, s;
    if (std::sscanf(iso.c_str(), "%d-%d-%dT%d:%d:%d", &y, &mo, &d, &h, &mi, &s) != 6) return 0;
    struct tm t = {};
    t.tm_year = y - 1900;
    t.tm_mon = mo - 1;
    t.tm_mday = d;
    t.tm_hour = h;
    t.tm_min = mi;
    t.tm_sec = s;
    return static_cast<int64_t>(timegm(&t));
}

std::string PlatformName(const std::string& p) {
    if (p == "windows") return "Windows";
    if (p == "mac") return "Mac";
    if (p == "linux") return "Linux";
    if (p == "ios") return "iPhone";
    return std::string();
}

void SignedOutHere() {
    AppSettings().remote.token.clear();
    AppSettings().Save();
}

}  // namespace

@interface FCDevice ()
@property (nonatomic, readonly) std::string deviceId;
@property (nonatomic, readonly) std::string ownerId;
@end

// Ask a computer (one shared with this account goes through its owner), on a
// worker thread; `done` on the main thread.
static void AskOn(FCDevice* device, const std::string& action, const json& data, int timeoutSec,
                  void (^done)(BrynifyResult r)) {
    BrynifyClient client = Client();
    std::string id = device.deviceId, owner = device.ownerId;
    std::thread([client, id, owner, action, data, timeoutSec, done]() {
        BrynifyResult r = client.Ask(id, action, data, timeoutSec, nullptr, owner);
        dispatch_async(dispatch_get_main_queue(), ^{
            done(r);
        });
    }).detach();
}

static NSString* ErrorOf(const BrynifyResult& r) {
    return r.ok ? nil : FCStr(r.error.empty() ? std::string("No answer") : r.error);
}

@implementation FCDevice
- (instancetype)initWithJson:(const json&)d {
    if ((self = [super init])) {
        _identifier = FCStr(JsonStr(d, "device_id"));
        _name = FCStr(JsonStr(d, "name", JsonStr(d, "device_id")));
        _platform = FCStr(PlatformName(JsonStr(d, "platform")));
        _online = JsonBool(d, "online");
        int64_t seen = ParseUtc(JsonStr(d, "last_seen_at"));
        _lastSeen = seen ? FCStr(FormatAgo(seen, NowSeconds())) : @"";
        _shared = JsonBool(d, "shared");
        _owner = FCStr(_shared ? JsonStr(d, "owner") : std::string());
        _watchOnly = _shared && JsonStr(d, "access") == "view";
        _deviceId = JsonStr(d, "device_id");
        _ownerId = FCCpp(_owner);
    }
    return self;
}
@end

@implementation FCRemoteProvider
- (instancetype)initWithJson:(const json&)p {
    if ((self = [super init])) {
        _identifier = FCStr(JsonStr(p, "id"));
        _name = FCStr(JsonStr(p, "name"));
        _defaultModel = FCStr(JsonStr(p, "default_model"));
    }
    return self;
}
@end

@implementation FCRemoteChoice
- (instancetype)initWithKey:(const std::string&)key label:(const std::string&)label {
    if ((self = [super init])) {
        _key = FCStr(key);
        _label = FCStr(label);
    }
    return self;
}
@end

@implementation FCRemoteConversation
- (instancetype)initWithJson:(const json&)c {
    if ((self = [super init])) {
        _identifier = JsonInt(c, "id");
        ConversationType type = ConversationTypeFromKey(JsonStr(c, "type", "chat"));
        std::string title = JsonStr(c, "title");
        _hasTitle = !title.empty();
        if (title.empty()) {
            std::string folder = JsonStr(c, "folder");
            title = type == ConversationType::Code && !folder.empty()
                        ? PathToUtf8(PathFromUtf8(folder).filename()) + " (code)"
                        : FCUntitledName(type);
        }
        _title = FCStr(title);
        _typeName = FCStr(ConversationTypeName(type));
        _model = FCStr(JsonStr(c, "model"));
        _pinned = JsonBool(c, "pinned");
        _busy = JsonBool(c, "busy");
        _waiting = JsonBool(c, "waiting");
        _updated = FCStr(FormatRelativeTime(JsonInt(c, "updated")));
        _messageCount = static_cast<NSInteger>(JsonInt(c, "count"));
    }
    return self;
}
@end

@implementation FCRemote

+ (BOOL)signedIn { return AppSettings().remote.SignedIn(); }
+ (NSString*)username { return FCStr(AppSettings().remote.username); }
+ (NSString*)registerUrl { return FCStr(BrynifyRegisterUrl()); }

+ (void)signInAs:(NSString*)user password:(NSString*)password completion:(void (^)(NSString*))completion {
    std::string u = Trim(FCCpp(user)), pw = FCCpp(password);
    std::thread([u, pw, completion]() {
        BrynifyClient client;
        BrynifyResult r = client.Login(u, pw);
        std::string token = client.Token();
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!r.ok) {
                completion(FCStr(r.error.empty() ? "You are not signed in." : r.error));
                return;
            }
            RemoteSettings& s = AppSettings().remote;
            s.username = JsonStr(r.data, "username", u);
            s.token = token;
            AppSettings().Save();
            completion(nil);
        });
    }).detach();
}

+ (void)signOut {
    BrynifyClient client = Client();
    std::thread([client]() { client.Logout(); }).detach();
    SignedOutHere();
}

+ (void)devicesWithCompletion:(void (^)(NSArray<FCDevice*>*, NSString*, BOOL))completion {
    BrynifyClient client = Client();
    std::thread([client, completion]() {
        BrynifyResult r = client.Devices();
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!r.ok) {
                if (r.SignedOut()) SignedOutHere();
                completion(@[], FCStr(r.error), r.SignedOut());
                return;
            }
            NSMutableArray* online = [NSMutableArray array];
            NSMutableArray* offline = [NSMutableArray array];
            if (auto it = r.data.find("devices"); it != r.data.end() && it->is_array()) {
                for (const auto& d : *it) {
                    if (JsonBool(d, "this_device")) continue;
                    FCDevice* device = [[FCDevice alloc] initWithJson:d];
                    [(device.online ? online : offline) addObject:device];
                }
            }
            [online addObjectsFromArray:offline];
            completion(online, nil, NO);
        });
    }).detach();
}

+ (void)removeDevice:(NSString*)deviceId completion:(void (^)(NSString*))completion {
    BrynifyClient client = Client();
    std::string device = FCCpp(deviceId);
    std::thread([client, device, completion]() {
        BrynifyResult r = client.RemoveDevice(device);
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(r.ok ? nil : FCStr(r.error));
        });
    }).detach();
}

+ (void)conversationsOn:(FCDevice*)device completion:(void (^)(NSArray<FCRemoteConversation*>*, NSString*))completion {
    AskOn(device, remote::kList, json::object(), 20, ^(BrynifyResult r) {
        if (!r.ok) {
            completion(@[], ErrorOf(r));
            return;
        }
        NSMutableArray* out = [NSMutableArray array];
        if (auto it = r.data.find("conversations"); it != r.data.end() && it->is_array()) {
            for (const auto& c : *it) [out addObject:[[FCRemoteConversation alloc] initWithJson:c]];
        }
        completion(out, nil);
    });
}

+ (void)providersOn:(FCDevice*)device
         completion:(void (^)(NSArray<FCRemoteProvider*>*, NSString*, NSString*, NSString*))completion {
    AskOn(device, remote::kModels, json::object(), remote::kAskTimeoutSec, ^(BrynifyResult r) {
        NSMutableArray* out = [NSMutableArray array];
        if (auto it = r.data.find("providers"); r.ok && it != r.data.end() && it->is_array()) {
            for (const auto& p : *it) [out addObject:[[FCRemoteProvider alloc] initWithJson:p]];
        }
        completion(out, FCStr(JsonStr(r.data, "default")), FCStr(JsonStr(r.data, "code_folder")), ErrorOf(r));
    });
}

+ (void)modelsOn:(FCDevice*)device provider:(NSString*)providerId completion:(void (^)(NSArray<FCModel*>*, NSString*))completion {
    AskOn(device, remote::kModels, {{"provider", FCCpp(providerId)}}, remote::kAskTimeoutSec, ^(BrynifyResult r) {
        std::vector<ModelInfo> models;
        if (auto it = r.data.find("models"); r.ok && it != r.data.end() && it->is_array()) {
            for (const auto& m : *it) {
                ModelInfo info;
                info.id = JsonStr(m, "id");
                info.name = JsonStr(m, "name", info.id);
                models.push_back(info);
            }
        }
        completion(FCModels(models), ErrorOf(r));
    });
}

+ (void)newConversationOn:(FCDevice*)device
                     type:(NSString*)type
                    title:(NSString*)title
                   folder:(NSString*)folder
                 provider:(NSString*)providerId
                    model:(NSString*)model
               completion:(void (^)(int64_t, NSString*))completion {
    json data = {{"type", FCCpp(type)}, {"title", FCCpp(title)}, {"folder", FCCpp(folder)},
                 {"provider", FCCpp(providerId)}, {"model", FCCpp(model)}};
    AskOn(device, remote::kNew, data, remote::kAskTimeoutSec, ^(BrynifyResult r) {
        completion(r.ok ? JsonInt(r.data, "conv") : 0, ErrorOf(r));
    });
}

+ (void)renameConversation:(int64_t)conversation on:(FCDevice*)device to:(NSString*)title completion:(void (^)(NSString*))completion {
    AskOn(device, remote::kSet, {{"conv", conversation}, {"title", FCCpp(title)}}, remote::kAskTimeoutSec,
          ^(BrynifyResult r) { completion(ErrorOf(r)); });
}

+ (void)setConversation:(int64_t)conversation on:(FCDevice*)device pinned:(BOOL)pinned completion:(void (^)(NSString*))completion {
    AskOn(device, remote::kSet, {{"conv", conversation}, {"pinned", static_cast<bool>(pinned)}}, remote::kAskTimeoutSec,
          ^(BrynifyResult r) { completion(ErrorOf(r)); });
}

+ (void)deleteConversation:(int64_t)conversation on:(FCDevice*)device completion:(void (^)(NSString*))completion {
    AskOn(device, remote::kDelete, {{"conv", conversation}}, remote::kAskTimeoutSec,
          ^(BrynifyResult r) { completion(ErrorOf(r)); });
}

@end

// ---------------------------------------------------------------------------

@implementation FCRemoteSession {
    FCDevice* _deviceObj;
    json _details;           // what can be set on it there (null until the first watch)
    bool _watchOnlyAccess;
    std::string _device;
    std::string _deviceNameStr;
    int64_t _conv;
    std::string _title;
    std::vector<Message> _all;
    NSArray<FCMessage*>* _rows;
    // Where the watch is up to.
    bool _loaded;
    int64_t _count;          // messages on the host, counting those left out
    int64_t _turn;
    int64_t _generation;     // the host's count of removals (ids can come back after one); -1 not known
    std::string _rev;
    bool _watching;
    int _failures;
    std::shared_ptr<std::atomic<bool>> _closed;
    // How it is there.
    std::string _model, _provider;
    std::vector<std::string> _statusBar;
    bool _running;
    std::string _status;
    std::string _streamText, _streamReasoning, _streamName;
    // An approval or question waiting there.
    std::string _promptShown, _promptDone;
    FCPrompt* _openPrompt;
    FCResponseSpeech _speech;
    bool _gotText, _gotReasoning;
}

@synthesize delegate = _delegate;

- (instancetype)initWithDevice:(FCDevice*)device conversation:(int64_t)conversationId title:(NSString*)title {
    if ((self = [super init])) {
        _deviceObj = device;
        _watchOnlyAccess = device.watchOnly;
        _device = device.deviceId;
        _deviceNameStr = FCCpp(device.name);
        _conv = conversationId;
        _title = FCCpp(title);
        _rows = @[];
        _turn = -1;
        _generation = -1;
        _closed = std::make_shared<std::atomic<bool>>(true);
        _status = "Connecting to " + _deviceNameStr;
    }
    return self;
}

- (void)dealloc {
    _closed->store(true);
}

- (NSString*)deviceName { return FCStr(_deviceNameStr); }
- (FCDevice*)device { return _deviceObj; }
- (int64_t)conversationIdentifier { return _conv; }
- (BOOL)watchOnly { return _watchOnlyAccess; }

// ---- What it is set to there

- (BOOL)hasDetails { return _details.is_object(); }
- (BOOL)pinned { return JsonBool(_details, "pinned"); }
- (NSString*)providerIdentifier { return FCStr(JsonStr(_details, "provider_id")); }
- (NSString*)modelIdentifier { return FCStr(JsonStr(_details, "model_id")); }
- (NSString*)reasoningEffort { return FCStr(JsonStr(_details, "effort")); }
- (NSArray<NSString*>*)effortChoices {
    NSMutableArray* out = [NSMutableArray array];
    if (auto it = _details.find("effort_levels"); _details.is_object() && it != _details.end() && it->is_array()) {
        for (const auto& e : *it) {
            if (e.is_string()) [out addObject:FCStr(e.get<std::string>())];
        }
    }
    return out;
}
- (NSString*)effortDefault { return FCStr(JsonStr(_details, "effort_default")); }
- (NSString*)permission { return FCStr(JsonStr(_details, "permission")); }
- (NSArray<FCRemoteChoice*>*)permissions {
    NSMutableArray* out = [NSMutableArray array];
    if (auto it = _details.find("permissions"); _details.is_object() && it != _details.end() && it->is_array()) {
        for (const auto& p : *it) [out addObject:[[FCRemoteChoice alloc] initWithKey:JsonStr(p, "key") label:JsonStr(p, "label")]];
    }
    return out;
}
- (json)settingsJson {
    auto it = _details.is_object() ? _details.find("settings") : _details.end();
    return _details.is_object() && it != _details.end() && it->is_object() ? *it : json::object();
}
- (NSString*)systemPrompt {
    json s = [self settingsJson];
    return s.contains("system_prompt") && s["system_prompt"].is_string() ? FCStr(s["system_prompt"].get<std::string>()) : nil;
}
- (NSString*)defaultSystemPrompt { return FCStr(JsonStr([self settingsJson], "default_system_prompt")); }
- (NSNumber*)temperature {
    json s = [self settingsJson];
    return s.contains("temperature") && s["temperature"].is_number() ? @(s["temperature"].get<double>()) : nil;
}
- (NSNumber*)maxTokens {
    json s = [self settingsJson];
    return s.contains("max_tokens") && s["max_tokens"].is_number_integer() ? @(s["max_tokens"].get<int64_t>()) : nil;
}
- (NSNumber*)webTools {
    json s = [self settingsJson];
    return s.contains("web_tools") && s["web_tools"].is_boolean() ? @(s["web_tools"].get<bool>()) : nil;
}
- (BOOL)defaultWebTools { return JsonBool([self settingsJson], "default_web_tools", true); }

// ---- Changing it there

- (void)change:(NSDictionary<NSString*, id>*)changes completion:(void (^)(NSString*))completion {
    json data = {{"conv", _conv}};
    for (NSString* key in changes) {
        id v = changes[key];
        std::string k = FCCpp(key);
        if ([v isKindOfClass:[NSNull class]]) data[k] = nullptr;
        else if ([v isKindOfClass:[NSString class]]) data[k] = FCCpp(v);
        else if ([v isKindOfClass:[NSNumber class]]) {
            NSNumber* n = v;
            const char* type = n.objCType;
            if (strcmp(type, @encode(BOOL)) == 0 || strcmp(type, "c") == 0 || n == (id)kCFBooleanTrue || n == (id)kCFBooleanFalse) {
                data[k] = static_cast<bool>(n.boolValue);
            } else if (strcmp(type, "d") == 0 || strcmp(type, "f") == 0) {
                data[k] = n.doubleValue;
            } else {
                data[k] = static_cast<int64_t>(n.longLongValue);
            }
        }
    }
    __weak FCRemoteSession* weakSelf = self;
    AskOn(_deviceObj, remote::kSet, data, remote::kAskTimeoutSec, ^(BrynifyResult r) {
        if (!r.ok) [weakSelf setStatusText:r.error];
        completion(ErrorOf(r));
    });
}

- (void)edit:(NSString*)op message:(FCMessage*)message completion:(void (^)(NSString*))completion {
    json data = {{"conv", _conv}, {"op", FCCpp(op)}, {"id", message ? message.identifier : 0}};
    AskOn(_deviceObj, remote::kEdit, data, remote::kAskTimeoutSec, ^(BrynifyResult r) { completion(ErrorOf(r)); });
}

- (void)accountWithCompletion:(void (^)(NSString*, NSString*, NSString*))completion {
    AskOn(_deviceObj, remote::kAccount, {{"conv", _conv}}, remote::kAskTimeoutSec, ^(BrynifyResult r) {
        if (!r.ok) completion(nil, nil, ErrorOf(r));
        else completion(FCStr(JsonStr(r.data, "title", "Account")), FCStr(JsonStr(r.data, "text")), nil);
    });
}
- (NSString*)title { return FCStr((_title.empty() ? std::string("Untitled") : _title) + " on " + _deviceNameStr); }
- (BOOL)hasTitle { return !_title.empty(); }
- (NSArray<FCMessage*>*)messages { return _rows; }
- (BOOL)running { return _running; }
- (NSString*)status { return FCStr(_status); }
- (NSString*)streamText { return FCStr(_streamText); }
- (NSString*)streamReasoning { return FCStr(_streamReasoning); }
- (NSString*)streamSpeaker { return FCStr(_streamName.empty() ? _model : _streamName); }
- (NSString*)modelName {
    if (_model.empty()) return FCStr("On " + _deviceNameStr);
    return FCStr(_model + (_provider.empty() ? "" : " on " + _provider) + ", on " + _deviceNameStr);
}
- (NSString*)modelProblem { return nil; }
- (NSArray<NSString*>*)statusFields {
    NSMutableArray* out = [NSMutableArray arrayWithObject:FCStr("On " + _deviceNameStr)];
    for (const auto& f : _statusBar) {
        if (!f.empty()) [out addObject:FCStr(f)];
    }
    return out;
}

- (void)notify:(EventId)event with:(EventContext)ctx {
    ctx.Set("conversation", _title.empty() ? std::string("untitled conversation") : _title);
    if (!_model.empty()) ctx.Set("model", _model);
    if (!_provider.empty()) ctx.Set("provider", _provider);
    NotifyEvent(event, ctx, nullptr);
}

- (void)notify:(EventId)event {
    [self notify:event with:EventContext()];
}

- (void)setStatusText:(const std::string&)status {
    _status = status;
    [self.delegate session:self statusDidChange:FCStr(status)];
}

- (void)rebuildRows {
    NSMutableArray* rows = [NSMutableArray array];
    for (const auto& m : _all) {
        if (FCShowsRow(m, false)) [rows addObject:FCMakeMessage(m)];
    }
    _rows = rows;
}

// ---------------------------------------------------------------------------
// Asking the other computer

- (void)ask:(const char*)action data:(json)data done:(void (^)(BrynifyResult r))done {
    AskOn(_deviceObj, action, data, remote::kAskTimeoutSec, done);
}

- (void)start {
    if (!_closed->load()) return;
    _closed = std::make_shared<std::atomic<bool>>(false);
    _watching = false;
    [self watch];
}

- (void)close {
    _closed->store(true);
}

- (void)watch {
    if (_closed->load() || _watching) return;
    if (!AppSettings().remote.SignedIn()) {
        [self setStatusText:"Not signed in to Brynify"];
        return;
    }
    _watching = true;
    remote::WatchFrom from;
    from.initial = !_loaded;
    from.count = _count;
    from.after = _count > 0 && !_all.empty() ? _all.back().id : 0;
    from.turn = _turn;
    from.textLen = _streamText.size();
    from.reasoningLen = _streamReasoning.size();
    from.rev = _rev;
    from.generation = _generation;
    json data = remote::WatchFromToJson(from);
    data["conv"] = _conv;
    auto closed = _closed;
    __weak FCRemoteSession* weakSelf = self;
    [self ask:remote::kWatch
         data:data
         done:^(BrynifyResult r) {
             FCRemoteSession* s = weakSelf;
             if (!s || closed->load()) return;
             [s watched:r];
         }];
}

- (void)watched:(const BrynifyResult&)r {
    _watching = false;
    if (r.ok) {
        if (_failures > 0 && _loaded) [self setStatusText:"Back in touch with " + _deviceNameStr];
        _failures = 0;
        [self apply:r.data];
        [self watch];
        return;
    }
    if (r.SignedOut()) {
        SignedOutHere();
        [self setStatusText:r.error];
        return;
    }
    if (r.code == "refused") {
        // It answered, and the answer is no (the conversation was deleted there...).
        [self setStatusText:r.error];
        return;
    }
    _failures++;
    [self setStatusText:"Lost touch with " + _deviceNameStr + ": " + r.error + " Trying again."];
    int delay = std::min(30, 2 * _failures);
    auto closed = _closed;
    __weak FCRemoteSession* weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, static_cast<int64_t>(delay) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        if (!closed->load()) [weakSelf watch];
    });
}

- (void)apply:(const json&)r {
    std::string title = JsonStr(r, "title");
    if (title != _title) {
        _title = title;
        [self.delegate sessionTitleDidChange:self];
    }
    _model = JsonStr(r, "model");
    _provider = JsonStr(r, "provider");
    _statusBar.clear();
    if (auto it = r.find("status_bar"); it != r.end() && it->is_array()) {
        for (const auto& f : *it) _statusBar.push_back(f.is_string() ? f.get<std::string>() : std::string());
    }
    bool resync = false;

    // Messages: from scratch, or the new ones.
    std::vector<Message> incoming;
    if (auto it = r.find("messages"); it != r.end() && it->is_array()) {
        for (const auto& j : *it) incoming.push_back(remote::MessageFromJson(j));
    }
    _generation = JsonInt(r, "generation", -1);
    if (auto it = r.find("details"); it != r.end() && it->is_object()) _details = *it;
    if (r.contains("access")) _watchOnlyAccess = JsonStr(r, "access") == "view";
    if (JsonBool(r, "reset")) {
        int64_t omitted = JsonInt(r, "omitted");
        _count = omitted + static_cast<int64_t>(incoming.size());
        _all.clear();
        if (omitted > 0) {
            _all.push_back(MakeNote(NoteKind::Note, std::to_string(omitted) + " earlier messages are on " + _deviceNameStr +
                                                         " and not shown here."));
        }
        for (auto& m : incoming) _all.push_back(std::move(m));
        bool first = !_loaded;
        _loaded = true;
        [self rebuildRows];
        [self.delegate sessionDidReloadMessages:self];
        if (first) [self setStatusText:"Connected to " + _deviceNameStr];
    } else {
        for (auto& m : incoming) {
            _count++;
            _all.push_back(m);
            if (m.role == Role::Assistant && GetNoteKind(m) == NoteKind::None) {
                _speech.Finished(m, nullptr);
                _streamText.clear();
                _streamReasoning.clear();
                _gotText = _gotReasoning = false;
            }
            if (GetNoteKind(m) == NoteKind::Compaction) [self notify:EventId::Compacted];
            if (!FCShowsRow(m, false)) continue;
            _rows = [_rows arrayByAddingObject:FCMakeMessage(m)];
            [self.delegate session:self didAppendMessageAtIndex:static_cast<NSInteger>(_rows.count) - 1];
        }
    }

    // A response in progress, streaming in.
    bool running = JsonBool(r, "running");
    if (running && !_running) {
        _running = true;
        _streamText.clear();
        _streamReasoning.clear();
        _gotText = _gotReasoning = false;
        _speech.Reset();
        _turn = -1;
    }
    if (running) {
        if (auto it = r.find("stream"); it != r.end() && it->is_object()) {
            const json& s = *it;
            int64_t turn = JsonInt(s, "turn");
            _streamName = JsonStr(s, "name");
            if (turn != _turn) {
                _turn = turn;
                _streamText.clear();
                _streamReasoning.clear();
                _gotText = _gotReasoning = false;
                _speech.Reset();
            }
            // Each part continues where ours ends; otherwise that part starts again.
            auto apply = [&](const char* fromKey, const char* key, std::string& have, bool reasoning) {
                size_t from = static_cast<size_t>(std::max<int64_t>(0, JsonInt(s, fromKey)));
                if (from > have.size()) {
                    resync = true;
                    return;
                }
                if (from < have.size()) have.resize(from);
                std::string piece = JsonStr(s, key);
                if (piece.empty()) return;
                bool& got = reasoning ? _gotReasoning : _gotText;
                if (!got) {
                    got = true;
                    [self notify:reasoning ? EventId::ReasoningStarted : EventId::ResponseStarted];
                }
                have += piece;
                _speech.Stream(piece, reasoning, nullptr);
            };
            apply("reasoning_from", "reasoning", _streamReasoning, true);
            apply("text_from", "text", _streamText, false);
        }
        std::string status = JsonStr(r, "status");
        if (!status.empty() && status != _status) [self setStatusText:status];
        [self.delegate sessionStreamDidChange:self];
    } else if (_running) {
        _running = false;
        _streamText.clear();
        _streamReasoning.clear();
        std::string outcome = JsonStr(r, "outcome");
        std::string error = JsonStr(r, "error");
        FCOutcome o = outcome == "stopped" ? FCOutcomeStopped : outcome == "failed" ? FCOutcomeFailed : FCOutcomeDone;
        [self setStatusText:o == FCOutcomeStopped ? std::string("Stopped")
                            : o == FCOutcomeFailed ? "Error: " + error
                                                   : std::string("Done")];
        EventContext ctx;
        if (!error.empty()) ctx.Set("error", error);
        [self notify:o == FCOutcomeStopped ? EventId::GenerationStopped
                     : o == FCOutcomeFailed || !error.empty() ? EventId::ResponseError
                                                              : EventId::ResponseComplete
                with:ctx];
        std::string response;
        for (auto it = _all.rbegin(); it != _all.rend(); ++it) {
            if (it->role == Role::User) break;
            if (it->role == Role::Assistant && !it->content.empty()) {
                response = it->content;
                break;
            }
        }
        [self.delegate sessionStreamDidChange:self];
        [self.delegate session:self didFinishWithOutcome:o error:FCStr(error) responseText:FCStr(response)];
    }

    // An approval or question waiting there: asked here too.
    json prompt = r.contains("prompt") && r["prompt"].is_object() ? r["prompt"] : json();
    std::string id = JsonStr(prompt, "id");
    if (_openPrompt && FCCpp(_openPrompt.identifier) != id) {
        // Answered there (or on another computer).
        FCPrompt* gone = _openPrompt;
        _openPrompt = nil;
        _promptDone = FCCpp(gone.identifier);
        [self.delegate session:self promptWasAnsweredElsewhere:gone];
    }
    if (!id.empty() && id != _promptShown && id != _promptDone && !_openPrompt) {
        _promptShown = id;
        [self showPrompt:prompt];
    }

    _rev = resync || JsonBool(r, "more") ? std::string() : JsonStr(r, "rev");
}

- (void)showPrompt:(const json&)p {
    std::string kind = JsonStr(p, "kind");
    if (kind != "approve" && kind != "permission" && kind != "questions" && kind != "plan") {
        _promptDone = JsonStr(p, "id");
        return;
    }
    FCPrompt* prompt = FCPromptFromJson(p);
    _openPrompt = prompt;
    EventContext ctx;
    if (kind == "questions") {
        ctx.Set("summary", prompt.questions.count ? FCCpp(prompt.questions.firstObject.question) : std::string()).Set("tool", "question");
        [self notify:EventId::QuestionAsked with:ctx];
    } else if (kind == "plan") {
        ctx.Set("summary", "Plan ready").Set("tool", "plan");
        [self notify:EventId::QuestionAsked with:ctx];
    } else {
        ctx.Set("summary", JsonStr(p, "what")).Set("tool", JsonStr(p, "what"));
        [self notify:EventId::ApprovalNeeded with:ctx];
    }
    __weak FCRemoteSession* weakSelf = self;
    [self.delegate session:self
                showPrompt:prompt
                    answer:^(FCPromptAnswer* answer) {
                        FCRemoteSession* s = weakSelf;
                        if (!s || s->_openPrompt != prompt) return;  // answered elsewhere meanwhile
                        s->_openPrompt = nil;
                        s->_promptDone = FCCpp(prompt.identifier);
                        [s setStatusText:"Sending your answer to " + s->_deviceNameStr];
                        json data = {{"conv", s->_conv}, {"prompt", FCCpp(prompt.identifier)},
                                     {"answer", FCPromptAnswerToJson(prompt, answer)}};
                        [s ask:remote::kAnswer
                            data:data
                            done:^(BrynifyResult r) {
                                [weakSelf setStatusText:r.ok ? std::string("Answered")
                                                             : "Your answer did not count: " + r.error];
                            }];
                    }];
}

// ---------------------------------------------------------------------------
// Sending, stopping, whole messages

- (BOOL)send:(NSString*)text error:(NSString**)error {
    if (_watchOnlyAccess) {
        if (error) *error = FCStr(_deviceNameStr + " is shared with you to watch only.");
        return NO;
    }
    if (Trim(FCCpp(text)).empty()) return NO;
    [self sendText:text attachments:@[]];
    return YES;
}

- (void)sendText:(NSString*)text attachments:(NSArray<FCAttachment*>*)attachments {
    std::string message = FCCpp(text);
    std::vector<Attachment> files;
    for (FCAttachment* a in attachments) files.push_back(FCAttachmentData(a));
    if (Trim(message).empty() && files.empty()) return;
    [self setStatusText:files.empty() ? "Sending to " + _deviceNameStr
                                      : "Sending " + std::to_string(files.size()) + (files.size() == 1 ? " file" : " files") +
                                            " to " + _deviceNameStr];
    [self notify:EventId::MessageSent];
    __weak FCRemoteSession* weakSelf = self;
    std::string device = _deviceNameStr;
    BrynifyClient client = Client();
    std::string to = _device, owner = _deviceObj.ownerId;
    int64_t conv = _conv;
    std::thread([client, to, owner, conv, message, files, weakSelf, device]() {
        // Each file goes ahead a piece at a time; then the message, naming them.
        BrynifyResult r;
        json sent = json::array();
        for (const auto& a : files) {
            std::string upload = NewId();
            size_t offset = 0;
            do {
                std::string piece = a.data.substr(offset, remote::kUploadPiece);
                r = client.Ask(to, remote::kUpload,
                               {{"upload", upload}, {"name", a.name}, {"offset", offset}, {"data", Base64Encode(piece)}},
                               remote::kAskTimeoutSec, nullptr, owner);
                if (!r.ok) break;
                offset += piece.size();
            } while (offset < a.data.size());
            if (!r.ok) break;
            sent.push_back({{"upload", upload}, {"name", a.name}});
        }
        if (files.empty() || r.ok) {
            json data = {{"conv", conv}, {"text", message}};
            if (!sent.empty()) data["attachments"] = sent;
            r = client.Ask(to, remote::kSend, data, remote::kAskTimeoutSec, nullptr, owner);
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            void (^done)(BrynifyResult) = ^(BrynifyResult r) {
             FCRemoteSession* s = weakSelf;
             if (!s) return;
             if (r.ok) {
                 [s setStatusText:JsonBool(r.data, "queued") ? "Queued on " + device + ": it goes to the model at its next step"
                                                            : "Sent to " + device];
             } else {
                 [s setStatusText:"Not sent: " + r.error];
                 EventContext ctx;
                 ctx.Set("error", "Not sent: " + r.error);
                 [s notify:EventId::ResponseError with:ctx];
                 [s.delegate session:s didFinishWithOutcome:FCOutcomeFailed error:FCStr("Not sent: " + r.error) responseText:@""];
             }
            };
            done(r);
        });
    }).detach();
}

- (void)stop {
    [self setStatusText:"Stopping"];
    __weak FCRemoteSession* weakSelf = self;
    [self ask:remote::kStop
         data:{{"conv", _conv}}
         done:^(BrynifyResult r) {
             if (!r.ok) [weakSelf setStatusText:"Not stopped: " + r.error];
         }];
}

- (void)fullMessage:(FCMessage*)message completion:(void (^)(FCMessage*, NSString*))completion {
    if (!message.cut) {
        completion(message, nil);
        return;
    }
    // Long messages came cut short: the rest is on the other computer.
    BrynifyClient client = Client();
    std::string device = _device, owner = _deviceObj.ownerId;
    int64_t conv = _conv, id = message.identifier;
    [self setStatusText:"Getting the whole message from " + _deviceNameStr];
    __weak FCRemoteSession* weakSelf = self;
    std::thread([client, device, owner, conv, id, completion, weakSelf]() {
        std::string all, error;
        for (int pieces = 0; pieces < 1000; pieces++) {
            BrynifyResult r = client.Ask(device, remote::kMessage, {{"conv", conv}, {"id", id}, {"offset", all.size()}},
                                         remote::kAskTimeoutSec, nullptr, owner);
            if (!r.ok) {
                error = r.error;
                break;
            }
            std::string piece = JsonStr(r.data, "text");
            all += piece;
            if (JsonBool(r.data, "done") || piece.empty()) break;
        }
        json j = error.empty() ? json::parse(all, nullptr, false) : json();
        dispatch_async(dispatch_get_main_queue(), ^{
            FCRemoteSession* s = weakSelf;
            if (!j.is_object()) {
                if (s) [s setStatusText:"Could not get the whole message"];
                completion(nil, FCStr(error.empty() ? "What came back was not a message." : error));
                return;
            }
            Message full = remote::MessageFromJson(j);
            if (s) {
                for (auto& m : s->_all) {
                    if (m.id == id) m = full;
                }
                [s rebuildRows];
                [s setStatusText:"Ready"];
                [s.delegate sessionDidReloadMessages:s];
            }
            completion(FCMakeMessage(full), nil);
        });
    }).detach();
}

@end
