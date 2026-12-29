export async function engine(bytes) {
  const { instance } = await WebAssembly.instantiate(bytes, { spectest: { print_char() {} } });
  const wasm = instance.exports;
  return fields => {
    wasm.reset();
    try {
      fields.forEach((text, i) => {
        if (text.length > 1048576) throw Error("Input exceeds 1 Mi code units.");
        for (const ch of text) wasm.append(i, ch.codePointAt(0));
      });
      const size = wasm.run();
      const output = new Uint8Array(size);
      for (let i = 0; i < size; i++) output[i] = wasm.byte_at(i);
      return JSON.parse(new TextDecoder("utf-8", { fatal: true }).decode(output));
    } finally {
      wasm.reset();
    }
  };
}
