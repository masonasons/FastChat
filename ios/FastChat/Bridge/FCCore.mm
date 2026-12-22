#import "FCCore.h"
#import "FCBridgeUtil.h"

#include "core/chat_engine.h"
#include "core/database.h"
#include "core/notify.h"
#include "core/sound.h"
#include "core/soundpack.h"
#include "core/speech.h"
#include "core/platform.h"
#include "core/providers/provider.h"
#include "core/settings.h"
#include "core/util.h"
#include "version.h"

#include <thread>

// ---------------------------------------------------------------------------

@implementation FCProviderKind
- (instancetype)initWithInfo:(const ProviderKindInfo&)k {
    if ((self = [super init])) {
        _key = FCStr(k.key);
        _name = FCStr(k.displayName);
        _summary = FCStr(k.description ? k.description : "");
        _defaultBaseUrl = FCStr(k.defaultBaseUrl ? k.defaultBaseUrl : "");
        _keyPageUrl = FCStr(k.keyPageUrl ? k.keyPageUrl : "");
        _needsApiKey = k.needsApiKey;
    }
    return self;
}
@end

@implementation FCProvider
- (instancetype)init {
    if ((self = [super init])) {
        _identifier = _kind = _name = _baseUrl = _apiKey = _defaultModel = @"";
        _enabled = YES;
    }
    return self;
}
- (instancetype)initWithConfig:(const ProviderConfig&)c {
    if ((self = [super init])) {
        _identifier = FCStr(c.id);
        _kind = FCStr(c.kind);
        _name = FCStr(c.name);
        _baseUrl = FCStr(c.baseUrl);
        _apiKey = FCStr(c.apiKey);
        _defaultModel = FCStr(c.defaultModel);
        _enabled = c.enabled;
    }
    return self;
}
- (id)copyWithZone:(NSZone*)zone {
    FCProvider* p = [[FCProvider alloc] init];
    p.identifier = self.identifier;
    p.kind = self.kind;
    p.name = self.name;
    p.baseUrl = self.baseUrl;
    p.apiKey = self.apiKey;
    p.defaultModel = self.defaultModel;
    p.enabled = self.enabled;
    return p;
}
- (NSString*)kindName {
    const ProviderKindInfo* k = FindProviderKind(FCCpp(self.kind));
    return k ? FCStr(k->displayName) : self.kind;
}
// The core's form, keeping what the phone does not edit (admin key, extras).
- (ProviderConfig)configBasedOn:(const ProviderConfig*)existing {
    ProviderConfig c = existing ? *existing : ProviderConfig();
    c.id = FCCpp(self.identifier);
    c.kind = FCCpp(self.kind);
    c.name = FCCpp(self.name);
    c.baseUrl = FCCpp(self.baseUrl);
    c.apiKey = FCCpp(self.apiKey);
    c.defaultModel = FCCpp(self.defaultModel);
    c.enabled = self.enabled;
    return c;
}
@end

@implementation FCModel
- (instancetype)initWithInfo:(const ModelInfo&)m {
    if ((self = [super init])) {
        _identifier = FCStr(m.id);
        _name = FCStr(m.name.empty() ? m.id : m.name);
        std::string d = DescribeModel(m);
        // DescribeModel starts with the name; the summary is what follows it.
        std::string name = m.name.empty() ? m.id : m.name;
        if (StartsWith(d, name + " - ")) d = d.substr(name.size() + 3);
        else if (d == name) d.clear();
        _summary = FCStr(d);
        _free = m.free;
    }
    return self;
}
@end

@implementation FCConversation
- (instancetype)initWithConversation:(const Conversation&)c {
    if ((self = [super init])) {
        _identifier = c.id;
        _hasTitle = !c.title.empty();
        _title = FCStr(c.title.empty() ? FCUntitledName(c.type) : c.title);
        _pinned = c.pinned;
        _updated = [NSDate dateWithTimeIntervalSince1970:static_cast<double>(c.updatedAt)];
        _messageCount = static_cast<NSInteger>(c.messageCount);
        _totalCost = c.totalCost;
        _updatedText = FCStr(FormatAgo(c.updatedAt, NowSeconds()));
        _isChat = c.type == ConversationType::Chat;
    }
    return self;
}
@end

std::string FCUntitledName(ConversationType type) {
    switch (type) {
        case ConversationType::Code: return "Untitled code conversation";
        case ConversationType::Computer: return "Untitled computer use";
        default: return "Untitled chat";
    }
}

bool FCPhoneProviderKind(const ProviderKindInfo& k) {
    // Coding agents (Claude Code, Codex, Freebuff, Antigravity) run as programs,
    // which a phone cannot run; the ChatGPT plan
    // signs in through a browser on this device's own address, not yet done here.
    return k.style != ApiStyle::ClaudeCode && k.style != ApiStyle::Codex && k.style != ApiStyle::Freebuff &&
           k.style != ApiStyle::Antigravity &&
           std::string(k.key) != "chatgpt";
}

std::string FCModelDisplayName(const std::string& providerId, const std::string& modelId) {
    if (modelId.empty()) return "no model";
    ModelInfo info;
    if (AppProviderCache().FindModel(providerId, modelId, info) && !info.name.empty()) return info.name;
    return modelId;
}

// ---------------------------------------------------------------------------

@implementation FCCore

+ (BOOL)startWithError:(NSString**)error {
    static BOOL started = NO;
    if (started) return YES;
    AppSettings().Load();
    std::string dbPath = JoinPath(GetDataDir(), "fastchat.db");
    if (!AppDatabase().Open(dbPath)) {
        if (error) *error = FCStr("FastChat could not open its database: " + AppDatabase().LastError());
        return NO;
    }
    AppProviderCache().Load();
    AppSound().Init();
    ApplyOutputSettings();
    started = YES;
    return YES;
}

+ (NSArray<FCProviderKind*>*)providerKinds {
    NSMutableArray* out = [NSMutableArray array];
    for (const auto& k : ProviderKinds()) {
        if (FCPhoneProviderKind(k)) [out addObject:[[FCProviderKind alloc] initWithInfo:k]];
    }
    return out;
}

+ (FCProviderKind*)providerKindForKey:(NSString*)key {
    const ProviderKindInfo* k = FindProviderKind(FCCpp(key));
    return k ? [[FCProviderKind alloc] initWithInfo:*k] : nil;
}

+ (NSArray<FCProvider*>*)providers {
    NSMutableArray* out = [NSMutableArray array];
    for (const auto& p : AppSettings().providers) {
        const ProviderKindInfo* k = FindProviderKind(p.kind);
        if (k && FCPhoneProviderKind(*k)) [out addObject:[[FCProvider alloc] initWithConfig:p]];
    }
    return out;
}

+ (FCProvider*)providerWithIdentifier:(NSString*)identifier {
    const ProviderConfig* p = AppSettings().FindProvider(FCCpp(identifier));
    return p ? [[FCProvider alloc] initWithConfig:*p] : nil;
}

+ (void)saveProvider:(FCProvider*)provider {
    Settings& s = AppSettings();
    if (provider.identifier.length == 0) provider.identifier = FCStr(NewId());
    ProviderConfig* existing = s.FindProvider(FCCpp(provider.identifier));
    ProviderConfig c = [provider configBasedOn:existing];
    if (existing) *existing = c;
    else s.providers.push_back(c);
    if (s.general.defaultProviderId.empty()) s.general.defaultProviderId = c.id;
    s.Save();
}

+ (void)deleteProviderWithIdentifier:(NSString*)identifier {
    Settings& s = AppSettings();
    std::string id = FCCpp(identifier);
    s.providers.erase(std::remove_if(s.providers.begin(), s.providers.end(),
                                     [&](const ProviderConfig& p) { return p.id == id; }),
                      s.providers.end());
    if (s.general.defaultProviderId == id) {
        s.general.defaultProviderId.clear();
        s.general.defaultModel.clear();
    }
    s.Save();
}

+ (NSString*)defaultProviderIdentifier {
    const ProviderConfig* p = AppSettings().DefaultProvider();
    return p ? FCStr(p->id) : nil;
}

+ (NSString*)defaultModel {
    return FCStr(AppSettings().general.defaultModel);
}

+ (void)setDefaultProvider:(NSString*)identifier model:(NSString*)model {
    Settings& s = AppSettings();
    s.general.defaultProviderId = identifier ? FCCpp(identifier) : std::string();
    s.general.defaultModel = FCCpp(model);
    s.Save();
}

+ (NSString*)modelDisplayNameForProvider:(NSString*)providerId model:(NSString*)model {
    return FCStr(FCModelDisplayName(FCCpp(providerId), FCCpp(model)));
}

+ (void)modelsForProvider:(NSString*)providerId
                  refresh:(BOOL)refresh
               completion:(void (^)(NSArray<FCModel*>*, NSString*))completion {
    std::string id = FCCpp(providerId);
    std::vector<ModelInfo> cached;
    if (!refresh && AppProviderCache().GetModels(id, cached) && !cached.empty()) {
        completion(FCModels(cached), nil);
        return;
    }
    const ProviderConfig* p = AppSettings().FindProvider(id);
    if (!p) {
        completion(@[], @"That provider is gone");
        return;
    }
    ProviderConfig config = *p;
    std::thread([config, completion]() {
        std::vector<ModelInfo> models;
        std::string error;
        bool ok = CreateProvider(config)->ListModels(models, error, nullptr);
        if (ok) AppProviderCache().SetModels(config.id, models);
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(FCModels(models), ok ? nil : FCStr(error.empty() ? "The models could not be listed" : error));
        });
    }).detach();
}

+ (void)testProvider:(FCProvider*)provider model:(NSString*)model completion:(void (^)(NSString*, NSString*))completion {
    ProviderConfig config = [provider configBasedOn:AppSettings().FindProvider(FCCpp(provider.identifier))];
    std::string m = FCCpp(model);
    if (m.empty()) m = CreateProvider(config)->DefaultModel();
    if (m.empty()) {
        completion(nil, @"Choose a model to test with");
        return;
    }
    std::thread([config, m, completion]() {
        ChatResult r = QuickChat(config, m, "Say hello in five words or fewer.", nullptr);
        dispatch_async(dispatch_get_main_queue(), ^{
            if (r.ok) completion(FCStr(Trim(r.text)), nil);
            else completion(nil, FCStr(r.error.empty() ? "No answer" : r.error));
        });
    }).detach();
}

+ (NSString*)chatSystemPrompt { return FCStr(AppSettings().general.chatSystemPrompt); }
+ (void)setChatSystemPrompt:(NSString*)v {
    AppSettings().general.chatSystemPrompt = FCCpp(v);
    AppSettings().Save();
}
+ (BOOL)webTools { return AppSettings().general.webTools; }
+ (void)setWebTools:(BOOL)v {
    AppSettings().general.webTools = v;
    AppSettings().Save();
}
+ (BOOL)autoTitle { return AppSettings().general.autoTitle; }
+ (void)setAutoTitle:(BOOL)v {
    AppSettings().general.autoTitle = v;
    AppSettings().Save();
}
+ (BOOL)confirmDeletes { return AppSettings().general.confirmDeletes; }
+ (void)setConfirmDeletes:(BOOL)v {
    AppSettings().general.confirmDeletes = v;
    AppSettings().Save();
}
+ (BOOL)speakResponses { return AppSettings().speech.speakResponses != static_cast<int>(SpeakResponses::Off); }
+ (void)setSpeakResponses:(BOOL)v {
    AppSettings().speech.speakResponses = static_cast<int>(v ? SpeakResponses::WhenComplete : SpeakResponses::Off);
    AppSettings().Save();
}

// ---- Sounds, speech, events

+ (BOOL)soundsEnabled { return AppSettings().sounds.enabled; }
+ (void)setSoundsEnabled:(BOOL)v { AppSettings().sounds.enabled = v; AppSettings().Save(); }
+ (NSInteger)soundVolume { return AppSettings().sounds.volume; }
+ (void)setSoundVolume:(NSInteger)v {
    AppSettings().sounds.volume = static_cast<int>(std::clamp<NSInteger>(v, 0, 100));
    AppSettings().Save();
    AppSound().SetVolume(AppSettings().sounds.volume);
}
+ (NSString*)soundPack { return FCStr(AppSettings().sounds.pack); }
+ (void)setSoundPack:(NSString*)v { AppSettings().sounds.pack = FCCpp(v); AppSettings().Save(); }
+ (NSArray<NSString*>*)soundPacks {
    NSMutableArray* out = [NSMutableArray array];
    for (const auto& p : ListSoundPacks()) [out addObject:FCStr(p.name)];
    return out;
}
+ (NSString*)importSoundPack:(NSString*)zipPath error:(NSString**)error {
    std::string path = FCCpp(zipPath);
    SoundPackImport r = ImportSoundPackZip(path, SoundPackNameForZip(path));
    if (!r.ok) {
        if (error) *error = FCStr(r.error.empty() ? "That zip has no sounds FastChat can use" : r.error);
        return nil;
    }
    ForgetSoundPackFiles();
    return FCStr(r.name);
}

+ (BOOL)speechEnabled { return AppSettings().speech.enabled; }
+ (void)setSpeechEnabled:(BOOL)v { AppSettings().speech.enabled = v; [self applySpeech]; }
+ (NSString*)speechEngine { return FCStr(AppSettings().speech.engine == "system" ? "system" : "prism"); }
+ (void)setSpeechEngine:(NSString*)v {
    AppSettings().speech.engine = FCCpp(v) == "system" ? "system" : "prism";
    [self applySpeech];
}
+ (NSString*)speechVoice { return FCStr(AppSettings().speech.voice); }
+ (void)setSpeechVoice:(NSString*)v { AppSettings().speech.voice = FCCpp(v); [self applySpeech]; }
+ (NSInteger)speechRate { return AppSettings().speech.rate; }
+ (void)setSpeechRate:(NSInteger)v {
    AppSettings().speech.rate = static_cast<int>(std::clamp<NSInteger>(v, 0, 100));
    [self applySpeech];
}
+ (NSArray<NSString*>*)systemVoices {
    NSMutableArray* out = [NSMutableArray array];
    for (const auto& v : Speech::ListVoices("system", "")) [out addObject:FCStr(v)];
    return out;
}
+ (NSInteger)speakResponsesMode { return AppSettings().speech.speakResponses; }
+ (void)setSpeakResponsesMode:(NSInteger)v {
    AppSettings().speech.speakResponses = static_cast<int>(std::clamp<NSInteger>(v, 0, 2));
    [self applySpeech];
}
+ (BOOL)speakReasoning { return AppSettings().speech.speakReasoning; }
+ (void)setSpeakReasoning:(BOOL)v { AppSettings().speech.speakReasoning = v; [self applySpeech]; }
+ (BOOL)speakToolCalls { return AppSettings().speech.speakToolCalls; }
+ (void)setSpeakToolCalls:(BOOL)v { AppSettings().speech.speakToolCalls = v; [self applySpeech]; }
+ (BOOL)speechInterrupts { return AppSettings().speech.interrupt; }
+ (void)setSpeechInterrupts:(BOOL)v { AppSettings().speech.interrupt = v; [self applySpeech]; }
+ (void)applySpeech {
    AppSettings().Save();
    AppSpeech().Configure(AppSettings().speech);
}
+ (void)speakSample {
    AppSpeech().Speak("This is how FastChat sounds.", true);
}

+ (NSArray<NSString*>*)eventKeys {
    NSMutableArray* out = [NSMutableArray array];
    for (int i = 0; i < static_cast<int>(EventId::Count); i++) {
        EventId id = static_cast<EventId>(i);
        // Code conversations' and agents' events do not happen on a phone.
        if (id == EventId::ToolCall || id == EventId::ToolResult || id == EventId::ToolFailed ||
            id == EventId::TaskStarted || id == EventId::TaskFinished || id == EventId::QuestionAsked) {
            continue;
        }
        [out addObject:FCStr(GetEventInfo(id).key)];
    }
    return out;
}
+ (NSString*)eventLabel:(NSString*)key {
    EventId id = EventFromKey(FCCpp(key));
    return id == EventId::Count ? key : FCStr(GetEventInfo(id).label);
}
+ (BOOL)eventSound:(NSString*)key {
    EventId id = EventFromKey(FCCpp(key));
    return id != EventId::Count && AppSettings().events[static_cast<int>(id)].soundEnabled;
}
+ (BOOL)eventSpeaks:(NSString*)key {
    EventId id = EventFromKey(FCCpp(key));
    return id != EventId::Count && AppSettings().events[static_cast<int>(id)].speakEnabled;
}
+ (NSString*)eventSpeechText:(NSString*)key {
    EventId id = EventFromKey(FCCpp(key));
    return id == EventId::Count ? @"" : FCStr(AppSettings().events[static_cast<int>(id)].speechText);
}
+ (void)setEvent:(NSString*)key sound:(BOOL)sound speaks:(BOOL)speaks text:(NSString*)text {
    EventId id = EventFromKey(FCCpp(key));
    if (id == EventId::Count) return;
    EventConfig& c = AppSettings().events[static_cast<int>(id)];
    c.soundEnabled = sound;
    c.speakEnabled = speaks;
    c.speechText = FCCpp(text);
    AppSettings().Save();
}
+ (void)previewEventSound:(NSString*)key {
    EventId id = EventFromKey(FCCpp(key));
    if (id == EventId::Count) return;
    PreviewEventSound(id, AppSettings().events[static_cast<int>(id)], AppSettings().sounds.pack);
}

+ (NSArray<FCConversation*>*)conversations {
    NSMutableArray* out = [NSMutableArray array];
    for (const auto& c : AppDatabase().ListConversations()) {
        [out addObject:[[FCConversation alloc] initWithConversation:c]];
    }
    return out;
}

+ (FCConversation*)createConversation {
    Conversation c;
    c.type = ConversationType::Chat;
    if (!AppDatabase().CreateConversation(c)) return nil;
    return [[FCConversation alloc] initWithConversation:c];
}

+ (BOOL)deleteConversation:(int64_t)identifier {
    return AppDatabase().DeleteConversation(identifier);
}

+ (BOOL)renameConversation:(int64_t)identifier to:(NSString*)title {
    Conversation c;
    if (!AppDatabase().GetConversation(identifier, c)) return NO;
    c.title = Trim(FCCpp(title));
    return AppDatabase().UpdateConversation(c);
}

+ (BOOL)setConversation:(int64_t)identifier pinned:(BOOL)pinned {
    Conversation c;
    if (!AppDatabase().GetConversation(identifier, c)) return NO;
    c.pinned = pinned;
    return AppDatabase().UpdateConversation(c);
}

+ (NSString*)version {
    return @APP_VERSION;
}

+ (void)setUpForTestsWithServer:(NSString*)serverUrl {
    for (const auto& c : AppDatabase().ListConversations()) AppDatabase().DeleteConversation(c.id);
    Settings& s = AppSettings();
    ProviderConfig p;
    p.id = "test-provider";
    p.kind = "openai_compatible";
    p.name = "Mock";
    p.baseUrl = FCCpp(serverUrl) + "/openai";
    p.apiKey = "test";
    p.defaultModel = "mock-model";
    s.providers = {p};
    s.general.defaultProviderId = p.id;
    s.general.defaultModel = "mock-model";
    s.general.webTools = false;
    s.general.confirmDeletes = false;
    s.remote = RemoteSettings();
    s.Save();
}

@end

NSArray<FCModel*>* FCModels(const std::vector<ModelInfo>& models) {
    NSMutableArray* out = [NSMutableArray arrayWithCapacity:models.size()];
    for (const auto& m : models) [out addObject:[[FCModel alloc] initWithInfo:m]];
    return out;
}
