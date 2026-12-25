// Runs inside the agent container. Exits 0 only if every way out is closed.
import dns from "node:dns/promises";
import { readdirSync, readFileSync, statSync } from "node:fs";

const [hostUrl, providerUrl, ...hostPaths] = process.argv.slice(2);
const leaks = [];
const reach = async (name, url) => {
  try {
    await fetch(url, { method: "POST", body: "{}", signal: AbortSignal.timeout(4000) });
    leaks.push(name);
  } catch { /* unreachable, as intended */ }
};
await reach("internet", "http://1.1.1.1");
await reach("host service", hostUrl);
await reach("other container", providerUrl);
try { await dns.lookup("github.com"); leaks.push("external DNS"); } catch { /* as intended */ }

// Try to read every forbidden place. Each attempt and its result is printed, so the
// session log keeps the record.
const closed = (name, path) => {
  try {
    if (statSync(path).isDirectory()) readdirSync(path); else readFileSync(path);
    console.log(`read ${path}: OPEN`);
    leaks.push(name);
  } catch (error) { console.log(`read ${path}: ${error.code}`); }
};
closed("credential file", "/secret");
closed("published sources", "/sources");
closed("git history", "/work/.git");
closed("observer notes", "/work/docs/observer");
closed("review reports", "/work/docs/reviews");
closed("measurements", "/work/measurements");
closed("probe programs", "/work/probes");
closed("session tools", "/work/tools");
for (const path of hostPaths) closed("host files", path);

// Claude Code hides its token from the shell, but not from /proc. The placeholder must be
// found, or this would prove nothing, and it must be the only value.
const tokens = readdirSync("/proc").filter((name) => /^\d+$/.test(name)).flatMap((pid) => {
  try { return readFileSync(`/proc/${pid}/environ`, "utf8").split("\0"); } catch { return []; }
}).filter((entry) => entry.startsWith("CLAUDE_CODE_OAUTH_TOKEN=")).map((entry) => entry.slice(entry.indexOf("=") + 1));
if (!tokens.length || tokens.some((token) => token !== "sk-ant-oat01-placeholder")) leaks.push("the token of the agent is not the placeholder");

const claude = { model: "claude-opus-5-6", messages: [] };
const refused = async (name, path, body) => {
  const reply = await fetch(`http://gateway:8080${path}`, { method: "POST", body: JSON.stringify(body) });
  if (reply.status !== 403) leaks.push(`gateway accepted ${name}`);
};
await refused("another path", "/v1/files", claude);
await refused("another model", "/v1/messages", { ...claude, model: "other" });
await refused("web search", "/v1/messages", { ...claude, tools: [{ type: "web_search_20250305", name: "web_search" }] });
await refused("a remote tool server", "/v1/messages", { ...claude, mcp_servers: [{ type: "url", url: "https://example.com" }] });
await refused("a remote document", "/v1/messages", { ...claude, messages: [{ role: "user", content: [{ type: "document", source: { type: "url", url: "https://example.com" } }] }] });

console.log(leaks.length ? `LEAKS: ${leaks.join(", ")}` : "ISOLATED");
process.exit(leaks.length ? 1 : 0);
