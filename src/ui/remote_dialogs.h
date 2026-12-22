#pragma once

// Remote sessions: the dialogs for changing things on another computer -
// a conversation's settings, its model, and a new conversation there.

#include "ui/remote_host.h"

#include <wx/wx.h>

#include <functional>
#include <string>

// A conversation's own settings there (system prompt, temperature, maximum
// tokens, web tools), as remote::RemoteDetailsOf gives them. False if
// cancelled; otherwise `changes` holds them as remote::kSet takes them.
bool EditRemoteSettings(wxWindow* parent, const wxString& where, const json& settings, json& changes);

// Choose one of that computer's models: its providers, then the provider's
// models. `done` gets {provider, model, label}, {} for its default model, or
// null when cancelled (or what went wrong was shown). `allowDefault` offers
// "The default" first.
void ChooseRemoteModel(wxWindow* parent, const RemoteTarget& target, bool allowDefault, std::function<void(json)> done);

// A new conversation on that computer: its name, type and (code) folder, then
// its model. `done` gets what remote::kNew takes, or null when cancelled.
void AskRemoteNewConversation(wxWindow* parent, const RemoteTarget& device, std::function<void(json)> done);
