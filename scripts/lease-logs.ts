// Prints a lease's recent container logs (Bun: headers + self-signed TLS on
// the WebSocket, which Node's built-in client can't do).
//
//   bun scripts/lease-logs.ts <dseq> [tail=200]
//
// Needs AKASH_API_KEY or AKASH_API_KEY_FILE. Mints a 5-minute JWT scoped to
// logs only.
import { readFileSync } from "node:fs";

const API = "https://console-api.akash.network";
const [dseq, tail = "200"] = process.argv.slice(2);
if (!dseq) throw new Error("usage: bun scripts/lease-logs.ts <dseq> [tail]");

const key = process.env.AKASH_API_KEY ?? readFileSync(process.env.AKASH_API_KEY_FILE ?? "", "utf8").trim();
const headers = { "x-api-key": key, "Content-Type": "application/json" };

const deployment = (await (await fetch(`${API}/v1/deployments/${dseq}`, { headers })).json()) as {
  data: { leases: { id: { provider: string; gseq: number; oseq: number } }[] };
};
const lease = deployment.data.leases[0];
if (!lease) throw new Error(`no lease on ${dseq}`);
const provider = (await (await fetch(`${API}/v1/providers/${lease.id.provider}`)).json()) as { hostUri: string };

const minted = (await (
  await fetch(`${API}/v1/create-jwt-token`, {
    method: "POST",
    headers,
    body: JSON.stringify({ data: { ttl: 300, leases: { access: "scoped", scope: ["logs"] } } })
  })
).json()) as { data: { token: string } };

const host = provider.hostUri.replace(/^https?:\/\//, "");
const url = `wss://${host}/lease/${dseq}/${lease.id.gseq}/${lease.id.oseq}/logs?follow=false&tail=${tail}`;
const ws = new WebSocket(url, {
  headers: { Authorization: `Bearer ${minted.data.token}` },
  tls: { rejectUnauthorized: false }
} as unknown as string[]);

ws.onmessage = event => {
  const line = JSON.parse(String(event.data)) as { name: string; message: string };
  console.log(`${line.name.replace(/^runner-[a-z0-9]+-/, "")} | ${line.message}`);
};
ws.onerror = event => console.error("websocket error", event);
const timer = setTimeout(() => ws.close(), 15_000);
ws.onclose = () => clearTimeout(timer);
