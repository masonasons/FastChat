#pragma once

// Remote sessions: FastChat on one computer showing and driving the
// conversations of FastChat on another, through the Brynify account both are
// signed in to (src/core/brynify.h). This is what the two sides say to each
// other: the actions, and how a conversation travels in them. No windows and
// no network here.
//
// One computer (the host) listens for requests; another (the controller) asks:
//   list     its conversations
//   watch    one conversation: what changed since what the controller has
//            (new messages, the response streaming in, an approval waiting).
//            The host holds it until something changes, up to kWatchHoldSec.
//   send     a message, as if typed there (it opens the conversation if needed)
//   stop     the response
//   answer   an approval or question waiting there
//   message  one message's whole text, a piece at a time (watch cuts long ones)
//   new      a new conversation there
//   models   its providers, and one provider's models
//   set      change a conversation: name, pinned, model, effort, permission
//            mode, system prompt, temperature, maximum tokens, web tools
//   edit     delete messages, edit and resend, regenerate, compact, clear
//   upload   a file for the next message, a piece at a time
//   delete   a conversation
//   account  the account and credits of a conversation's provider
// Every answer stays under Brynify's 64 KB for a request's reply.
//
// Requests from another account the computer is shared with carry its access
// (Brynify passes it on): "view" may only list, watch and read; "control" and
// the computer's own account ("owner") may do everything.

#include "core/conversation.h"
#include "core/providers/provider.h"

#include <functional>
#include <string>
#include <vector>

namespace remote {

constexpr int kProtocol = 1;

inline constexpr const char* kList = "fastchat.list";
inline constexpr const char* kWatch = "fastchat.watch";
inline constexpr const char* kSend = "fastchat.send";
inline constexpr const char* kStop = "fastchat.stop";
inline constexpr const char* kAnswer = "fastchat.answer";
inline constexpr const char* kMessage = "fastchat.message";
inline constexpr const char* kNew = "fastchat.new";
inline constexpr const char* kModels = "fastchat.models";
inline constexpr const char* kSet = "fastchat.set";
inline constexpr const char* kEdit = "fastchat.edit";
inline constexpr const char* kUpload = "fastchat.upload";
inline constexpr const char* kDelete = "fastchat.delete";
inline constexpr const char* kAccount = "fastchat.account";

// Whether `access` ("owner", "control", "view") may do `action`.
bool Allowed(const std::string& access, const std::string& action);

constexpr size_t kReplyBudget = 48 * 1024;   // a reply's JSON
constexpr size_t kContentCap = 12 * 1024;    // a message's text in a watch reply
constexpr size_t kToolContentCap = 3 * 1024; // a tool result's
constexpr size_t kReasoningCap = 4 * 1024;
constexpr size_t kArgumentsCap = 2 * 1024;   // a tool call's arguments
constexpr size_t kStreamCap = 16 * 1024;     // the response streaming in, per reply
constexpr size_t kChunk = 40 * 1024;         // a whole message's text, per piece
constexpr int kWatchHoldSec = 20;            // a watch with nothing new waits this long
constexpr int kAskTimeoutSec = 30;           // how long a controller waits for an answer
constexpr size_t kUploadPiece = 36 * 1024;   // a file's bytes per upload request (base64 makes it 48 KB)
constexpr size_t kMaxUpload = 20 * 1024 * 1024;  // the largest file sent to another computer

// A message as it travels. Long text is cut (full = false) and marked so; the
// display name of the model that wrote it goes with it.
json MessageToJson(const Message& m, const std::string& assistantName, bool full = false);
Message MessageFromJson(const json& j);
// Whether this message (received) was cut short: its whole text is on the host.
bool IsCut(const Message& m);
void SetCut(Message& m, bool cut);
// The model's name the host gave a received message ("" if none).
std::string RemoteName(const Message& m);

json QuestionsToJson(const std::vector<AgentQuestion>& questions);
std::vector<AgentQuestion> QuestionsFromJson(const json& j);

// One conversation as the host has it now.
struct HostView {
    std::string rev;                      // changes whenever anything below does
    std::string title;
    ConversationType type = ConversationType::Chat;
    std::string folder;
    const std::vector<Message>* messages = nullptr;
    std::string model, provider;          // display names: the model, and the provider's name
    std::string providerKind;             // "anthropic", "claude_code"...
    std::vector<std::string> statusBar;   // the host window's status bar fields after the first
    bool running = false;
    std::string status;                   // "Thinking", "Running command: ..."
    std::string runningTool;
    int64_t turn = 0;                     // which streamed step: it starts over with each
    int64_t generation = 0;               // goes up whenever messages are removed (their ids can come back)
    std::string streamName;               // the model's name
    std::string text, reasoning;          // streamed so far in this step
    json prompt;                          // an approval or question waiting (null: none)
    json details;                         // what can be set on it there (effort, permission modes, settings)
    std::string outcome;                  // the last response: "done", "stopped", "failed" ("" none yet)
    std::string error;
};

// A cheap fingerprint of `v` (everything but messages' text): if a watch's rev
// equals it, nothing has changed.
std::string ViewRev(const HostView& v);

// What the controller has: sent with each watch.
struct WatchFrom {
    bool initial = true;       // has nothing yet: send the latest messages
    int64_t count = 0;         // how many messages it has (counting those left out at the start)
    int64_t after = 0;         // the id of its last one
    int64_t turn = -1;         // the streamed step it has
    int64_t generation = -1;   // the host's generation it has (-1: not known; older controllers)
    size_t textLen = 0, reasoningLen = 0;
    std::string rev;
    int wait = kWatchHoldSec;
};
json WatchFromToJson(const WatchFrom& from);
WatchFrom WatchFromJson(const json& j);

// The answer to a watch: everything the controller lacks, within the budget.
//   rev, title, type, folder, model, provider, provider_kind, status_bar, running, status, running_tool,
//   outcome, error, prompt, details, count (messages on the host),
//   reset + omitted (the controller should start over from these messages;
//   that many older ones are left out), messages, stream {turn, name,
//   text_from, text, reasoning_from, reasoning}, more (ask again at once).
json BuildWatchReply(const HostView& v, const WatchFrom& from,
                     const std::function<std::string(const Message&)>& nameOf);

// A piece of a long text, from `offset`: {text, offset, total, done}.
json TextChunk(const std::string& text, size_t offset);

}  // namespace remote
