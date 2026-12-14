// Applies Heeler's changes to shared state: each `<id>.json` request in ~/.local/state/heeler-bridge/inbox/
// is checked against its key's revision, applied (ops.js) and answered with `<id>.reply.json`. Shown as a
// zero-size block in layouts/purrterm.json, as purrterm-ship-inbox: a mod only runs while a layout shows it.
// The protocol: README.md beside this file in the Heeler repository (integrations/herdr-app/heeler-bridge).
import { View, div } from "gpui-kit";
import { readdir } from "fs/promises";
import { home, exec, readTextFile, writeTextFile, watchFolder, shared, setShared, spaces, checking } from "herdr";
import { handle, inbox } from "./ops.js";

// The desktop's task id formula (purrterm-tasks's addTasks()).
const newId = (i) => Date.now().toString(36) + i.toString(36) + Math.random().toString(36).slice(2, 6);

export default class HeelerBridge extends View {
  init(_props, cx) {
    // Ids answered by this copy: the phone removes the reply before the request, which must not be answered again.
    this.seen = new Set();
    this.busy = false;
    if (checking()) return;
    this.folder = `${home()}/.local/state/heeler-bridge/inbox`;
    cx.spawn(async () => {
      await exec("mkdir", ["-p", "-m", "700", this.folder]);
      for (;;) {
        await this.sweep();
        await watchFolder(this.folder);
      }
    });
    // An idle watch may be reclaimed.
    cx.timer.every(2000, () => this.sweep());
  }

  async sweep() {
    if (this.busy) return;
    this.busy = true;
    try {
      const names = await readdir(this.folder);
      const { requests, orphans } = inbox(names);
      for (const id of requests) {
        if (this.seen.has(id)) continue;
        const text = await readTextFile(`${this.folder}/${id}.json`);
        if (text === null) continue;
        const { reply, key, value } = handle(id, text, shared, { spaces: spaces(), now: Date.now(), newId });
        if (key) setShared(key, value);
        this.seen.add(id);
        await writeTextFile(`${this.folder}/${id}.reply.json`, JSON.stringify(reply), null);
      }
      const listed = new Set(names);
      for (const id of this.seen) if (!listed.has(`${id}.json`)) this.seen.delete(id);
      if (orphans.length) await exec("rm", ["-f", ...orphans.map((name) => `${this.folder}/${name}`)]);
    } catch (error) {
      console.log(`heeler-bridge: ${error}`);
    } finally {
      this.busy = false;
    }
  }

  render() {
    return div().size_0();
  }
}
