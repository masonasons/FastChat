#include "core/remote.h"
#include "core/brynify.h"
#include "core/util.h"

#include <algorithm>
#include <cstdio>

namespace remote {

namespace {

std::string Cut(const std::string& s, size_t cap, bool& cut) {
    if (s.size() <= cap) return s;
    cut = true;
    return TruncateUtf8(s, cap);
}

// FastChat's own marks on a message (notes, compactions), with long strings cut.
json TrimmedMarks(const json& marks, bool full) {
    if (!marks.is_object()) return json();
    json out = json::object();
    for (auto& [key, value] : marks.items()) {
        if (value.is_string() && !full) {
            out[key] = TruncateUtf8(value.get<std::string>(), 4096);
        } else if (value.is_string() || value.is_number() || value.is_boolean()) {
            out[key] = value;
        }
    }
    return out;
}

}  // namespace

json MessageToJson(const Message& m, const std::string& assistantName, bool full) {
    bool cut = false;
    size_t cap = full ? std::string::npos : m.role == Role::Tool ? kToolContentCap : kContentCap;
    json j = {{"id", m.id}, {"role", RoleKey(m.role)}, {"content", Cut(m.content, cap, cut)}};
    if (!m.reasoning.empty()) j["reasoning"] = Cut(m.reasoning, full ? std::string::npos : kReasoningCap, cut);
    if (!m.toolCalls.empty()) {
        json calls = json::array();
        for (const auto& c : m.toolCalls) {
            calls.push_back({{"id", c.id}, {"name", c.name}, {"arguments", Cut(c.arguments, full ? std::string::npos : kArgumentsCap, cut)}});
        }
        j["tool_calls"] = calls;
    }
    if (!m.toolCallId.empty()) j["tool_call_id"] = m.toolCallId;
    if (!m.toolName.empty()) j["tool_name"] = m.toolName;
    if (m.toolError) j["tool_error"] = true;
    if (!m.model.empty()) j["model"] = m.model;
    if (!assistantName.empty()) j["name"] = assistantName;
    if (m.usage.HasTokens() || m.usage.cost >= 0) j["usage"] = UsageToJson(m.usage);
    j["created"] = m.createdAt;
    if (m.durationMs) j["duration"] = m.durationMs;
    if (!m.stopReason.empty()) j["stop"] = m.stopReason;
    if (m.providerData.is_object() && m.providerData.contains("fastchat")) {
        json marks = TrimmedMarks(m.providerData["fastchat"], full);
        if (!marks.is_null()) j["fastchat"] = marks;
    }
    if (!m.images.empty()) {
        // What was attached, not the files themselves.
        json images = json::array();
        for (const auto& img : m.images) images.push_back({{"type", img.mediaType}, {"name", img.name}});
        j["images"] = images;
    }
    if (cut) j["cut"] = true;
    return j;
}

Message MessageFromJson(const json& j) {
    Message m;
    m.id = JsonInt(j, "id");
    m.role = RoleFromKey(JsonStr(j, "role", "user"));
    m.content = SanitizeUtf8(JsonStr(j, "content"));
    m.reasoning = SanitizeUtf8(JsonStr(j, "reasoning"));
    if (auto it = j.find("tool_calls"); it != j.end() && it->is_array()) {
        for (const auto& c : *it) m.toolCalls.push_back({JsonStr(c, "id"), JsonStr(c, "name"), JsonStr(c, "arguments")});
    }
    m.toolCallId = JsonStr(j, "tool_call_id");
    m.toolName = JsonStr(j, "tool_name");
    m.toolError = JsonBool(j, "tool_error");
    m.model = JsonStr(j, "model");
    if (auto it = j.find("usage"); it != j.end() && it->is_object()) m.usage = UsageFromJson(*it);
    m.createdAt = JsonInt(j, "created");
    m.durationMs = JsonInt(j, "duration");
    m.stopReason = JsonStr(j, "stop");
    m.providerData = json::object();
    if (auto it = j.find("fastchat"); it != j.end() && it->is_object()) m.providerData["fastchat"] = *it;
    if (auto it = j.find("images"); it != j.end() && it->is_array()) {
        for (const auto& img : *it) {
            ImageData d;
            d.mediaType = JsonStr(img, "type");
            d.name = JsonStr(img, "name");
            m.images.push_back(d);
        }
    }
    json mark = json::object();
    if (std::string name = JsonStr(j, "name"); !name.empty()) mark["name"] = name;
    if (JsonBool(j, "cut")) mark["cut"] = true;
    if (!mark.empty()) m.providerData["remote"] = mark;
    return m;
}

bool IsCut(const Message& m) {
    return m.providerData.is_object() && m.providerData.contains("remote") && JsonBool(m.providerData["remote"], "cut");
}

void SetCut(Message& m, bool cut) {
    if (!m.providerData.is_object()) m.providerData = json::object();
    if (cut) {
        m.providerData["remote"]["cut"] = true;
    } else if (m.providerData.contains("remote") && m.providerData["remote"].is_object()) {
        m.providerData["remote"].erase("cut");
    }
}

std::string RemoteName(const Message& m) {
    if (!m.providerData.is_object() || !m.providerData.contains("remote")) return std::string();
    return JsonStr(m.providerData["remote"], "name");
}

json QuestionsToJson(const std::vector<AgentQuestion>& questions) {
    json out = json::array();
    for (const auto& q : questions) {
        json options = json::array();
        for (const auto& o : q.options) options.push_back({{"label", o.label}, {"description", o.description}});
        out.push_back({{"header", q.header}, {"question", q.question}, {"options", options},
                       {"multi", q.multiSelect}, {"secret", q.secret}});
    }
    return out;
}

std::vector<AgentQuestion> QuestionsFromJson(const json& j) {
    std::vector<AgentQuestion> out;
    if (!j.is_array()) return out;
    for (const auto& q : j) {
        AgentQuestion a;
        a.header = JsonStr(q, "header");
        a.question = JsonStr(q, "question");
        a.multiSelect = JsonBool(q, "multi");
        a.secret = JsonBool(q, "secret");
        if (auto it = q.find("options"); it != q.end() && it->is_array()) {
            for (const auto& o : *it) a.options.push_back({JsonStr(o, "label"), JsonStr(o, "description")});
        }
        out.push_back(a);
    }
    return out;
}

bool Allowed(const std::string& access, const std::string& action) {
    if (access != "view") return true;
    return action == kList || action == kWatch || action == kMessage;
}

std::string ViewRev(const HostView& v) {
    size_t count = v.messages ? v.messages->size() : 0;
    int64_t last = count ? v.messages->back().id : 0;
    std::string s = std::to_string(count) + "|" + std::to_string(last) + "|" + (v.running ? "1" : "0") + "|" +
                    std::to_string(v.turn) + "|" + std::to_string(v.generation) + "|" + std::to_string(v.text.size()) + "|" +
                    std::to_string(v.reasoning.size()) + "|" + v.status + "|" + v.runningTool + "|" +
                    JsonStr(v.prompt, "id") + "|" + v.title + "|" + v.outcome + "|" + v.error + "|" + v.model + "|" +
                    v.provider + "|" + (v.details.is_null() ? std::string() : JsonDump(v.details));
    for (const auto& f : v.statusBar) s += "|" + f;
    char hex[32];
    std::snprintf(hex, sizeof(hex), "%016llx", static_cast<unsigned long long>(std::hash<std::string>{}(s)));
    return hex;
}

json WatchFromToJson(const WatchFrom& from) {
    return {{"initial", from.initial}, {"count", from.count}, {"after", from.after}, {"turn", from.turn},
            {"generation", from.generation},
            {"text_len", from.textLen}, {"reasoning_len", from.reasoningLen}, {"rev", from.rev}, {"wait", from.wait}};
}

WatchFrom WatchFromJson(const json& j) {
    WatchFrom f;
    f.initial = JsonBool(j, "initial", true);
    f.count = std::max<int64_t>(0, JsonInt(j, "count"));
    f.after = JsonInt(j, "after");
    f.turn = JsonInt(j, "turn", -1);
    f.generation = JsonInt(j, "generation", -1);
    f.textLen = static_cast<size_t>(std::max<int64_t>(0, JsonInt(j, "text_len")));
    f.reasoningLen = static_cast<size_t>(std::max<int64_t>(0, JsonInt(j, "reasoning_len")));
    f.rev = JsonStr(j, "rev");
    f.wait = static_cast<int>(std::clamp<int64_t>(JsonInt(j, "wait", kWatchHoldSec), 0, kWatchHoldSec));
    return f;
}

json BuildWatchReply(const HostView& v, const WatchFrom& from,
                     const std::function<std::string(const Message&)>& nameOf) {
    static const std::vector<Message> none;
    const std::vector<Message>& msgs = v.messages ? *v.messages : none;
    json r = {{"protocol", kProtocol},
              {"rev", v.rev.empty() ? ViewRev(v) : v.rev},
              {"title", v.title},
              {"type", ConversationTypeKey(v.type)},
              {"folder", v.folder},
              {"model", v.model},
              {"provider", v.provider},
              {"provider_kind", v.providerKind},
              {"status_bar", v.statusBar},
              {"running", v.running},
              {"status", v.status},
              {"running_tool", v.runningTool},
              {"outcome", v.outcome},
              {"error", v.error},
              {"prompt", v.prompt},
              {"details", v.details},
              {"count", static_cast<int64_t>(msgs.size())},
              {"generation", v.generation}};
    size_t used = JsonDump(r).size() + 64;
    bool more = false;

    // Messages first: the controller is behind on what is settled.
    // (Ids can come back after a removal: a controller that knows the generation
    // starts over when it has moved on.)
    bool consistent = !from.initial && (from.generation < 0 || from.generation == v.generation) &&
                      from.count <= static_cast<int64_t>(msgs.size()) &&
                      (from.count == 0 || msgs[static_cast<size_t>(from.count - 1)].id == from.after);
    json list = json::array();
    auto sized = [&](size_t i) {
        json j = MessageToJson(msgs[i], msgs[i].role == Role::Assistant && nameOf ? nameOf(msgs[i]) : std::string());
        return std::make_pair(j, JsonDump(j).size() + 1);
    };
    if (!consistent) {
        // Start over: the latest messages that fit, leaving the oldest out.
        size_t start = msgs.size();
        std::vector<json> tail;
        while (start > 0) {
            auto [j, size] = sized(start - 1);
            if (used + size > kReplyBudget && !tail.empty()) break;
            used += size;
            tail.push_back(std::move(j));
            start--;
        }
        for (auto it = tail.rbegin(); it != tail.rend(); ++it) list.push_back(std::move(*it));
        r["reset"] = true;
        r["omitted"] = static_cast<int64_t>(start);
    } else {
        size_t i = static_cast<size_t>(from.count);
        for (; i < msgs.size(); i++) {
            auto [j, size] = sized(i);
            if (used + size > kReplyBudget && !list.empty()) break;
            used += size;
            list.push_back(std::move(j));
        }
        if (i < msgs.size()) more = true;
    }
    r["messages"] = list;

    // Then what is streaming in, with what room is left.
    // (When messages are still to come, they go first; the stream waits for the next answer.)
    if (v.running && !more) {
        bool sameTurn = !from.initial && from.turn == v.turn;
        size_t textFrom = sameTurn ? std::min(from.textLen, v.text.size()) : 0;
        size_t reasoningFrom = sameTurn ? std::min(from.reasoningLen, v.reasoning.size()) : 0;
        size_t room = used < kReplyBudget ? kReplyBudget - used : 0;
        size_t cap = std::min(kStreamCap, room / 2);
        json s;
        for (;;) {
            std::string text = TruncateUtf8(v.text.substr(textFrom), cap);
            std::string reasoning = TruncateUtf8(v.reasoning.substr(reasoningFrom), cap);
            s = {{"turn", v.turn}, {"name", v.streamName}, {"text_from", textFrom}, {"text", text},
                 {"reasoning_from", reasoningFrom}, {"reasoning", reasoning}};
            size_t size = JsonDump(s).size();
            if (used + size <= kReplyBudget || cap < 256) {
                if (textFrom + text.size() < v.text.size() || reasoningFrom + reasoning.size() < v.reasoning.size()) more = true;
                if (used + size > kReplyBudget) {
                    // No room at all: only where it is.
                    s["text"] = "";
                    s["reasoning"] = "";
                    more = true;
                }
                break;
            }
            cap /= 2;  // text full of escapes takes more room than it measures
        }
        r["stream"] = s;
    }
    r["more"] = more;
    return r;
}

json TextChunk(const std::string& text, size_t offset) {
    offset = std::min(offset, text.size());
    std::string piece = TruncateUtf8(text.substr(offset), kChunk);
    return {{"text", piece},
            {"offset", static_cast<int64_t>(offset)},
            {"total", static_cast<int64_t>(text.size())},
            {"done", offset + piece.size() >= text.size()}};
}

}  // namespace remote
