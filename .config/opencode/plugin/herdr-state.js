// herdr-state: tells herdr which opencode session this process shows and whether it works.
//
// Writes $XDG_STATE_HOME/opencode-herdr/<pid>.json (default ~/.local/state/opencode-herdr/):
//   {pid, session, status, cwd, at}
// status is "busy", "retry", "blocked" (waiting for a permission answer) or "idle".
// herdr's freeze.sh (herdr-helm, mods/helm/bin/freeze.sh) reads it to resume the exact session
// with `opencode -s <id>` and to refuse a freeze or kill while the session works.
// install.sh links this file into ~/.config/opencode/plugin/. Files of dead pids are harmless:
// freeze.sh only reads the file of a live opencode process.
import { mkdirSync, writeFileSync, renameSync } from "node:fs";
import { join } from "node:path";
import { homedir } from "node:os";

const dir = join(process.env.XDG_STATE_HOME || join(homedir(), ".local", "state"), "opencode-herdr");
const file = join(dir, `${process.pid}.json`);

export const HerdrState = async ({ directory, client }) => {
  let session = null;
  let status = "idle";
  const pending = new Set();
  // Subagent sessions (the task tool) have a parent; the TUI's own session has none.
  const roots = new Map();
  const isRoot = async (id) => {
    if (roots.has(id)) return roots.get(id);
    let root = true;
    try {
      const r = await client.session.get({ path: { id } });
      root = !r?.data?.parentID;
    } catch {}
    roots.set(id, root);
    return root;
  };
  const save = () => {
    try {
      mkdirSync(dir, { recursive: true });
      const s = pending.size > 0 && status !== "idle" ? "blocked" : status;
      writeFileSync(`${file}.tmp`, JSON.stringify({ pid: process.pid, session, status: s, cwd: directory, at: Date.now() }));
      renameSync(`${file}.tmp`, file);
    } catch {}
  };
  save();
  return {
    event: async ({ event }) => {
      const p = event.properties || {};
      switch (event.type) {
        case "session.status": {
          const id = p.sessionID;
          if (!id || !(await isRoot(id))) return;
          // The session that last started work is the one the person looks at.
          if (p.status?.type === "busy" || session === null) session = id;
          if (id === session) status = p.status?.type || "idle";
          break;
        }
        case "session.idle":
          if (p.sessionID !== session) return;
          status = "idle";
          pending.clear();
          break;
        case "permission.updated":
        case "permission.asked":
        case "question.asked":
          if (p.id) pending.add(p.id);
          break;
        case "permission.replied":
        case "question.replied":
        case "question.rejected":
          pending.delete(p.permissionID || p.requestID || p.id);
          break;
        default:
          return;
      }
      save();
    },
  };
};
