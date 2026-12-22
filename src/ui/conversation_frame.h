#pragma once

// A conversation's window: the messages, the box to write in, an Actions
// button, and a status bar with the model, context size and cost.

#include "core/attachments.h"
#include "core/brynify.h"
#include "core/chat_engine.h"
#include "core/conversation.h"
#include "core/notify.h"
#include "core/remote.h"
#include "ui/activity_window.h"
#include "ui/dialogs.h"
#include "ui/remote_host.h"

#include <wx/weakref.h>

#include <wx/wx.h>

#include <memory>
#include <string>
#include <vector>

class MainFrame;

class ConversationFrame : public wxFrame, public ChatListener {
public:
    // `quiet`: opened for another computer (remote sessions): it does not take the focus.
    ConversationFrame(MainFrame* main, const Conversation& conversation, bool quiet = false);
    // A conversation on another computer.
    ConversationFrame(MainFrame* main, const RemoteTarget& target);
    ~ConversationFrame() override;

    bool IsRemote() const { return m_remote; }
    const RemoteTarget& Target() const { return m_target; }

    // Remote sessions, on the computer the conversation is on: what another
    // computer sees of it, and what it does to it.
    remote::HostView RemoteView() const;
    const Conversation& Conv() const { return m_conv; }
    // False (with why) if it could not be sent; `queued`: it waits for the response running now.
    bool RemoteSend(const std::string& text, std::vector<Attachment> attachments, bool& queued, std::string& error);
    // Change it (remote::kSet), or its messages (remote::kEdit: "delete",
    // "delete_after", "truncate_from", "regenerate", "regenerate_from",
    // "compact", "clear"), as another computer asked. False, with why, if not.
    bool RemoteSet(const json& changes, std::string& error);
    bool RemoteEdit(const std::string& op, int64_t messageId, std::string& error);
    void RemoteStop();
    // Answer the approval or question waiting here (`promptId`), as if answered
    // in its dialog. False (with why) if it is not waiting any more.
    bool RemoteAnswer(const std::string& promptId, const json& answer, std::string& error);

    // What a conversation runs on and what can be set on it, for any
    // conversation (remote sessions describe ones that are not open).
    static bool ResolveModelFor(const Conversation& c, ProviderConfig& provider, std::string& model, std::string& error);
    static bool UsesClaudeCodeFor(const Conversation& c);
    static bool UsesAntigravityFor(const Conversation& c);
    static std::vector<std::string> EffortLevelsOf(const Conversation& c);
    static std::string EffectiveApprovalOf(const Conversation& c);
    static wxString PermissionNameOf(const Conversation& c, const std::string& key);
    static std::vector<std::pair<std::string, wxString>> PermissionChoicesOf(const Conversation& c);
    static std::string CurrentPermissionOf(const Conversation& c);

    void FocusInput();
    // A response (or compaction) is running.
    bool IsBusy() const { return m_running; }
    // Closing from outside (deleting it, closing FastChat): stops any response.
    void CloseSilently();
    // The conversation was changed elsewhere (renamed in the list).
    void ConversationUpdated(const Conversation& c);
    void SettingsChanged();
    void EditSettings();
    // Attach these files to the next message (also what dropping files does).
    void AttachPaths(const wxArrayString& paths);

    // ChatListener
    void OnReasoningDelta(const std::string& text) override;
    void OnTextDelta(const std::string& text) override;
    void OnToolCallStarted(const std::string& toolName) override;
    void OnMessage(Message& message) override;
    void OnToolRunning(const ToolCall& call, const std::string& description) override;
    void OnApproveCommand(const std::string& what, bool isCommand, std::function<void(bool)> answer) override;
    void OnApprovePermission(const std::string& what, bool sessionOption,
                             std::function<void(PermissionDecision)> answer) override;
    void OnAskQuestions(const std::vector<AgentQuestion>& questions,
                        std::function<void(bool answered, std::vector<std::string> answers)> answer) override;
    void OnApprovePlan(const std::string& plan, std::function<void(PlanDecision)> answer) override;
    void OnAgentModeChanged(const std::string& mode) override;
    void OnFinished(Outcome outcome, const std::string& error) override;
    void OnStatus(const std::string& text) override;
    void OnProblem(const std::string& error, const std::string& details) override;
    void OnQueuedDelivered(Message& message) override;
    void OnActivity(const ActivityEvent& event) override;

private:
    void BuildMenuIds();
    void FillList(int select = -1);
    wxString RowText(int index) const;
    void RefreshTimes();  // relative times ("5 minutes ago") as time passes
    bool ShowsRow(int index) const;
    // Whether a message is from before the latest compaction (shown only in
    // the full history).
    bool BeforeCompaction(int index) const;
    const Message* CallerOf(int index) const;
    std::string CommandOf(int index) const;
    int RowForMessage(int index) const;
    // Buffers: views of the message list (Left and Right).
    void SwitchBuffer(int to);
    bool PendingShown() const;
    bool QueuedShown() const;
    int QueuedStart() const;
    void AppendRow(int index);
    std::string AssistantName(const Message& m) const;
    void SetPendingRow(bool force);
    void RemovePendingRow();
    int SelectedMessage() const;

    void Send();
    // Send this text and these attachments (typed here, or from another computer).
    bool SendText(const std::string& text, std::vector<Attachment> attachments);
    bool StartTurn(bool compactOnly = false);
    // Files to send with the next message (Attach files, pasting, dropping).
    void ChooseAttachments();
    // Where attached files that are not images, PDFs or text are saved: a code
    // conversation's folder ("" in a chat).
    std::string AttachmentFolder() const;
    void AddAttachment(const Attachment& a);
    bool PasteAttachments();  // false: nothing on the clipboard to attach
    void RemoveAttachment(int index);
    void UpdateAttachments();
    void Compact();
    void ShowActivity();
    bool TakeBackQueued(int row);
    // Messages queued too late for a turn: sent next, or given back after a stop.
    void HandleLeftover(Outcome outcome, std::vector<Message>& leftover);
    int64_t ContextUsed(bool& exact) const;
    bool ResolveModel(ProviderConfig& provider, std::string& model, std::string& error) const;
    std::string SystemPrompt() const;
    void SaveConversation();
    void UpdateTitle();
    void UpdateStatusBar();
    void SetStatus(const wxString& text);
    void MaybeGenerateTitle();
    void RefreshCredits();
    bool WindowActive() const;
    EventContext MakeContext() const;

    // Speech while a response streams: whole sentences as they complete.
    void StreamSpeech(const std::string& text, bool reasoning);
    void FlushStreamSpeech(bool reasoning);

    // Commands
    void ShowActions();
    void ShowMessageMenu();
    void ViewMessage(int index);
    void ViewThinking(int index);
    void MessageDetails(int index);
    void CopyMessage(int index);
    void CopyCodeBlocks(int index);
    void SpeakMessage(int index);
    void DeleteMessage(int index, bool andAfter, bool confirm = true);
    void EditMessage(int index);
    void RegenerateFrom(int index);
    void Regenerate();
    void ChangeModel();
    // Reasoning effort and what runs without asking, changed on the fly.
    bool UsesClaudeCode() const;   // a code conversation on Claude Code
    bool UsesAntigravity() const;  // a code conversation on Antigravity (agy)
    std::vector<std::string> EffortLevels() const;
    void SetEffort(const std::string& key);
    void NextEffort();
    std::string EffectiveApproval() const;  // "ask", "auto", "deny"
    wxString PermissionName(const std::string& key) const;
    std::vector<std::pair<std::string, wxString>> PermissionChoices() const;  // key ("" default), label
    std::string CurrentPermission() const;
    void SetPermission(const std::string& key);
    void NextPermission();
    void Rename();
    void ShowInfo();
    void Export();
    void ClearMessages();
    void Stop();
    void ReleaseStopHotkey();
    void SpeakLastResponse();
    void CopyLastResponse();

    void OnCommand(wxCommandEvent& e);
    void OnCharHook(wxKeyEvent& e);
    void OnClose(wxCloseEvent& e);
    void BuildWindow();

    // Remote sessions, on the conversation's computer: an approval or question
    // waiting here, which another computer may answer instead.
    void BeginPrompt(json prompt);
    void EndPrompt();
    // Remote sessions, showing a conversation that is on another computer.
    BrynifyClient RemoteClient() const;
    void RemoteAsk(const std::string& action, json data, std::function<void(BrynifyResult)> done);
    void RemoteWatch();
    void ApplyRemote(const json& r);
    void ShowRemotePrompt();
    // Says so and returns true when this cannot be done to a conversation on another computer.
    bool RemoteRefuses();
    // Says so and returns true when the other computer is shared with this
    // account to watch only.
    bool WatchOnly();
    // Change the conversation there (remote::kSet), saying `done` when it has.
    void RemoteChange(json changes, const wxString& done = wxString());
    // Change its messages there (remote::kEdit), then `after`.
    void RemoteEditOp(const std::string& op, int64_t messageId, const wxString& doing, std::function<void()> after);
    // Runs `then` (with the message's index) once its whole text is here:
    // from another computer, long ones arrive cut.
    void WithFullMessage(int index, std::function<void(int)> then);
    // The main window, unless this is a conversation on another computer.
    void TellMainChanged();

    MainFrame* m_main;
    Conversation m_conv;
    std::vector<Message> m_messages;
    std::vector<int> m_rows;  // list row -> message index (turns that only call tools have no row)
    std::shared_ptr<ChatRunner> m_runner;

    wxPanel* m_panel;
    wxListBox* m_list;
    wxStaticText* m_listLabel = nullptr;
    int m_buffer = 0;
    std::vector<bool> m_beforeCompaction;  // per message, as of the last FillList
    wxTextCtrl* m_input;
    wxStaticText* m_attachLabel = nullptr;
    wxListBox* m_attachList = nullptr;
    std::vector<Attachment> m_attachments;
    int m_pasted = 0;  // pasted images so far, for their names
    wxButton* m_send;
    wxButton* m_attach;
    wxButton* m_actions;
    wxTimer m_timer;
    wxTimer m_timesTimer;

    // The response being received
    bool m_running = false;
    bool m_pendingRow = false;
    bool m_gotText = false;
    bool m_gotReasoning = false;
    std::string m_streamText;
    std::string m_streamReasoning;
    std::string m_speechBuffer;
    std::string m_reasoningSpeechBuffer;
    bool m_spokeFirstSentence = false;
    std::string m_streamModel;
    std::string m_runningTool;  // the pending row while a tool runs
    std::string m_statusText;
    int64_t m_turnStartMs = 0;
    bool m_autoApprove = false;
    bool m_compacting = false;
    std::vector<std::string> m_queued;  // messages sent while it works, not yet taken
    std::vector<Activity> m_activities; // subagents, shells and tools, this session
    wxWeakRef<ActivityWindow> m_activityWindow;
    bool m_stopHotkey = false;
    bool m_silentClose = false;
    int64_t m_lastCreditsCheck = 0;

    // Remote sessions, on the conversation's computer
    json m_hostPrompt;             // waiting for an answer here (null: nothing)
    json m_remoteAnswer;           // the answer another computer gave it
    PromptHandle m_promptHandle;   // the dialog asking it here
    int64_t m_streamTurn = 0;      // counts streamed steps (each starts its text afresh)
    int64_t m_messagesGeneration = 0;  // counts removals of messages (ids can come back after one)
    std::string m_lastOutcome;     // the last response: "done", "stopped", "failed"
    std::string m_lastError;

    // Remote sessions, showing a conversation on another computer
    bool m_remote = false;
    RemoteTarget m_target;
    bool m_remoteLoaded = false;   // the first answer has come
    int64_t m_remoteCount = 0;     // messages up to the last we have, on the host (some left out)
    int64_t m_remoteOmitted = 0;   // older messages not brought over
    int64_t m_remoteTurn = -1;
    int64_t m_remoteGeneration = -1;  // the host's count of removals, as last seen
    std::string m_remoteRev;
    std::string m_remoteModel, m_remoteProvider, m_remoteProviderKind;
    std::vector<std::string> m_remoteStatusBar;
    // What can be set there: reasoning effort and permission modes, as the other computer offers them.
    std::vector<std::string> m_remoteEffortLevels;
    std::string m_remoteEffortDefault;   // the name of its default effort ("High")
    std::vector<std::pair<std::string, wxString>> m_remotePermissionChoices;
    std::string m_remotePermission;      // the one chosen ("" default)
    std::string m_remoteApproval;        // what its commands setting comes to ("ask", "auto", "deny")
    json m_remoteSettings;               // system prompt, temperature, maximum tokens, web tools
    std::string m_remoteAccess = "owner"; // "owner", "control" (shared with you) or "view" (watch only)
    json m_remotePrompt;           // what the host is asking (null: nothing)
    std::string m_promptShownId;   // the one whose dialog is open here
    std::string m_promptDoneId;    // the last one answered (here or there)
    bool m_remoteWatching = false;
    int m_remoteFailures = 0;
    bool m_remoteClosing = false;
};
