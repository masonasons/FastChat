#include "ui/remote_window.h"
#include "ui/conversation_frame.h"
#include "ui/main_frame.h"
#include "ui/remote_dialogs.h"
#include "ui/remote_host.h"
#include "ui/ui_util.h"
#include "core/brynify.h"
#include "core/remote.h"
#include "core/settings.h"
#include "core/speech.h"
#include "core/util.h"

#include <wx/weakref.h>

#include <algorithm>
#include <cstdio>
#include <ctime>
#include <map>
#include <thread>

namespace {

enum {
    ID_SIGN_IN = wxID_HIGHEST + 300,
    ID_REGISTER,
    ID_OPEN,
    ID_REFRESH,
    ID_SIGN_OUT,
    ID_CLOSE_WINDOW,
    ID_NEW_REMOTE,
    ID_SHARE,
    ID_REMOVE_DEVICE,
};

class RemoteWindow;
wxWeakRef<RemoteWindow> g_window;
// Conversations from other computers open here, by "device/conversation".
std::map<std::string, wxWeakRef<ConversationFrame>> g_remoteFrames;

// "2026-12-20T10:00:00Z" as seconds since 1970 (0 if it is not that).
int64_t ParseUtc(const std::string& iso) {
    std::tm t{};
    if (std::sscanf(iso.c_str(), "%d-%d-%dT%d:%d:%d", &t.tm_year, &t.tm_mon, &t.tm_mday, &t.tm_hour, &t.tm_min, &t.tm_sec) != 6)
        return 0;
    t.tm_year -= 1900;
    t.tm_mon -= 1;
#ifdef _WIN32
    return static_cast<int64_t>(_mkgmtime(&t));
#else
    return static_cast<int64_t>(timegm(&t));
#endif
}

std::string PlatformName(const std::string& p) {
    if (p == "windows") return "Windows";
    if (p == "mac") return "Mac";
    if (p == "linux") return "Linux";
    return p;
}

// Change a list's rows to `rows` with as little as possible changing (a screen
// reader reads again whatever row changes under it), then select `select`.
void SetRows(wxListBox* list, const std::vector<std::string>& rows, int select) {
    bool frozen = false;
    auto freeze = [&]() {
        if (!frozen) list->Freeze();
        frozen = true;
    };
    unsigned count = list->GetCount();
    for (unsigned i = 0; i < rows.size(); i++) {
        wxString text = U(rows[i]);
        if (i < count) {
            if (list->GetString(i) != text) {
                freeze();
                list->SetString(i, text);
            }
        } else {
            freeze();
            list->Append(text);
        }
    }
    while (list->GetCount() > rows.size()) {
        freeze();
        list->Delete(list->GetCount() - 1);
    }
    if (select >= 0 && select < static_cast<int>(list->GetCount()) && list->GetSelection() != select) list->SetSelection(select);
    if (frozen) list->Thaw();
}

class RemoteWindow : public wxFrame {
public:
    explicit RemoteWindow(MainFrame* main)
        : wxFrame(nullptr, wxID_ANY, "Remote sessions - FastChat", wxDefaultPosition, wxSize(720, 560)), m_main(main),
          m_timer(this) {
        auto* top = new wxBoxSizer(wxVERTICAL);
        BuildSignedOut();
        BuildSignedIn();
        top->Add(m_out, 1, wxEXPAND);
        top->Add(m_in, 1, wxEXPAND);
        SetSizer(top);
        CreateReadableStatusBar(this, 1);

        Bind(wxEVT_BUTTON, [this](wxCommandEvent&) { SignIn(); }, ID_SIGN_IN);
        Bind(wxEVT_BUTTON, [](wxCommandEvent&) { wxLaunchDefaultBrowser(U(BrynifyRegisterUrl())); }, ID_REGISTER);
        Bind(wxEVT_BUTTON, [this](wxCommandEvent&) { OpenSelected(); }, ID_OPEN);
        Bind(wxEVT_BUTTON, [this](wxCommandEvent&) { RefreshDevices(true); }, ID_REFRESH);
        Bind(wxEVT_BUTTON, [this](wxCommandEvent&) { SignOut(); }, ID_SIGN_OUT);
        Bind(wxEVT_BUTTON, [this](wxCommandEvent&) { Close(); }, ID_CLOSE_WINDOW);
        Bind(wxEVT_BUTTON, [this](wxCommandEvent&) { NewConversation(); }, ID_NEW_REMOTE);
        Bind(wxEVT_BUTTON, [this](wxCommandEvent&) { ShowShares(); }, ID_SHARE);
        Bind(wxEVT_BUTTON, [this](wxCommandEvent&) { RemoveSelectedDevice(); }, ID_REMOVE_DEVICE);
        Bind(wxEVT_CHAR_HOOK, [this](wxKeyEvent& e) {
            if (e.GetKeyCode() == WXK_ESCAPE && !e.HasAnyModifiers()) {
                Close();
                return;
            }
            if (e.GetKeyCode() == WXK_F5 && !e.HasAnyModifiers() && AppSettings().remote.SignedIn()) {
                RefreshDevices(true);
                return;
            }
            // Enter in the lists, caught here: the window's own keyboard
            // handling takes it before a list would see it.
            bool enter = (e.GetKeyCode() == WXK_RETURN || e.GetKeyCode() == WXK_NUMPAD_ENTER) && !e.HasAnyModifiers();
            if (enter && m_convs && wxWindow::FindFocus() == m_convs) {
                OpenSelected();
                return;
            }
            if (enter && m_devices && wxWindow::FindFocus() == m_devices && m_convs->GetCount() > 0) {
                m_convs->SetFocus();
                if (m_convs->GetSelection() < 0) m_convs->SetSelection(0);
                return;
            }
            e.Skip();
        });
        Bind(wxEVT_TIMER, [this](wxTimerEvent&) {
            // Keep the lists current while the window is in use.
            if (IsShown() && !IsIconized() && AppSettings().remote.SignedIn()) RefreshDevices(false);
        });
        Bind(wxEVT_CLOSE_WINDOW, [this](wxCloseEvent& e) {
            m_timer.Stop();
            AppRemoteHost().onStateChanged = nullptr;
            e.Skip();
        });
        AppRemoteHost().onStateChanged = [this]() { ShowHostState(); };
        m_timer.Start(15000);
        ShowState();
    }

    void ShowState() {
        bool in = AppSettings().remote.SignedIn();
        m_out->Show(!in);
        m_in->Show(in);
        Layout();
        if (in) {
            const RemoteSettings& r = AppSettings().remote;
            m_who->SetLabel("Signed in to Brynify as " + U(r.username) + ". This computer is " + U(RemoteDeviceName()) + ".");
            m_name->ChangeValue(U(r.deviceName));
            m_name->SetHint(U(RemoteDeviceName()));
            m_host->SetValue(r.host);
            ShowHostState();
            m_devices->SetFocus();
            RefreshDevices(true);
        } else {
            SetStatusText("Not signed in");
            if (!AppSettings().remote.username.empty()) m_user->ChangeValue(U(AppSettings().remote.username));
            (m_user->IsEmpty() ? m_user : m_password)->SetFocus();
        }
    }

private:
    void BuildSignedOut() {
        m_out = new wxPanel(this);
        auto* s = new wxBoxSizer(wxVERTICAL);
        auto* intro = new wxStaticText(m_out, wxID_ANY,
                                       "Sign in with your Brynify account to reach FastChat on your other computers: see their "
                                       "conversations, write in them, stop responses, and answer approvals. Sign in the same way "
                                       "on each computer.");
        intro->Wrap(640);
        s->Add(intro, 0, wxALL, 10);
        m_user = new wxTextCtrl(m_out, wxID_ANY);
        s->Add(LabeledRow(m_out, "&Username or email:", m_user), 0, wxEXPAND | wxLEFT | wxRIGHT | wxBOTTOM, 10);
        m_password = new wxTextCtrl(m_out, wxID_ANY, "", wxDefaultPosition, wxDefaultSize, wxTE_PASSWORD | wxTE_PROCESS_ENTER);
        s->Add(LabeledRow(m_out, "&Password:", m_password), 0, wxEXPAND | wxLEFT | wxRIGHT | wxBOTTOM, 10);
        m_password->Bind(wxEVT_TEXT_ENTER, [this](wxCommandEvent&) { SignIn(); });
        auto* buttons = new wxBoxSizer(wxHORIZONTAL);
        m_signIn = new wxButton(m_out, ID_SIGN_IN, "&Sign in");
        buttons->Add(m_signIn, 0, wxRIGHT, 6);
        buttons->Add(new wxButton(m_out, ID_REGISTER, "Create an &account..."), 0, wxRIGHT, 6);
        buttons->Add(new wxButton(m_out, ID_CLOSE_WINDOW, "Clos&e"), 0);
        s->Add(buttons, 0, wxALL, 10);
        m_out->SetSizer(s);
    }

    void BuildSignedIn() {
        m_in = new wxPanel(this);
        auto* s = new wxBoxSizer(wxVERTICAL);
        m_who = new wxStaticText(m_in, wxID_ANY, "");
        s->Add(m_who, 0, wxALL, 8);
        m_name = new wxTextCtrl(m_in, wxID_ANY, "", wxDefaultPosition, wxDefaultSize, wxTE_PROCESS_ENTER);
        s->Add(LabeledRow(m_in, "This computer's &name:", m_name), 0, wxEXPAND | wxLEFT | wxRIGHT | wxBOTTOM, 8);
        m_name->Bind(wxEVT_TEXT_ENTER, [this](wxCommandEvent&) { SaveName(); });
        m_name->Bind(wxEVT_KILL_FOCUS, [this](wxFocusEvent& e) {
            SaveName();
            e.Skip();
        });
        m_host = new wxCheckBox(m_in, wxID_ANY, "&Let my other computers see and control this computer's conversations");
        s->Add(m_host, 0, wxLEFT | wxRIGHT | wxBOTTOM, 8);
        m_host->Bind(wxEVT_CHECKBOX, [this](wxCommandEvent&) { SetHosting(m_host->GetValue()); });
        m_hostState = new wxStaticText(m_in, wxID_ANY, "");
        s->Add(m_hostState, 0, wxLEFT | wxRIGHT | wxBOTTOM, 8);

        s->Add(new wxStaticText(m_in, wxID_ANY, "Your other co&mputers, and those shared with you:"), 0, wxLEFT | wxRIGHT, 8);
        m_devices = new wxListBox(m_in, wxID_ANY, wxDefaultPosition, wxSize(-1, 90), 0, nullptr, wxLB_SINGLE);
        s->Add(m_devices, 0, wxEXPAND | wxALL, 8);
        m_devices->Bind(wxEVT_LISTBOX, [this](wxCommandEvent&) { RefreshConversations(true); });
        m_devices->Bind(wxEVT_KEY_DOWN, [this](wxKeyEvent& e) {
            if ((e.GetKeyCode() == WXK_RETURN || e.GetKeyCode() == WXK_NUMPAD_ENTER) && m_convs->GetCount() > 0) {
                m_convs->SetFocus();
                if (m_convs->GetSelection() < 0) m_convs->SetSelection(0);
                return;
            }
            if (IsDeleteKey(e.GetKeyCode(), e.GetModifiers())) {
                RemoveSelectedDevice();
                return;
            }
            e.Skip();
        });

        s->Add(new wxStaticText(m_in, wxID_ANY, "Con&versations on that computer:"), 0, wxLEFT | wxRIGHT, 8);
        m_convs = new wxListBox(m_in, wxID_ANY, wxDefaultPosition, wxDefaultSize, 0, nullptr, wxLB_SINGLE);
        s->Add(m_convs, 1, wxEXPAND | wxALL, 8);
        m_convs->Bind(wxEVT_LISTBOX_DCLICK, [this](wxCommandEvent&) { OpenSelected(); });
        m_convs->Bind(wxEVT_KEY_DOWN, [this](wxKeyEvent& e) {
            int key = e.GetKeyCode();
            if (key == WXK_RETURN || key == WXK_NUMPAD_ENTER) {
                OpenSelected();
                return;
            }
            if (IsDeleteKey(key, e.GetModifiers())) {
                DeleteSelected();
                return;
            }
            if (key == WXK_F2 && !e.HasAnyModifiers()) {
                RenameSelected();
                return;
            }
            if (key == 'P' && e.GetModifiers() == wxMOD_CONTROL) {
                PinSelected();
                return;
            }
            e.Skip();
        });

        auto* buttons = new wxBoxSizer(wxHORIZONTAL);
        buttons->Add(new wxButton(m_in, ID_OPEN, "&Open"), 0, wxRIGHT, 6);
        buttons->Add(new wxButton(m_in, ID_NEW_REMOTE, "Ne&w conversation..."), 0, wxRIGHT, 6);
        buttons->Add(new wxButton(m_in, ID_SHARE, "S&hare this computer..."), 0, wxRIGHT, 6);
        buttons->Add(new wxButton(m_in, ID_REMOVE_DEVICE, "Remove &that computer..."), 0, wxRIGHT, 6);
        buttons->Add(new wxButton(m_in, ID_REFRESH, "&Refresh"), 0, wxRIGHT, 6);
        buttons->Add(new wxButton(m_in, ID_SIGN_OUT, "Sign o&ut"), 0, wxRIGHT, 6);
        buttons->Add(new wxButton(m_in, ID_CLOSE_WINDOW, "Clos&e"), 0);
        s->Add(buttons, 0, wxALL, 8);
        m_in->SetSizer(s);
    }

    void ShowHostState() {
        const RemoteSettings& r = AppSettings().remote;
        std::string state = !r.host ? std::string("Your other computers cannot reach this one.") : AppRemoteHost().State() + ".";
        m_hostState->SetLabel(U(state));
        SetStatusText(U(state));
        if (!AppSettings().remote.SignedIn() && m_in->IsShown()) ShowState();  // the sign-in ended
    }

    // ---- Signing in and out ----

    void SignIn() {
        std::string user = Trim(S(m_user->GetValue()));
        std::string password = S(m_password->GetValue());
        if (user.empty() || password.empty()) {
            ShowError(this, "Enter your Brynify username (or email) and password.", "Sign in");
            (user.empty() ? m_user : m_password)->SetFocus();
            return;
        }
        m_signIn->Disable();
        SetStatusText("Signing in...");
        AppSpeech().Announce("Signing in");
        struct Result {
            BrynifyResult r;
            std::string token;
        };
        RunInBackground<Result>(
            this,
            [user, password]() {
                BrynifyClient client;
                Result out;
                out.r = client.Login(user, password);
                out.token = client.Token();
                return out;
            },
            [this](Result out) {
                m_signIn->Enable();
                if (!out.r.ok) {
                    SetStatusText("Not signed in");
                    ShowError(this, "You are not signed in. " + U(out.r.error), "Sign in");
                    m_password->SetFocus();
                    m_password->SelectAll();
                    return;
                }
                RemoteSettings& r = AppSettings().remote;
                r.username = JsonStr(out.r.data, "username", Trim(S(m_user->GetValue())));
                r.token = out.token;
                if (r.deviceId.empty()) r.deviceId = NewId();
                AppSettings().Save();
                m_password->Clear();
                AppRemoteHost().Apply();
                AppSpeech().Announce("Signed in as " + r.username);
                ShowState();
            });
    }

    void SignOut() {
        if (!AskYesNo(this, "Sign out of Brynify on this computer? Your other computers will not see it until you sign in again.",
                      "Sign out")) {
            return;
        }
        BrynifyClient client = MakeRemoteClient();
        std::string device = AppSettings().remote.deviceId;
        // Off the list of devices, then signed out, in the background.
        std::thread([client, device]() {
            if (!device.empty()) client.ForgetDevice(device);
            client.Logout();
        }).detach();
        AppSettings().remote.token.clear();
        AppSettings().Save();
        AppRemoteHost().Apply();
        CloseRemoteConversations();
        m_deviceRows.clear();
        m_convRows.clear();
        m_devices->Clear();
        m_convs->Clear();
        AppSpeech().Announce("Signed out");
        ShowState();
    }

    void SaveName() {
        RemoteSettings& r = AppSettings().remote;
        std::string name = Trim(S(m_name->GetValue()));
        if (name == r.deviceName) return;
        r.deviceName = name;
        AppSettings().Save();
        AppRemoteHost().Apply();  // registers again, under the new name
        m_who->SetLabel("Signed in to Brynify as " + U(r.username) + ". This computer is " + U(RemoteDeviceName()) + ".");
    }

    void SetHosting(bool on) {
        RemoteSettings& r = AppSettings().remote;
        if (r.host == on) return;
        if (!on) {
            // Off the list the others see, too.
            BrynifyClient client = MakeRemoteClient();
            std::string device = r.deviceId;
            std::thread([client, device]() { client.ForgetDevice(device); }).detach();
        }
        r.host = on;
        AppSettings().Save();
        AppRemoteHost().Apply();
        ShowHostState();
    }

    // ---- The other computers and their conversations ----

    std::string SelectedDevice() const {
        int i = m_devices->GetSelection();
        if (i < 0 || i >= static_cast<int>(m_deviceRows.size())) return std::string();
        // Another account's computer is told apart by whose it is.
        const json& d = m_deviceRows[i];
        return (JsonBool(d, "shared") ? JsonStr(d, "owner") + "/" : std::string()) + JsonStr(d, "device_id");
    }

    // The computer chosen, as conversations on it are reached (no conversation yet).
    bool SelectedTarget(RemoteTarget& t) const {
        int i = m_devices->GetSelection();
        if (i < 0 || i >= static_cast<int>(m_deviceRows.size())) return false;
        const json& d = m_deviceRows[i];
        t = RemoteTarget();
        t.deviceId = JsonStr(d, "device_id");
        t.deviceName = JsonStr(d, "name", t.deviceId);
        if (JsonBool(d, "shared")) {
            t.owner = JsonStr(d, "owner");
            t.access = JsonStr(d, "access", "view") == "control" ? "control" : "view";
        }
        return !t.deviceId.empty();
    }

    // The conversation chosen on it.
    const json* SelectedConversation() const {
        int i = m_convs->GetSelection();
        return i >= 0 && i < static_cast<int>(m_convRows.size()) ? &m_convRows[i] : nullptr;
    }

    // Says so when the computer chosen is shared with this account to watch only.
    bool WatchOnly(const RemoteTarget& t) {
        if (t.access != "view") return false;
        ShowError(this, U(t.deviceName) + " is shared with you to watch only.", "Remote sessions");
        return true;
    }

    void RefreshDevices(bool andConversations) {
        if (m_loadingDevices) {
            // A list asked for by hand, or after a change, must be newer than the one under way.
            if (andConversations) m_devicesAgain = true;
            return;
        }
        m_loadingDevices = true;
        m_devicesAgain = false;
        BrynifyClient client = MakeRemoteClient();
        std::string thisDevice = AppSettings().remote.deviceId;
        RunInBackground<BrynifyResult>(
            this, [client]() { return client.Devices(); },
            [this, andConversations, thisDevice](BrynifyResult r) {
                m_loadingDevices = false;
                if (!AppSettings().remote.SignedIn()) return;
                if (r.ok && m_devicesAgain) {
                    RefreshDevices(true);
                    return;
                }
                if (!r.ok) {
                    if (r.SignedOut()) {
                        AppSettings().remote.token.clear();
                        AppSettings().Save();
                        AppRemoteHost().Apply();
                        ShowError(this, U(r.error), "Remote sessions");
                        ShowState();
                        return;
                    }
                    SetStatusText("Could not list your computers: " + U(r.error));
                    return;
                }
                std::string selected = SelectedDevice();
                std::vector<json> rows;
                if (auto it = r.data.find("devices"); it != r.data.end() && it->is_array()) {
                    for (const auto& d : *it) {
                        if (!JsonBool(d, "shared") && JsonStr(d, "device_id") == thisDevice) continue;
                        rows.push_back(d);
                    }
                }
                // Online ones first.
                std::stable_sort(rows.begin(), rows.end(),
                                 [](const json& a, const json& b) { return JsonBool(a, "online") && !JsonBool(b, "online"); });
                std::vector<std::string> lines;
                int select = rows.empty() ? -1 : 0;
                for (size_t i = 0; i < rows.size(); i++) {
                    const json& d = rows[i];
                    std::string line = JsonStr(d, "name", JsonStr(d, "device_id"));
                    if (JsonBool(d, "shared")) {
                        std::string who = JsonStr(d, "owner_display_name", JsonStr(d, "owner"));
                        line += ", " + who + "'s, " +
                                (JsonStr(d, "access") == "control" ? std::string("shared with you") : std::string("shared with you to watch"));
                    }
                    if (std::string p = PlatformName(JsonStr(d, "platform")); !p.empty()) line += ", " + p;
                    if (JsonBool(d, "online")) {
                        line += ", online";
                    } else {
                        int64_t seen = ParseUtc(JsonStr(d, "last_seen_at"));
                        line += ", offline" + (seen ? ", last seen " + FormatAgo(seen, NowSeconds()) : std::string());
                    }
                    lines.push_back(line);
                    std::string key = (JsonBool(d, "shared") ? JsonStr(d, "owner") + "/" : std::string()) + JsonStr(d, "device_id");
                    if (key == selected) select = static_cast<int>(i);
                }
                if (lines.empty()) lines.push_back("None yet. Sign in to FastChat with this account on your other computers.");
                m_deviceRows = rows;
                SetRows(m_devices, lines, select);
                bool deviceChanged = SelectedDevice() != selected;
                if (andConversations || deviceChanged) RefreshConversations(deviceChanged);
                else RefreshConversations(false);
            });
    }

    // Take the computer chosen off the account: off the list, and signed out there.
    void RemoveSelectedDevice() {
        RemoteTarget device;
        if (!SelectedTarget(device)) {
            ShowError(this, "Choose a computer first.", "Remove computer");
            return;
        }
        if (!device.owner.empty()) {
            ShowError(this,
                      U(device.deviceName) + " belongs to " + U(device.owner) +
                          ", who shares it with you. They can stop sharing it, under Share this computer there.",
                      "Remove computer");
            return;
        }
        if (!AskYesNo(this,
                      "Remove " + U(device.deviceName) +
                          " from your computers? FastChat there is signed out of Brynify, and anyone it is shared with "
                          "loses it. Its conversations stay on it. To have it back, sign in on it again.",
                      "Remove computer")) {
            return;
        }
        SetStatusText("Removing " + U(device.deviceName) + "...");
        BrynifyClient client = MakeRemoteClient();
        RunInBackground<BrynifyResult>(
            this, [client, device]() { return client.RemoveDevice(device.deviceId); },
            [this, device](BrynifyResult r) {
                if (!r.ok) {
                    SetStatusText("Not removed");
                    ShowError(this, U(device.deviceName) + " was not removed: " + U(r.error), "Remove computer");
                    return;
                }
                CloseRemoteConversations(device.owner + "/" + device.deviceId + "/");
                SetStatusText("Removed " + U(device.deviceName));
                AppSpeech().Announce("Removed " + device.deviceName);
                RefreshDevices(true);
            });
    }

    void RefreshConversations(bool fresh) {
        std::string device = SelectedDevice();
        int index = m_devices->GetSelection();
        if (device.empty()) {
            m_convRows.clear();
            m_convs->Clear();
            return;
        }
        const json& d = m_deviceRows[index];
        std::string name = JsonStr(d, "name", device);
        if (fresh) {
            m_convRows.clear();
            SetRows(m_convs, {"Loading..."}, -1);
        }
        if (!JsonBool(d, "online")) {
            m_convRows.clear();
            SetRows(m_convs, {name + " is offline. FastChat must be running there, signed in, and letting your other computers in."}, 0);
            return;
        }
        // A refresh waits for the one under way; another computer chosen does
        // not (the answer for the one before is dropped when it comes).
        if (m_loadingConvs && !fresh) return;
        m_loadingConvs = true;
        int generation = ++m_convGeneration;
        RemoteTarget target;
        SelectedTarget(target);
        RunInBackground<BrynifyResult>(
            this, [target]() { return AskRemote(target, remote::kList, json::object(), 20); },
            [this, device, name, generation](BrynifyResult r) {
                if (generation != m_convGeneration) return;  // a newer request is under way
                m_loadingConvs = false;
                if (device != SelectedDevice()) {
                    RefreshConversations(true);  // the computer chosen changed meanwhile
                    return;
                }
                if (!r.ok) {
                    m_convRows.clear();
                    SetRows(m_convs, {name + " did not answer: " + r.error}, 0);
                    return;
                }
                int64_t selected = 0;
                if (int i = m_convs->GetSelection(); i >= 0 && i < static_cast<int>(m_convRows.size()))
                    selected = JsonInt(m_convRows[i], "id");
                std::vector<json> rows;
                std::vector<std::string> lines;
                int select = -1;
                if (auto it = r.data.find("conversations"); it != r.data.end() && it->is_array()) {
                    for (const auto& c : *it) {
                        ConversationType type = ConversationTypeFromKey(JsonStr(c, "type", "chat"));
                        std::string title = JsonStr(c, "title");
                        if (title.empty()) {
                            std::string folder = JsonStr(c, "folder");
                            title = type == ConversationType::Code && !folder.empty()
                                        ? PathToUtf8(PathFromUtf8(folder).filename()) + " (code)"
                                    : type == ConversationType::Computer ? std::string("Untitled computer use")
                                    : type == ConversationType::Code     ? std::string("Untitled code conversation")
                                                                         : std::string("Untitled chat");
                        }
                        std::string line = (JsonBool(c, "pinned") ? "Pinned: " : "") + title + ", " +
                                            ConversationTypeName(type) + ", " + JsonStr(c, "model");
                        if (JsonBool(c, "waiting")) line += ", waiting for an answer";
                        else if (JsonBool(c, "busy")) line += ", responding";
                        line += ", " + FormatRelativeTime(JsonInt(c, "updated")) + ", " +
                                std::to_string(JsonInt(c, "count")) + " messages";
                        if (JsonInt(c, "id") == selected) select = static_cast<int>(rows.size());
                        rows.push_back(c);
                        lines.push_back(line);
                    }
                }
                if (lines.empty()) lines.push_back(name + " has no conversations yet.");
                if (select < 0 && !rows.empty()) select = 0;
                m_convRows = rows;
                SetRows(m_convs, lines, select);
                SetStatusText(U(std::to_string(rows.size()) + " conversations on " + name));
            });
    }

    void OpenSelected() {
        int i = m_convs->GetSelection();
        int d = m_devices->GetSelection();
        if (i < 0 || i >= static_cast<int>(m_convRows.size()) || d < 0 || d >= static_cast<int>(m_deviceRows.size())) return;
        const json& c = m_convRows[i];
        RemoteTarget t;
        if (!SelectedTarget(t)) return;
        t.conversationId = JsonInt(c, "id");
        t.title = JsonStr(c, "title");
        t.type = ConversationTypeFromKey(JsonStr(c, "type", "chat"));
        OpenTarget(t);
    }

    void OpenTarget(const RemoteTarget& t) {
        std::string key = t.owner + "/" + t.deviceId + "/" + std::to_string(t.conversationId);
        if (auto it = g_remoteFrames.find(key); it != g_remoteFrames.end() && it->second) {
            it->second->Iconize(false);
            it->second->Raise();
            it->second->Show();
            return;
        }
        auto* frame = new ConversationFrame(m_main, t);
        g_remoteFrames[key] = frame;
        frame->Show();
        frame->Raise();
    }

    // ---- Changing what is on the other computer ----

    void NewConversation() {
        RemoteTarget device;
        if (!SelectedTarget(device)) {
            ShowError(this, "Choose a computer first.", "New conversation");
            return;
        }
        if (WatchOnly(device)) return;
        AskRemoteNewConversation(this, device, [this, device](json choice) {
            if (choice.is_null()) return;
            SetStatusText("Making the conversation on " + U(device.deviceName) + "...");
            RunInBackground<BrynifyResult>(
                this, [device, choice]() { return AskRemote(device, remote::kNew, choice); },
                [this, device](BrynifyResult r) {
                    if (!r.ok) {
                        SetStatusText("Not made");
                        ShowError(this, "The conversation was not made: " + U(r.error), "New conversation");
                        return;
                    }
                    RemoteTarget t = device;
                    t.conversationId = JsonInt(r.data, "conv");
                    t.title = JsonStr(r.data, "title");
                    t.type = ConversationTypeFromKey(JsonStr(r.data, "type", "chat"));
                    RefreshConversations(false);
                    OpenTarget(t);
                });
        });
    }

    // Ask the computer chosen to do `action` to the conversation chosen, then refresh the list.
    void ChangeSelected(const std::string& action, json data, const wxString& done) {
        RemoteTarget device;
        const json* c = SelectedConversation();
        if (!c || !SelectedTarget(device) || WatchOnly(device)) return;
        data["conv"] = JsonInt(*c, "id");
        RunInBackground<BrynifyResult>(
            this, [device, action, data]() { return AskRemote(device, action, data); },
            [this, done](BrynifyResult r) {
                if (!r.ok) {
                    ShowError(this, U(r.error), "Remote sessions");
                    return;
                }
                SetStatusText(done);
                AppSpeech().Announce(S(done));
                RefreshConversations(false);
            });
    }

    void DeleteSelected() {
        RemoteTarget device;
        const json* c = SelectedConversation();
        if (!c || !SelectedTarget(device) || WatchOnly(device)) return;
        std::string title = JsonStr(*c, "title", "this conversation");
        if (title.empty()) title = "this conversation";
        if (!AskYesNo(this, "Delete " + U(title) + " and all its messages on " + U(device.deviceName) + "?", "Delete conversation")) return;
        ChangeSelected(remote::kDelete, json::object(), "Deleted");
    }

    void RenameSelected() {
        RemoteTarget device;
        const json* c = SelectedConversation();
        if (!c || !SelectedTarget(device) || WatchOnly(device)) return;
        wxTextEntryDialog dlg(this, "Name:", "Rename conversation", U(JsonStr(*c, "title")));
        if (dlg.ShowModal() != wxID_OK) return;
        ChangeSelected(remote::kSet, {{"title", Trim(S(dlg.GetValue()))}}, "Renamed");
    }

    void PinSelected() {
        const json* c = SelectedConversation();
        if (!c) return;
        bool pin = !JsonBool(*c, "pinned");
        ChangeSelected(remote::kSet, {{"pinned", pin}}, pin ? "Pinned" : "Unpinned");
    }

    void ShowShares();

public:
    // Those whose key starts with `prefix` (all of them without one).
    static void CloseRemoteConversations(const std::string& prefix = {}) {
        for (auto it = g_remoteFrames.begin(); it != g_remoteFrames.end();) {
            if (it->first.compare(0, prefix.size(), prefix) != 0) {
                ++it;
                continue;
            }
            if (it->second) it->second->Close(true);
            it = g_remoteFrames.erase(it);
        }
    }

private:
    MainFrame* m_main;
    wxTimer m_timer;
    wxPanel* m_out = nullptr;
    wxPanel* m_in = nullptr;
    wxTextCtrl* m_user = nullptr;
    wxTextCtrl* m_password = nullptr;
    wxButton* m_signIn = nullptr;
    wxStaticText* m_who = nullptr;
    wxTextCtrl* m_name = nullptr;
    wxCheckBox* m_host = nullptr;
    wxStaticText* m_hostState = nullptr;
    wxListBox* m_devices = nullptr;
    wxListBox* m_convs = nullptr;
    std::vector<json> m_deviceRows;
    std::vector<json> m_convRows;
    bool m_loadingDevices = false;
    bool m_devicesAgain = false;   // list them again once the list under way is here
    bool m_loadingConvs = false;
    int m_convGeneration = 0;
};

// Who else this computer is shared with, and how far: add, change, remove.
class SharesDialog : public wxDialog {
public:
    explicit SharesDialog(wxWindow* parent)
        : wxDialog(parent, wxID_ANY, "Share " + U(RemoteDeviceName()), wxDefaultPosition, wxDefaultSize,
                   wxDEFAULT_DIALOG_STYLE | wxRESIZE_BORDER) {
        auto* s = new wxBoxSizer(wxVERTICAL);
        auto* intro = new wxStaticText(this, wxID_ANY,
                                       "Other Brynify accounts can reach this computer's conversations from their own FastChat. "
                                       "Watch only: they can read conversations as they go. Full control: they can also write in "
                                       "them, answer approvals, start new ones and change them, as you can from your other computers.");
        intro->Wrap(520);
        s->Add(intro, 0, wxALL, 8);
        s->Add(new wxStaticText(this, wxID_ANY, "&Shared with:"), 0, wxLEFT | wxRIGHT, 8);
        m_list = new wxListBox(this, wxID_ANY, wxDefaultPosition, wxSize(-1, 120), 0, nullptr, wxLB_SINGLE);
        s->Add(m_list, 1, wxEXPAND | wxALL, 8);
        m_user = new wxTextCtrl(this, wxID_ANY);
        s->Add(LabeledRow(this, "Their &username or email:", m_user), 0, wxEXPAND | wxLEFT | wxRIGHT | wxBOTTOM, 8);
        wxString levels[] = {"Watch only", "Full control"};
        m_access = new wxChoice(this, wxID_ANY, wxDefaultPosition, wxDefaultSize, 2, levels);
        m_access->SetSelection(0);
        s->Add(LabeledRow(this, "&They can:", m_access, 0), 0, wxLEFT | wxRIGHT | wxBOTTOM, 8);
        auto* buttons = new wxBoxSizer(wxHORIZONTAL);
        auto* add = new wxButton(this, wxID_ANY, "Sh&are");
        auto* change = new wxButton(this, wxID_ANY, "&Give the one chosen this access");
        auto* remove = new wxButton(this, wxID_ANY, "Stop sharing with the one &chosen");
        buttons->Add(add, 0, wxRIGHT, 6);
        buttons->Add(change, 0, wxRIGHT, 6);
        buttons->Add(remove, 0, wxRIGHT, 6);
        buttons->Add(new wxButton(this, wxID_CANCEL, "Clos&e"), 0);
        s->Add(buttons, 0, wxALL, 8);
        SetSizerAndFit(s);
        CentreOnParent();
        SetEscapeId(wxID_CANCEL);
        add->Bind(wxEVT_BUTTON, [this](wxCommandEvent&) {
            std::string user = Trim(S(m_user->GetValue()));
            if (user.empty()) {
                ShowError(this, "Type their Brynify username or email.", "Share");
                m_user->SetFocus();
                return;
            }
            Run([user, access = Access()](const BrynifyClient& c, const std::string& d) { return c.Share(d, user, access); },
                "Shared with " + user);
            m_user->Clear();
        });
        change->Bind(wxEVT_BUTTON, [this](wxCommandEvent&) {
            std::string user = Chosen();
            if (user.empty()) return;
            Run([user, access = Access()](const BrynifyClient& c, const std::string& d) { return c.SetShareAccess(d, user, access); },
                "Changed");
        });
        remove->Bind(wxEVT_BUTTON, [this](wxCommandEvent&) {
            std::string user = Chosen();
            if (user.empty()) return;
            if (!AskYesNo(this, "Stop sharing this computer with " + U(user) + "?", "Stop sharing")) return;
            Run([user](const BrynifyClient& c, const std::string& d) { return c.Unshare(d, user); }, "No longer shared with " + user);
        });
        m_list->Bind(wxEVT_KEY_DOWN, [remove](wxKeyEvent& e) {
            if (IsDeleteKey(e.GetKeyCode(), e.GetModifiers())) {
                wxCommandEvent click(wxEVT_BUTTON, remove->GetId());
                click.SetEventObject(remove);
                remove->ProcessWindowEvent(click);
                return;
            }
            e.Skip();
        });
        m_user->SetFocus();
        Load();
    }

private:
    std::string Access() const { return m_access->GetSelection() == 1 ? "control" : "view"; }

    std::string Chosen() {
        int i = m_list->GetSelection();
        if (i < 0 || i >= static_cast<int>(m_shares.size())) {
            ShowError(this, "Choose someone in the list first.", "Share");
            m_list->SetFocus();
            return std::string();
        }
        return JsonStr(m_shares[i], "username");
    }

    void Load() {
        BrynifyClient client = MakeRemoteClient();
        std::string device = AppSettings().remote.deviceId;
        RunInBackground<BrynifyResult>(
            this, [client, device]() { return client.Shares(device); },
            [this](BrynifyResult r) { Fill(r); });
    }

    void Fill(const BrynifyResult& r) {
        if (!r.ok) {
            m_list->Clear();
            m_list->Append(U("Could not list them: " + r.error));
            m_shares.clear();
            return;
        }
        m_shares.clear();
        wxArrayString rows;
        if (auto it = r.data.find("shares"); it != r.data.end() && it->is_array()) {
            for (const auto& sh : *it) {
                m_shares.push_back(sh);
                std::string name = JsonStr(sh, "display_name");
                std::string user = JsonStr(sh, "username");
                rows.Add(U((name.empty() || name == user ? user : name + " (" + user + ")") + ", " +
                           (JsonStr(sh, "access") == "control" ? "full control" : "watch only")));
            }
        }
        if (rows.empty()) rows.Add("Nobody else yet.");
        int keep = m_list->GetSelection();
        m_list->Set(rows);
        if (!m_shares.empty()) m_list->SetSelection(std::clamp(keep, 0, static_cast<int>(m_shares.size()) - 1));
    }

    void Run(std::function<BrynifyResult(const BrynifyClient&, const std::string&)> what, const std::string& done) {
        BrynifyClient client = MakeRemoteClient();
        std::string device = AppSettings().remote.deviceId;
        RunInBackground<BrynifyResult>(
            this, [client, device, what]() { return what(client, device); },
            [this, done](BrynifyResult r) {
                if (!r.ok) {
                    ShowError(this, U(r.error), "Share");
                    return;
                }
                AppSpeech().Announce(done);
                Load();
            });
    }

    wxListBox* m_list;
    wxTextCtrl* m_user;
    wxChoice* m_access;
    std::vector<json> m_shares;
};

void RemoteWindow::ShowShares() {
    const RemoteSettings& r = AppSettings().remote;
    if (!r.host) {
        ShowError(this,
                  "Turn on \"Let my other computers see and control this computer's conversations\" first: the accounts you "
                  "share it with reach it the same way.",
                  "Share");
        return;
    }
    SharesDialog dlg(this);
    dlg.ShowModal();
}

}  // namespace

void ShowRemoteWindow(MainFrame* main) {
    if (g_window) {
        g_window->Iconize(false);
        g_window->Raise();
        g_window->Show();
        return;
    }
    g_window = new RemoteWindow(main);
    g_window->Show();
    g_window->Raise();
}

void CloseRemoteWindows() {
    RemoteWindow::CloseRemoteConversations();
    if (g_window) g_window->Close(true);
}
