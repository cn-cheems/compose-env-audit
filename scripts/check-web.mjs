import { readFile } from "node:fs/promises";
import assert from "node:assert/strict";
import { engine } from "../web/engine.mjs";

const read = file => readFile("examples/replay/" + file, "utf8");
const bytes = process.argv[2]?.startsWith("https://")
  ? await (await fetch(process.argv[2])).arrayBuffer()
  : await readFile(process.argv[2] || "_build/wasm-gc/release/build/cmd/web/web.wasm");
const run = await engine(bytes);
const inputs = await read("inputs.json");
const fields = [await read("compose.yaml"), await read("policy.json"), "prod",
  inputs.replace('".env"', '"环境🌱.env"'), await read("fault.json")];
assert.ok(run(["services: []", ...fields.slice(1)]).error);
const report = run(fields);
assert.equal(report.passed, false);
assert.deepEqual(report.changed_services, ["api"]);
assert.equal(report.graph_before.nodes[1].origin, "环境🌱.env");
assert.deepEqual(report.graph_after.nodes.at(-2).reads, [1, 2]);
assert.deepEqual(run([...fields.slice(0, 4), ""]), report.graph_before);
assert.deepEqual(run(fields), report);
console.log("WebAssembly replay, UTF-8 and recovery passed");
