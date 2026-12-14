// Applies Heeler's changes to shared state: each `<id>.json` request in ~/.local/state/heeler-bridge/inbox/
// is checked against its key's revision, applied (ops.js) and answered with `<id>.reply.json`. Shown as a
// zero-size block beside `commits` in the `work` column's never-hidden `status-row` (layouts/purrterm.json):
// a copy starts the first time its block shows, so in a sidebar hidden at launch it would answer nothing.
// The protocol: README.md beside this file in the Heeler repository (integrations/herdr-app/heeler-bridge).
import { View, div } from "gpui-kit";
import { readdir } from "fs/promises";
import { home, exec, readTextFile, writeTextFile, watchFolder, shared, setShared, spaces, checking } from "herdr";
import { handle, inbox } from "./ops.js";

// The desktop's task id formula (purrterm-tasks's addTasks()).
const newId = (i) => Date.now().toString(36) + i.toString(36) + Math.random().toString(36).slice(2, 6);

export default class HeelerBridge extends View {
  init(_props, cx) {
    // Replies this copy could not write yet, by id: a later sweep writes them, and their request is not applied
    // again. An answered request needs no memory, as inbox() skips it while its reply is beside it.
    this.unwritten = new Map();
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
      const { requests } = inbox(names);
      for (const id of requests) {
        if (!this.unwritten.has(id)) {
          const text = await readTextFile(`${this.folder}/${id}.json`);
          if (text === null) continue;
          const { reply, key, value } = handle(id, text, shared, { spaces: spaces(), now: Date.now(), newId });
          if (key) setShared(key, value);
          this.unwritten.set(id, JSON.stringify(reply));
        }
        await writeTextFile(`${this.folder}/${id}.reply.json`, this.unwritten.get(id), null);
        this.unwritten.delete(id);
      }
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
