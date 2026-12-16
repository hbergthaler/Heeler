# heeler-bridge

A zero-size Herdr desktop app mod that applies Heeler's changes to the app's
shared state (`~/.config/herdr-app/shared.json`). Heeler writes a request into
`~/.local/state/heeler-bridge/inbox/`; the mod checks it against the current
value, applies it with copies of the desktop's own task and pin helpers, and
writes a reply beside it.

- `main.js`: the mod. It watches the inbox (with a 2 s timer as fallback).
- `ops.js`: the pure part, loaded by the app and by Node: revisions, the inbox
  listing and every operation.
- `ops.test.js`: its tests.

## Files

- Request `<id>.json`: `{ id, op, base, args }`; `id` matches the file name
  (`[A-Za-z0-9-]+`).
- Reply `<id>.reply.json`: `{ id, ok: true, revision }`, or
  `{ id, ok: false, error, conflict }`. `conflict` is true when `base` no
  longer matches the key, so nothing was applied.

`base` and `revision` are `HerdrAppShared.revisions`' hash of the op's key
(`Sources/Heeler/Spaces/HerdrAppShared.swift`): the lowercase SHA-256 hex of the
value's canonical JSON, an absent key hashing as `null`. For `space.pins` the
mod also takes as `base`, and answers with, the revision of the value without
the `after` entries of spaces that are not pinned and open, because the
desktop's sidebar drops those by itself once an unpinned space is back in its
place. Heeler removes the request first, then the reply.

## Operations

| op | key | args |
| --- | --- | --- |
| `task.upsert` | `tasks.v1` | `{ ids, newIds, markdown, space, section }` |
| `task.tick` | `tasks.v1` | `{ id, index, done }` |
| `task.done` | `tasks.v1` | `{ id, done }` |
| `task.move` | `tasks.v1` | `{ id, section }` |
| `task.reorder` | `tasks.v1` | `{ id, onto }` |
| `task.link` | `tasks.v1` | `{ id, space }` |
| `task.unlink` | `tasks.v1` | `{ id, index }` |
| `task.pane` | `tasks.v1` | `{ id, index, pane }` |
| `task.delete` | `tasks.v1` | `{ id }` |
| `task.icon` | `tasks.v1` | `{ id, icon }` |
| `space.pin` | `space.pins` | `{ id }` |
| `space.unpin` | `space.pins` | `{ id }` |
| `space.reorder` | `space.pins` | `{ id, onto }` |
| `space.icon` | `space.icons` | `{ id, icon }` |
| `launcher.icon` | `launcher.icons` | `{ key, icon }` |
| `launcher.pin` | `launcher.pins` | `{ key }` |
| `launcher.unpin` | `launcher.pins` | `{ key }` |
| `pane.hide` | `panes.hidden` | `{ terminal, space, tab, name, title, program, app, cwd }` |
| `pane.show` | `panes.hidden` | `{ terminal }` |
| `agents.order` | `agents.order.v2` | `{ mode, keys }` |

`task.upsert`'s markdown is the desktop's nvim task file: a `# Title` block per
task in `ids`, then any new tasks. It holds only open subtasks; the done ones
keep their places, as on the desktop.
`newIds` holds Heeler's ids for the new tasks, in order. The mod keeps each one
that is a string and that no task has yet, and gives the task an id of its own
otherwise, so the changes Heeler queued after this one find the new tasks under
those ids. The mod refuses an id in `ids` that the task list does not have
(error `No such task`), and a task in `ids` that is open in nvim on the desktop,
or saved there and not imported yet, so listed in the shared `tasks.drafts.v1`
(error `The task is open in nvim on the desktop`): the desktop's import of that
draft would write the old text back over the edit. Both refusals reply with
`ok: false` and `conflict: false`, so they are errors of the request, not a
stale `base`.

`launcher.icon` sets a project folder's icon (key `f/…`); a layout's icon is
written into its layout file.

The pane order goes to `agents.order.v2`, the key the desktop reads now.
Heeler still mirrors the former `agents.order`, so it does not send
`agents.order` yet.

## Install

The mod lives in the dotfiles repository, whose `herdr-app/` is the live
`~/.config/herdr-app`, so an edit loads at once:

1. Copy `main.js`, `ops.js` and `mod.json` to
   `~/Developer/dotfiles/herdr-app/mods/purrterm-heeler-bridge/`.
2. Add `!/mods/purrterm-heeler-bridge/` to `herdr-app/.gitignore`.
3. Add
   `{ "id": "heeler-bridge", "type": "block", "content": { "mod": "purrterm-heeler-bridge" }, "size": { "px": 0 } }`
   beside the zero-size `commits` block in the `work` column's never-hidden
   `status-row` of `herdr-app/layouts/purrterm.json`, and a row and section to
   `herdr-app/README.md`. A copy starts the first time its block shows, so in a
   sidebar hidden at launch the bridge would answer nothing.
4. Check: `python3 -B -m json.tool herdr-app/layouts/purrterm.json`,
   `herdr-app check ~/.config/herdr-app/mods/purrterm-heeler-bridge`, and
   `herdr-app status` with `"errors": []`.

## Test

```sh
node --test integrations/herdr-app/heeler-bridge/ops.test.js
```

The task file's cases are the shared
`plugin/test-vectors/herdr-app-task-markdown-v1.json`, which
`HerdrAppTaskMarkdownTests` reads too; `draftText` in `ops.js` exists for them.
