#import "FCChatSession.h"
#import "FCBridgeUtil.h"

#include "core/brynify.h"
#include "core/remote.h"

namespace {

// "&Allow" -> "Allow": the desktop's labels carry keyboard mnemonics.
NSString* Label(const json& p, const char* key, const char* fallback) {
    std::string s = JsonStr(p, key, fallback);
    std::string out;
    for (size_t i = 0; i < s.size(); i++) {
        if (s[i] == '&' && i + 1 < s.size() && s[i + 1] != '&') continue;
        out += s[i];
    }
    return FCStr(out);
}

}  // namespace

@implementation FCQuestion
- (instancetype)initWithQuestion:(const AgentQuestion&)q {
    if ((self = [super init])) {
        _header = FCStr(q.header);
        _question = FCStr(q.question);
        NSMutableArray* labels = [NSMutableArray array];
        NSMutableArray* descriptions = [NSMutableArray array];
        for (const auto& o : q.options) {
            [labels addObject:FCStr(o.label)];
            [descriptions addObject:FCStr(o.description)];
        }
        _options = labels;
        _optionDescriptions = descriptions;
        _multiSelect = q.multiSelect;
    }
    return self;
}
@end

@implementation FCPrompt {
@public
    std::string _kindKey;
}
@end

@implementation FCPromptAnswer
- (instancetype)init {
    if ((self = [super init])) {
        _answers = @[];
        _mode = @"";
        _feedback = @"";
    }
    return self;
}
@end

FCPrompt* FCPromptFromJson(const json& p) {
    FCPrompt* prompt = [[FCPrompt alloc] init];
    std::string kind = JsonStr(p, "kind");
    prompt->_kindKey = kind;
    [prompt setValue:FCStr(JsonStr(p, "id")) forKey:@"identifier"];
    FCPromptKind k = kind == "questions" ? FCPromptKindQuestions : kind == "plan" ? FCPromptKindPlan : FCPromptKindApprove;
    [prompt setValue:@(k) forKey:@"kind"];
    bool command = JsonBool(p, "command");
    [prompt setValue:Label(p, "title", command ? "Run command" : "Allow action") forKey:@"title"];
    [prompt setValue:Label(p, "question", command ? "Run this command?" : "Allow this?") forKey:@"question"];
    [prompt setValue:FCStr(JsonStr(p, "what")) forKey:@"what"];
    [prompt setValue:Label(p, "yes", command ? "Run" : "Allow") forKey:@"yesLabel"];
    [prompt setValue:Label(p, "no", command ? "Don't run" : "Don't allow") forKey:@"noLabel"];
    // An approval's third choice: the desktop's "allow everything" box, or
    // Codex's "keep this access for the session".
    std::string all = kind == "permission" ? JsonStr(p, "remember")
                    : kind == "approve"    ? std::string("Allow everything in this conversation")
                                           : std::string();
    [prompt setValue:Label({{"l", all}}, "l", "") forKey:@"allLabel"];
    [prompt setValue:FCStr(JsonStr(p, "asker", "The model")) forKey:@"asker"];
    [prompt setValue:FCStr(JsonStr(p, "plan")) forKey:@"plan"];
    [prompt setValue:@(JsonBool(p, "codex")) forKey:@"codex"];
    NSMutableArray* questions = [NSMutableArray array];
    for (const auto& q : remote::QuestionsFromJson(p.contains("questions") ? p["questions"] : json())) {
        [questions addObject:[[FCQuestion alloc] initWithQuestion:q]];
    }
    [prompt setValue:questions forKey:@"questions"];
    return prompt;
}

json FCPromptAnswerToJson(FCPrompt* prompt, FCPromptAnswer* a) {
    switch (prompt.kind) {
        case FCPromptKindQuestions: {
            json answers = json::array();
            for (NSString* s in a.answers) answers.push_back(FCCpp(s));
            return {{"answered", static_cast<bool>(a.answered)}, {"answers", answers}};
        }
        case FCPromptKindPlan:
            return {{"start", static_cast<bool>(a.start)}, {"mode", FCCpp(a.mode)}, {"feedback", FCCpp(a.feedback)}};
        default:
            return {{"allow", static_cast<bool>(a.allow)}, {"all", static_cast<bool>(a.allow && a.all)}};
    }
}
