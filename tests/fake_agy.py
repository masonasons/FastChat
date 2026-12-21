#!/usr/bin/env python3
"""A stand-in for Google Antigravity CLI (`agy`) for FastChat's core tests."""
import json
import os
import sys


def send(message):
    message["jsonrpc"] = "2.0"
    print(json.dumps(message), flush=True)


def reply(request, result):
    send({"id": request["id"], "result": result})


def read():
    line = sys.stdin.readline()
    return json.loads(line) if line else None


args = sys.argv[1:]
if args == ["models"]:
    print("Fetching available models...")
    print("gemini-4-neon-high\tGemini Neon (High)")
    print("gemini-4-neon-xhigh\tGemini Neon (XHigh)")
    print("gemini-4-neon-medium\tGemini Neon (Medium)")
    print("gemini-4-neon-low\tGemini Neon (Low)")
    print("gemini-4-carbon-high\tGemini Carbon (High)")
    print("gemini-4-carbon-medium\tGemini Carbon (Medium)")
    print("gemini-4-carbon-low\tGemini Carbon (Low)")
    print("gemini-pro-orchestrator-neon\tOrchestrator (Neon)")
    sys.exit(0)

if args == ["usage", "--json"]:
    print(json.dumps({
        "conversation_id": "",
        "status": "SUCCESS",
        "command": {
            "name": "usage",
            "data": {
                "groups": [
                    {
                        "name": "Gemini Models",
                        "buckets": [
                            {
                                "id": "gemini-weekly",
                                "name": "Weekly Limit Remaining",
                                "window": "weekly",
                                "remaining_fraction": 0.90,
                                "reset_time": "2026-12-27T15:56:45Z",
                            },
                            {
                                "id": "gemini-5h",
                                "name": "Five Hour Limit Remaining",
                                "window": "5h",
                                "remaining_fraction": 0.80,
                                "reset_time": "2026-12-21T17:39:05Z",
                            },
                        ],
                    },
                    {
                        "name": "Claude and GPT models",
                        "buckets": [
                            {
                                "id": "3p-weekly",
                                "name": "Weekly Limit Remaining",
                                "window": "weekly",
                                "remaining_fraction": 1.0,
                            },
                        ],
                    },
                ]
            },
        },
    }))
    sys.exit(0)

assert args and args[0] == "acp", args
sandboxed = "--sandbox" in args
session_id = "agy-sess-1"
current_model = "gemini-4-neon"
current_effort = "high"
current_mode = "default"
resumed = False
system_append = ""
turn_count = 0


def config_options():
    efforts = (
        [{"value": "low", "name": "Low"}, {"value": "medium", "name": "Medium"},
         {"value": "high", "name": "High"}]
        if current_model == "gemini-4-carbon"
        else [{"value": "low", "name": "Low"}, {"value": "medium", "name": "Medium"},
              {"value": "high", "name": "High"}, {"value": "xhigh", "name": "Extra"}]
    )
    return [
        {
            "id": "model",
            "name": "Model",
            "category": "model",
            "type": "select",
            "currentValue": current_model,
            "options": [
                {"value": "gemini-4-neon", "name": "Gemini Neon"},
                {"value": "gemini-4-carbon", "name": "Gemini Carbon"},
                {"value": "gemini-pro-orchestrator-neon", "name": "Orchestrator (Neon)"},
            ],
        },
        {
            "id": "thought_level",
            "name": "Thinking Level",
            "category": "thought_level",
            "type": "select",
            "currentValue": current_effort,
            "options": efforts,
        },
        {
            "id": "mode",
            "name": "Mode",
            "category": "mode",
            "type": "select",
            "currentValue": current_mode,
            "options": [
                {"value": "default", "name": "Default"},
                {"value": "accept-edits", "name": "Accept edits"},
                {"value": "auto", "name": "Auto"},
                {"value": "plan", "name": "Plan"},
            ],
        },
    ]


def session_update(update):
    send({"method": "session/update", "params": {"sessionId": session_id, "update": update}})


while request := read():
    method = request.get("method", "")
    params = request.get("params", {})
    if method == "initialize":
        reply(request, {
            "protocolVersion": 1,
            "agentCapabilities": {
                "loadSession": True,
                "promptCapabilities": {"image": True},
                "sessionCapabilities": {"resume": {}, "load": {}, "list": {}},
                "_meta": {"antigravity": {"tier": True, "systemPrompt": {"append": True}, "turnUsage": True}},
            },
            "agentInfo": {"name": "Fake Antigravity ACP", "version": "1.6.1"},
        })
    elif method == "session/list":
        ws_main = os.path.abspath("saved-workspace")
        ws_other = os.path.abspath("other-workspace")
        if "cwd" in params:
            reply(request, {
                "sessions": [{
                    "sessionId": "earlier-agy-sess",
                    "cwd": params["cwd"],
                    "title": "Earlier Antigravity work",
                    "updatedAt": "2026-12-21T12:00:00Z",
                }]
            })
        else:
            reply(request, {
                "sessions": [
                    {
                        "sessionId": "earlier-agy-sess",
                        "cwd": ws_main,
                        "title": "Earlier Antigravity work",
                        "updatedAt": "2026-12-21T12:00:00Z",
                    },
                    {
                        "sessionId": "other-agy-sess",
                        "cwd": ws_other,
                        "title": "Another Antigravity project",
                        "updatedAt": "2026-12-20T10:00:00Z",
                    },
                ]
            })
    elif method == "session/load":
        assert params["sessionId"] == "earlier-agy-sess"
        session_id = params["sessionId"]
        session_update({"sessionUpdate": "user_message_chunk", "content": {"type": "text", "text": "Earlier agy question"}})
        session_update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "Earlier agy answer"}})
        reply(request, {"sessionId": session_id, "configOptions": config_options()})
    elif method in ("session/new", "session/resume"):
        resumed = method == "session/resume"
        if resumed:
            session_id = params["sessionId"]
        else:
            session_id = "agy-sess-1"
            system_append = (
                params.get("_meta", {}).get("antigravity", {}).get("systemPrompt", {}).get("append", "")
            )
        reply(request, {
            "sessionId": session_id,
            "modes": {"currentModeId": current_mode},
            "models": {"currentModelId": f"{current_model}-{current_effort}"},
            "configOptions": config_options(),
        })
    elif method == "session/set_config_option":
        cid = params.get("configId")
        val = params.get("value", "")
        if cid == "model":
            current_model = val
        elif cid == "thought_level":
            current_effort = val
        elif cid == "mode":
            current_mode = val
        reply(request, {"configOptions": config_options()})
    elif method == "session/set_model":
        current_model = params.get("modelId", current_model)
        reply(request, {})
    elif method == "session/set_mode":
        current_mode = params.get("modeId", current_mode)
        session_update({"sessionUpdate": "current_mode_update", "currentModeId": current_mode})
        reply(request, {})
    elif method == "session/prompt":
        turn_count += 1
        blocks = params.get("prompt", [])
        prompt = "\n".join(b.get("text", "") for b in blocks if b.get("type") == "text")
        images = [b for b in blocks if b.get("type") == "image"]

        if "wait for cancel" in prompt:
            notif = read()
            assert notif and notif.get("method") == "session/cancel", notif
            reply(request, {"stopReason": "cancelled"})
            continue

        session_update({
            "sessionUpdate": "agent_thought_chunk",
            "content": {"type": "text", "text": f"model={current_model} effort={current_effort} mode={current_mode}"
                        + (" sandbox" if sandboxed else "")},
        })

        def ask_perm(call_id, name, kind, title, tool_args, with_always=False):
            opts = [{"optionId": "allow", "name": "Allow", "kind": "allow_once"}]
            if with_always:
                opts.append({"optionId": "allow_always", "name": "Allow always", "kind": "allow_always"})
            opts.append({"optionId": "deny", "name": "Deny", "kind": "reject_once"})
            send({
                "id": f"perm-{turn_count}-{call_id}",
                "method": "session/request_permission",
                "params": {
                    "sessionId": session_id,
                    "toolCall": {
                        "sessionUpdate": "tool_call",
                        "toolCallId": call_id,
                        "name": name,
                        "kind": kind,
                        "title": title,
                        "args": tool_args,
                    },
                    "options": opts,
                },
            })
            ans = read()
            assert ans["id"] == f"perm-{turn_count}-{call_id}", ans
            outcome = ans["result"]["outcome"]
            return outcome.get("optionId") if outcome.get("outcome") == "selected" else None

        if "run command" in prompt:
            cid = f"call-{turn_count}-cmd"
            targs = {"CommandLine": "echo hi"}
            session_update({
                "sessionUpdate": "tool_call",
                "toolCallId": cid,
                "name": "run_command",
                "kind": "execute",
                "title": "echo hi",
                "args": targs,
                "status": "in_progress",
            })
            chosen = ask_perm(cid, "run_command", "execute", "echo hi", targs)
            if chosen == "allow":
                session_update({
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": cid,
                    "name": "run_command",
                    "kind": "execute",
                    "title": "echo hi",
                    "status": "completed",
                    "content": [{"type": "content", "content": {"type": "text", "text": "hi\n"}}],
                })
                answer = "Command succeeded."
            else:
                session_update({
                    "sessionUpdate": "tool_call_update",
                    "toolCallId": cid,
                    "name": "run_command",
                    "kind": "execute",
                    "title": "echo hi",
                    "status": "failed",
                    "rawOutput": "user denied permission",
                })
                answer = "Command denied."
        elif "web lookup" in prompt:
            cid = f"call-{turn_count}-web"
            targs = {"query": "fastchat"}
            session_update({
                "sessionUpdate": "tool_call",
                "toolCallId": cid,
                "name": "search_web",
                "kind": "fetch",
                "title": "Search fastchat",
                "args": targs,
                "status": "in_progress",
            })
            chosen = ask_perm(cid, "search_web", "fetch", "Search fastchat", targs)
            ok = chosen == "allow"
            session_update({
                "sessionUpdate": "tool_call_update",
                "toolCallId": cid,
                "name": "search_web",
                "kind": "fetch",
                "title": "Search fastchat",
                "status": "completed" if ok else "failed",
                "rawOutput": "search results" if ok else "denied",
            })
            answer = "Web allowed." if ok else "Web denied."
        else:
            answer = "Hello from Antigravity."
            if resumed:
                answer += f" Resumed {session_id}."
            if system_append:
                answer += f" Sys={system_append}."
            if images:
                answer += f" Images={len(images)}:{images[0]['mimeType']}."

        session_update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": answer}})
        usage = {
            "inputTokens": 200,
            "outputTokens": 40,
            "cachedReadTokens": 800,
            "cachedWriteTokens": 0,
            "thoughtTokens": 15,
            "totalTokens": 1040,
        }
        session_update({"sessionUpdate": "usage_update", "used": 1040, "size": 1048576,
                        "_meta": {"antigravity": {"turnUsage": usage}}})
        reply(request, {"stopReason": "end_turn", "usage": usage})
    else:
        if "id" in request:
            send({"id": request["id"], "error": {"code": -32601, "message": f"Unknown method {method}"}})
