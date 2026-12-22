#pragma once

// FastChat's dialogs.

#include "core/conversation.h"
#include "core/settings.h"

#include <wx/wx.h>

#include <string>
#include <vector>

struct AgentQuestion;
struct PlanDecision;

// Lets a dialog that asks the user (an approval, a question, a plan) be
// answered somewhere else instead - on another computer, in remote sessions.
// While the dialog is open `dialog` is set; Close() ends it unanswered, and
// `closed` then tells the caller to take the answer from elsewhere.
struct PromptHandle {
    wxDialog* dialog = nullptr;
    bool closed = false;
    bool Open() const { return dialog != nullptr; }
    void Close() {
        if (!dialog) return;
        closed = true;
        dialog->EndModal(wxID_CANCEL);
    }
};

// Read-only text in a multiline box, for reading a message line by line,
// account details, conversation information.
void ShowTextDialog(wxWindow* parent, const wxString& title, const wxString& text,
                    const wxString& linkLabel = {}, const wxString& linkUrl = {});

// Choose a provider and model. `allowDefault` adds "Use the default" (both
// results empty). Returns false if cancelled.
bool PickModel(wxWindow* parent, std::string& providerId, std::string& modelId, bool allowDefault,
               const wxString& title = "Choose a model");

// New conversation: returns false if cancelled.
struct NewConversationChoice {
    std::string title;
    ConversationType type = ConversationType::Chat;
    std::string folder;
    std::string providerId;  // empty: default
    std::string model;
    std::string codexSourceThread;
    std::string antigravitySourceSession;
};
bool AskNewConversation(wxWindow* parent, NewConversationChoice& out);

// Settings > (Ctrl+,). `page` selects the starting tab (0 general, 1 providers,
// 2 speech, 3 sounds, 4 updates). Returns true if the settings changed.
bool ShowSettingsDialog(wxWindow* parent, int page = 0);

// Add or edit a provider. Returns false if cancelled.
bool EditProvider(wxWindow* parent, ProviderConfig& config, bool adding);

// Fetch and show a provider's account details (credits, spend, limits).
void ShowAccountInfo(wxWindow* parent, const ProviderConfig& config);
// Those details as text (remote sessions send them to another computer).
struct AccountInfo;
std::string AccountText(const ProviderConfig& config, const AccountInfo& info);

// The conversation's own settings. Returns false if cancelled.
bool EditConversationSettings(wxWindow* parent, Conversation& conversation);

// A coding agent's questions with choices (one group of options per question,
// and an answer in the user's own words). False if they chose not to answer;
// otherwise one answer per question.
bool AskAgentQuestions(wxWindow* parent, const wxString& asker, const std::vector<AgentQuestion>& questions,
                       std::vector<std::string>& answers, PromptHandle* handle = nullptr);

// Asking before a command or another action runs: the question, then what it
// is in a read-only box (focused, so it is read first). `allowAll`: the user
// also chose to allow everything for the rest of the conversation.
struct ApprovalRequest {
    wxString title;       // "Run command"
    wxString question;    // "Run this command in the project folder?"
    wxString boxLabel;    // "&Command:"
    std::string what;     // the command, or what the action does
    wxString yesLabel;    // "&Run"
    wxString noLabel;     // "&Don't run"
    wxString rememberLabel = "Allow &everything without asking for the rest of this conversation";
};
bool AskToAllow(wxWindow* parent, const ApprovalRequest& request, bool& allowAll, PromptHandle* handle = nullptr);

// Shows a dialog modally, open to being answered elsewhere through `handle`
// (which may be null); returns what ShowModal does.
int ShowPromptDialog(wxDialog& dlg, PromptHandle* handle);

// A coding agent's plan (Claude Code's plan mode): start on it accepting
// edits, start asking before edits, or keep planning (with what to change).
PlanDecision AskPlanApproval(wxWindow* parent, const wxString& asker, const std::string& plan, bool codex = false,
                             PromptHandle* handle = nullptr);

