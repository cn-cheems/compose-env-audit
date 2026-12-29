import { engine } from "./engine.mjs";
const el = id => document.getElementById(id);
const fields = ["yaml", "policy", "target", "inputs", "fault"].map(el);
const status = el("status");
function clear(message, warn = false) {
  status.textContent = message;
  status.classList.toggle("warn", warn);
  for (const id of ["graph", "changes", "result"]) el(id).replaceChildren();
  el("save").disabled = true;
}
function add(parent, tag, text) {
  const item = document.createElement(tag);
  item.textContent = text;
  el(parent).append(item);
}
function draw(graph, title) {
  add("graph", "h3", title);
  for (const node of graph.nodes) {
    const name = [node.service, node.key].filter(Boolean).join(".");
    const origin = node.origin + (node.line ? ":" + node.line : "");
    const reads = node.reads.map(id => "#" + id + " " + graph.nodes[id].key);
    add("graph", "div", "#" + node.id + "  " + name + "  ·  " + node.state +
      (node.effective ? "  ✓ 生效" : "") + "\n" + node.scope + " " + origin +
      (reads.length ? "\n← " + reads.join(", ") : ""));
  }
}
async function load(name, binary = false) {
  const response = await fetch("./" + name);
  if (!response.ok) throw Error("加载失败 " + name);
  return binary ? response.arrayBuffer() : response.text();
}
try {
  const run = await engine(await load("web.wasm", true));
  const example = await Promise.all(["compose.yaml", "policy.json", null, "inputs.json", "fault.json"]
    .map(name => name ? load("sample/" + name) : "prod"));
  function analyze(simulate) {
    clear("计算中…");
    try {
      const values = fields.map(field => field.value);
      if (!simulate) values[4] = "";
      else if (!values[4].trim()) throw Error("请填写模拟操作");
      const data = run(values);
      if (data.error) throw Error(data.error);
      if (simulate) {
        clear((data.passed ? "通过" : "未通过") + " · 绑定变化 " + data.changes.length +
          " 项 · 涉及服务 " + (data.changed_services.join(", ") || "无"), !data.passed);
        for (const c of data.changes) add("changes", "div",
          c.service + "." + c.key + "   " + c.before.state + " → " + c.after.state);
        draw(data.graph_before, "模拟前");
        draw(data.graph_after, "模拟后");
      } else {
        clear("已追踪 " + data.nodes.length + " 个节点");
        draw(data, "当前依赖");
      }
      el("result").textContent = JSON.stringify(data, null, 2);
      el("save").disabled = false;
    } catch (err) { clear(err.message, true); }
  }
  for (const field of fields) {
    field.spellcheck = false;
    field.oninput = () => clear("输入已更改，请重新运行。");
  }
  el("trace").disabled = el("run").disabled = false;
  el("trace").onclick = () => analyze(false);
  el("run").onclick = () => analyze(true);
  el("reset").onclick = () => {
    fields.forEach((field, i) => field.value = example[i]);
    analyze(true);
  };
  el("save").onclick = () => {
    const link = document.createElement("a");
    link.href = URL.createObjectURL(new Blob([el("result").textContent], { type: "application/json" }));
    link.download = "compose-audit.json";
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 1000);
  };
  el("reset").click();
} catch (err) { clear("请使用支持 Wasm-GC 的浏览器。 " + err.message, true); }
