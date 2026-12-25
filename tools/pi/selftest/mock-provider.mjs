// Stand-in for the model APIs, used by selftest.sh only. The first reply asks for
// one bash call with the contents of /scenario; the next reply ends the session.
// A scenario that starts with "#answer-as NAME" is answered under another model name.
import { readFileSync } from "node:fs";
import http from "node:http";

http.createServer(async (req, res) => {
  let text = "";
  for await (const chunk of req) text += chunk;
  const body = JSON.parse(text);
  // Only the gateway knows the credential. A request with anything else is turned away.
  if (req.headers.authorization !== (body.messages ? "Bearer selftest-claude-credential" : "Bearer selftest-access-credential")) {
    res.writeHead(401, { "content-type": "application/json" });
    return res.end(JSON.stringify({ type: "error", error: { type: "authentication_error", message: "wrong credential" } }));
  }
  const items = body.messages ?? body.input;
  const done = /tool_result|call_output/.test(JSON.stringify(items));
  const scenario = readFileSync("/scenario", "utf8");
  const model = /^#answer-as (.+)/.exec(scenario)?.[1] ?? body.model;
  const args = JSON.stringify({ command: scenario });
  const send = (event) => res.write(`event: ${event.type}\ndata: ${JSON.stringify(event)}\n\n`);
  res.writeHead(200, { "content-type": "text/event-stream" });

  if (body.messages) {
    send({ type: "message_start", message: { id: "m", type: "message", role: "assistant", model, content: [], stop_reason: null, usage: { input_tokens: 1, output_tokens: 1 } } });
    if (done) {
      send({ type: "content_block_start", index: 0, content_block: { type: "text", text: "" } });
      send({ type: "content_block_delta", index: 0, delta: { type: "text_delta", text: "done" } });
    } else {
      send({ type: "content_block_start", index: 0, content_block: { type: "tool_use", id: "toolu_1", name: body.tools.find((tool) => /^bash$/i.test(tool.name)).name, input: {} } });
      send({ type: "content_block_delta", index: 0, delta: { type: "input_json_delta", partial_json: args } });
    }
    send({ type: "content_block_stop", index: 0 });
    send({ type: "message_delta", delta: { stop_reason: done ? "end_turn" : "tool_use" }, usage: { output_tokens: 2 } });
    send({ type: "message_stop" });
  } else {
    const item = done
      ? { type: "message", id: "msg_1", role: "assistant", status: "completed", content: [{ type: "output_text", text: "done", annotations: [] }] }
      : { type: "function_call", id: "fc_1", call_id: "c1", name: "bash", arguments: args, status: "completed" };
    send({ type: "response.created", response: { id: "r1" } });
    send({ type: "response.output_item.added", output_index: 0, item: done ? { ...item, content: [] } : { ...item, arguments: "" } });
    send({ type: "response.output_item.done", output_index: 0, item });
    send({ type: "response.completed", response: { id: "r1", model, status: "completed", output: [item], usage: { input_tokens: 1, output_tokens: 1, total_tokens: 2 } } });
  }
  res.end();
}).listen(9000, "0.0.0.0", () => console.log("mock ready"));
