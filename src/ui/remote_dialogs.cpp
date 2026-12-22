#include "ui/remote_dialogs.h"
#include "ui/ui_util.h"
#include "core/util.h"

#include <wx/choicdlg.h>
#include <wx/spinctrl.h>

namespace {

// The models of one provider there, then `done` with the one chosen.
void ChooseProviderModel(wxWindow* parent, const RemoteTarget& target, const json& provider,
                         std::function<void(json)> done) {
    std::string providerId = JsonStr(provider, "id");
    RunInBackground<BrynifyResult>(
        parent, [target, providerId]() { return AskRemote(target, remote::kModels, {{"provider", providerId}}); },
        [parent, provider, providerId, done](BrynifyResult r) {
            if (!r.ok) {
                ShowError(parent, "The models could not be listed: " + U(r.error), "Choose a model");
                done(nullptr);
                return;
            }
            std::string def = JsonStr(provider, "default_model");
            wxArrayString choices;
            choices.Add(def.empty() ? wxString("Its default model") : "Its default model (" + U(def) + ")");
            std::vector<json> models;
            if (auto it = r.data.find("models"); it != r.data.end() && it->is_array()) {
                for (const auto& m : *it) {
                    models.push_back(m);
                    choices.Add(U(JsonStr(m, "name", JsonStr(m, "id"))));
                }
            }
            wxSingleChoiceDialog dlg(parent, "Model on " + U(JsonStr(provider, "name")) + ":", "Choose a model", choices);
            if (dlg.ShowModal() != wxID_OK) {
                done(nullptr);
                return;
            }
            int i = dlg.GetSelection();
            if (i <= 0) {
                done({{"provider", providerId}, {"model", ""}, {"label", JsonStr(provider, "name") + "'s default model"}});
                return;
            }
            const json& m = models[i - 1];
            done({{"provider", providerId}, {"model", JsonStr(m, "id")}, {"label", JsonStr(m, "name", JsonStr(m, "id"))}});
        });
}

}  // namespace

bool EditRemoteSettings(wxWindow* parent, const wxString& where, const json& settings, json& changes) {
    wxDialog dlg(parent, wxID_ANY, "Conversation settings on " + where, wxDefaultPosition, wxDefaultSize,
                 wxDEFAULT_DIALOG_STYLE | wxRESIZE_BORDER);
    auto* s = new wxBoxSizer(wxVERTICAL);
    bool ownPrompt = settings.contains("system_prompt") && settings["system_prompt"].is_string();
    auto* own = new wxCheckBox(&dlg, wxID_ANY, "Its own &system prompt (otherwise the default)");
    own->SetValue(ownPrompt);
    s->Add(own, 0, wxALL, 8);
    s->Add(new wxStaticText(&dlg, wxID_ANY, "System &prompt:"), 0, wxLEFT | wxRIGHT, 8);
    auto* prompt = new wxTextCtrl(&dlg, wxID_ANY,
                                  U(ownPrompt ? JsonStr(settings, "system_prompt") : JsonStr(settings, "default_system_prompt")),
                                  wxDefaultPosition, wxSize(520, 120), wxTE_MULTILINE);
    prompt->Enable(ownPrompt);
    own->Bind(wxEVT_CHECKBOX, [prompt, own](wxCommandEvent&) { prompt->Enable(own->GetValue()); });
    s->Add(prompt, 1, wxEXPAND | wxALL, 8);

    bool ownTemp = settings.contains("temperature") && settings["temperature"].is_number();
    auto* tempOn = new wxCheckBox(&dlg, wxID_ANY, "Set the &temperature (not every model accepts one)");
    tempOn->SetValue(ownTemp);
    s->Add(tempOn, 0, wxALL, 8);
    auto* temp = new wxSpinCtrlDouble(&dlg, wxID_ANY, "", wxDefaultPosition, wxDefaultSize, wxSP_ARROW_KEYS, 0, 2,
                                      ownTemp ? settings["temperature"].get<double>() : 1.0, 0.05);
    temp->Enable(ownTemp);
    tempOn->Bind(wxEVT_CHECKBOX, [temp, tempOn](wxCommandEvent&) { temp->Enable(tempOn->GetValue()); });
    s->Add(LabeledRow(&dlg, "Te&mperature:", temp, 0), 0, wxALL, 8);

    auto* web = MakeTriChoice(&dlg, JsonBool(settings, "default_web_tools", true));
    std::optional<bool> webValue;
    if (settings.contains("web_tools") && settings["web_tools"].is_boolean()) webValue = settings["web_tools"].get<bool>();
    SetTriChoice(web, webValue);
    s->Add(LabeledRow(&dlg, "&Web search and pages:", web, 0), 0, wxALL, 8);

    int maxTokens = static_cast<int>(JsonInt(settings, "max_tokens", 0));
    auto* tokens = new wxSpinCtrl(&dlg, wxID_ANY, "", wxDefaultPosition, wxDefaultSize, wxSP_ARROW_KEYS, 0, 1000000, maxTokens);
    s->Add(LabeledRow(&dlg, "Maximum response to&kens (0 for the default):", tokens, 0), 0, wxALL, 8);

    s->Add(dlg.CreateStdDialogButtonSizer(wxOK | wxCANCEL), 0, wxEXPAND | wxALL, 8);
    dlg.SetSizerAndFit(s);
    dlg.CentreOnParent();
    own->SetFocus();
    if (dlg.ShowModal() != wxID_OK) return false;
    changes = json::object();
    changes["system_prompt"] = own->GetValue() ? json(S(prompt->GetValue())) : json();
    changes["temperature"] = tempOn->GetValue() ? json(temp->GetValue()) : json();
    changes["max_tokens"] = tokens->GetValue() > 0 ? json(tokens->GetValue()) : json();
    std::optional<bool> w = GetTriChoice(web);
    changes["web_tools"] = w ? json(*w) : json();
    return true;
}

void ChooseRemoteModel(wxWindow* parent, const RemoteTarget& target, bool allowDefault, std::function<void(json)> done) {
    RunInBackground<BrynifyResult>(
        parent, [target]() { return AskRemote(target, remote::kModels, json::object()); },
        [parent, target, allowDefault, done](BrynifyResult r) {
            if (!r.ok) {
                ShowError(parent, "The models on " + U(target.deviceName) + " could not be listed: " + U(r.error), "Choose a model");
                done(nullptr);
                return;
            }
            std::vector<json> providers;
            wxArrayString choices;
            if (allowDefault) choices.Add("The default (" + U(JsonStr(r.data, "default", "none")) + ")");
            if (auto it = r.data.find("providers"); it != r.data.end() && it->is_array()) {
                for (const auto& p : *it) {
                    providers.push_back(p);
                    choices.Add(U(JsonStr(p, "name")));
                }
            }
            if (providers.empty()) {
                ShowError(parent, U(target.deviceName) + " has no providers yet.", "Choose a model");
                done(nullptr);
                return;
            }
            wxSingleChoiceDialog dlg(parent, "Provider on " + U(target.deviceName) + ":", "Choose a model", choices);
            if (dlg.ShowModal() != wxID_OK) {
                done(nullptr);
                return;
            }
            int i = dlg.GetSelection() - (allowDefault ? 1 : 0);
            if (i < 0) {
                done(json::object());
                return;
            }
            ChooseProviderModel(parent, target, providers[i], done);
        });
}

void AskRemoteNewConversation(wxWindow* parent, const RemoteTarget& device, std::function<void(json)> done) {
    RunInBackground<BrynifyResult>(
        parent, [device]() { return AskRemote(device, remote::kModels, json::object()); },
        [parent, device, done](BrynifyResult r) {
            if (!r.ok) {
                ShowError(parent, U(device.deviceName) + " did not answer: " + U(r.error), "New conversation");
                done(nullptr);
                return;
            }
            std::vector<json> providers;
            if (auto it = r.data.find("providers"); it != r.data.end() && it->is_array()) {
                for (const auto& p : *it) providers.push_back(p);
            }
            std::string base = JsonStr(r.data, "code_folder");

            wxDialog dlg(parent, wxID_ANY, "New conversation on " + U(device.deviceName));
            auto* s = new wxBoxSizer(wxVERTICAL);
            auto* name = new wxTextCtrl(&dlg, wxID_ANY);
            name->SetHint("Leave blank to name it after the first reply");
            s->Add(LabeledRow(&dlg, "&Name:", name), 0, wxEXPAND | wxALL, 8);
            wxString types[] = {"Chat", "Code", "Computer use"};
            auto* type = new wxRadioBox(&dlg, wxID_ANY, "&Type", wxDefaultPosition, wxDefaultSize, 3, types, 1);
            s->Add(type, 0, wxEXPAND | wxALL, 8);
            wxString folderLabel = base.empty() ? wxString("&Folder on " + U(device.deviceName) + " (its full path):")
                                                : "&Folder on " + U(device.deviceName) + " (a name inside " + U(base) + ", or a full path):";
            auto* folder = new wxTextCtrl(&dlg, wxID_ANY);
            s->Add(LabeledRow(&dlg, folderLabel, folder), 0, wxEXPAND | wxALL, 8);
            folder->Enable(false);
            type->Bind(wxEVT_RADIOBOX, [type, folder](wxCommandEvent&) { folder->Enable(type->GetSelection() == 1); });
            auto* model = new wxChoice(&dlg, wxID_ANY);
            model->Append("The default (" + U(JsonStr(r.data, "default", "none")) + ")");
            for (const auto& p : providers) model->Append(U(JsonStr(p, "name")) + ", choose a model next");
            model->SetSelection(0);
            s->Add(LabeledRow(&dlg, "&Model:", model, 0), 0, wxALL, 8);
            s->Add(dlg.CreateStdDialogButtonSizer(wxOK | wxCANCEL), 0, wxEXPAND | wxALL, 8);
            dlg.SetSizerAndFit(s);
            dlg.CentreOnParent();
            dlg.Bind(wxEVT_BUTTON, [&](wxCommandEvent& e) {
                if (type->GetSelection() == 1 && Trim(S(folder->GetValue())).empty()) {
                    ShowError(&dlg, "Say which folder to work in.", "New conversation");
                    folder->SetFocus();
                    return;
                }
                e.Skip();
            }, wxID_OK);
            name->SetFocus();
            if (dlg.ShowModal() != wxID_OK) {
                done(nullptr);
                return;
            }
            const char* keys[] = {"chat", "code", "computer"};
            json choice = {{"title", Trim(S(name->GetValue()))},
                           {"type", keys[type->GetSelection()]},
                           {"folder", type->GetSelection() == 1 ? Trim(S(folder->GetValue())) : std::string()},
                           {"provider", ""},
                           {"model", ""}};
            int p = model->GetSelection() - 1;
            if (p < 0) {
                done(choice);
                return;
            }
            ChooseProviderModel(parent, device, providers[p], [choice, done](json m) mutable {
                if (m.is_null()) {
                    done(nullptr);
                    return;
                }
                choice["provider"] = m["provider"];
                choice["model"] = m["model"];
                done(choice);
            });
        });
}
