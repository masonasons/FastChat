// Shared by the bridge's Objective-C++ files (not seen by Swift).

#import <Foundation/Foundation.h>

#include "core/attachments.h"
#include "core/conversation.h"
#include "core/providers/provider.h"

#include <string>
#include <vector>

@class FCModel;

inline NSString* FCStr(const std::string& s) {
    NSString* r = [[NSString alloc] initWithBytes:s.data() length:s.size() encoding:NSUTF8StringEncoding];
    return r ? r : @"";
}
inline std::string FCCpp(NSString* s) {
    if (!s) return std::string();
    const char* c = s.UTF8String;
    return c ? std::string(c) : std::string();
}

std::string FCUntitledName(ConversationType type);
// The kinds of provider a phone can use.
bool FCPhoneProviderKind(const ProviderKindInfo& k);
// "Claude Opus 5.5" for a model, or its id.
std::string FCModelDisplayName(const std::string& providerId, const std::string& modelId);
NSArray<FCModel*>* FCModels(const std::vector<ModelInfo>& models);

@class FCMessage, FCPrompt, FCPromptAnswer;

// A message as a row.
FCMessage* FCMakeMessage(const Message& m);
// Whether a message is a row of its own (a turn that only calls tools is not;
// nor is one before the latest compaction).
bool FCShowsRow(const Message& m, bool beforeCompaction);

// Prompts in the form remote sessions carry them (src/core/remote.h): kind
// "approve", "permission", "questions" or "plan".
FCPrompt* FCPromptFromJson(const nlohmann::json& p);
nlohmann::json FCPromptAnswerToJson(FCPrompt* prompt, FCPromptAnswer* answer);

// A response spoken as it streams in (sentence by sentence) or when it is
// complete, as the speech settings and the conversation's own say: the
// desktop conversation window's rules.
struct ConversationSettings;
class FCResponseSpeech {
public:
    // A new response (or the next step of one) begins.
    void Reset();
    void Stream(const std::string& text, bool reasoning, const ConversationSettings* conv);
    // The response's message arrived whole.
    void Finished(const Message& m, const ConversationSettings* conv);

private:
    void Flush(bool reasoning, const ConversationSettings* conv);
    std::string m_text, m_reasoning;
    bool m_spokeFirst = false;
};

@class FCAttachment;
// The file an attachment carries.
const Attachment& FCAttachmentData(FCAttachment* attachment);
