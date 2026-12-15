// The bridge's pure part: revisions, the inbox listing and the operations on shared state, loaded by
// main.js in the desktop app and by ops.test.js in Node. README.md describes the protocol.
import { createHash } from "crypto";

const canonical = (v) => {
  if (Array.isArray(v)) return `[${v.map(canonical).join(",")}]`;
  if (v && typeof v === "object") return `{${Object.keys(v).sort().map((k) => `${JSON.stringify(k)}:${canonical(v[k])}`).join(",")}}`;
  return JSON.stringify(v);
};

/** HerdrAppShared.revisions' hash: SHA-256 hex of the value's canonical JSON, absent as null. */
export function revision(value) {
  return createHash("sha256").update(canonical(value ?? null)).digest("hex");
}

const REQUEST = /^([A-Za-z0-9-]+)\.json$/;

/** From a folder listing: the ids of requests not answered yet. */
export function inbox(names) {
  const listed = new Set(names);
  const requests = [];
  for (const name of names) {
    const request = REQUEST.exec(name);
    if (request && !listed.has(`${request[1]}.reply.json`)) requests.push(request[1]);
  }
  return { requests };
}

// Copies of the desktop's task helpers (~/Developer/dotfiles/herdr-app/mods/purrterm-tasks/main.js, from
// `// Tasks (shared "tasks.v1")`; readTasks() takes the value), and readPins() of purrterm-spaces/main.js.
function readTasks(v) {
  if (!Array.isArray(v?.tasks)) return [];
  return v.tasks.filter((x) => x && typeof x.id === "string").map(({ link, pane, ...x }) => ({
    ...x,
    links: Array.isArray(x.links)
      ? x.links.filter((e) => e?.link).map((e) => ({ link: e.link, pane: e.pane ?? null }))
      : link ? [{ link, pane: pane ?? null }] : [],
  }));
}
function sectionOf(task) {
  return task.section === "backlog" ? "backlog" : "sidebar";
}
const linkOf = (s) => ({ space: s.id, machine: s.machine ?? null, folder: s.folder, name: s.name, named: Boolean(s.named) });
// Drafts (shared "tasks.drafts.v1"): tasks open in nvim on the desktop, or saved there and not imported yet.
// drafts() takes the value; idsOf() and draftFiles() read the earlier shapes too.
const drafts = (v) => (Array.isArray(v?.drafts) ? v.drafts : []);
const idsOf = (f) => (Array.isArray(f?.ids) ? f.ids : f?.id ? [f.id] : []);
const draftFiles = (d) => (Array.isArray(d?.files) ? d.files : [d]).map((f) => ({ file: f?.file, ids: idsOf(f) }));
const subtasksOf = (task) => (Array.isArray(task?.subtasks) ? task.subtasks : []);
// The mod does not call draftText; ops.test.js checks the shared task markdown vectors with it.
const demote = (note) => note.replace(/^([ \t]*)#(?=[ \t])/gm, "$1##");
export const draftText = (task) => {
  const subs = subtasksOf(task).filter((x) => !x.done).map((x) => `- [ ] ${x.text}`);
  return [`# ${task.title}`, "", ...(task.note ? [demote(task.note), ""] : []), ...subs].join("\n").trimEnd() + "\n";
};
const SECTION = /^\s*##\s+(description|subtasks)\s*:?\s*$/i;
const TITLE = /^\s*#\s+(.*\S)\s*$/;
const BOX = /^\s*[-*+]\s+\[([ xX])\]\s?(.*)$/;
const ITEM = /^\s*[-*+]\s+(.*)$/;
const parseDraft = (text) => {
  const lines = text.replace(/\r\n/g, "\n").split("\n");
  let at = lines.findIndex((l) => TITLE.test(l));
  if (at < 0) at = lines.findIndex((l) => l.trim() && !SECTION.test(l) && !BOX.test(l));
  if (at < 0) return null;
  const title = lines[at].replace(/^\s*#+(?:\s+|$)/, "").replace(/\s+/g, " ").trim();
  if (!title) return null;
  const desc = [], subtasks = [], ignored = [];
  let inList = false;
  lines.forEach((l, i) => {
    if (i === at || SECTION.test(l)) return;
    const box = BOX.exec(l);
    if (box) inList = true;
    if (!inList) return desc.push(l);
    if (!l.trim()) return;
    const item = !box && ITEM.exec(l);
    const text = (box ? box[2] : item ? item[1] : "").trim();
    if (box || item) { if (text) subtasks.push({ text, done: Boolean(box && box[1] !== " ") }); }
    else ignored.push(l.trim());
  });
  return { title, note: desc.join("\n").replace(/^\s*\n/, "").trim(), subtasks, ignored };
};
export const parseDrafts = (text) => {
  const lines = text.replace(/\r\n/g, "\n").split("\n");
  const starts = lines.flatMap((l, i) => (TITLE.test(l) ? [i] : []));
  const cuts = [0, ...starts.slice(1), lines.length];
  return cuts.slice(0, -1).map((from, k) => parseDraft(lines.slice(from, cuts[k + 1]).join("\n")));
};
const mergeSubs = (old, got) => {
  let k = 0;
  const out = [];
  for (const x of old) {
    if (x?.done) out.push(x);
    else if (k < got.length) out.push(got[k++]);
  }
  return [...out, ...got.slice(k)];
};
const changed = (task, got) => {
  const subs = (list) => JSON.stringify(list.map((x) => [String(x.text ?? "").trim(), Boolean(x.done)]));
  return task.title.trim() !== got.title || String(task.note ?? "").trim() !== got.note || subs(subtasksOf(task)) !== subs(got.subtasks);
};
function readPins(p) {
  return {
    order: Array.isArray(p?.order) ? [...p.order] : [],
    after: p?.after && typeof p.after === "object" && !Array.isArray(p.after) ? { ...p.after } : {},
  };
}
// The pins as ordered() of purrterm-spaces/main.js leaves them: it drops the `after` of each space not pinned and open.
function settledPins(value, live) {
  const pins = readPins(value);
  for (const id of Object.keys(pins.after)) if (!pins.order.includes(id) || !live.spaces.some((s) => s.id === id)) delete pins.after[id];
  return pins;
}

function taskAt(list, id) {
  const i = list.findIndex((x) => x.id === id);
  if (i < 0) throw new Error("No such task");
  return i;
}
function openSpace(live, id) {
  const s = live.spaces.find((x) => x.id === id);
  if (!s) throw new Error("The space is not open");
  return s;
}
function linkAt(task, index) {
  if (!Number.isInteger(index) || !task.links[index]) throw new Error("No such link");
  return index;
}
const icon = (i) => (i?.text || i?.color ? { text: i.text || null, color: i.color || null } : null);
const objectOf = (v) => (v && typeof v === "object" && !Array.isArray(v) ? { ...v } : {});
const launchPins = (p) => (Array.isArray(p) ? p.filter((k) => typeof k === "string") : []);

// Runs `fn(list, task index)` on task `args.id` of the tasks.v1 value; its list is the new value.
const onTask = (fn) => (value, args, live) => {
  const list = readTasks(value);
  return { tasks: fn(list, taskAt(list, args.id), args, live) };
};
const setTask = (fn) => onTask((list, i, args, live) => list.map((x, j) => (j === i ? fn(x, args, live) : x)));

// `newIds` are Heeler's ids for the new tasks, each kept unless a task has it, so the changes Heeler queued
// after this one find them; an id in `ids` the list does not have is refused.
function upsert(value, { ids, newIds, markdown, space, section }, live, read) {
  ids = Array.isArray(ids) ? ids : [];
  newIds = Array.isArray(newIds) ? newIds : [];
  // The desktop imports a draft by writing its file over the task, which would undo this edit.
  const drafted = new Set(drafts(read("tasks.drafts.v1")).flatMap((d) => draftFiles(d).flatMap((f) => f.ids)));
  if (ids.some((id) => drafted.has(id))) throw new Error("The task is open in nvim on the desktop");
  const blocks = parseDrafts(String(markdown ?? ""));
  let list = readTasks(value);
  ids.forEach((id, i) => {
    const old = list[taskAt(list, id)];
    const parsed = blocks[i] ?? null;
    if (!parsed) return;
    const got = { ...parsed, subtasks: mergeSubs(subtasksOf(old), parsed.subtasks) };
    if (changed(old, got)) list = list.map((x) => (x.id === id ? { ...x, title: got.title, note: got.note, subtasks: got.subtasks } : x));
  });
  const fresh = blocks.slice(ids.length).filter(Boolean);
  if (!ids.length && !fresh.length) throw new Error("The task has no title");
  if (!fresh.length) return { tasks: list };
  const link = space == null ? null : linkOf(openSpace(live, space));
  const sec = link && section !== "backlog" ? "sidebar" : "backlog";
  const taken = new Set(list.map((x) => x.id));
  const made = fresh.map((b, i) => {
    const id = typeof newIds[i] === "string" && !taken.has(newIds[i]) ? newIds[i] : live.newId(i);
    taken.add(id);
    return {
      id,
      title: b.title, note: b.note, subtasks: b.subtasks, icon: null, done: false, doneAt: null, section: sec,
      links: link ? [{ link, pane: null }] : [],
    };
  });
  const at = sec === "backlog" ? list.findIndex((x) => !x.done && sectionOf(x) === "backlog") : -1;
  return { tasks: at < 0 ? [...list, ...made] : [...list.slice(0, at), ...made, ...list.slice(at)] };
}

const OPS = {
  "task.upsert": ["tasks.v1", upsert],
  "task.tick": ["tasks.v1", setTask((x, { index, done }) => {
    if (!Number.isInteger(index) || !subtasksOf(x)[index]) throw new Error("No such subtask");
    return { ...x, subtasks: subtasksOf(x).map((s, j) => (j === index ? { ...s, done: Boolean(done) } : s)) };
  })],
  "task.done": ["tasks.v1", setTask((x, { done }, live) => ({ ...x, done: Boolean(done), doneAt: done ? live.now : null }))],
  "task.move": ["tasks.v1", onTask((all, i, { section }) => {
    const task = all[i];
    if (task.done) throw new Error("The task is done");
    const list = all.filter((_x, j) => j !== i);
    if (section === "backlog") {
      const at = list.findIndex((x) => !x.done && sectionOf(x) === "backlog");
      list.splice(at < 0 ? list.length : at, 0, { ...task, section: "backlog" });
      return list;
    }
    if (!task.links.length) throw new Error("A Sidebar task needs a space");
    return [...list, { ...task, section: "sidebar" }];
  })],
  "task.reorder": ["tasks.v1", onTask((list, a, { onto }) => {
    const b = taskAt(list, onto);
    const [x] = list.splice(a, 1);
    list.splice(b, 0, x);
    return list;
  })],
  "task.link": ["tasks.v1", setTask((x, { space }, live) => ({ ...x, links: [...x.links, { link: linkOf(openSpace(live, space)), pane: null }] }))],
  "task.unlink": ["tasks.v1", setTask((x, { index }) => {
    linkAt(x, index);
    if (sectionOf(x) === "sidebar" && x.links.length === 1) throw new Error("A Sidebar task needs a space");
    return { ...x, links: x.links.filter((_e, j) => j !== index) };
  })],
  "task.pane": ["tasks.v1", setTask((x, { index, pane }) => {
    linkAt(x, index);
    return { ...x, links: x.links.map((e, j) => (j === index ? { ...e, pane: pane ?? null } : e)) };
  })],
  "task.delete": ["tasks.v1", onTask((list, i) => list.filter((_x, j) => j !== i))],
  "task.icon": ["tasks.v1", setTask((x, args) => ({ ...x, icon: icon(args.icon) }))],
  "space.pin": ["space.pins", (value, { id }, live) => {
    const pins = readPins(value);
    if (pins.order.includes(id)) return pins;
    openSpace(live, id);
    const i = live.spaces.findIndex((s) => s.id === id);
    const m = live.spaces[i].machine ?? null;
    const above = live.spaces.slice(0, i).reverse().find((s) => (s.machine ?? null) === m && !pins.order.includes(s.id));
    pins.after[id] = above?.id ?? null;
    pins.order.push(id);
    return pins;
  }],
  "space.unpin": ["space.pins", (value, { id }) => {
    const pins = readPins(value);
    return { ...pins, order: pins.order.filter((x) => x !== id) };
  }],
  "space.reorder": ["space.pins", (value, { id, onto }) => {
    const pins = readPins(value);
    if (!pins.order.includes(id) || !pins.order.includes(onto)) throw new Error("The space is not pinned");
    const to = pins.order.indexOf(onto);
    pins.order = pins.order.filter((x) => x !== id);
    pins.order.splice(to, 0, id);
    return pins;
  }],
  "space.icon": ["space.icons", (value, args, live) => {
    const all = objectOf(value);
    const set = icon(args.icon);
    if (set) all[args.id] = { ...set, machine: openSpace(live, args.id).machine ?? null };
    else delete all[args.id];
    return all;
  }],
  "launcher.icon": ["launcher.icons", (value, args) => {
    if (typeof args.key !== "string") throw new Error("The key is not a string");
    const all = objectOf(value);
    const set = icon(args.icon);
    if (set) all[args.key] = set;
    else delete all[args.key];
    return all;
  }],
  "launcher.pin": ["launcher.pins", (value, { key }) => {
    if (typeof key !== "string") throw new Error("The key is not a string");
    const pins = launchPins(value);
    return pins.includes(key) ? pins : [...pins, key];
  }],
  "launcher.unpin": ["launcher.pins", (value, { key }) => launchPins(value).filter((k) => k !== key)],
  "pane.hide": ["panes.hidden", (value, args, live) => [
    ...(Array.isArray(value) ? value : []).filter((h) => h?.terminal !== args.terminal),
    { terminal: args.terminal ?? null, space: args.space ?? null, tab: args.tab ?? null, name: args.name ?? null, title: args.title ?? null,
      program: args.program ?? null, app: args.app ?? null, cwd: args.cwd ?? null, hidden_at: live.now },
  ]],
  "pane.show": ["panes.hidden", (value, { terminal }) => (Array.isArray(value) ? value : []).filter((h) => h?.terminal !== terminal)],
  "agents.order": ["agents.order.v2", (_value, { mode, keys }) => ({
    mode: mode === "custom" ? "custom" : "state",
    keys: (Array.isArray(keys) ? keys : []).filter((k) => typeof k === "string"),
  })],
};

/**
 * Answers request file `file` (its id) with content `text`: `{ reply }`, with `key` and `value` to set
 * when it applies. `read(key)` is the shared value; `live` is `{ spaces, now, newId }`.
 */
export function handle(file, text, read, live) {
  const refuse = (error) => ({ reply: { id: file, ok: false, error, conflict: false } });
  let request = null;
  try { request = JSON.parse(text); } catch {}
  if (!request || typeof request !== "object" || Array.isArray(request)) return refuse("The request is not a JSON object.");
  // Making an op such as { toString: null } a key or text throws and would stop every later request, so it is not quoted.
  if (typeof request.op !== "string") return refuse("The request's op is not a string.");
  if (!Object.hasOwn(OPS, request.op)) return refuse(`Unknown operation: ${request.op}`);
  const [key, op] = OPS[request.op];
  const current = read(key);
  const settled = (v) => (key === "space.pins" ? settledPins(v, live) : v);
  if (request.base !== revision(current) && request.base !== revision(settled(current))) return { reply: { id: file, ok: false, error: "Changed on the desktop.", conflict: true } };
  let value;
  try {
    value = op(current, objectOf(request.args), live, read);
  } catch (e) {
    return refuse(String(e?.message ?? e));
  }
  return { reply: { id: file, ok: true, revision: revision(settled(value)) }, key, value };
}
