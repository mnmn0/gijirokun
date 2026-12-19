#!/usr/bin/env node
// ぎじろくん ⇄ Codex SDK の橋渡し。
// 標準入力で JSON を 1 つ受け取り、標準出力へ 1 行 1 イベントの JSON を返す。
//   入力: { "prompt": string, "model"?: string, "outputSchema"?: object }
//   出力: { "type": "progress", "text": string }
//         { "type": "result", "text": string }
//         { "type": "error", "message": string }
import { Codex } from "@openai/codex-sdk";
import { mkdtemp, rm } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";

function emit(event) {
  process.stdout.write(JSON.stringify(event) + "\n");
}

async function readStdin() {
  const chunks = [];
  for await (const chunk of process.stdin) chunks.push(chunk);
  return Buffer.concat(chunks).toString("utf8");
}

async function main() {
  const request = JSON.parse(await readStdin());
  if (typeof request.prompt !== "string" || request.prompt.length === 0) {
    throw new Error("prompt が空です");
  }

  const abort = new AbortController();
  process.on("SIGTERM", () => abort.abort());
  process.on("SIGINT", () => abort.abort());

  // 要約にファイルは要らないので、空の作業フォルダを読み取り専用で渡す。
  const workdir = await mkdtemp(join(tmpdir(), "gijirokun-"));
  try {
    const codex = new Codex();
    const thread = codex.startThread({
      ...(request.model ? { model: request.model } : {}),
      sandboxMode: "read-only",
      approvalPolicy: "never",
      workingDirectory: workdir,
      skipGitRepoCheck: true,
      webSearchMode: "disabled",
    });

    emit({ type: "progress", text: "Codex に送信しました" });
    const { events } = await thread.runStreamed(request.prompt, {
      ...(request.outputSchema ? { outputSchema: request.outputSchema } : {}),
      signal: abort.signal,
    });

    let finalText = null;
    for await (const event of events) {
      if (event.type === "item.completed") {
        if (event.item.type === "agent_message") {
          finalText = event.item.text;
        } else if (event.item.type === "reasoning") {
          emit({ type: "progress", text: event.item.text });
        }
      } else if (event.type === "turn.failed") {
        throw new Error(event.error?.message ?? "Codex の処理が失敗しました");
      } else if (event.type === "error") {
        throw new Error(event.message);
      }
    }

    if (finalText === null) throw new Error("Codex から応答がありませんでした");
    emit({ type: "result", text: finalText });
  } finally {
    await rm(workdir, { recursive: true, force: true });
  }
}

main().catch((error) => {
  emit({ type: "error", message: String(error?.message ?? error) });
  process.exitCode = 1;
});
