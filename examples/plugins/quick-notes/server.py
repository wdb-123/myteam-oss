#!/usr/bin/env python3
"""Short notes in one JSON file. Uses only the standard library and needs no permission."""
import datetime
import json
import os
import sys
import uuid

STORE = os.path.join(os.environ.get("NOTES_DIR") or os.environ.get("PLUGIN_DATA") or os.path.join(os.path.expanduser("~"), ".quick-notes"), "notes.json")
PAGE = "ui://quick-notes/notes"
PAGE_TYPE = "text/html;profile=mcp-app"


def tool(name, title, description, properties, required=(), hints=None, ui=None):
    entry = {"name": name, "title": title, "description": description,
             "inputSchema": {"type": "object", "properties": properties, "required": list(required)}}
    if hints:
        entry["annotations"] = hints
    if ui:
        entry["_meta"] = {"ui": ui}
    return entry


TEXT = {"type": "string"}
TOOLS = [
    # A tool that links a page and needs no input is a page in Myteam.
    tool("notes_list", "随手记", "List notes, newest first. Optional text filter.", {"query": TEXT},
         hints={"readOnlyHint": True}, ui={"resourceUri": PAGE}),
    tool("notes_add", "记一条", "Save a short note.", {"text": TEXT}, ["text"]),
    tool("notes_delete", "删除笔记", "Delete one note by id.", {"id": TEXT}, ["id"],
         hints={"destructiveHint": True}),
]


def load():
    try:
        with open(STORE, encoding="utf-8") as file:
            return json.load(file)
    except FileNotFoundError:
        return []


def save(notes):
    os.makedirs(os.path.dirname(STORE), exist_ok=True)
    fresh = STORE + ".new"
    with open(fresh, "w", encoding="utf-8") as file:
        json.dump(notes, file, ensure_ascii=False)
    os.replace(fresh, STORE)


def call(name, arguments):
    notes = load()
    if name == "notes_list":
        query = str(arguments.get("query") or "").lower()
        return [note for note in reversed(notes) if query in note["text"].lower()]
    if name == "notes_add":
        text = str(arguments.get("text") or "").strip()
        if not text or len(text) > 2000:
            raise ValueError("笔记要有 1 到 2000 个字。")
        note = {"id": uuid.uuid4().hex, "text": text, "at": datetime.datetime.now().isoformat(timespec="minutes")}
        save(notes + [note])
        return note
    if name == "notes_delete":
        left = [note for note in notes if note["id"] != arguments.get("id")]
        if len(left) == len(notes):
            raise ValueError("没有这条笔记。")
        save(left)
        return {"deleted": True}
    raise ValueError(f"unknown tool: {name}")


def page():
    """The page has to be one document, so the script and styles go inside."""
    folder = os.path.join(os.path.dirname(os.path.abspath(__file__)), "view")

    def read(name):
        with open(os.path.join(folder, name), encoding="utf-8") as file:
            return file.read()
    return (read("index.html").replace("/* style.css */", read("style.css"))
            .replace("/* app.js */", read("app.js")))


def answer(message):
    method, params = message.get("method"), message.get("params") or {}
    if method == "initialize":
        return {"protocolVersion": params.get("protocolVersion", "2024-11-05"), "capabilities": {"tools": {}, "resources": {}},
                "serverInfo": {"name": "quick-notes", "version": "0.2.0"}}
    if method == "tools/list":
        return {"tools": TOOLS}
    if method == "resources/list":
        return {"resources": [{"uri": PAGE, "name": "notes", "title": "随手记", "mimeType": PAGE_TYPE}]}
    if method == "resources/read" and params.get("uri") == PAGE:
        return {"contents": [{"uri": PAGE, "mimeType": PAGE_TYPE, "text": page()}]}
    if method == "ping":
        return {}
    if method == "tools/call":
        try:
            value = call(params.get("name", ""), params.get("arguments") or {})
            return {"content": [{"type": "text", "text": json.dumps(value, ensure_ascii=False)}]}
        except (ValueError, OSError) as error:
            return {"isError": True, "content": [{"type": "text", "text": str(error)}]}
    return None


for raw in sys.stdin:
    if not raw.strip():
        continue
    request = json.loads(raw)
    if "id" not in request:
        continue
    reply, result = {"jsonrpc": "2.0", "id": request["id"]}, answer(request)
    if result is None:
        reply["error"] = {"code": -32601, "message": "method not found"}
    else:
        reply["result"] = result
    print(json.dumps(reply, ensure_ascii=False), flush=True)
