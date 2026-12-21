// Google Antigravity CLI (`agy`) as a provider over the Agent Client Protocol
// (ACP) JSON-RPC stdio server (`agy acp`), with `agy models` for model listing
// and `agy usage --json` for account quota reporting.

#include "core/providers/provider_impl.h"
#include "core/platform.h"
#include "core/util.h"
#include "version.h"

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <filesystem>
#include <map>
#include <set>

namespace {

std::string Str(const json& j, const char* key) {
    auto it = j.find(key);
    return it != j.end() && it->is_string() ? it->get<std::string>() : std::string();
}

json Object(const json& value, const char* key) {
    auto it = value.find(key);
    return it != value.end() && it->is_object() ? *it : json::object();
}

bool SendRpc(ChildProcess& child, json message) {
    message["jsonrpc"] = "2.0";
    return child.Write(JsonDump(message) + "\n");
}

bool Request(ChildProcess& child, int id, const char* method, const json& params) {
    return SendRpc(child, {{"id", id}, {"method", method}, {"params", params}});
}

bool Notify(ChildProcess& child, const char* method, const json& params) {
    return SendRpc(child, {{"method", method}, {"params", params}});
}

json StartupRequest(ChildProcess& child, int id, const char* method, const json& params,
                    const std::atomic<bool>* cancel, std::string& error,
                    const std::function<void(const json&)>& onNotif = nullptr) {
    if (Request(child, id, method, params)) {
        auto deadline = std::chrono::steady_clock::now() + std::chrono::seconds(60);
        std::string line;
        while ((!cancel || !cancel->load()) && std::chrono::steady_clock::now() < deadline) {
            auto read = child.ReadLine(line, 100);
            if (read == ChildProcess::Read::End) break;
            if (read != ChildProcess::Read::Line) continue;
            json reply = json::parse(line, nullptr, false);
            if (!reply.is_object()) continue;
            if (reply.contains("method") && reply.contains("id")) {
                SendRpc(child, {{"id", reply["id"]},
                                {"error", {{"code", -32601}, {"message", "Unsupported request during startup"}}}});
            } else if (reply.contains("method")) {
                if (onNotif) onNotif(reply);
            } else if (reply.contains("id") && reply["id"] == id) {
                error = Str(Object(reply, "error"), "message");
                return Object(reply, "result");
            }
        }
    }
    if (cancel && cancel->load()) error = "Cancelled.";
    else error = std::string("Antigravity did not answer ") + method;
    return json::object();
}

std::string AgyProgram(const ProviderConfig& config) {
    return config.baseUrl.empty() ? FindProgram("agy") : config.baseUrl;
}

bool OpenServer(ChildProcess& child, const ProviderConfig& config, const std::string& folder, bool sandbox,
                const std::atomic<bool>* cancel, std::string& error, json* initResult = nullptr) {
    std::string program = AgyProgram(config);
    if (program.empty()) {
        error = "Antigravity CLI (agy) was not found. Install it, or set its program in the provider's settings.";
        return false;
    }
    std::vector<std::string> argv = {program, "acp"};
    if (sandbox) argv.push_back("--sandbox");
    if (!child.Start(argv, folder, {}, error)) return false;
    json init = StartupRequest(
        child, 1, "initialize",
        {{"protocolVersion", 1},
         {"clientCapabilities",
          {{"fs", {{"readTextFile", false}, {"writeTextFile", false}}}, {"terminal", false}}},
         {"clientInfo", {{"name", "fastchat"}, {"version", APP_VERSION}}}},
        cancel, error);
    if (!error.empty()) return false;
    if (initResult) *initResult = std::move(init);
    return true;
}

// Parse an ISO-8601 UTC timestamp like "2026-12-27T15:56:45Z" into Unix seconds.
int64_t ParseIsoUtc(const std::string& text) {
    int y = 0, mo = 0, d = 0, h = 0, mi = 0, s = 0;
    if (std::sscanf(text.c_str(), "%d-%d-%dT%d:%d:%d", &y, &mo, &d, &h, &mi, &s) != 6) return 0;
    std::tm tm{};
    tm.tm_year = y - 1900;
    tm.tm_mon = mo - 1;
    tm.tm_mday = d;
    tm.tm_hour = h;
    tm.tm_min = mi;
    tm.tm_sec = s;
#ifdef _WIN32
    return static_cast<int64_t>(_mkgmtime(&tm));
#else
    return static_cast<int64_t>(timegm(&tm));
#endif
}

std::string Short(const std::string& path, const std::string& folder) {
    if (!folder.empty() && path.size() > folder.size() + 1 &&
        ToLower(path.substr(0, folder.size())) == ToLower(folder)) {
        return path.substr(folder.size() + 1);
    }
    return path;
}

std::string FirstStr(const json& j, std::initializer_list<const char*> keys) {
    for (const char* k : keys) {
        std::string v = Str(j, k);
        if (!v.empty()) return v;
    }
    return {};
}

bool IsExecuteTool(const std::string& name, const std::string& kind) {
    return kind == "execute" || name == "run_command" || name == "Bash" || name == "PowerShell";
}

bool IsReadOnlyWebTool(const std::string& name, const std::string& kind) {
    return kind == "fetch" || name == "search_web" || name == "read_url_content" || name == "WebSearch" ||
           name == "WebFetch";
}

std::string DescribeTool(const std::string& name, const std::string& kind, const std::string& title,
                         const json& args, const std::string& folder) {
    if (IsExecuteTool(name, kind)) {
        std::string cmd = FirstStr(args, {"CommandLine", "command", "cmd"});
        if (cmd.empty()) cmd = title;
        return "Run: " + OneLine(cmd, 200);
    }
    std::string path = FirstStr(args, {"Path", "file_path", "path", "TargetFile", "AbsolutePath"});
    if (kind == "edit" || name == "edit_file" || name == "write_file" || name == "Write" || name == "Edit") {
        if (!path.empty()) return (name == "write_file" || name == "Write" ? "Write " : "Edit ") + Short(path, folder);
    }
    if (kind == "read" || name == "read_file" || name == "Read") {
        if (!path.empty()) return "Read " + Short(path, folder);
    }
    if (kind == "search" || name == "grep_search" || name == "find_by_name") {
        std::string q = FirstStr(args, {"Query", "Pattern", "query", "pattern"});
        if (!q.empty()) return "Search for " + OneLine(q, 120);
    }
    if (IsReadOnlyWebTool(name, kind)) {
        std::string q = FirstStr(args, {"query", "Query", "url", "Url"});
        if (!q.empty()) return (name == "search_web" || name == "WebSearch" ? "Search the web for " : "Fetch ") + OneLine(q, 120);
    }
    if (!title.empty()) return OneLine(title, 200);
    if (!args.empty()) return name + " " + OneLine(JsonDump(args), 100);
    return name.empty() ? std::string("tool") : name;
}

std::string ExtractToolOutput(const json& update) {
    std::string out;
    if (auto content = update.find("content"); content != update.end() && content->is_array()) {
        for (const auto& item : *content) {
            if (!item.is_object()) continue;
            std::string type = Str(item, "type");
            if (type == "content") {
                const json inner = Object(item, "content");
                if (Str(inner, "type") == "text") {
                    if (!out.empty()) out += "\n";
                    out += Str(inner, "text");
                }
            } else if (type == "text") {
                if (!out.empty()) out += "\n";
                out += Str(item, "text");
            } else if (type == "diff") {
                std::string path = Str(item, "path");
                if (!out.empty()) out += "\n";
                out += "Updated " + path;
            }
        }
    }
    if (!out.empty()) return SanitizeUtf8(out);
    if (auto raw = update.find("rawOutput"); raw != update.end() && !raw->is_null()) {
        if (raw->is_string()) return SanitizeUtf8(raw->get<std::string>());
        return SanitizeUtf8(JsonDump(*raw));
    }
    return {};
}

Usage ReadTurnUsage(const json& u) {
    Usage usage;
    if (!u.is_object()) return usage;
    usage.cachedInputTokens = u.value("cachedReadTokens", int64_t{0});
    usage.cacheWriteTokens = u.value("cachedWriteTokens", int64_t{0});
    usage.inputTokens = u.value("inputTokens", int64_t{0}) + usage.cachedInputTokens + usage.cacheWriteTokens;
    usage.outputTokens = u.value("outputTokens", int64_t{0});
    usage.reasoningTokens = u.value("thoughtTokens", int64_t{0});
    return usage;
}

// Strip trailing thinking-level suffix ("-low", "-medium", "-high", "-xhigh",
// "-max") from a model ID and matching display label (" (High)", " (XHigh)",
// " (Extra)", ...) so the model picker shows clean base models while Ctrl+Shift+E
// controls reasoning effort.
void SplitModelEffort(const std::string& id, const std::string& name, std::string& baseId,
                      std::string& baseName, std::string& effort) {
    static const std::pair<const char*, const char*> kSuffixes[] = {
        {"-xhigh", "xhigh"},
        {"-medium", "medium"},
        {"-high", "high"},
        {"-low", "low"},
        {"-max", "max"},
    };
    baseId = id;
    baseName = name.empty() ? id : name;
    effort.clear();
    std::string lowerId = ToLower(id);
    for (const auto& [suffix, level] : kSuffixes) {
        if (EndsWith(lowerId, suffix) && id.size() > std::strlen(suffix)) {
            baseId = id.substr(0, id.size() - std::strlen(suffix));
            effort = level;
            break;
        }
    }
    if (!effort.empty()) {
        static const char* kLabelSuffixes[] = {" (Low)", " (Medium)", " (High)", " (XHigh)", " (Extra)", " (Max)"};
        std::string lowerName = ToLower(baseName);
        for (const char* label : kLabelSuffixes) {
            std::string lowerLabel = ToLower(label);
            if (EndsWith(lowerName, lowerLabel) && baseName.size() > lowerLabel.size()) {
                baseName = Trim(baseName.substr(0, baseName.size() - lowerLabel.size()));
                break;
            }
        }
    }
}

void OrderEfforts(std::vector<std::string>& levels) {
    static const std::vector<std::string> kOrder = {"low", "medium", "high", "xhigh", "max"};
    std::vector<std::string> sorted;
    for (const auto& lvl : kOrder) {
        if (std::find(levels.begin(), levels.end(), lvl) != levels.end()) sorted.push_back(lvl);
    }
    for (const auto& lvl : levels) {
        if (std::find(sorted.begin(), sorted.end(), lvl) == sorted.end()) sorted.push_back(lvl);
    }
    levels = std::move(sorted);
}

bool ParseAgyModels(const std::string& output, std::vector<ModelInfo>& out) {
    out.clear();
    std::map<std::string, size_t> indexById;
    for (const std::string& raw : SplitLines(output)) {
        std::string line = Trim(raw);
        size_t tab = line.find('\t');
        if (tab == std::string::npos) continue;
        std::string id = Trim(line.substr(0, tab));
        std::string name = Trim(line.substr(tab + 1));
        if (id.empty()) continue;
        std::string baseId, baseName, effort;
        SplitModelEffort(id, name, baseId, baseName, effort);
        auto it = indexById.find(baseId);
        if (it == indexById.end()) {
            ModelInfo info;
            info.id = baseId;
            info.name = baseName.empty() ? baseId : baseName;
            info.reasoning = true;
            info.vision = true;
            info.tools = true;
            if (StartsWith(ToLower(baseId), "gemini")) info.contextLength = 1048576;
            if (!effort.empty()) info.effortLevels.push_back(effort);
            indexById[baseId] = out.size();
            out.push_back(std::move(info));
        } else if (!effort.empty()) {
            auto& levels = out[it->second].effortLevels;
            if (std::find(levels.begin(), levels.end(), effort) == levels.end()) levels.push_back(effort);
        }
    }
    for (auto& m : out) OrderEfforts(m.effortLevels);
    return !out.empty();
}

void ParseUsageJson(const std::string& output, AccountInfo& info) {
    size_t start = output.find('{');
    json root = start == std::string::npos ? json() : json::parse(output.substr(start), nullptr, false);
    if (!root.is_object()) {
        std::string text = OneLine(Trim(output), 300);
        if (!text.empty()) info.Add("Usage", text);
        return;
    }
    const json cmd = Object(root, "command");
    const json data = Object(cmd, "data");
    const auto groups = data.find("groups");
    if (groups == data.end() || !groups->is_array()) {
        std::string resp = OneLine(Trim(Str(root, "response")), 300);
        if (!resp.empty()) info.Add("Usage", resp);
        return;
    }
    std::string primary5h, primaryWeekly;
    bool firstGroup = true;
    for (const auto& group : *groups) {
        if (!group.is_object()) continue;
        std::string gname = Str(group, "name");
        if (gname.empty()) gname = "Antigravity";
        const auto buckets = group.find("buckets");
        if (buckets == group.end() || !buckets->is_array()) continue;
        for (const auto& b : *buckets) {
            if (!b.is_object()) continue;
            std::string window = Str(b, "window");
            std::string bname = Str(b, "name");
            std::string wlabel = window == "5h" ? "5 hours" : window == "weekly" ? "7 days" : bname;
            double rem = b.contains("remaining_fraction") && b["remaining_fraction"].is_number()
                             ? std::clamp(b["remaining_fraction"].get<double>(), 0.0, 1.0)
                             : -1.0;
            std::string val;
            if (rem >= 0.0) {
                double used = std::clamp(1.0 - rem, 0.0, 1.0);
                val = FormatPercent(used) + " used (" + FormatPercent(rem) + " left)";
                if (firstGroup) {
                    if (window == "5h" && primary5h.empty()) primary5h = FormatPercent(rem) + " left (5h)";
                    if (window == "weekly" && primaryWeekly.empty()) primaryWeekly = FormatPercent(rem) + " left (weekly)";
                }
            }
            std::string resetStr = Str(b, "reset_time");
            if (!resetStr.empty()) {
                int64_t ts = ParseIsoUtc(resetStr);
                val += (val.empty() ? "Resets " : ", resets ") + (ts > 0 ? FormatLocalTime(ts) : resetStr);
            }
            if (!val.empty()) info.Add(gname + (wlabel.empty() ? "" : " (" + wlabel + ")"), val);
        }
        firstGroup = false;
    }
    if (!primary5h.empty() && !primaryWeekly.empty())
        info.summary = "Antigravity " + primary5h + ", " + primaryWeekly;
    else if (!primary5h.empty())
        info.summary = "Antigravity " + primary5h;
    else if (!primaryWeekly.empty())
        info.summary = "Antigravity " + primaryWeekly;
}

// Config option helpers for ACP `configOptions`.
struct AcpConfigState {
    std::string model;
    std::vector<std::string> models;
    std::string thoughtLevel;
    std::vector<std::string> thoughtLevels;
    std::string mode;
    std::vector<std::string> modes;

    void UpdateFrom(const json& options) {
        if (!options.is_array()) return;
        for (const auto& opt : options) {
            if (!opt.is_object()) continue;
            std::string id = Str(opt, "id");
            std::string cur = Str(opt, "currentValue");
            std::vector<std::string> vals;
            if (auto arr = opt.find("options"); arr != opt.end() && arr->is_array()) {
                for (const auto& v : *arr) {
                    std::string sv = Str(v, "value");
                    if (!sv.empty()) vals.push_back(sv);
                }
            }
            if (id == "model") {
                if (!cur.empty()) model = cur;
                if (!vals.empty()) models = std::move(vals);
            } else if (id == "thought_level") {
                if (!cur.empty()) thoughtLevel = cur;
                if (!vals.empty()) thoughtLevels = std::move(vals);
            } else if (id == "mode") {
                if (!cur.empty()) mode = cur;
                if (!vals.empty()) modes = std::move(vals);
            }
        }
    }

    static bool Has(const std::vector<std::string>& list, const std::string& val) {
        return std::find(list.begin(), list.end(), val) != list.end();
    }
};

std::string MapEffortForAgy(const std::string& requested, const std::vector<std::string>& supported) {
    if (requested.empty()) return {};
    std::string target = requested;
    if (target == "none") target = "low";
    if (target == "max") target = "xhigh";
    if (supported.empty() || AcpConfigState::Has(supported, target)) return target;
    if (target == "xhigh" && AcpConfigState::Has(supported, "high")) return "high";
    return {};
}

class AntigravityProvider : public Provider {
public:
    using Provider::Provider;

    bool IsAgent() const override { return true; }

    std::string Program() const { return AgyProgram(m_config); }

    ChatResult RunAgent(const AgentTurn& turn, const AgentCallbacks& callbacks,
                        const std::atomic<bool>* cancel) override;

    ChatResult Chat(const ChatRequest& request, const StreamCallbacks& callbacks,
                    const std::atomic<bool>* cancel) override {
        AgentTurn turn;
        turn.request = request;
        turn.tools = false;
        AgentCallbacks cb;
        static_cast<StreamCallbacks&>(cb) = callbacks;
        return RunAgent(turn, cb, cancel);
    }

    bool ListModels(std::vector<ModelInfo>& out, std::string& error, const std::atomic<bool>*) override {
        std::string program = Program();
        if (program.empty()) {
            error = "Antigravity CLI (agy) was not found. Install it, or set its program in the provider's settings.";
            return false;
        }
        std::string output;
        if (!CaptureProgram({program, "models"}, output, error, 30000)) {
            error = "Antigravity did not list its models (" + error + "). Make sure you signed in with `agy login`.";
            return false;
        }
        if (!ParseAgyModels(output, out)) {
            error = "Antigravity's model list was empty or not understood. Make sure you signed in with `agy login`.";
            return false;
        }
        return true;
    }

    AccountInfo GetAccountInfo(const std::atomic<bool>*) override {
        AccountInfo info;
        info.fetchedAt = NowSeconds();
        std::string program = Program();
        if (program.empty()) {
            info.error = "Antigravity CLI (agy) was not found.";
            return info;
        }
        info.Add("Program", program);
        std::string output, error;
        if (!CaptureProgram({program, "usage", "--json"}, output, error, 30000)) {
            info.error = "Could not read Antigravity usage (" + error + "). Run `agy login` if you are not signed in.";
            return info;
        }
        ParseUsageJson(output, info);
        if (info.lines.size() == 1) info.Add("Plan usage", "No current Antigravity quota was reported.");
        info.ok = true;
        return info;
    }

private:
    std::unique_ptr<ChildProcess> m_server;
    std::string m_session;
    std::string m_folder;
    bool m_sandbox = false;
    bool m_supportsSystemAppend = false;
    AcpConfigState m_configState;
    int m_nextRequest = 0;
};

ChatResult AntigravityProvider::RunAgent(const AgentTurn& turn, const AgentCallbacks& callbacks,
                                         const std::atomic<bool>* cancel) {
    ChatResult result;
    std::string program = Program();
    if (program.empty()) {
        result.error = "Antigravity CLI (agy) was not found. Install it, or set its program in the provider's settings.";
        return result;
    }

    std::string folder = turn.tools && !turn.folder.empty() ? turn.folder : AgentChatFolder();
    std::error_code pathError;
    auto absoluteFolder = std::filesystem::absolute(PathFromUtf8(folder), pathError);
    if (pathError) {
        result.error = "Could not resolve Antigravity's working folder: " + folder;
        return result;
    }
    folder = PathToUtf8(absoluteFolder.lexically_normal());
    const bool sandbox = !turn.tools;
    const std::string targetSession =
        !turn.resumeSession.empty() ? turn.resumeSession : turn.antigravitySourceSession;

    if (m_session != targetSession || m_folder != folder || m_sandbox != sandbox) {
        m_server.reset();
    }

    auto failure = [&]() {
        result.cancelled = cancel && cancel->load();
        if (m_server && !result.cancelled) {
            std::string err = Trim(SanitizeUtf8(m_server->Stderr()));
            result.errorDetails = "Program: " + program + "\nAntigravity ACP error output:\n" +
                                  (err.empty() ? "(nothing)" : TruncateUtf8(err, 4000)) + "\n";
        }
        m_server.reset();
        m_session.clear();
        return result;
    };

    const ChatRequest& req = turn.request;
    if (!m_server) {
        m_session.clear();
        m_configState = AcpConfigState();
        m_nextRequest = 1;
        m_supportsSystemAppend = false;
        m_server = std::make_unique<ChildProcess>();
        json initResult;
        if (!OpenServer(*m_server, m_config, folder, sandbox, cancel, result.error, &initResult)) return failure();
        const json agMeta = Object(Object(Object(initResult, "agentCapabilities"), "_meta"), "antigravity");
        m_supportsSystemAppend = Object(agMeta, "systemPrompt").value("append", false);

        json openParams = {{"cwd", folder}, {"mcpServers", json::array()}};
        const char* openMethod = "session/new";
        if (!targetSession.empty()) {
            openMethod = "session/resume";
            openParams["sessionId"] = targetSession;
        } else if (m_supportsSystemAppend && !Trim(req.systemPrompt).empty()) {
            openParams["_meta"] = {{"antigravity", {{"systemPrompt", {{"append", req.systemPrompt}}}}}};
        }
        json opened = StartupRequest(*m_server, ++m_nextRequest, openMethod, openParams, cancel, result.error);
        if (!result.error.empty() && !turn.resumeSession.empty()) {
            // Prior session may have been cleaned up; start a fresh one cleanly.
            result.error.clear();
            json freshParams = {{"cwd", folder}, {"mcpServers", json::array()}};
            if (m_supportsSystemAppend && !Trim(req.systemPrompt).empty()) {
                freshParams["_meta"] = {{"antigravity", {{"systemPrompt", {{"append", req.systemPrompt}}}}}};
            }
            opened = StartupRequest(*m_server, ++m_nextRequest, "session/new", freshParams, cancel, result.error);
        }
        m_session = Str(opened, "sessionId");
        if (!result.error.empty() || m_session.empty()) {
            if (result.error.empty()) result.error = "Antigravity did not return a session ID.";
            return failure();
        }
        m_configState.UpdateFrom(opened.value("configOptions", json::array()));
        if (m_configState.mode.empty()) m_configState.mode = Str(Object(opened, "modes"), "currentModeId");
        if (m_configState.model.empty()) m_configState.model = Str(Object(opened, "models"), "currentModelId");
        m_folder = folder;
        m_sandbox = sandbox;
    }

    ChildProcess& child = *m_server;
    const std::string session = m_session;

    // Apply model, thinking level, and permission mode before sending the prompt.
    if (!req.model.empty() && req.model != "default") {
        std::string reqBase, reqName, reqEff;
        SplitModelEffort(req.model, req.model, reqBase, reqName, reqEff);
        if (AcpConfigState::Has(m_configState.models, req.model)) {
            if (m_configState.model != req.model) {
                std::string optErr;
                json r = StartupRequest(child, ++m_nextRequest, "session/set_config_option",
                                        {{"sessionId", session}, {"configId", "model"}, {"value", req.model}}, cancel,
                                        optErr);
                if (optErr.empty()) {
                    m_configState.UpdateFrom(r.value("configOptions", json::array()));
                    m_configState.model = req.model;
                }
            }
        } else if (m_configState.model != req.model) {
            std::string modErr;
            StartupRequest(child, ++m_nextRequest, "session/set_model",
                           {{"sessionId", session}, {"modelId", req.model}}, cancel, modErr);
            if (modErr.empty()) {
                m_configState.model = reqBase.empty() ? req.model : reqBase;
                if (!reqEff.empty()) m_configState.thoughtLevel = reqEff;
            }
        }
    }

    if (!req.reasoningEffort.empty()) {
        std::string mapped = MapEffortForAgy(req.reasoningEffort, m_configState.thoughtLevels);
        if (!mapped.empty() && m_configState.thoughtLevel != mapped) {
            std::string effErr;
            json r = StartupRequest(child, ++m_nextRequest, "session/set_config_option",
                                    {{"sessionId", session}, {"configId", "thought_level"}, {"value", mapped}}, cancel,
                                    effErr);
            if (effErr.empty()) {
                m_configState.UpdateFrom(r.value("configOptions", json::array()));
                m_configState.thoughtLevel = mapped;
            }
        }
    }

    const bool chosenMode = turn.tools && !turn.permissionMode.empty();
    std::string desiredMode = "default";
    if (turn.tools) {
        if (!turn.permissionMode.empty()) {
            desiredMode = turn.permissionMode;
        } else if (turn.approval == "auto") {
            desiredMode = "accept-edits";
        } else if (turn.approval == "plan") {
            desiredMode = "plan";
        } else {
            desiredMode = "default";
        }
    }
    if (!desiredMode.empty() && m_configState.mode != desiredMode) {
        std::string modeErr;
        StartupRequest(child, ++m_nextRequest, "session/set_mode",
                       {{"sessionId", session}, {"modeId", desiredMode}}, cancel, modeErr);
        if (modeErr.empty()) m_configState.mode = desiredMode;
    }

    // Build ACP prompt content blocks (text + inline base64 images).
    std::string promptText = AgentPrompt(turn);
    if (!m_supportsSystemAppend && targetSession.empty() && !Trim(req.systemPrompt).empty()) {
        promptText = "Instructions: " + req.systemPrompt + "\n\n" + promptText;
    }
    json promptBlocks = json::array();
    for (const auto& file : AgentAttachments(turn)) {
        if (file.IsPdf()) {
            promptText += "\n\n[" + (file.name.empty() ? std::string("A PDF") : file.name) +
                          " was attached, which Antigravity ACP cannot receive inline.]";
            continue;
        }
        promptBlocks.push_back({{"type", "image"}, {"mimeType", file.mediaType}, {"data", file.base64}});
    }
    promptBlocks.insert(promptBlocks.begin(), json{{"type", "text"}, {"text", promptText}});

    const int promptId = ++m_nextRequest;
    if (!Request(child, promptId, "session/prompt", {{"sessionId", session}, {"prompt", promptBlocks}})) {
        result.error = "Could not send the prompt to Antigravity.";
        return failure();
    }

    Message pending;
    bool hasPending = false;
    struct TrackedTool {
        std::string name;
        std::string kind;
        std::string title;
        json args = json::object();
        bool startedEmitted = false;
        bool finishedEmitted = false;
    };
    std::map<std::string, TrackedTool> tools;

    auto post = [&](Message& m) {
        m.providerData["antigravity"] = {{"session_id", session}};
        if (callbacks.onMessage) callbacks.onMessage(m);
    };
    auto flush = [&]() {
        if (!hasPending) return;
        hasPending = false;
        post(pending);
        for (const auto& call : pending.toolCalls) {
            auto it = tools.find(call.id);
            std::string desc = it != tools.end()
                                   ? DescribeTool(it->second.name, it->second.kind, it->second.title, it->second.args,
                                                  folder)
                                   : call.name;
            if (callbacks.onToolRunning) callbacks.onToolRunning(call, desc);
        }
        pending = Message();
    };
    auto ensurePending = [&]() {
        if (!hasPending) {
            hasPending = true;
            pending = Message();
            pending.role = Role::Assistant;
            pending.model = !m_configState.model.empty() ? m_configState.model : req.model;
        }
    };
    auto emitToolStart = [&](const std::string& id, TrackedTool& t) {
        if (t.startedEmitted) return;
        t.startedEmitted = true;
        if (callbacks.onToolCallStarted) callbacks.onToolCallStarted(t.name);
        ensurePending();
        pending.toolCalls.push_back({id, t.name, JsonDump(t.args)});
        flush();
    };
    auto emitToolDone = [&](const std::string& id, TrackedTool& t, const json& update, bool failed) {
        if (t.finishedEmitted) return;
        emitToolStart(id, t);
        t.finishedEmitted = true;
        Message tool;
        tool.role = Role::Tool;
        tool.toolCallId = id;
        tool.toolName = t.name.empty() ? std::string("tool") : t.name;
        tool.content = ExtractToolOutput(update);
        tool.toolError = failed;
        tool.reasoning =
            DescribeTool(t.name, t.kind, t.title, t.args, folder) + (failed ? " (failed)" : "");
        post(tool);
    };

    bool finished = false;
    bool cancelSent = false;
    std::chrono::steady_clock::time_point cancelDeadline{};
    std::string line;

    while (!finished) {
        const auto now = std::chrono::steady_clock::now();
        if (cancel && cancel->load() && !cancelSent) {
            result.cancelled = true;
            Notify(child, "session/cancel", {{"sessionId", session}});
            cancelSent = true;
            cancelDeadline = now + std::chrono::seconds(3);
        }
        if (cancelSent && now >= cancelDeadline) break;

        if (!cancelSent && turn.tools && callbacks.takeModeChange) {
            std::string wanted = callbacks.takeModeChange();
            if (!wanted.empty() && wanted != m_configState.mode) {
                Request(child, ++m_nextRequest, "session/set_mode",
                        {{"sessionId", session}, {"modeId", wanted}});
                m_configState.mode = wanted;
            }
        }

        ChildProcess::Read r = child.ReadLine(line, 100);
        if (r == ChildProcess::Read::End) break;
        if (r == ChildProcess::Read::Timeout) continue;

        json ev = json::parse(line, nullptr, false);
        if (!ev.is_object()) continue;

        const std::string method = Str(ev, "method");
        // 1. Response to one of our requests.
        if (method.empty() && ev.contains("id")) {
            if (ev["id"] == promptId) {
                if (ev.contains("error")) {
                    result.error = Str(Object(ev, "error"), "message");
                    if (result.error.empty()) result.error = "Antigravity returned an error.";
                } else {
                    const json res = Object(ev, "result");
                    result.stopReason = Str(res, "stopReason");
                    if (result.stopReason == "cancelled") result.cancelled = true;
                    if (res.contains("usage") && res["usage"].is_object()) {
                        result.usage = ReadTurnUsage(res["usage"]);
                    }
                }
                finished = true;
            }
            continue;
        }

        // 2. Server -> Client request (e.g., session/request_permission).
        if (!method.empty() && ev.contains("id")) {
            if (method == "session/request_permission") {
                flush();
                const json params = Object(ev, "params");
                const json tc = Object(params, "toolCall");
                std::string tname = Str(tc, "name");
                std::string tkind = Str(tc, "kind");
                std::string ttitle = Str(tc, "title");
                json targs = tc.contains("args") && tc["args"].is_object()
                                 ? tc["args"]
                                 : Object(tc, "rawInput");
                std::string allowOnce, allowAlways, rejectOnce;
                for (const auto& opt : params.value("options", json::array())) {
                    if (!opt.is_object()) continue;
                    std::string okind = Str(opt, "kind");
                    std::string oid = Str(opt, "optionId");
                    if (okind == "allow_once" && allowOnce.empty()) allowOnce = oid;
                    else if (okind == "allow_always" && allowAlways.empty()) allowAlways = oid;
                    else if ((okind == "reject_once" || okind == "reject_always") && rejectOnce.empty()) rejectOnce = oid;
                }
                if (allowOnce.empty()) allowOnce = allowAlways;

                std::string what = IsExecuteTool(tname, tkind)
                                       ? FirstStr(targs, {"CommandLine", "command", "cmd"})
                                       : DescribeTool(tname, tkind, ttitle, targs, folder);
                if (what.empty()) what = DescribeTool(tname, tkind, ttitle, targs, folder);

                std::string chosen;
                if (cancelSent) {
                    // Cancelled below.
                } else if (!turn.tools) {
                    // Plain chat: allow only read-only web lookups when enabled; refuse computer actions.
                    if (turn.webTools && IsReadOnlyWebTool(tname, tkind)) chosen = allowOnce;
                    else chosen = rejectOnce;
                } else if (!chosenMode && turn.approval == "auto") {
                    chosen = allowOnce;
                } else if (!chosenMode && turn.approval == "deny") {
                    chosen = rejectOnce;
                } else if (!allowAlways.empty() && callbacks.approvePermission) {
                    PermissionDecision dec = callbacks.approvePermission(what, true);
                    if (dec == PermissionDecision::AllowSession) chosen = allowAlways;
                    else if (dec == PermissionDecision::AllowOnce) chosen = allowOnce;
                    else chosen = rejectOnce;
                } else if (callbacks.approve) {
                    bool ok = callbacks.approve(what, IsExecuteTool(tname, tkind));
                    chosen = ok ? allowOnce : rejectOnce;
                } else {
                    chosen = rejectOnce;
                }

                json outcome = chosen.empty() ? json{{"outcome", "cancelled"}}
                                              : json{{"outcome", "selected"}, {"optionId", chosen}};
                if (!SendRpc(child, {{"id", ev["id"]}, {"result", {{"outcome", outcome}}}})) break;
            } else {
                SendRpc(child, {{"id", ev["id"]},
                                {"error", {{"code", -32601}, {"message", "Not supported by FastChat"}}}});
            }
            continue;
        }

        // 3. Server -> Client notification (`session/update`).
        if (method != "session/update") continue;
        const json params = Object(ev, "params");
        std::string evSession = Str(params, "sessionId");
        if (!evSession.empty() && evSession != session) continue;
        const json update = Object(params, "update");
        const std::string kind = Str(update, "sessionUpdate");

        if (kind == "agent_message_chunk") {
            const json content = Object(update, "content");
            if (Str(content, "type") == "text") {
                std::string delta = Str(content, "text");
                if (!delta.empty()) {
                    ensurePending();
                    pending.content += delta;
                    if (callbacks.onText) callbacks.onText(delta);
                }
            }
        } else if (kind == "agent_thought_chunk") {
            const json content = Object(update, "content");
            if (Str(content, "type") == "text") {
                std::string delta = Str(content, "text");
                if (!delta.empty()) {
                    ensurePending();
                    pending.reasoning += delta;
                    if (callbacks.onReasoning) callbacks.onReasoning(delta);
                }
            }
        } else if (kind == "tool_call" || kind == "tool_call_update") {
            std::string id = Str(update, "toolCallId");
            if (id.empty()) continue;
            TrackedTool& t = tools[id];
            if (!Str(update, "name").empty()) t.name = Str(update, "name");
            if (!Str(update, "kind").empty()) t.kind = Str(update, "kind");
            if (!Str(update, "title").empty()) t.title = Str(update, "title");
            if (update.contains("args") && update["args"].is_object() && !update["args"].empty()) {
                t.args = update["args"];
            } else if (update.contains("rawInput") && update["rawInput"].is_object() && !update["rawInput"].empty()) {
                t.args = update["rawInput"];
            }
            std::string status = Str(update, "status");
            if (kind == "tool_call" || status == "in_progress") emitToolStart(id, t);
            if (status == "completed" || status == "failed") emitToolDone(id, t, update, status == "failed");
        } else if (kind == "plan") {
            const auto entries = update.find("entries");
            if (entries != update.end() && entries->is_array()) {
                for (const auto& entry : *entries) {
                    if (Str(entry, "status") == "in_progress" && callbacks.onStatus) {
                        std::string content = Str(entry, "content");
                        if (!content.empty()) callbacks.onStatus(OneLine(content, 120));
                        break;
                    }
                }
            }
        } else if (kind == "current_mode_update") {
            std::string nowMode = Str(update, "currentModeId");
            if (!nowMode.empty() && nowMode != m_configState.mode) {
                m_configState.mode = nowMode;
                if (callbacks.onModeChanged) callbacks.onModeChanged(nowMode);
            }
        } else if (kind == "config_option_update") {
            std::string prevMode = m_configState.mode;
            m_configState.UpdateFrom(update.value("configOptions", json::array()));
            if (!m_configState.mode.empty() && m_configState.mode != prevMode && callbacks.onModeChanged) {
                callbacks.onModeChanged(m_configState.mode);
            }
        } else if (kind == "usage_update") {
            const json turnUsage = Object(Object(Object(update, "_meta"), "antigravity"), "turnUsage");
            if (!turnUsage.empty()) result.usage = ReadTurnUsage(turnUsage);
        }
    }

    if (hasPending) {
        pending.usage = result.usage;
        result.text = pending.content;
        result.reasoning = pending.reasoning;
    }
    flush();
    result.providerData["antigravity"] = {{"session_id", session}};
    if (!finished && result.error.empty() && !result.cancelled) {
        std::string err = Trim(SanitizeUtf8(child.Stderr()));
        result.error = err.empty() ? "Antigravity ended without finishing the turn." : "Antigravity: " + OneLine(err, 400);
    }
    if (!result.error.empty() || (!finished && !result.cancelled)) return failure();
    if (result.cancelled && !finished) {
        // The server did not confirm cancellation in time; restart it next turn.
        m_server.reset();
        m_session.clear();
    }
    result.model = !m_configState.model.empty() ? m_configState.model : req.model;
    result.ok = !result.cancelled;
    return result;
}

}  // namespace

std::vector<std::string> ListAntigravityWorkspaces(const ProviderConfig& config, std::string& error) {
    ChildProcess server;
    if (!OpenServer(server, config, {}, false, nullptr, error)) return {};
    const json reply = StartupRequest(server, 2, "session/list", json::object(), nullptr, error);
    if (!error.empty()) return {};
    std::vector<std::string> paths;
    std::set<std::string> seen;
    for (const auto& s : reply.value("sessions", json::array())) {
        std::string cwd = Str(s, "cwd");
        if (cwd.empty()) continue;
        auto normalized = PathFromUtf8(cwd).lexically_normal();
        if (!normalized.is_absolute()) continue;
        std::string key = PathToUtf8(normalized.make_preferred());
#ifdef _WIN32
        key = ToLower(key);
#endif
        if (seen.insert(key).second) paths.push_back(cwd);
    }
    return paths;
}

std::vector<std::pair<std::string, std::string>> ListAntigravitySessions(
    const ProviderConfig& config, const std::string& folder, bool workspaceOnly, std::string& error) {
    ChildProcess server;
    if (!OpenServer(server, config, folder, false, nullptr, error)) return {};
    json params = json::object();
    if (workspaceOnly && !folder.empty()) params["cwd"] = folder;
    const json reply = StartupRequest(server, 2, "session/list", params, nullptr, error);
    if (!error.empty()) return {};
    std::vector<std::pair<std::string, std::string>> out;
    std::set<std::string> ids;
    for (const auto& s : reply.value("sessions", json::array())) {
        std::string id = Str(s, "sessionId");
        if (id.empty() || !ids.insert(id).second) continue;
        std::string title = Str(s, "title");
        if (title.empty()) title = "Untitled Antigravity session";
        std::string cwd = Str(s, "cwd");
        if (!cwd.empty()) title += " — " + cwd;
        std::string updated = Str(s, "updatedAt");
        if (!updated.empty()) {
            int64_t ts = ParseIsoUtc(updated);
            title += " (" + (ts > 0 ? FormatLocalTime(ts) : updated) + ")";
        }
        out.emplace_back(std::move(id), std::move(title));
    }
    return out;
}

std::string PreviewAntigravitySession(const ProviderConfig& config, const std::string& folder,
                                      const std::string& id, std::string& error) {
    ChildProcess server;
    if (!OpenServer(server, config, folder, false, nullptr, error)) return {};
    std::vector<std::pair<std::string, std::string>> turns;
    auto onNotif = [&](const json& notif) {
        if (Str(notif, "method") != "session/update") return;
        const json update = Object(Object(notif, "params"), "update");
        const std::string kind = Str(update, "sessionUpdate");
        if (kind != "user_message_chunk" && kind != "agent_message_chunk") return;
        const json content = Object(update, "content");
        if (Str(content, "type") != "text") return;
        const std::string text = Str(content, "text");
        if (text.empty()) return;
        const std::string speaker = kind == "user_message_chunk" ? "You" : "Antigravity";
        if (!turns.empty() && turns.back().first == speaker) turns.back().second += text;
        else turns.emplace_back(speaker, text);
    };
    StartupRequest(server, 2, "session/load",
                   {{"sessionId", id}, {"cwd", folder}, {"mcpServers", json::array()}}, nullptr, error, onNotif);
    if (!error.empty()) return {};
    size_t start = turns.size() > 6 ? turns.size() - 6 : 0;
    std::string preview;
    for (size_t i = start; i < turns.size(); ++i) {
        const std::string body = Trim(turns[i].second);
        if (body.empty()) continue;
        preview += turns[i].first + "\n" + TruncateUtf8(body, 2000) + "\n\n";
    }
    return Trim(preview);
}

std::unique_ptr<Provider> CreateAntigravityProvider(const ProviderConfig& config) {
    return std::make_unique<AntigravityProvider>(config);
}
