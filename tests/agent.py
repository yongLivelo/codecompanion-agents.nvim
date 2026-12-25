#!/usr/bin/env python3
# A small ACP agent for tests/recover.sh and tests/limit.sh. It logs "<method> <sessionId> <cwd>" per request to $AGENT_LOG,
# keeps its sessions in $AGENT_STORE (so they survive it being killed), and answers each prompt with
# "ok", except "wait" (never answered), "tool" (a tool call opens, then
# nothing) and "offline" (a connection error). $LOAD_FAILS: session/load answers an internal error. $SLOW: the method it
# takes a second to answer. $NO_DELETE_ANSWER: it offers session/delete and never answers it.
# $IGNORE_TERM: SIGTERM doesn't end it.
import json, os, signal, sys, time, uuid

store = os.environ["AGENT_STORE"]
if os.environ.get("IGNORE_TERM"):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)


def send(**message):
    print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)


for line in sys.stdin:
    msg = json.loads(line)
    method, params = msg.get("method"), msg.get("params") or {}
    sid = params.get("sessionId")
    with open(os.environ["AGENT_LOG"], "a") as log:
        log.write(f"{method} {sid} {params.get('cwd')}\n")
    if "id" not in msg or not method:
        continue
    if method == os.environ.get("SLOW"):
        time.sleep(1)
    result = {}
    if method == "initialize":
        caps = {"loadSession": True, "sessionCapabilities": {"list": {}}}
        if os.environ.get("NO_DELETE_ANSWER"):
            caps["sessionCapabilities"]["delete"] = {}
        result = {"protocolVersion": 1, "agentCapabilities": caps, "authMethods": []}
    elif method == "session/new":
        result = {"sessionId": f"ses_{uuid.uuid4().hex[:8]}"}
        open(os.path.join(store, result["sessionId"]), "w").close()
    elif method == "session/list":
        result = {"sessions": [{"sessionId": s, "title": f"Title {s}", "cwd": params["cwd"]} for s in os.listdir(store)]}
    elif method == "session/load" and (os.environ.get("LOAD_FAILS") or not os.path.exists(os.path.join(store, sid))):
        send(id=msg["id"], error={"code": -32603, "message": "Internal error"})
        continue
    elif method == "session/load":
        for kind, text in (("user_message_chunk", "old question"), ("agent_message_chunk", "old answer")):
            update = {"sessionUpdate": kind, "content": {"type": "text", "text": text}}
            send(method="session/update", params={"sessionId": sid, "update": update})
        update = {"sessionUpdate": "subagent_update", "sessionId": "ses_sub", "title": "old subagent"}
        send(method="session/update", params={"sessionId": sid, "update": update})
    elif method == "session/delete" and os.environ.get("NO_DELETE_ANSWER"):
        continue
    elif method == "session/prompt":
        text = params["prompt"][-1].get("text")
        if text == "tool":
            update = {"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "make", "kind": "execute", "status": "pending"}
            send(method="session/update", params={"sessionId": sid, "update": update})
        if text in ("wait", "tool"):
            continue
        if text == "offline" or os.environ.get("OFFLINE"):
            error = "Internal error: API Error: Can't reach the API server — check your internet or DNS (EAI_AGAIN)"
            send(id=msg["id"], error={"code": -32603, "message": error})
            continue
        update = {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "ok"}}
        send(method="session/update", params={"sessionId": sid, "update": update})
        result = {"stopReason": "end_turn"}
    send(id=msg["id"], result=result)
