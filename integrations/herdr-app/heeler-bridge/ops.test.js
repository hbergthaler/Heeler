import { test } from "node:test";
import assert from "node:assert/strict";
import { createHash } from "node:crypto";
import { readFileSync } from "node:fs";
import { draftText, handle, inbox, parseDrafts, revision } from "./ops.js";

const MARKDOWN = JSON.parse(readFileSync(new URL("../../../plugin/test-vectors/herdr-app-task-markdown-v1.json", import.meta.url), "utf8"));

const sha256 = (text) => createHash("sha256").update(text).digest("hex");

const SPACES = [
  { id: "w1", name: "heeler", folder: "/src/heeler", machine: null, named: true },
  { id: "w2", name: "dotfiles", folder: "/src/dotfiles", machine: null, named: false },
  { id: "w3", name: "lab", folder: "/home/lab", machine: "spark", named: true },
];
const link = (s) => ({ space: s.id, machine: s.machine ?? null, folder: s.folder, name: s.name, named: Boolean(s.named) });
const TASKS = {
  tasks: [
    {
      id: "t1", title: "Bridge", note: "The mod", section: "sidebar", done: false, doneAt: null, icon: null,
      subtasks: [{ text: "open one", done: false }, { text: "done one", done: true }],
      links: [{ link: link(SPACES[0]), pane: null }, { link: link(SPACES[2]), pane: null }],
    },
    { id: "t2", title: "Later", note: "", section: "backlog", done: false, doneAt: null, icon: null, subtasks: [], links: [] },
    { id: "t3", title: "Shipped", note: "", section: "sidebar", done: true, doneAt: 5, icon: null, subtasks: [], links: [{ link: link(SPACES[1]), pane: null }] },
  ],
};
const STATE = {
  "tasks.v1": TASKS,
  "space.pins": { order: ["w2"], after: { w2: "w1" } },
  "launcher.pins": ["f/a"],
  "panes.hidden": [{ terminal: "k1", hidden_at: 1 }],
};
const LIVE = { spaces: SPACES, now: 1000, newId: (i) => `new${i}` };

// Sends op through handle() with the current base; the reply and the new value.
function send(op, args, state = STATE) {
  const text = JSON.stringify({ id: "r1", op, base: revision(state[KEYS[op]]), args });
  return handle("r1", text, (k) => state[k], LIVE);
}
const KEYS = Object.fromEntries([
  ...["upsert", "tick", "done", "move", "reorder", "link", "unlink", "pane", "delete", "icon"].map((x) => [`task.${x}`, "tasks.v1"]),
  ...["pin", "unpin", "reorder"].map((x) => [`space.${x}`, "space.pins"]),
  ["space.icon", "space.icons"], ["launcher.icon", "launcher.icons"], ["launcher.pin", "launcher.pins"], ["launcher.unpin", "launcher.pins"],
  ["pane.hide", "panes.hidden"], ["pane.show", "panes.hidden"], ["agents.order", "agents.order.v2"],
]);
const applied = (op, args) => {
  const r = send(op, args);
  assert.equal(r.reply.ok, true, r.reply.error);
  return r.value;
};
const refused = (op, args) => {
  const r = send(op, args);
  assert.equal(r.reply.ok, false);
  assert.equal(r.reply.conflict, false);
  assert.equal(r.key, undefined);
  return r.reply.error;
};
const ids = (value) => value.tasks.map((x) => x.id);
const task = (value, id) => value.tasks.find((x) => x.id === id);

test("revision hashes canonical JSON as HerdrAppShared does", () => {
  assert.equal(revision({ b: 1, a: { sp2f: 1, sp22: 2, Z: 3 } }), sha256('{"a":{"Z":3,"sp22":2,"sp2f":1},"b":1}'));
  assert.equal(revision(["a\nb\tc/d\"e\u001bé"]), sha256('["a\\nb\\tc/d\\"e\\u001bé"]'));
  assert.equal(revision({ doneAt: 1796327916406, x: 1.5, y: [true, null] }), sha256('{"doneAt":1796327916406,"x":1.5,"y":[true,null]}'));
  assert.equal(revision(undefined), sha256("null"));
});

test("inbox takes unanswered requests and leaves a reply whose request is gone", () => {
  // d's reply, written after Heeler stopped waiting, answers the d Heeler resends; checked again, an applied d would be a conflict.
  const got = inbox(["a.json", "b.json", "b.reply.json", "c.json.heeler-1234-abcd", "d.reply.json"]);
  assert.deepEqual(got, { requests: ["a"] });
});

test("a stale base is a conflict", () => {
  const r = handle("r1", JSON.stringify({ id: "r1", op: "task.delete", base: revision(null), args: { id: "t1" } }), (k) => STATE[k], LIVE);
  assert.deepEqual(r, { reply: { id: "r1", ok: false, error: "Changed on the desktop.", conflict: true } });
});

test("bad requests and failed ops are refused without conflict", () => {
  const read = (k) => STATE[k];
  for (const text of [
    "{", "[]", JSON.stringify({ id: "r1", op: "nope" }),
    // An op that is not a string: making it a key or text throws, which would stall every later request.
    JSON.stringify({ id: "r1", op: { toString: null } }),
  ]) {
    const r = handle("r1", text, read, LIVE);
    assert.equal(r.reply.id, "r1");
    assert.equal(r.reply.ok, false);
    assert.equal(r.reply.conflict, false);
    assert.equal(r.key, undefined);
  }
  assert.equal(refused("task.delete", { id: "t9" }), "No such task");
});

test("a success answers the new value's revision; an absent key's base is revision(null)", () => {
  const r = send("launcher.pin", { key: "f/x" }, {});
  assert.deepEqual(r.value, ["f/x"]);
  assert.equal(r.key, "launcher.pins");
  assert.deepEqual(r.reply, { id: "r1", ok: true, revision: revision(["f/x"]) });
});

test("task.upsert", () => {
  const md = "# Bridge v2\n\nThe mod\n\n- [ ] open edited\n- [ ] added\n\n# Extra\n\n- [ ] first\n";
  let v = applied("task.upsert", { ids: ["t1"], markdown: md, space: null, section: null });
  assert.deepEqual(task(v, "t1").subtasks, [{ text: "open edited", done: false }, { text: "done one", done: true }, { text: "added", done: false }]);
  assert.equal(task(v, "t1").title, "Bridge v2");
  // with space: null, at the top of Backlog without a link
  assert.deepEqual(ids(v), ["t1", "new0", "t2", "t3"]);
  assert.deepEqual(task(v, "new0"), { id: "new0", title: "Extra", note: "", subtasks: [{ text: "first", done: false }], icon: null, done: false, doneAt: null, section: "backlog", links: [] });

  v = applied("task.upsert", { ids: [], markdown: "# New one\n", space: "w2", section: "sidebar" });
  assert.deepEqual(ids(v), ["t1", "t2", "t3", "new0"]);
  assert.equal(task(v, "new0").section, "sidebar");
  assert.deepEqual(task(v, "new0").links, [{ link: link(SPACES[1]), pane: null }]);

  v = applied("task.upsert", { ids: ["t1", "t2"], markdown: "# Bridge\n\nThe mod\n\n- [ ] open one\n", space: null });
  assert.deepEqual(v, TASKS);

  assert.equal(refused("task.upsert", { ids: [], markdown: "\n- [ ] only a box\n" }), "The task has no title");
});

test("task.upsert makes new tasks under Heeler's ids, so an edit queued after the add applies", () => {
  // Offline, Heeler adds "A" as p1 and then renames p1 "B"; both replay in order.
  const add = send("task.upsert", { ids: [], newIds: ["p1"], markdown: "# A\n", space: "w2", section: "sidebar" });
  assert.equal(add.reply.ok, true, add.reply.error);
  assert.deepEqual(ids(add.value), ["t1", "t2", "t3", "p1"]);
  const rename = send("task.upsert", { ids: ["p1"], newIds: [], markdown: "# B\n", space: "w2", section: "sidebar" }, { "tasks.v1": add.value });
  assert.equal(rename.reply.ok, true, rename.reply.error);
  assert.equal(task(rename.value, "p1").title, "B");

  // An id that is not a string, or one a task already has, gets the desktop's.
  const v = applied("task.upsert", { ids: [], newIds: ["t2", 7, "p2", "p2"], markdown: "# C\n\n# D\n\n# E\n\n# F\n", space: null });
  assert.deepEqual(ids(v), ["t1", "new0", "new1", "p2", "new3", "t2", "t3"]);

  // An edit of a task the list does not have is refused, not skipped.
  assert.equal(refused("task.upsert", { ids: ["p1"], newIds: [], markdown: "# B\n", space: null }), "No such task");
});

test("task.upsert refuses a task open in nvim on the desktop, whose draft would write the old text back", () => {
  // Renaming "Bridge" while the desktop has it in a draft: importing the draft, even after :q, writes "Bridge" back.
  // The desktop's draft now, and its earlier shapes { file, id } and { files: [{ file, id }] }.
  const rename = { ids: ["t1"], markdown: "# B\n\nThe mod\n\n- [ ] open one\n", space: null };
  for (const draft of [
    { base: "/s/a", files: [{ file: "/s/a.md", ids: ["t2", "t1"] }], terminal: "k1", link: null, section: "backlog", quiet: false },
    { file: "/s/a.md", id: "t1", terminal: "k1", link: null, section: "backlog" },
    { files: [{ file: "/s/a.md", id: "t1" }], terminal: "k1", link: null, section: "backlog" },
  ]) {
    const state = { "tasks.v1": TASKS, "tasks.drafts.v1": { drafts: [draft] } };
    const r = send("task.upsert", rename, state);
    assert.deepEqual(r, { reply: { id: "r1", ok: false, error: "The task is open in nvim on the desktop", conflict: false } }, JSON.stringify(draft));
    // Another task, and a new one, still apply.
    const other = send("task.upsert", { ids: ["t3"], markdown: "# Shipped v2\n\n# New\n", space: null }, state);
    assert.equal(other.reply.ok, true, other.reply.error);
    assert.deepEqual(ids(other.value), ["t1", "new0", "t2", "t3"]);
  }

  // A draft of new tasks holds no task, and an imported draft is gone.
  for (const drafts of [[{ base: "/s/b", files: [{ file: "/s/b.md", ids: [] }], terminal: "k2" }, { file: "/s/c.md", id: null, terminal: "k3" }], []]) {
    const r = send("task.upsert", rename, { "tasks.v1": TASKS, "tasks.drafts.v1": { drafts } });
    assert.equal(r.reply.ok, true, r.reply.error);
    assert.equal(task(r.value, "t1").title, "B");
  }
});

test("task markdown vectors: serialize", () => {
  assert.ok(MARKDOWN.serialize.length);
  for (const c of MARKDOWN.serialize) assert.equal(c.tasks.map(draftText).join("\n"), c.markdown, c.name);
});

test("task markdown vectors: parse", () => {
  assert.ok(MARKDOWN.parse.length);
  for (const c of MARKDOWN.parse) assert.deepEqual(parseDrafts(c.markdown), c.blocks, c.name);
});

test("task markdown vectors: edit through task.upsert", () => {
  assert.ok(MARKDOWN.edit.length);
  const fields = ({ title, note, subtasks }) => ({ title, note, subtasks });
  for (const c of MARKDOWN.edit) {
    const ids = c.tasks.map((x) => x.id);
    const r = send("task.upsert", { ids, markdown: c.markdown, space: null }, { "tasks.v1": { tasks: c.tasks } });
    assert.equal(r.reply.ok, true, `${c.name}: ${r.reply.error}`);
    for (const input of c.tasks) {
      assert.deepEqual(fields(task(r.value, input.id)), c.changed[input.id] ?? fields(input), c.name);
    }
    const added = c.added.map((_x, i) => LIVE.newId(i));
    assert.deepEqual(r.value.tasks.filter((x) => !ids.includes(x.id)).map((x) => x.id), added, c.name);
    assert.deepEqual(added.map((id) => fields(task(r.value, id))), c.added, c.name);
    assert.deepEqual(parseDrafts(c.markdown).flatMap((b) => b?.ignored ?? []), c.ignored, c.name);
  }
});

test("task.tick", () => {
  assert.equal(task(applied("task.tick", { id: "t1", index: 0, done: true }), "t1").subtasks[0].done, true);
  assert.equal(task(applied("task.tick", { id: "t1", index: 1, done: false }), "t1").subtasks[1].done, false);
  assert.equal(refused("task.tick", { id: "t1", index: 5, done: true }), "No such subtask");
});

test("task.done", () => {
  const done = task(applied("task.done", { id: "t1", done: true }), "t1");
  assert.equal(done.done, true);
  assert.equal(done.doneAt, 1000);
  const open = task(applied("task.done", { id: "t3", done: false }), "t3");
  assert.equal(open.done, false);
  assert.equal(open.doneAt, null);
});

test("task.move", () => {
  let v = applied("task.move", { id: "t1", section: "backlog" });
  assert.deepEqual(ids(v), ["t1", "t2", "t3"]);
  assert.equal(task(v, "t1").section, "backlog");
  const state = { "tasks.v1": { tasks: [TASKS.tasks[1], { ...TASKS.tasks[0], section: "backlog" }, TASKS.tasks[2]] } };
  v = send("task.move", { id: "t1", section: "sidebar" }, state).value;
  assert.deepEqual(ids(v), ["t2", "t3", "t1"]);
  assert.equal(task(v, "t1").section, "sidebar");
  // Back to Backlog: before the first open Backlog task, or at the end when there is none.
  v = send("task.move", { id: "t1", section: "backlog" }, { "tasks.v1": v }).value;
  assert.deepEqual(ids(v), ["t1", "t2", "t3"]);
  v = send("task.move", { id: "t1", section: "backlog" }, { "tasks.v1": { tasks: [TASKS.tasks[0], TASKS.tasks[2]] } }).value;
  assert.deepEqual(ids(v), ["t3", "t1"]);
  assert.equal(refused("task.move", { id: "t3", section: "backlog" }), "The task is done");
  assert.equal(refused("task.move", { id: "t2", section: "sidebar" }), "A Sidebar task needs a space");
});

test("task.reorder", () => {
  assert.deepEqual(ids(applied("task.reorder", { id: "t1", onto: "t3" })), ["t2", "t3", "t1"]);
  assert.deepEqual(ids(applied("task.reorder", { id: "t3", onto: "t1" })), ["t3", "t1", "t2"]);
});

test("task.link", () => {
  assert.deepEqual(task(applied("task.link", { id: "t2", space: "w3" }), "t2").links, [{ link: link(SPACES[2]), pane: null }]);
  assert.equal(refused("task.link", { id: "t2", space: "gone" }), "The space is not open");
});

test("task.unlink", () => {
  assert.deepEqual(task(applied("task.unlink", { id: "t1", index: 0 }), "t1").links, [{ link: link(SPACES[2]), pane: null }]);
  const state = { "tasks.v1": { tasks: [{ ...TASKS.tasks[0], links: [TASKS.tasks[0].links[0]] }] } };
  const r = send("task.unlink", { id: "t1", index: 0 }, state);
  assert.equal(r.reply.error, "A Sidebar task needs a space");
  assert.equal(refused("task.unlink", { id: "t3", index: 0 }), "A Sidebar task needs a space");
  assert.equal(refused("task.unlink", { id: "t1", index: 4 }), "No such link");
});

test("task.pane", () => {
  const pane = { pane: "p1", terminal: "k1", label: "tab 1 · pi" };
  const v = applied("task.pane", { id: "t1", index: 1, pane });
  assert.deepEqual(task(v, "t1").links[1].pane, pane);
  const state = { "tasks.v1": v };
  assert.equal(task(send("task.pane", { id: "t1", index: 1, pane: null }, state).value, "t1").links[1].pane, null);
});

test("task.delete", () => {
  assert.deepEqual(ids(applied("task.delete", { id: "t2" })), ["t1", "t3"]);
});

test("task.icon", () => {
  assert.deepEqual(task(applied("task.icon", { id: "t1", icon: { text: "B", color: "ansi4" } }), "t1").icon, { text: "B", color: "ansi4" });
  assert.deepEqual(task(applied("task.icon", { id: "t1", icon: { text: "🚀" } }), "t1").icon, { text: "🚀", color: null });
  assert.equal(task(applied("task.icon", { id: "t1", icon: { text: "", color: null } }), "t1").icon, null);
  assert.equal(task(applied("task.icon", { id: "t1", icon: null }), "t1").icon, null);
});

test("space.pin", () => {
  assert.deepEqual(applied("space.pin", { id: "w3" }), { order: ["w2", "w3"], after: { w2: "w1", w3: null } });
  const state = { "space.pins": { order: [], after: {} } };
  assert.deepEqual(send("space.pin", { id: "w2" }, state).value, { order: ["w2"], after: { w2: "w1" } });
  assert.deepEqual(send("space.pin", { id: "w1" }, state).value, { order: ["w1"], after: { w1: null } });
  // A pinned space above is skipped: with w1 pinned, w2 has no unpinned neighbour to return under.
  assert.deepEqual(send("space.pin", { id: "w2" }, { "space.pins": { order: ["w1"], after: {} } }).value, { order: ["w1", "w2"], after: { w2: null } });
  assert.deepEqual(applied("space.pin", { id: "w2" }), STATE["space.pins"]);
});

test("space.unpin", () => {
  assert.deepEqual(applied("space.unpin", { id: "w2" }), { order: [], after: { w2: "w1" } });
});

test("a space.pins base may be the revision the desktop's cleanup leaves", () => {
  const unpin = send("space.unpin", { id: "w1" }, { "space.pins": { order: ["w1"], after: { w1: null } } });
  assert.deepEqual(unpin.value, { order: [], after: { w1: null } });
  assert.equal(unpin.reply.revision, revision({ order: [], after: {} }));

  // ordered() of purrterm-spaces: drops the `after` of each space not pinned and open.
  const cleanup = (v) => {
    const after = { ...v.after };
    for (const id of Object.keys(after)) if (!v.order.includes(id) || !SPACES.some((s) => s.id === id)) delete after[id];
    return { ...v, after };
  };
  const cleaned = cleanup(unpin.value);
  assert.deepEqual(cleaned, { order: [], after: {} });

  const pin = (value) => handle("r2", JSON.stringify({ id: "r2", op: "space.pin", base: unpin.reply.revision, args: { id: "w2" } }), () => value, LIVE);
  const after = revision({ order: ["w2"], after: { w2: "w1" } });
  let r = pin(cleaned);
  assert.equal(r.reply.ok, true, r.reply.error);
  assert.deepEqual(r.value, { order: ["w2"], after: { w2: "w1" } });
  assert.equal(r.reply.revision, after);
  r = pin(unpin.value);
  assert.equal(r.reply.ok, true, r.reply.error);
  assert.deepEqual(r.value, { order: ["w2"], after: { w1: null, w2: "w1" } });
  assert.equal(r.reply.revision, after);

  r = pin({ order: ["w3"], after: {} });
  assert.equal(r.reply.conflict, true);
  assert.equal(r.key, undefined);

  const gone = send("space.unpin", { id: "w1" }, { "space.pins": { order: ["w9", "w1"], after: { w9: null, w1: null } } });
  assert.equal(gone.reply.revision, revision({ order: ["w9"], after: {} }));
});

test("space.reorder", () => {
  const state = { "space.pins": { order: ["w1", "w2", "w3"], after: {} } };
  assert.deepEqual(send("space.reorder", { id: "w3", onto: "w1" }, state).value.order, ["w3", "w1", "w2"]);
  assert.deepEqual(send("space.reorder", { id: "w1", onto: "w3" }, state).value.order, ["w2", "w3", "w1"]);
  assert.equal(refused("space.reorder", { id: "w1", onto: "w2" }), "The space is not pinned");
});

test("space.icon", () => {
  const v = applied("space.icon", { id: "w3", icon: { text: "L", color: "red" } });
  assert.deepEqual(v, { w3: { text: "L", color: "red", machine: "spark" } });
  assert.deepEqual(send("space.icon", { id: "w3", icon: null }, { "space.icons": v }).value, {});
  assert.deepEqual(send("space.icon", { id: "w3", icon: { text: "", color: "" } }, { "space.icons": v }).value, {});
});

test("launcher.icon", () => {
  const v = applied("launcher.icon", { key: "f/a", icon: { text: "D", color: "blue" } });
  assert.deepEqual(v, { "f/a": { text: "D", color: "blue" } });
  assert.deepEqual(send("launcher.icon", { key: "f/a", icon: null }, { "launcher.icons": v }).value, {});
  assert.deepEqual(send("launcher.icon", { key: "f/a", icon: { text: "", color: "" } }, { "launcher.icons": v }).value, {});
  assert.equal(refused("launcher.icon", { icon: { text: "D" } }), "The key is not a string");
});

test("launcher.pin", () => {
  assert.deepEqual(applied("launcher.pin", { key: "f/b" }), ["f/a", "f/b"]);
  assert.deepEqual(applied("launcher.pin", { key: "f/a" }), ["f/a"]);
});

test("launcher.pin refuses a key that is not a string", () => {
  // A missing key would put a hole in the list, and the reply's revision would not match the list the desktop stores.
  for (const args of [{}, { key: null }, { key: 7 }]) assert.equal(refused("launcher.pin", args), "The key is not a string", JSON.stringify(args));
});

test("launcher.unpin", () => {
  assert.deepEqual(applied("launcher.unpin", { key: "f/a" }), []);
});

test("pane.hide", () => {
  const v = applied("pane.hide", { terminal: "k1", space: "w1", tab: "tb1", name: "pi", cwd: "/src" });
  assert.deepEqual(v, [{ terminal: "k1", space: "w1", tab: "tb1", name: "pi", title: null, program: null, app: null, cwd: "/src", hidden_at: 1000 }]);
  assert.equal(send("pane.hide", { terminal: "k2" }, { "panes.hidden": { bad: true } }).value.length, 1);
});

test("pane.show", () => {
  assert.deepEqual(applied("pane.show", { terminal: "k1" }), []);
});

test("agents.order", () => {
  // The desktop reads agents.order.v2; the former agents.order would leave its pane order as it was.
  assert.equal(send("agents.order", { mode: "custom", keys: [] }).key, "agents.order.v2");
  assert.deepEqual(applied("agents.order", { mode: "custom", keys: ["a", 1, "b"] }), { mode: "custom", keys: ["a", "b"] });
  assert.deepEqual(applied("agents.order", { mode: "other", keys: null }), { mode: "state", keys: [] });
});
