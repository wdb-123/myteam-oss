// Talks to the host by the MCP Apps rules: JSON-RPC over postMessage.
const pending = new Map();
let nextId = 1;

function request(method, params) {
  return new Promise((resolve, reject) => {
    const id = nextId++;
    pending.set(id, { resolve, reject });
    window.parent.postMessage({ jsonrpc: "2.0", id, method, params }, "*");
  });
}

function notify(method, params = {}) {
  window.parent.postMessage({ jsonrpc: "2.0", method, params }, "*");
}

function applyContext(context) {
  for (const [key, value] of Object.entries(context?.styles?.variables ?? {})) document.documentElement.style.setProperty(key, value);
}

window.addEventListener("message", (event) => {
  const message = event.data;
  if (event.source !== window.parent || !message || message.jsonrpc !== "2.0") return;
  if (message.method === "ui/notifications/host-context-changed") return applyContext(message.params);
  if (message.method === "ui/notifications/tool-result") return run(async () => show(read(message.params)));
  if (message.method === "ui/resource-teardown") return window.parent.postMessage({ jsonrpc: "2.0", id: message.id, result: {} }, "*");
  const entry = message.method ? undefined : pending.get(message.id);
  if (!entry) return;
  pending.delete(message.id);
  if (message.error) entry.reject(new Error(message.error.message || "请求失败"));
  else entry.resolve(message.result);
});

const byId = (id) => document.getElementById(id);
const [form, text, query, status, list] = ["form", "text", "query", "status", "list"].map(byId);

function read(result) {
  const body = (result.content || []).map((item) => item.text || "").join("\n");
  if (result.isError) throw new Error(body);
  return JSON.parse(body);
}

async function call(name, args) {
  return read(await request("tools/call", { name, arguments: args }));
}

async function refresh() {
  show(await call("notes_list", { query: query.value }));
}

function show(notes) {
  status.textContent = notes.length ? `${notes.length} 条笔记` : query.value ? "没有找到。" : "还没有笔记。";
  list.replaceChildren(...notes.map((note) => {
    const row = document.createElement("li"), body = document.createElement("span"), at = document.createElement("time"), remove = document.createElement("button");
    body.textContent = note.text;
    at.textContent = note.at.replace("T", " ");
    remove.textContent = "删除";
    remove.className = "plain";
    remove.addEventListener("click", () => {
      // The first click asks, the second deletes.
      if (!remove.classList.contains("sure")) {
        remove.classList.add("sure");
        remove.textContent = "确认删除";
        return;
      }
      run(async () => { await call("notes_delete", { id: note.id }); await refresh(); });
    });
    remove.addEventListener("blur", () => { remove.classList.remove("sure"); remove.textContent = "删除"; });
    row.append(body, at, remove);
    return row;
  }));
}

async function run(work) {
  try { await work(); } catch (error) { status.textContent = error.message; }
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  run(async () => { await call("notes_add", { text: text.value }); text.value = ""; await refresh(); });
});
query.addEventListener("input", () => run(refresh));
run(async () => {
  const host = await request("ui/initialize", { protocolVersion: "2026-01-26", appInfo: { name: "quick-notes", version: "0.2.0" }, appCapabilities: {} });
  applyContext(host.hostContext);
  // The first list arrives as the tool result of opening the page.
  notify("ui/notifications/initialized");
});
