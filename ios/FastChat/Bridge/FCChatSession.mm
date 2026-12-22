#import "FCChatSession.h"
#import "FCBridgeUtil.h"

#include "core/attachments.h"
#include "core/chat_engine.h"
#include "core/database.h"
#include "core/notify.h"
#include "core/remote.h"
#include "core/settings.h"
#include "core/util.h"

#include <memory>
#include <thread>

class FCListener;

@interface FCAttachment ()
- (instancetype)initWith:(const Attachment&)a;
@end

@interface FCChatSession ()
- (void)onReasoning:(const std::string&)text;
- (void)onText:(const std::string&)text;
- (void)onToolCallStarted:(const std::string&)name;
- (void)onMessage:(Message&)message;
- (void)onToolRunning:(const std::string&)description;
- (void)onApprove:(const std::string&)what answer:(std::function<void(bool)>)answer;
- (void)onFinished:(ChatListener::Outcome)outcome error:(const std::string&)error;
- (void)onStatus:(const std::string&)text;
- (void)onProblem:(const std::string&)error details:(const std::string&)details;
- (void)onQueuedDelivered:(Message&)message;
@end

// The engine's listener: every call arrives on the main thread (ChatRunner's post).
class FCListener : public ChatListener {
public:
    explicit FCListener(FCChatSession* owner) : m_owner(owner) {}
    void OnReasoningDelta(const std::string& text) override { [m_owner onReasoning:text]; }
    void OnTextDelta(const std::string& text) override { [m_owner onText:text]; }
    void OnToolCallStarted(const std::string& toolName) override { [m_owner onToolCallStarted:toolName]; }
    void OnMessage(Message& message) override { [m_owner onMessage:message]; }
    void OnToolRunning(const ToolCall&, const std::string& description) override { [m_owner onToolRunning:description]; }
    void OnApproveCommand(const std::string& what, bool, std::function<void(bool)> answer) override {
        [m_owner onApprove:what answer:std::move(answer)];
    }
    void OnFinished(Outcome outcome, const std::string& error) override { [m_owner onFinished:outcome error:error]; }
    void OnStatus(const std::string& text) override { [m_owner onStatus:text]; }
    void OnProblem(const std::string& error, const std::string& details) override {
        [m_owner onProblem:error details:details];
    }
    void OnQueuedDelivered(Message& message) override { [m_owner onQueuedDelivered:message]; }

private:
    __weak FCChatSession* m_owner;
};

namespace {

FCMessageKind KindOf(const Message& m) {
    switch (GetNoteKind(m)) {
        case NoteKind::Error: return FCMessageKindError;
        case NoteKind::Note: return FCMessageKindNote;
        case NoteKind::Compaction: return FCMessageKindSummary;
        default: break;
    }
    switch (m.role) {
        case Role::User: return FCMessageKindUser;
        case Role::Assistant: return FCMessageKindAssistant;
        case Role::Tool: return FCMessageKindTool;
        default: return FCMessageKindNote;
    }
}

std::string AssistantName(const Message& m) {
    // From another computer: the name it gave (its models are not known here).
    if (std::string given = remote::RemoteName(m); !given.empty()) return given;
    std::string name = FCModelDisplayName(m.providerId, m.model);
    return name.empty() || name == "no model" ? std::string("Assistant") : name;
}

}  // namespace

@implementation FCMessage
- (instancetype)initWithMessage:(const Message&)m {
    if ((self = [super init])) {
        _identifier = m.id;
        _kind = KindOf(m);
        _reasoning = FCStr(m.reasoning);
        _stopped = m.stopReason == "cancelled";
        _attachmentCount = static_cast<NSInteger>(m.images.size());
        std::vector<std::string> blocks = ExtractCodeBlocks(m.content);
        _codeBlockCount = static_cast<NSInteger>(blocks.size());
        std::string code;
        for (const auto& b : blocks) code += (code.empty() ? "" : "\n") + b;
        _codeBlocks = FCStr(code);
        _cut = remote::IsCut(m);
        _timeText = m.createdAt > 0 ? FCStr(FormatAgo(m.createdAt, NowSeconds())) : @"";

        std::string speaker, text = m.content, summary;
        switch (_kind) {
            case FCMessageKindUser:
                speaker = "You";
                summary = "You: " + OneLine(m.content) + AttachmentsSuffix(m);
                break;
            case FCMessageKindAssistant:
                speaker = AssistantName(m);
                if (text.empty() && !m.reasoning.empty()) text = m.reasoning;
                summary = speaker + ": " + (m.content.empty() && !m.reasoning.empty() ? "(thinking only) " : "") + OneLine(text);
                if (_stopped) summary += " (stopped)";
                break;
            case FCMessageKindTool: {
                speaker = "Tool";
                std::string what = m.reasoning.empty() ? m.toolName : m.reasoning;
                summary = "Tool: " + what + (m.toolError ? " (failed)" : "");
                text = what + (m.toolError ? " (failed)" : "") + "\n\n" + m.content;
                _reasoning = @"";
                break;
            }
            case FCMessageKindError:
                speaker = "Error";
                summary = "Error: " + OneLine(m.content);
                break;
            case FCMessageKindSummary: {
                speaker = "Summary";
                int count = 0;
                if (m.providerData.is_object() && m.providerData.contains("fastchat")) {
                    count = m.providerData["fastchat"].value("count", 0);
                }
                summary = "Summary of the " + std::to_string(count) + " earlier messages, which are no longer sent: " +
                          OneLine(m.content, 300);
                break;
            }
            default:
                speaker = "Note";
                summary = OneLine(m.content);
                break;
        }
        _speaker = FCStr(speaker);
        _text = FCStr(text);
        _summary = FCStr(summary);

        // Details: who wrote it, when, what it cost; an error's details.
        std::string d;
        if (m.createdAt > 0) d += "When: " + FormatLocalTime(m.createdAt) + "\n";
        if (_kind == FCMessageKindAssistant) {
            d += "Model: " + speaker + (m.model.empty() || m.model == speaker ? "" : " (" + m.model + ")") + "\n";
            if (m.usage.HasTokens()) {
                d += "Tokens: " + FormatThousands(m.usage.inputTokens) + " in";
                if (m.usage.cachedInputTokens) d += " (" + FormatThousands(m.usage.cachedInputTokens) + " cached)";
                d += ", " + FormatThousands(m.usage.outputTokens) + " out";
                if (m.usage.reasoningTokens) d += " (" + FormatThousands(m.usage.reasoningTokens) + " thinking)";
                d += "\n";
            }
            if (m.usage.cost >= 0) d += "Cost: " + FormatMoney(m.usage.cost) + "\n";
            if (m.durationMs) {
                char seconds[32];
                std::snprintf(seconds, sizeof(seconds), "%.1f seconds", m.durationMs / 1000.0);
                d += std::string("Took: ") + seconds + "\n";
            }
            if (!m.stopReason.empty()) d += "Ended: " + m.stopReason + "\n";
        }
        if (_kind == FCMessageKindError && m.providerData.is_object() && m.providerData.contains("fastchat")) {
            std::string details = m.providerData["fastchat"].value("details", std::string());
            if (!details.empty()) d += "\n" + details;
        }
        _details = FCStr(Trim(d));
    }
    return self;
}
@end

bool FCShowsRow(const Message& m, bool beforeCompaction) {
    if (beforeCompaction) return false;
    if (m.role == Role::Assistant && GetNoteKind(m) == NoteKind::None && Trim(m.content).empty() &&
        Trim(m.reasoning).empty() && m.stopReason != "cancelled") {
        return false;
    }
    if (m.role == Role::System && GetNoteKind(m) == NoteKind::None) return false;
    return true;
}

FCMessage* FCMakeMessage(const Message& m) {
    return [[FCMessage alloc] initWithMessage:m];
}

@implementation FCAttachment {
@public
    Attachment _a;
}

+ (instancetype)attachmentWithName:(NSString*)name data:(NSData*)data error:(NSString**)error {
    Attachment a;
    std::string problem;
    std::string bytes(static_cast<const char*>(data.bytes), data.length);
    if (!MakeAttachment(FCCpp(name), bytes, a, problem)) {
        if (error) *error = FCStr(problem);
        return nil;
    }
    // A chat has no folder for other files: only small ones go, in its text.
    if (std::string why = AttachmentProblem(a, false); !why.empty()) {
        if (error) *error = FCStr(why);
        return nil;
    }
    return [[FCAttachment alloc] initWith:a];
}

- (instancetype)initWith:(const Attachment&)a {
    if ((self = [super init])) _a = a;
    return self;
}

- (NSString*)name { return FCStr(_a.name); }
- (NSString*)summary { return FCStr(DescribeAttachment(_a)); }
- (BOOL)isImage { return _a.IsImageOrPdf() && _a.mediaType != "application/pdf"; }
@end

const Attachment& FCAttachmentData(FCAttachment* attachment) {
    return attachment->_a;
}

@implementation FCChatSession {
    Conversation _conv;
    std::vector<Message> _all;       // every message, as in the database
    std::vector<size_t> _rows;       // which of them are rows
    NSArray<FCMessage*>* _rowObjects;
    std::shared_ptr<ChatRunner> _runner;
    std::unique_ptr<FCListener> _listener;
    std::string _streamText, _streamReasoning, _streamModel, _streamProvider;
    bool _gotText, _gotReasoning;
    FCResponseSpeech _speech;
    int64_t _turnStartMs;
}

@synthesize delegate = _delegate;
@synthesize status = _status;

- (instancetype)initWithConversation:(int64_t)identifier {
    if (!(self = [super init])) return nil;
    if (!AppDatabase().GetConversation(identifier, _conv)) return nil;
    _all = AppDatabase().LoadMessages(identifier);
    _listener = std::make_unique<FCListener>(self);
    _runner = std::make_shared<ChatRunner>([](std::function<void()> fn) {
        dispatch_async(dispatch_get_main_queue(), ^{
            fn();
        });
    });
    _runner->SetListener(_listener.get());
    _status = @"";
    [self rebuildRows];
    return self;
}

- (void)dealloc {
    if (_runner) {
        _runner->SetListener(nullptr);
        _runner->Stop();
    }
}

// ---------------------------------------------------------------------------
// Rows

// A turn that only calls tools has no row of its own (its results show what it
// did); messages before the latest compaction are left out, as the model no
// longer sees them.
- (BOOL)showsRow:(size_t)i before:(const std::vector<bool>&)before {
    return FCShowsRow(_all[i], i < before.size() && before[i]);
}

- (void)rebuildRows {
    _rows.clear();
    std::vector<bool> before = BeforeLatestCompaction(_all);
    NSMutableArray* objects = [NSMutableArray array];
    for (size_t i = 0; i < _all.size(); i++) {
        if (![self showsRow:i before:before]) continue;
        _rows.push_back(i);
        [objects addObject:FCMakeMessage(_all[i])];
    }
    _rowObjects = objects;
}

- (NSArray<FCMessage*>*)messages {
    return _rowObjects;
}

// The index in _all of a row's message, or -1.
- (NSInteger)indexOf:(FCMessage*)message {
    for (size_t i = 0; i < _all.size(); i++) {
        if (_all[i].id == message.identifier) return static_cast<NSInteger>(i);
    }
    return -1;
}

// ---------------------------------------------------------------------------
// The conversation

- (int64_t)conversationIdentifier { return _conv.id; }
- (NSString*)title { return FCStr(_conv.title.empty() ? FCUntitledName(_conv.type) : _conv.title); }
- (BOOL)hasTitle { return !_conv.title.empty(); }
- (BOOL)running { return _runner->Running(); }
- (NSString*)streamText { return FCStr(_streamText); }
- (NSString*)streamReasoning { return FCStr(_streamReasoning); }
- (NSString*)streamSpeaker { return FCStr(FCModelDisplayName(_streamProvider, _streamModel)); }
- (NSString*)providerIdentifier { return FCStr(_conv.settings.providerId); }
- (NSString*)modelIdentifier { return FCStr(_conv.settings.model); }

- (BOOL)resolve:(ProviderConfig&)provider model:(std::string&)model error:(std::string&)error {
    const Settings& s = AppSettings();
    const ProviderConfig* p = nullptr;
    if (!_conv.settings.providerId.empty()) {
        p = s.FindProvider(_conv.settings.providerId);
        if (!p) {
            error = "Its provider was removed: choose a model";
            return NO;
        }
        model = _conv.settings.model;
    } else {
        p = s.DefaultProvider();
        if (!p) {
            error = "No provider: add one in Settings";
            return NO;
        }
        model = s.general.defaultModel;
    }
    if (model.empty()) model = CreateProvider(*p)->DefaultModel();
    if (model.empty()) {
        error = "No model chosen";
        return NO;
    }
    provider = *p;
    return YES;
}

- (NSString*)modelName {
    ProviderConfig p;
    std::string model, error;
    if (![self resolve:p model:model error:error]) return @"No model";
    return FCStr(FCModelDisplayName(p.id, model) + " on " + p.name);
}

- (NSString*)modelProblem {
    ProviderConfig p;
    std::string model, error;
    if ([self resolve:p model:model error:error]) return nil;
    return FCStr(error);
}

- (std::string)systemPromptText {
    return _conv.settings.systemPrompt ? *_conv.settings.systemPrompt : AppSettings().general.chatSystemPrompt;
}

- (NSString*)systemPrompt {
    return _conv.settings.systemPrompt ? FCStr(*_conv.settings.systemPrompt) : nil;
}

- (void)setSystemPrompt:(NSString*)prompt {
    if (prompt) _conv.settings.systemPrompt = FCCpp(prompt);
    else _conv.settings.systemPrompt.reset();
    AppDatabase().UpdateConversation(_conv);
}

- (void)setProvider:(NSString*)providerIdentifier model:(NSString*)model {
    _conv.settings.providerId = FCCpp(providerIdentifier);
    _conv.settings.model = FCCpp(model);
    AppDatabase().UpdateConversation(_conv);
    [self.delegate session:self statusDidChange:self.status];
}

- (void)rename:(NSString*)title {
    _conv.title = Trim(FCCpp(title));
    AppDatabase().UpdateConversation(_conv);
    [self.delegate sessionTitleDidChange:self];
}

- (int64_t)contextUsed:(bool&)exact {
    int lastUsage = -1, lastCompaction = -1;
    for (int i = static_cast<int>(_all.size()) - 1; i >= 0; i--) {
        if (lastUsage < 0 && _all[i].role == Role::Assistant && _all[i].usage.HasTokens()) lastUsage = i;
        if (lastCompaction < 0 && GetNoteKind(_all[i]) == NoteKind::Compaction) lastCompaction = i;
    }
    if (lastUsage > lastCompaction) {
        exact = true;
        int64_t used = _all[lastUsage].usage.inputTokens + _all[lastUsage].usage.outputTokens;
        for (size_t i = lastUsage + 1; i < _all.size(); i++) {
            if (GetNoteKind(_all[i]) == NoteKind::None) used += EstimateTokens(_all[i].content);
        }
        return used;
    }
    exact = false;
    int64_t used = EstimateTokens([self systemPromptText]);
    for (const auto& m : ContextMessages(_all)) used += EstimateTokens(m.content) + EstimateTokens(m.reasoning) / 2;
    return used;
}

- (NSArray<NSString*>*)statusFields {
    NSMutableArray* fields = [NSMutableArray array];
    ProviderConfig provider;
    std::string model, error;
    if (![self resolve:provider model:model error:error]) {
        [fields addObject:FCStr(error)];
        return fields;
    }
    [fields addObject:FCStr(FCModelDisplayName(provider.id, model) + " on " + provider.name)];
    ModelInfo info;
    AppProviderCache().FindModel(provider.id, model, info);
    bool exact = false;
    int64_t used = [self contextUsed:exact];
    std::string ctx = "Context " + std::string(exact ? "" : "about ") + FormatTokensShort(used);
    if (info.contextLength > 0) {
        ctx += " of " + FormatTokensShort(info.contextLength) + " (" +
               FormatPercent(static_cast<double>(used) / info.contextLength) + ")";
    }
    [fields addObject:FCStr(ctx)];
    double total = 0;
    bool anyCost = false;
    const Message* last = nullptr;
    for (const auto& m : _all) {
        if (m.role != Role::Assistant) continue;
        if (m.usage.cost >= 0) {
            total += m.usage.cost;
            anyCost = true;
        }
        if (m.usage.HasTokens()) last = &m;
    }
    if (last) {
        std::string usage = "Last response " + FormatTokensShort(last->usage.inputTokens) + " in, " +
                            FormatTokensShort(last->usage.outputTokens) + " out";
        if (last->usage.cost >= 0) usage += ", " + FormatMoney(last->usage.cost);
        if (anyCost) usage += "; total " + FormatMoney(total);
        [fields addObject:FCStr(usage)];
    }
    AccountInfo account;
    if (AppProviderCache().GetAccount(provider.id, account)) {
        if (account.creditsRemaining >= 0) [fields addObject:FCStr("Credits " + FormatMoney(account.creditsRemaining))];
        else if (!account.summary.empty()) [fields addObject:FCStr(account.summary)];
    }
    return fields;
}

- (EventContext)context {
    EventContext ctx;
    ctx.Set("conversation", _conv.title.empty() ? std::string("untitled conversation") : _conv.title);
    ProviderConfig provider;
    std::string model, error;
    if ([self resolve:provider model:model error:error]) {
        ctx.Set("model", FCModelDisplayName(provider.id, model));
        ctx.Set("provider", provider.name);
    }
    return ctx;
}

- (void)notify:(EventId)event {
    NotifyEvent(event, [self context], &_conv.settings);
}

- (void)openedNew:(BOOL)isNew {
    [self notify:isNew ? EventId::ConversationCreated : EventId::ConversationOpened];
}

- (void)setStatusText:(NSString*)status {
    _status = [status copy];
    [self.delegate session:self statusDidChange:_status];
}

// ---------------------------------------------------------------------------
// Sending

- (BOOL)send:(NSString*)text error:(NSString**)error {
    return [self sendText:text attachments:@[] error:error];
}

- (BOOL)sendText:(NSString*)text attachments:(NSArray<FCAttachment*>*)attachments error:(NSString**)error {
    std::string content = FCCpp(text);
    std::vector<Attachment> files;
    for (FCAttachment* a in attachments) files.push_back(a->_a);
    if (Trim(content).empty() && files.empty()) return NO;
    if (_runner->Running()) {
        // Sent while it works: it goes to the model at its next step.
        Message queued;
        queued.role = Role::User;
        queued.conversationId = _conv.id;
        queued.content = content;
        AttachToMessage(queued, files);
        _runner->Enqueue(queued);
        [self notify:EventId::MessageSent];
        [self setStatusText:@"Queued: it goes to the model at its next step"];
        return YES;
    }
    ProviderConfig provider;
    std::string model, problem;
    if (![self resolve:provider model:model error:problem]) {
        if (error) *error = FCStr(problem);
        return NO;
    }
    Message m;
    m.role = Role::User;
    m.conversationId = _conv.id;
    m.content = content;
    AttachToMessage(m, files);
    if (!AppDatabase().AddMessage(m)) {
        if (error) *error = FCStr("The message could not be saved: " + AppDatabase().LastError());
        return NO;
    }
    [self appendMessage:m];
    [self notify:EventId::MessageSent];
    return [self startTurn:error];
}

- (BOOL)startTurn:(NSString**)error {
    if (_runner->Running()) return NO;
    ProviderConfig provider;
    std::string model, problem;
    if (![self resolve:provider model:model error:problem]) {
        if (error) *error = FCStr(problem);
        return NO;
    }
    const GeneralSettings& g = AppSettings().general;
    ChatTurn turn;
    turn.provider = provider;
    turn.request.model = model;
    turn.request.systemPrompt = [self systemPromptText];
    turn.request.messages = ContextMessages(_all);
    turn.request.temperature = _conv.settings.temperature;
    turn.request.maxTokens = _conv.settings.maxTokens.value_or(g.maxTokens);
    turn.request.reasoningEffort = _conv.settings.reasoningEffort.empty() ? g.reasoningEffort : _conv.settings.reasoningEffort;
    turn.webTools = _conv.settings.webTools.value_or(g.webTools);
    turn.maxSteps = g.maxToolSteps;
    turn.toolContext.commandApproval = "ask";

    // Compacted automatically when the context is filling up.
    int64_t beforeNew = 0;
    for (int i = static_cast<int>(_all.size()) - 1; i >= 0; i--) {
        if (_all[i].role != Role::User || GetNoteKind(_all[i]) != NoteKind::None) {
            beforeNew = _all[i].id;
            break;
        }
    }
    if (g.autoCompactPercent > 0 && beforeNew) {
        ModelInfo info;
        AppProviderCache().FindModel(provider.id, model, info);
        bool exact = false;
        if (info.contextLength > 0 && [self contextUsed:exact] * 100 >= info.contextLength * g.autoCompactPercent) {
            turn.compactFirst = true;
            turn.compactThrough = beforeNew;
        }
    }

    _streamText.clear();
    _streamReasoning.clear();
    _gotText = _gotReasoning = false;
    _streamModel = model;
    _streamProvider = provider.id;
    _speech.Reset();
    _turnStartMs = NowMillis();
    if (!_runner->Start(std::move(turn))) return NO;
    [self setStatusText:FCStr("Waiting for " + FCModelDisplayName(provider.id, model))];
    [self.delegate sessionStreamDidChange:self];
    return YES;
}

- (void)stop {
    _runner->Stop();
}

- (void)appendMessage:(const Message&)m {
    _all.push_back(m);
    std::vector<bool> before = BeforeLatestCompaction(_all);
    size_t i = _all.size() - 1;
    if (GetNoteKind(m) == NoteKind::Compaction) {
        [self rebuildRows];
        [self.delegate sessionDidReloadMessages:self];
        return;
    }
    if (![self showsRow:i before:before]) return;
    _rows.push_back(i);
    _rowObjects = [_rowObjects arrayByAddingObject:FCMakeMessage(m)];
    [self.delegate session:self didAppendMessageAtIndex:static_cast<NSInteger>(_rowObjects.count) - 1];
}

// ---------------------------------------------------------------------------
// The engine's reports

- (void)onReasoning:(const std::string&)text {
    if (!_gotReasoning) {
        _gotReasoning = true;
        [self setStatusText:@"Thinking"];
        [self notify:EventId::ReasoningStarted];
    }
    _streamReasoning += text;
    _speech.Stream(text, true, &_conv.settings);
    [self.delegate sessionStreamDidChange:self];
}

- (void)onText:(const std::string&)text {
    if (!_gotText) {
        _gotText = true;
        [self setStatusText:@"Responding"];
        [self notify:EventId::ResponseStarted];
    }
    _streamText += text;
    _speech.Stream(text, false, &_conv.settings);
    [self.delegate sessionStreamDidChange:self];
}

- (void)onToolCallStarted:(const std::string&)name {
    [self setStatusText:FCStr("Preparing " + name)];
}

- (void)onToolRunning:(const std::string&)description {
    [self setStatusText:FCStr(description)];
}

- (void)onMessage:(Message&)message {
    message.conversationId = _conv.id;
    AppDatabase().AddMessage(message);
    if (message.role == Role::Assistant && GetNoteKind(message) == NoteKind::None) {
        _speech.Finished(message, &_conv.settings);
        // The next step of a tool loop streams afresh.
        _streamText.clear();
        _streamReasoning.clear();
        _gotText = _gotReasoning = false;
    }
    [self appendMessage:message];
    if (GetNoteKind(message) == NoteKind::Compaction) [self notify:EventId::Compacted];
    [self.delegate sessionStreamDidChange:self];
}

- (void)onQueuedDelivered:(Message&)message {
    [self onMessage:message];
}

- (void)onApprove:(const std::string&)what answer:(std::function<void(bool)>)answer {
    id<FCChatSessionDelegate> delegate = self.delegate;
    if (!delegate) {
        answer(false);
        return;
    }
    __block std::function<void(bool)> reply = std::move(answer);
    EventContext ctx = [self context];
    ctx.Set("summary", what).Set("tool", what);
    NotifyEvent(EventId::ApprovalNeeded, ctx, &_conv.settings);
    json p = {{"id", NewId()}, {"kind", "approve"}, {"title", "Allow action"}, {"question", "Allow this?"},
              {"what", what}, {"yes", "Allow"}, {"no", "Don't allow"}};
    [delegate session:self
           showPrompt:FCPromptFromJson(p)
               answer:^(FCPromptAnswer* a) {
                   if (reply) reply(a.allow);
                   reply = nullptr;
               }];
}

- (void)fullMessage:(FCMessage*)message completion:(void (^)(FCMessage*, NSString*))completion {
    completion(message, nil);
}

- (void)close {
    _runner->Stop();
}

- (void)onStatus:(const std::string&)text {
    [self setStatusText:FCStr(text)];
}

- (void)onProblem:(const std::string&)error details:(const std::string&)details {
    // Kept in the conversation, so its details can be read later.
    Message note = MakeNote(NoteKind::Error, error, {{"details", details}});
    note.createdAt = NowSeconds();
    [self onMessage:note];
}

- (void)onFinished:(ChatListener::Outcome)outcome error:(const std::string&)error {
    std::vector<Message> leftover = _runner->TakeQueued();
    std::string response;
    for (auto it = _all.rbegin(); it != _all.rend(); ++it) {
        if (it->role == Role::User) break;
        if (it->role == Role::Assistant && !it->content.empty()) {
            response = it->content;
            break;
        }
    }
    _streamText.clear();
    _streamReasoning.clear();
    FCOutcome o = outcome == ChatListener::Outcome::Done      ? FCOutcomeDone
                  : outcome == ChatListener::Outcome::Stopped ? FCOutcomeStopped
                                                              : FCOutcomeFailed;
    EventContext ctx = [self context];
    char seconds[32];
    std::snprintf(seconds, sizeof(seconds), "%.1f seconds", (NowMillis() - _turnStartMs) / 1000.0);
    ctx.Set("duration", seconds);
    for (auto it = _all.rbegin(); it != _all.rend(); ++it) {
        if (it->role == Role::Assistant) {
            ctx.Set("tokens", FormatThousands(it->usage.outputTokens));
            if (it->usage.cost >= 0) ctx.Set("cost", FormatMoney(it->usage.cost));
            break;
        }
    }
    if (!error.empty()) ctx.Set("error", error);
    switch (o) {
        case FCOutcomeDone:
            [self setStatusText:error.empty() ? FCStr(std::string("Done in ") + seconds) : FCStr(error)];
            NotifyEvent(error.empty() ? EventId::ResponseComplete : EventId::ResponseError, ctx, &_conv.settings);
            break;
        case FCOutcomeStopped:
            [self setStatusText:@"Stopped"];
            NotifyEvent(EventId::GenerationStopped, ctx, &_conv.settings);
            break;
        case FCOutcomeFailed:
            [self setStatusText:FCStr("Error: " + error)];
            NotifyEvent(EventId::ResponseError, ctx, &_conv.settings);
            break;
    }
    [self.delegate sessionStreamDidChange:self];
    [self.delegate session:self didFinishWithOutcome:o error:FCStr(error) responseText:FCStr(response)];
    if (o == FCOutcomeDone) [self maybeGenerateTitle];

    if (!leftover.empty()) {
        if (o == FCOutcomeDone) {
            // Sent too late for that turn: the next one.
            for (auto& m : leftover) {
                m.conversationId = _conv.id;
                AppDatabase().AddMessage(m);
                [self appendMessage:m];
            }
            [self startTurn:nil];
        } else {
            [self setStatusText:@"Your queued message was not sent"];
        }
    }
}

- (void)maybeGenerateTitle {
    if (!_conv.title.empty() || !AppSettings().general.autoTitle) return;
    std::string userText, assistantText;
    for (const auto& m : _all) {
        if (m.role == Role::User && userText.empty()) userText = m.content;
        if (m.role == Role::Assistant && !m.content.empty() && assistantText.empty()) assistantText = m.content;
    }
    if (userText.empty()) return;
    ProviderConfig provider;
    std::string model, error;
    const GeneralSettings& g = AppSettings().general;
    if (!g.titleProviderId.empty() && AppSettings().FindProvider(g.titleProviderId) && !g.titleModel.empty()) {
        provider = *AppSettings().FindProvider(g.titleProviderId);
        model = g.titleModel;
    } else if (![self resolve:provider model:model error:error]) {
        return;
    }
    int64_t id = _conv.id;
    __weak FCChatSession* weakSelf = self;
    std::thread([provider, model, userText, assistantText, id, weakSelf]() {
        std::string problem;
        std::string title = GenerateTitle(provider, model, userText, assistantText, problem);
        if (title.empty()) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            Conversation fresh;
            if (!AppDatabase().GetConversation(id, fresh) || !fresh.title.empty()) return;
            fresh.title = title;
            AppDatabase().UpdateConversation(fresh);
            FCChatSession* s = weakSelf;
            if (s && s->_conv.id == id) {
                s->_conv.title = title;
                [s notify:EventId::TitleGenerated];
                [s.delegate sessionTitleDidChange:s];
            }
        });
    }).detach();
}

// ---------------------------------------------------------------------------
// Changing messages

- (void)regenerate {
    for (int i = static_cast<int>(_all.size()) - 1; i >= 0; i--) {
        if (_all[i].role == Role::User && GetNoteKind(_all[i]) == NoteKind::None) {
            if (i + 1 < static_cast<int>(_all.size())) [self regenerateFromIndex:i + 1];
            else [self startTurn:nil];
            return;
        }
    }
    [self setStatusText:@"There is nothing to regenerate"];
}

- (void)regenerateFromMessage:(FCMessage*)message {
    NSInteger i = [self indexOf:message];
    if (i >= 0) [self regenerateFromIndex:static_cast<int>(i)];
}

- (void)regenerateFromIndex:(int)index {
    if (_runner->Running()) return;
    // Back to the message that asked for this response.
    while (index > 0 && _all[index].role != Role::Assistant) index--;
    int start = index;
    while (start > 0 && _all[start - 1].role != Role::User) start--;
    if (start <= 0) start = index;
    for (size_t i = start; i < _all.size(); i++) AppDatabase().DeleteMessage(_all[i].id);
    _all.erase(_all.begin() + start, _all.end());
    [self rebuildRows];
    [self.delegate sessionDidReloadMessages:self];
    if (_all.empty() || _all.back().role != Role::User) {
        [self setStatusText:@"There is no message to respond to"];
        return;
    }
    [self startTurn:nil];
}

// The range deleteMessage takes: a tool call and its results go together
// (providers refuse one without the other).
- (std::pair<int, int>)rangeFor:(FCMessage*)message andAfter:(BOOL)andAfter {
    int index = static_cast<int>([self indexOf:message]);
    if (index < 0) return {-1, -2};
    int first = index, last = index;
    if (_all[index].role == Role::Tool) {
        while (first > 0 && _all[first].role == Role::Tool) first--;
    }
    if (_all[first].role == Role::Assistant && !_all[first].toolCalls.empty()) {
        last = first;
        while (last + 1 < static_cast<int>(_all.size()) && _all[last + 1].role == Role::Tool) last++;
    }
    if (andAfter) last = static_cast<int>(_all.size()) - 1;
    return {first, last};
}

- (NSInteger)countToDelete:(FCMessage*)message andAfter:(BOOL)andAfter {
    auto [first, last] = [self rangeFor:message andAfter:andAfter];
    return std::max(0, last - first + 1);
}

- (void)deleteMessage:(FCMessage*)message andAfter:(BOOL)andAfter {
    if (_runner->Running()) {
        [self setStatusText:@"Stop the response before deleting messages"];
        return;
    }
    auto [first, last] = [self rangeFor:message andAfter:andAfter];
    if (first < 0) return;
    for (int i = first; i <= last; i++) AppDatabase().DeleteMessage(_all[i].id);
    _all.erase(_all.begin() + first, _all.begin() + last + 1);
    [self rebuildRows];
    [self notify:EventId::MessageDeleted];
    [self.delegate sessionDidReloadMessages:self];
}

- (NSArray<FCAttachment*>*)attachmentsOfMessage:(FCMessage*)message {
    NSMutableArray* out = [NSMutableArray array];
    NSInteger index = [self indexOf:message];
    if (index < 0) return out;
    for (const auto& img : _all[index].images) {
        Attachment a;
        a.name = img.name.empty() ? (img.IsPdf() ? std::string("document.pdf") : std::string("image")) : img.name;
        a.mediaType = img.mediaType;
        a.data = Base64Decode(img.base64);
        [out addObject:[[FCAttachment alloc] initWith:a]];
    }
    return out;
}

// ---------------------------------------------------------------------------
// Its own settings

- (void)saveSettings {
    AppDatabase().UpdateConversation(_conv);
    [self.delegate session:self statusDidChange:self.status];
}

- (NSString*)reasoningEffort { return FCStr(_conv.settings.reasoningEffort); }
- (void)setReasoningEffort:(NSString*)v {
    _conv.settings.reasoningEffort = FCCpp(v);
    [self saveSettings];
}
- (NSArray<NSString*>*)effortChoices {
    NSMutableArray* out = [NSMutableArray array];
    ProviderConfig provider;
    std::string model, error;
    if (![self resolve:provider model:model error:error]) return out;
    ModelInfo info;
    bool known = AppProviderCache().FindModel(provider.id, model, info);
    for (const auto& e : EffortLevelsFor(provider.kind, model, known ? &info : nullptr)) [out addObject:FCStr(e)];
    return out;
}
- (NSNumber*)temperature { return _conv.settings.temperature ? @(*_conv.settings.temperature) : nil; }
- (void)setTemperature:(NSNumber*)v {
    if (v) _conv.settings.temperature = v.doubleValue;
    else _conv.settings.temperature.reset();
    [self saveSettings];
}
- (NSNumber*)maxTokens { return _conv.settings.maxTokens ? @(*_conv.settings.maxTokens) : nil; }
- (void)setMaxTokens:(NSNumber*)v {
    if (v) _conv.settings.maxTokens = v.intValue;
    else _conv.settings.maxTokens.reset();
    [self saveSettings];
}
- (NSNumber*)webTools { return _conv.settings.webTools ? @(*_conv.settings.webTools) : nil; }
- (void)setWebTools:(NSNumber*)v {
    if (v) _conv.settings.webTools = v.boolValue;
    else _conv.settings.webTools.reset();
    [self saveSettings];
}
- (NSNumber*)soundsEnabled { return _conv.settings.soundsEnabled ? @(*_conv.settings.soundsEnabled) : nil; }
- (void)setSoundsEnabled:(NSNumber*)v {
    if (v) _conv.settings.soundsEnabled = v.boolValue;
    else _conv.settings.soundsEnabled.reset();
    [self saveSettings];
}
- (NSString*)soundPack { return _conv.settings.soundPack ? FCStr(*_conv.settings.soundPack) : nil; }
- (void)setSoundPack:(NSString*)v {
    if (v) _conv.settings.soundPack = FCCpp(v);
    else _conv.settings.soundPack.reset();
    [self saveSettings];
}
- (NSNumber*)speechEnabled { return _conv.settings.speech.enabled ? @(*_conv.settings.speech.enabled) : nil; }
- (void)setSpeechEnabled:(NSNumber*)v {
    if (v) _conv.settings.speech.enabled = v.boolValue;
    else _conv.settings.speech.enabled.reset();
    [self saveSettings];
}
- (NSNumber*)speakResponsesMode {
    return _conv.settings.speech.speakResponses ? @(*_conv.settings.speech.speakResponses) : nil;
}
- (void)setSpeakResponsesMode:(NSNumber*)v {
    if (v) _conv.settings.speech.speakResponses = v.intValue;
    else _conv.settings.speech.speakResponses.reset();
    [self saveSettings];
}

- (NSString*)takeBackMessage:(FCMessage*)message {
    if (_runner->Running()) return @"";
    NSInteger index = [self indexOf:message];
    if (index < 0) return @"";
    std::string text = _all[index].content;
    for (size_t i = index; i < _all.size(); i++) AppDatabase().DeleteMessage(_all[i].id);
    _all.erase(_all.begin() + index, _all.end());
    [self rebuildRows];
    [self.delegate sessionDidReloadMessages:self];
    return FCStr(text);
}

- (void)clearMessages {
    if (_runner->Running()) return;
    AppDatabase().DeleteAllMessages(_conv.id);
    _all.clear();
    [self rebuildRows];
    [self.delegate sessionDidReloadMessages:self];
}

@end
