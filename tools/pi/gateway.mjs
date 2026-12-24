// Model gateway for implementer sessions.
//
// The agent container has no route to the internet. Its only peer is this
// process, which
//   - forwards one API path of one provider, for one model;
//   - adds the credential, so the agent never sees it;
//   - rejects requests that would let the provider fetch outside material
//     (server-side web search, remote files, remote tool servers);
//   - records every request and response where the agent cannot write.
//
// Record format:
//   requests.jsonl       one line per call; message, input and tool items are
//                        replaced by {"$ref": "<sha256>"}
//   blobs.jsonl          {"sha256": ..., "value": ...}, each item stored once
//   responses/NNNN.body  response body as received

import { createHash } from "node:crypto";
import { appendFileSync, createWriteStream, mkdirSync, readFileSync } from "node:fs";
import http from "node:http";
import https from "node:https";
import * as zlib from "node:zlib";

const env = (name) => {
  const value = process.env[name];
  if (!value) throw new Error(`${name} is not set`);
  return value;
};

const PROVIDER = env("GW_PROVIDER");
const MODEL = env("GW_MODEL");
const LOG = env("GW_LOG");
const SECRET = readFileSync(env("GW_SECRET_FILE"), "utf8").trim();
const MAX_REQUESTS = Number(env("GW_MAX_REQUESTS"));
const UPSTREAM_OVERRIDE = process.env.GW_TEST_UPSTREAM; // tests only

const PROVIDERS = {
  anthropic: {
    path: "/v1/messages",
    upstream: "https://api.anthropic.com/v1/messages",
    credentials: () => ({ "x-api-key": SECRET }),
  },
  openai: {
    path: "/v1/responses",
    upstream: "https://api.openai.com/v1/responses",
    credentials: () => ({ authorization: `Bearer ${SECRET}` }),
  },
  "openai-codex": {
    path: "/codex/responses",
    upstream: "https://chatgpt.com/backend-api/codex/responses",
    credentials: () => {
      const login = JSON.parse(SECRET)["openai-codex"];
      return { authorization: `Bearer ${login.access}`, "chatgpt-account-id": login.accountId };
    },
  },
};

const provider = PROVIDERS[PROVIDER];
if (!provider) throw new Error(`unknown provider: ${PROVIDER}`);
const upstream = new URL(UPSTREAM_OVERRIDE || provider.upstream);
const credentials = provider.credentials();

mkdirSync(`${LOG}/responses`, { recursive: true });

const seen = new Set();
const store = (value) => {
  const text = JSON.stringify(value);
  const sha256 = createHash("sha256").update(text).digest("hex");
  if (!seen.has(sha256)) {
    seen.add(sha256);
    appendFileSync(`${LOG}/blobs.jsonl`, `{"sha256":"${sha256}","value":${text}}\n`);
  }
  return { $ref: sha256 };
};
const compact = (body) => {
  const out = { ...body };
  for (const key of ["system", "messages", "input", "tools"])
    if (Array.isArray(out[key])) out[key] = out[key].map(store);
  if (typeof out.instructions === "string") out.instructions = store(out.instructions);
  return out;
};
const record = (entry) =>
  appendFileSync(`${LOG}/requests.jsonl`, `${JSON.stringify({ time: new Date().toISOString(), ...entry })}\n`);

// Keys that make the provider use state or services this log cannot show.
const HIDDEN_STATE = ["mcp_servers", "container", "previous_response_id", "conversation", "prompt", "background"];
const LOCAL_TOOL_TYPES = new Set([undefined, "custom", "function"]);

function violation(body) {
  if (body === null || typeof body !== "object" || Array.isArray(body)) return "body is not an object";
  if (body.model !== MODEL) return `model ${JSON.stringify(body.model)} is not the session model`;
  if (body.store === true) return "store must be false";
  for (const key of HIDDEN_STATE) if (body[key]) return `field ${key} is not allowed`;
  return walk(body);
}
function walk(node) {
  if (node === null || typeof node !== "object") return undefined;
  if (Array.isArray(node)) {
    for (const item of node) {
      const found = walk(item);
      if (found) return found;
    }
    return undefined;
  }
  // Arguments the model already produced for a local tool are plain data.
  if (node.type === "tool_use") return undefined;
  if (node.type === "url" || node.type === "file" || node.type === "item_reference") return `${node.type} source is not allowed`;
  for (const [key, value] of Object.entries(node)) {
    if (/^(file_id|file_url)$/.test(key) && value) return `${key} is not allowed`;
    if (key === "image_url" && typeof value === "string" && !value.startsWith("data:")) return "remote image is not allowed";
    // Tool schemas may use any property name, so check the tool type only.
    if (key === "tools" && Array.isArray(value)) {
      const bad = value.find((tool) => !LOCAL_TOOL_TYPES.has(tool?.type));
      if (bad) return `server-side tool ${JSON.stringify(bad.type)} is not allowed`;
      continue;
    }
    if (key === "tool" && value && !LOCAL_TOOL_TYPES.has(value.type)) return `tool ${JSON.stringify(value.type)} is not allowed`;
    const found = walk(value);
    if (found) return found;
  }
  return undefined;
}

const decode = (buffer, encoding) => {
  if (!encoding || encoding === "identity") return buffer;
  if (encoding === "zstd") return zlib.zstdDecompressSync(buffer);
  if (encoding === "gzip") return zlib.gunzipSync(buffer);
  throw new Error(`unsupported content-encoding ${encoding}`);
};

const DROP_HEADERS = new Set([
  "host", "connection", "content-length", "content-encoding", "accept-encoding",
  "transfer-encoding", "x-api-key", "authorization", "chatgpt-account-id", "cookie",
]);

let count = 0;

const server = http.createServer(async (req, res) => {
  const n = ++count;
  const refuse = (status, reason) => {
    record({ n, refused: reason, method: req.method, url: req.url });
    res.writeHead(status, { "content-type": "application/json" });
    res.end(JSON.stringify({ type: "error", error: { type: "invalid_request_error", message: `gateway: ${reason}` } }));
  };
  try {
    const url = new URL(req.url, "http://gateway");
    if (req.method !== "POST" || url.pathname !== provider.path) return refuse(403, "path is not allowed");
    if (n > MAX_REQUESTS) return refuse(403, "request limit reached");

    const chunks = [];
    for await (const chunk of req) chunks.push(chunk);
    let body;
    try {
      body = JSON.parse(decode(Buffer.concat(chunks), req.headers["content-encoding"]).toString("utf8"));
    } catch (error) {
      return refuse(400, `unreadable body: ${error.message}`);
    }
    const reason = violation(body);
    if (reason) {
      record({ n, rejected_body: compact(body) });
      return refuse(403, reason);
    }

    const headers = {};
    for (const [key, value] of Object.entries(req.headers)) if (!DROP_HEADERS.has(key)) headers[key] = value;
    // Send exactly what was checked and recorded.
    const payload = Buffer.from(JSON.stringify(body));
    record({ n, url: req.url, headers, body: compact(body) });

    const target = new URL(upstream);
    target.search = url.search;
    const client = target.protocol === "http:" ? http : https;
    const out = client.request(
      target,
      { method: "POST", headers: { ...headers, ...credentials, "accept-encoding": "identity", "content-length": payload.length } },
      (answer) => {
        const file = createWriteStream(`${LOG}/responses/${String(n).padStart(4, "0")}.body`);
        const hash = createHash("sha256");
        const replyHeaders = { ...answer.headers };
        for (const key of ["connection", "transfer-encoding", "set-cookie"]) delete replyHeaders[key];
        res.writeHead(answer.statusCode, replyHeaders);
        answer.on("data", (chunk) => {
          file.write(chunk);
          hash.update(chunk);
          res.write(chunk);
        });
        const finish = (complete) => {
          file.end();
          record({ n, status: answer.statusCode, complete, response_sha256: hash.digest("hex") });
          res.end();
        };
        answer.once("end", () => finish(true));
        answer.once("error", () => finish(false));
      },
    );
    out.on("error", (error) => {
      record({ n, upstream_error: error.message });
      if (!res.headersSent) res.writeHead(502, { "content-type": "application/json" });
      res.end(JSON.stringify({ type: "error", error: { type: "api_error", message: "gateway: upstream error" } }));
    });
    res.on("close", () => {
      if (!res.writableEnded) out.destroy();
    });
    out.end(payload);
  } catch (error) {
    if (!res.headersSent) refuse(500, error.message);
    else res.end();
  }
});

server.requestTimeout = 0;
server.listen(8080, "0.0.0.0", () => console.log("gateway ready"));
process.on("SIGTERM", () => server.close(() => process.exit(0)));
