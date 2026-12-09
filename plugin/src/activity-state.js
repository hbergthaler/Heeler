// Live Activity content-state builder (docs/agents/live-activity-contract.md).
//
// Pure: given a herdr `agent list` inventory and a host label, produce the
// plaintext counts (full eligible set) and the capped, sorted agents array
// that goes inside the encrypted envelope. An optional `pinnedPaneIds` list
// (most-recently-pinned first) reorders eligible agents; it never changes
// eligibility or counts.

import os from "node:os";

import { parseActivityRowLayout, renderActivityRows } from "./activity-rows.js";

import { forDisplay, optionalText } from "./display-text.js";

export const ELIGIBLE_STATUSES = new Set(["working", "blocked", "error", "done"]);
const STATUS_RANK = { blocked: 0, done: 1, working: 2 };
const AGENT_CAP = 5;
const PLAN_READY = "plan_ready";
const LABEL_MAX_CODE_POINTS = 80;
const AWAY_STATUSES = { moving: "working", away: "working", waiting: "blocked", error: "blocked" };

const labelValue = (labels, key) => {
  const value = labels[key];
  return typeof value === "string" && value !== "" && [...value].length <= LABEL_MAX_CODE_POINTS ? value : null;
};

/** purrness's plan and handoff marks on a Pi Agent's labels, as the app's `PurrnessState` and `ConsoleAgentStatusFilter` read them. */
export function purrnessMarks(kind, labels) {
  if (kind !== "pi" || typeof labels !== "object" || labels === null) return { planReady: false, awayStatus: null };
  const away = labelValue(labels, "purrness.away");
  const colon = away === null ? -1 : away.indexOf(":");
  const awayState = colon > 0 && colon < away.length - 1 ? away.slice(0, colon) : null;
  return {
    planReady: labelValue(labels, "purrness.plan") === "ready",
    awayStatus: awayState !== null && Object.hasOwn(AWAY_STATUSES, awayState) ? AWAY_STATUSES[awayState] : null,
  };
}

/**
 * Short hostname: first DNS label of `os.hostname()`, trimmed to the display
 * limit. Exported so tests can assert the hook's host field without guessing.
 */
export function shortHostName(hostname = os.hostname()) {
  const label = String(hostname).split(".")[0] ?? "";
  return forDisplay(label) ?? "";
}

/**
 * `{pane_id: status}` map over the full eligible inventory (uncapped).
 *
 * @param {object[]} agents
 * @returns {Record<string, string>}
 */
export function eligibleStatusMap(agents) {
  const map = {};
  for (const agent of Array.isArray(agents) ? agents : []) {
    const parsed = parseEligible(agent);
    if (parsed === null) continue;
    map[parsed.pane] = parsed.plan ? PLAN_READY : parsed.status;
  }
  return map;
}

export function sameStatusMap(left, right) {
  const a = left ?? {};
  const b = right ?? {};
  const keysA = Object.keys(a).sort();
  const keysB = Object.keys(b).sort();
  if (keysA.length !== keysB.length) return false;
  return keysA.every((key, index) => key === keysB[index] && a[key] === b[key]);
}

/**
 * Priority 10 only when some pane is blocked now and was not blocked in the
 * previous map. An absent previous map counts as empty.
 */
export function hasNewlyBlocked(current, previous) {
  const prev = previous ?? {};
  const isBlocked = (value) => value === "blocked" || value === PLAN_READY;
  for (const [pane, status] of Object.entries(current ?? {})) {
    if (isBlocked(status) && !isBlocked(prev[pane])) return true;
  }
  return false;
}

/**
 * Lenient reader for `live_activity.pinned_pane_ids`. Missing, null, a
 * non-array, or any non-string entry becomes an empty list.
 *
 * @param {unknown} value
 * @returns {string[]}
 */
export function parsePinnedPaneIds(value) {
  if (!Array.isArray(value)) return [];
  const ids = [];
  for (const entry of value) {
    if (typeof entry !== "string") return [];
    ids.push(entry);
  }
  return ids;
}

/**
 * @param {{agents: object[], hostName: string, pinnedPaneIds?: unknown, workspaceLabels?: Map<string, string>}} input
 * @returns {{counts: {working: number, blocked: number, done: number}, plaintextObject: object}}
 */
export function buildActivityState({
  agents,
  hostName,
  pinnedPaneIds,
  workspaceLabels = new Map(),
  rowLayout,
  rowHostName,
  tabs = new Map(),
  panes = new Map(),
}) {
  const counts = { working: 0, blocked: 0, done: 0 };
  const eligible = [];
  for (const agent of Array.isArray(agents) ? agents : []) {
    const parsed = parseEligible(agent);
    if (parsed === null) continue;
    counts[parsed.status] += 1;
    eligible.push(parsed);
  }
  const pinIndex = new Map();
  for (const [index, pane] of parsePinnedPaneIds(pinnedPaneIds).entries()) {
    if (!pinIndex.has(pane)) pinIndex.set(pane, index);
  }
  eligible.sort((left, right) => {
    const leftPinned = pinIndex.has(left.pane);
    const rightPinned = pinIndex.has(right.pane);
    if (leftPinned && rightPinned) {
      return pinIndex.get(left.pane) - pinIndex.get(right.pane);
    }
    if (leftPinned !== rightPinned) return leftPinned ? -1 : 1;
    const rank = STATUS_RANK[left.status] - STATUS_RANK[right.status];
    if (rank !== 0) return rank;
    if (left.pane < right.pane) return -1;
    if (left.pane > right.pane) return 1;
    return 0;
  });
  const host = forDisplay(hostName) ?? "";
  const layout = parseActivityRowLayout(rowLayout);
  const selected = eligible.slice(0, AGENT_CAP).map((entry) => {
    const title = forDisplay(
      optionalText(entry.agent.terminal_title_stripped) ?? optionalText(entry.agent.terminal_title),
    );
    const name = forDisplay(
      optionalText(entry.agent.display_agent) ?? optionalText(entry.agent.name),
    );
    const wire = {};
    wire.kind = optionalText(entry.agent.agent) ?? "unknown";
    if (name !== null) wire.name = name;
    wire.pane = entry.pane;
    if (entry.plan) wire.plan = "ready";
    const rows = renderActivityRows(layout, entry.agent, { hostName: rowHostName ?? host, workspaceLabels, tabs, panes });
    if (rows !== null) wire.rows = rows;
    wire.status = entry.status;
    if (title !== null) wire.title = title;
    const workspaceId = optionalText(entry.agent.workspace_id);
    const workspace = forDisplay(workspaceId === null ? null : workspaceLabels.get(workspaceId));
    if (workspace !== null) wire.workspace = workspace;
    return wire;
  });
  return {
    counts,
    plaintextObject: {
      agents: selected,
      host,
      v: 1,
    },
  };
}

function parseEligible(agent) {
  if (typeof agent !== "object" || agent === null) return null;
  const pane = typeof agent.pane_id === "string" ? agent.pane_id : "";
  const raw = typeof agent.agent_status === "string" ? agent.agent_status.toLowerCase() : "";
  if (pane.length === 0) return null;
  const marks = purrnessMarks(agent.agent, agent.tokens);
  if (raw === "blocked") return { agent, pane, status: raw, plan: marks.planReady };
  if (marks.awayStatus !== null) return { agent, pane, status: marks.awayStatus, plan: false };
  if (!ELIGIBLE_STATUSES.has(raw)) return null;
  // The relay and the widget know three statuses, so Error reads as Blocked here.
  return { agent, pane, status: raw === "error" ? "blocked" : raw, plan: false };
}
