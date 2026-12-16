#!/usr/bin/env python3
"""Exercise the shipped, line-delimited MCP transport and CLI against a private store."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import json
import os
import subprocess
import sys
import tempfile

executable = Path(sys.argv[1]).resolve()
assertion_count = 0

def expect(ok, note):
    global assertion_count
    if not ok:
        raise AssertionError(note)
    assertion_count += 1

def run_cases(box):
    base = [str(executable), "--store", str(box)]
    def cli(*args, body=None, reject=False):
        result = subprocess.run([*base, *args], text=True, input=body, capture_output=True, timeout=15)
        if reject:
            expect(result.returncode != 0, "unexpected success " + str(args))
            return result.stderr
        if result.returncode:
            raise RuntimeError(result.stderr)
        return json.loads(result.stdout)

    process = subprocess.Popen([*base, "mcp"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                               text=True, bufsize=1)
    serial = 0
    def rpc(method, params):
        nonlocal serial
        serial += 1
        line = json.dumps(dict(jsonrpc="2.0", id=serial, method=method, params=params), ensure_ascii=False)
        process.stdin.write(line + "\n")
        process.stdin.flush()
        response = json.loads(process.stdout.readline())
        assert response["id"] == serial
        return response["result"]

    def call(name, reject=False, **args):
        result = rpc("tools/call", dict(name="wuyu_" + name, arguments=args))
        text = result["content"][0]["text"]
        expect(result["isError"] == reject, name + " " + text[:100])
        if reject or name in ("read_thread", "get_current"):
            return text
        return json.loads(text)
    try:
        hello = rpc("initialize", {"protocolVersion":"2024-11-05"})
        expect(hello["serverInfo"]["version"] == "3.1.0", "server version")
        names = {row["name"] for row in rpc("tools/list", {})["tools"]}
        expect(names == {"wuyu_" + action for action in ("create_workflow", "get_current", "list_threads",
               "submit_reply", "update_status", "read_thread", "send_message", "set_delivery")}, "all tools")
        expect(cli("threads") == [], "empty store")
        root = call("create_workflow", subject="提交导出方案", body="阶段一", to="antigravity",
                    template="implement_review_fix", workspace_path=str(box), **{"from": "codex"})
        tid = root["threadId"]
        expect(tid == root["packetId"] and root["waitingFor"] == "antigravity", "initial workflow")
        expect("阶段一" in call("get_current", client="antigravity"), "current by target")
        expect(cli("current", "gemini") is None, "do not surface another client's pending task")
        expect(tid in call("read_thread", id=tid), "read by UUID")
        call("submit_reply", reject=True, body="不应该代回复", **{"from":"gemini"})
        call("set_delivery", reject=True, id=tid, state="failed")
        call("set_delivery", id=tid, state="failed", detail="客户端关闭")
        expect(cli("read", tid)["delivery"]["state"] == "failed", "persist failed")
        call("set_delivery", id=tid, state="pending")
        expect("delivery" not in cli("read", tid), "reset to pending")
        call("set_delivery", id=tid, state="delivered")
        sub = call("create_workflow", subject="核对目录", body="分支", to="codex",
                   parent_packet_id=tid, **{"from":"gemini"})
        child = sub["threadId"]
        expect(cli("thread", child)["root"]["parentPacketID"] == tid, "parent anchor")
        summary = call("list_threads", query="目录")
        expect(len(summary) == 1 and summary[0]["parentPacketId"] == tid, "filter and provenance")
        call("submit_reply", id=child, body="分工完成", mark_done=True, **{"from":"codex"})
        expect(cli("thread", child)["status"] == "done", "independent done")
        expect(cli("thread", tid)["currentStepIndex"] == 1, "parent unaffected")
        call("update_status", id=child, status="archived")
        expect(len(cli("threads")) == 1, "hidden archive")
        follow = call("submit_reply", id=tid, body="阶段二", **{"from":"antigravity"})
        expect(follow["waitingFor"] == "codex", "next phase")
        call("set_delivery", reject=True, id=tid, state="failed", detail="不可能")
        done = call("submit_reply", id=follow["replyId"], body="第三阶段", **{"from":"codex"})
        expect(done["threadStatus"] == "done", "automatic completion")
        expect(cli("read", done["replyId"])["replyTo"] == follow["replyId"], "exact original")
        expect(cli("read", tid)["delivery"]["state"] == "delivered", "root receipt survives")
        repeated = call("send_message", thread_id=tid, body="重新讨论", to="claude", **{"from":"codex"})
        expect(cli("current", "claude")["latest"]["id"] == repeated["packetId"], "in-session follow-up")
        call("submit_reply", body="完成", mark_done=True, **{"from":"claude"})
        expect(cli("current") is None, "nothing pending")
        call("create_workflow", reject=True, subject="bad", body="bad", to="gemini",
             parent_packet_id="missing", **{"from": "codex"})
        call("send_message", reject=True, thread_id=tid, body="bad", to="codex", **{"from":"codex"})
        r = cli("send","claude","codex","批量并行","-", body="Hello\n多行文本")
        main = r["threadId"]
        expect(cli("read", main)["body"] == "Hello\n多行文本", "multiline body")
        cli("delivery", main, "invalid", reject=True)
        cli("delivery", main, "failed", "进程未启动")
        expect(cli("read", main)["delivery"]["detail"] == "进程未启动", "failure details")
        cli("delivery", main, "pending")
        cli("send","claude","claude","错误","-",body="msg",reject=True)
        cli("send","claude","codex","超限","-",body="字"*180000,reject=True)
        cli("reply",main,"gemini","-",body="伪回执",reject=True)
        branch = cli("branch",main,"codex","gemini","并行", "-", body="B")
        expect(branch["parentPacketID"] == main, "child CLI")
        question = cli("message", main, "claude","codex","-",body="问题2")
        expect(question["threadId"] == main and "replyTo" not in question, "new independent exchange")
        def submit(index):
            if index == 0:
                return cli("delivery", main, "delivered")
            return cli("reply",question["id"],"codex","-",body="并发回复 " + str(index))
        with ThreadPoolExecutor(max_workers=8) as pool:
            results = list(pool.map(submit, range(25)))
        thread = cli("thread", main)
        expect(len(thread["messages"]) == 26, "24 simultaneous replies kept")
        expect(len({p["id"] for p in thread["messages"]}) == 26, "unique message IDs")
        expect(all(p.get("replyTo") == question["id"] for p in results[1:]), "all reply targets correct")
        expect(thread["root"]["delivery"]["state"] == "delivered", "concurrent root receipt preserved")
        expect(not list(box.glob("*.tmp")), "no temporary writes left")
        expect((box.stat().st_mode & 0o777) == 0o700, "private store")
        expect(all((p.stat().st_mode & 0o777) == 0o600 for p in box.glob("*.json")), "private records")
        cli("delete", main)
        expect(cli("thread",branch["id"])["id"] == branch["id"], "delete excludes linked children")
        expect((box / (tid + ".json")).exists(), "unrelated history preserved")
    finally:
        process.stdin.close()
        process.wait(timeout=4)
        expect(process.returncode == 0, "clean MCP shutdown")

with tempfile.TemporaryDirectory(prefix="Wuyu-Protocol-") as temp:
    box = Path(temp) / "isolated-mailbox"
    os.environ["WUYU_MAILBOX_DIR"] = str(Path(temp) / "should-not-exist")
    run_cases(box)
    expect(not Path(os.environ["WUYU_MAILBOX_DIR"]).exists(), "--store precedence")
print(f"PASS · {assertion_count} CLI/MCP assertions, including 24 concurrent replies")
