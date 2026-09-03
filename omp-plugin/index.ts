import { existsSync } from "node:fs";
import { basename } from "node:path";
import { createConnection } from "node:net";
import { hostname } from "node:os";
import type { ExtensionAPI, ExtensionContext } from "@oh-my-pi/pi-coding-agent";

type AgentStatus = "idle" | "running" | "attention" | "completed" | "removed";

type TokenCounts = {
	context: number;
	contextWindow: number;
	percent: number;
	input: number;
	output: number;
};

type LiveState = {
	id: string;
	status: AgentStatus;
	state: string;
	prompt: string;
	tool: string;
	recentTools: string[];
	tokens: TokenCounts;
};

const SOCKET_PATH =
	process.env.OMP_AGENT_STATUS_SOCKET ??
	`${process.env.XDG_STATE_HOME ?? `${process.env.HOME}/.local/state`}/omarchy-omp.sock`;
const CONNECT_TIMEOUT_MS = 200;
const MAX_PROMPT_LENGTH = 500;

function truncate(text: unknown, limit = MAX_PROMPT_LENGTH): string {
	const normalized = String(text ?? "").replace(/\s+/g, " ").trim();
	return normalized.length > limit ? `${normalized.slice(0, limit - 1)}…` : normalized;
}

function numeric(value: unknown): number {
	const parsed = Number(value ?? 0);
	return Number.isFinite(parsed) && parsed > 0 ? Math.round(parsed) : 0;
}

function messageUsage(message: unknown): { input: number; output: number } {
	if (!message || typeof message !== "object") return { input: 0, output: 0 };
	const usage = (message as Record<string, unknown>).usage;
	if (!usage || typeof usage !== "object") return { input: 0, output: 0 };
	const values = usage as Record<string, unknown>;
	return {
		input: numeric(values.input ?? values.inputTokens ?? values.promptTokens),
		output: numeric(values.output ?? values.outputTokens ?? values.completionTokens),
	};
}

async function publish(event: Record<string, unknown>): Promise<void> {
	if (!existsSync(SOCKET_PATH)) return;

	await new Promise<void>(resolve => {
		let settled = false;
		const finish = () => {
			if (settled) return;
			settled = true;
			clearTimeout(timeout);
			resolve();
		};
		const socket = createConnection({ path: SOCKET_PATH });
		const timeout = setTimeout(() => {
			socket.destroy();
			finish();
		}, CONNECT_TIMEOUT_MS);
		socket.once("connect", () => socket.end(`${JSON.stringify(event)}\n`));
		socket.once("close", finish);
		socket.once("error", finish);
	});
}

export default function ompAgentStatus(pi: ExtensionAPI): void {
	pi.setLabel("Omarchy OMP Agent Status");

	let live: LiveState | undefined;

	function sessionId(ctx: ExtensionContext): string {
		return ctx.sessionManager.getSessionId() || `${hostname()}-${process.pid}`;
	}

	function ensureState(ctx: ExtensionContext): LiveState {
		const id = sessionId(ctx);
		if (!live || live.id !== id) {
			live = {
				id,
				status: "idle",
				state: "Idle",
				prompt: "",
				tool: "",
				recentTools: [],
				tokens: { context: 0, contextWindow: 0, percent: 0, input: 0, output: 0 },
			};
		}
		return live;
	}

	function refreshContextTokens(ctx: ExtensionContext, state: LiveState): void {
		const usage = ctx.getContextUsage();
		if (!usage) return;
		state.tokens.context = numeric(usage.tokens);
		state.tokens.contextWindow = numeric(usage.contextWindow);
		state.tokens.percent = numeric(usage.percent);
	}

	async function emit(ctx: ExtensionContext, status?: AgentStatus, stateText?: string): Promise<void> {
		const state = ensureState(ctx);
		if (status) state.status = status;
		if (stateText !== undefined) state.state = stateText;
		refreshContextTokens(ctx, state);

		await publish({
			kind: "agent",
			agent: {
				id: state.id,
				provider: "omp",
				name: pi.getSessionName() || `${basename(ctx.cwd) || "OMP"} · ${state.id.slice(0, 8)}`,
				status: state.status,
				state: state.state,
				prompt: state.prompt,
				tool: state.tool,
				recentTools: state.recentTools,
				tokens: state.tokens,
				cwd: ctx.cwd,
				pid: process.pid,
				host: hostname(),
				updatedAt: Date.now(),
			},
		});
	}

	pi.on("session_start", async (_event, ctx) => {
		await emit(ctx, "idle", "Idle");
		ctx.setInterval(() => emit(ctx), 10_000);
	});

	pi.on("session_before_switch", async () => {
		if (live) await publish({ kind: "agent", agent: { id: live.id, status: "removed" } });
		live = undefined;
	});

	pi.on("session_switch", async (_event, ctx) => {
		live = undefined;
		await emit(ctx, "idle", "Idle");
	});

	pi.on("input", async (event, ctx) => {
		const state = ensureState(ctx);
		state.prompt = truncate(event.text);
		state.tool = "";
		await emit(ctx, "running", "Starting");
	});

	pi.on("before_agent_start", async (event, ctx) => {
		const state = ensureState(ctx);
		state.prompt = truncate(event.prompt) || state.prompt;
		await emit(ctx, "running", "Thinking");
	});

	pi.on("agent_start", async (_event, ctx) => emit(ctx, "running", "Thinking"));
	pi.on("turn_start", async (_event, ctx) => emit(ctx, "running", "Thinking"));

	pi.on("tool_execution_start", async (event, ctx) => {
		const state = ensureState(ctx);
		state.tool = event.toolName;
		state.recentTools = [event.toolName, ...state.recentTools.filter(tool => tool !== event.toolName)].slice(0, 4);
		const waiting = event.toolName === "ask";
		await emit(ctx, waiting ? "attention" : "running", waiting ? "Waiting for input" : `Using ${event.toolName}`);
	});

	pi.on("tool_execution_end", async (event, ctx) => {
		const state = ensureState(ctx);
		state.tool = "";
		await emit(ctx, "running", event.isError ? `${event.toolName} failed` : "Thinking");
	});

	pi.on("tool_approval_requested", async (event, ctx) => {
		const state = ensureState(ctx);
		state.tool = event.toolName;
		await emit(ctx, "attention", `Approve ${event.toolName}`);
	});

	pi.on("tool_approval_resolved", async (_event, ctx) => emit(ctx, "running", "Thinking"));

	pi.on("message_end", async (event, ctx) => {
		const state = ensureState(ctx);
		const usage = messageUsage(event.message);
		if (usage.input > 0) state.tokens.input = usage.input;
		if (usage.output > 0) state.tokens.output = usage.output;
		await emit(ctx);
	});

	pi.on("auto_retry_start", async (event, ctx) => {
		await emit(ctx, "running", `Retrying ${event.attempt}/${event.maxAttempts}`);
	});

	pi.on("auto_compaction_start", async (_event, ctx) => emit(ctx, "running", "Compacting context"));
	pi.on("agent_end", async (event, ctx) => {
		if (!event.willContinue) await emit(ctx, "completed", "Completed");
	});
	pi.on("session_stop", async (_event, ctx) => emit(ctx, "completed", "Completed"));

	pi.on("session_shutdown", async () => {
		if (live) await publish({ kind: "agent", agent: { id: live.id, status: "removed" } });
		live = undefined;
	});
}
