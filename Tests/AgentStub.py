#!/usr/bin/python3
"""Offline protocol simulator for exercising error boundaries. No account access."""
import json
import sys
import time

def send(d):
    print(json.dumps({"jsonrpc":"2.0", **d}), flush=True)

if sys.argv[1] == "exec":
    arg = sys.stdin.read()
    if arg == "hang":
        time.sleep(15)
    if arg == "boom":
        print('{"type":"turn.failed","error":{"message":"access token SENTINEL"}}')
        raise SystemExit(4)
    print('{"type":"turn.started"}')
    print('{"type":"item.completed","item":{"type":"agent_message","text":"ok"}}')
    print('{"type":"turn.completed"}')
    if arg == "partial":
        raise SystemExit(2)
    raise SystemExit(0)

dsh = sys.argv[1:3] == ["--profile","acp"]
assert sys.argv[1] == "acp" or dsh
assert "--sandbox" in sys.argv or dsh
assert "--dangerously-skip-permissions" not in sys.argv
model = "gemini-4-neon"
deepseek = '["deepseek-official","deepseek-v4-flash"]'
for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    if method == "initialize":
        send({"id":request["id"],"result":{"protocolVersion":1}})
    elif method == "session/new":
        assert request["params"]["mcpServers"] == []
        settings = [{"id":"model","currentValue":deepseek,"options":[{"group":"deepseek-official","options":[{"value":deepseek}]}]},
                    {"id":"reasoning_effort","currentValue":"high","options":[{"value":"high"},{"value":"max"}]}]
        send({"id":request["id"],"result":{"sessionId":"s","configOptions":settings if dsh else [],
             "models":{"availableModels":[{"modelId":"gemini-4-neon-medium"},{"modelId":"gemini-4-neon-xhigh"}]}}})
    elif method == "session/set_model":
        assert request["params"]["modelId"] in ["gemini-4-neon-medium","gemini-4-neon-xhigh"]
        send({"id":request["id"],"result":{}})
    elif method == "session/set_config_option":
        field, value = request["params"]["configId"], request["params"]["value"]
        if field == "model":
            assert dsh and value == deepseek
        if field == "reasoning_effort" and value == "max":
            value = "low"  # simulate a silent downgrade
        send({"id":request["id"],"result":{"configOptions":[{"id":"model","currentValue":deepseek if dsh else model},
            {"id":field,"currentValue":value}]}})
    elif method == "session/prompt":
        prompt = request["params"]["prompt"][0]["text"]
        if prompt == "timeout":
            time.sleep(15)
        if prompt == "permission":
            send({"id":"check","method":"session/request_permission","params":{"sessionId":"s"}})
            answer = json.loads(sys.stdin.readline())
            assert answer["result"]["outcome"]["outcome"] == "cancelled"
        if prompt == "login":
            send({"id":request["id"],"error":{"code":-32000, "message":"Authentication required: SENTINEL"}})
            continue
        if prompt == "die":
            raise SystemExit(2)
        def update(session,kind,chunk):
            send({"method":"session/update","params":{"sessionId":session, "update":{"sessionUpdate":kind,"content":{"type":"text","text":chunk}}}})
        update("wrong","agent_message_chunk","SENTINEL")
        update("s","agent_thought_chunk","SENTINEL")
        if prompt == "quota":
            update("s","agent_message_chunk","⚠ Third-party quota reached. Resets in 74h37m56s.")
        elif prompt != "empty":
            update("s","agent_message_chunk","回复")
            update("s","agent_message_chunk","完成\nWUYU {\"action\":\"finish\"}")
        send({"id":request["id"],"result":{"stopReason":"max_tokens" if prompt == "truncate" else "end_turn"}})
    elif method == "session/cancel":
        raise SystemExit(0)
