#!/usr/bin/env python3
# A small ACP agent for the tests that need one. It logs "<method> <sessionId> <cwd>" per request to $AGENT_LOG,
# keeps its sessions in $AGENT_STORE (so they survive it being killed), and answers each prompt with
# "ok", except "say <text>" (answered with <text>, its backslashes left out), "quiet" (the turn ends after a
# second, without an answer), "wait" (never answered), "tool" (a tool call opens, then nothing), "offline" (a
# connection error, that every prompt gets while the file $OFFLINE exists) and "limited" (a usage limit that resets
# at $RESETS).
# $LOAD_FAILS: session/load answers an internal error. $SLOW: the method it takes a second to answer.
# $NO_DELETE_ANSWER: it offers session/delete and never answers it. $IGNORE_TERM: SIGTERM doesn't end it.
# $PROMPTS: a file that gets the texts of each prompt (a JSON list per line); session/load then replays
# what was really said in the session, not "old question" and "old answer".
import json, os, signal, sys, time, uuid

store = os.environ["AGENT_STORE"]
if os.environ.get("IGNORE_TERM"):
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
prompts = os.environ.get("PROMPTS")


def send(**message):
    print(json.dumps({"jsonrpc": "2.0", **message}), flush=True)


def chunk(sid, kind, content, id=None):
    update = {"sessionUpdate": kind, "content": content, "messageId": id}
    send(method="session/update", params={"sessionId": sid, "update": update})


def text_block(text):
    return {"type": "text", "text": text}


def keep(sid, kind, blocks):
    id = uuid.uuid4().hex
    with open(os.path.join(store, sid), "a") as session:
        session.writelines(json.dumps([kind, block, id]) + "\n" for block in blocks)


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
        caps = {"loadSession": True, "promptCapabilities": {"image": True}, "sessionCapabilities": {"list": {}}}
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
    elif method == "session/load" and prompts:
        for message in open(os.path.join(store, sid)):
            chunk(sid, *json.loads(message))
    elif method == "session/load":
        chunk(sid, "user_message_chunk", text_block("old question"))
        chunk(sid, "agent_message_chunk", text_block("old answer"))
        update = {"sessionUpdate": "subagent_update", "sessionId": "ses_sub", "title": "old subagent"}
        send(method="session/update", params={"sessionId": sid, "update": update})
    elif method == "session/delete" and os.environ.get("NO_DELETE_ANSWER"):
        continue
    elif method == "session/prompt":
        texts = [block.get("text", f"[{block['type']}]") for block in params["prompt"]]
        text = texts[-1] if texts else ""
        if prompts:
            keep(sid, "user_message_chunk", params["prompt"])
            with open(prompts, "a") as file:
                file.write(json.dumps(texts) + "\n")
        if text == "tool":
            update = {"sessionUpdate": "tool_call", "toolCallId": "t1", "title": "make", "kind": "execute", "status": "pending"}
            send(method="session/update", params={"sessionId": sid, "update": update})
        if text in ("wait", "tool"):
            continue
        error = None
        if text == "offline" or os.path.exists(os.environ.get("OFFLINE", "")):
            error = "Internal error: API Error: Can't reach the API server — check your internet or DNS (EAI_AGAIN)"
        elif text == "limited":
            error = f"You've hit your 5-hour limit · resets {os.environ['RESETS']}"
        if error:
            send(id=msg["id"], error={"code": -32603, "message": error})
            continue
        if text == "quiet":
            time.sleep(1)
        else:
            answer = text_block(text[4:].replace("\\", "") if text.startswith("say ") else "ok")
            if prompts:
                keep(sid, "agent_message_chunk", [answer])
            chunk(sid, "agent_message_chunk", answer)
        result = {"stopReason": "end_turn"}
    send(id=msg["id"], result=result)
