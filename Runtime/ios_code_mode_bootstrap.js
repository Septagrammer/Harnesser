(() => {
    delete globalThis.Atomics;
    delete globalThis.SharedArrayBuffer;
    const unwrap = raw => { const r = JSON.parse(raw); if (!r.ok) throw new Error(r.error); return r.value; };
    const stringify = value => typeof value === 'string' ? value : (JSON.stringify(value) ?? String(value));
    const call = __call, emit = __text, save = __store, read = __load, wake = __yield, send = __notify;
    const metadata = JSON.parse(__metadata);
    const tools = Object.create(null);
    for (const tool of metadata) tools[tool.name] = async input => unwrap(call(tool.name, JSON.stringify(input ?? null)));
    globalThis.tools = Object.freeze(tools);
    globalThis.ALL_TOOLS = Object.freeze(metadata.map(Object.freeze));
    globalThis.text = value => unwrap(emit(stringify(value)));
    globalThis.store = (key, value) => unwrap(save(String(key), JSON.stringify(value)));
    globalThis.load = key => { const r = JSON.parse(read(String(key))); return r.present ? r.value : undefined; };
    globalThis.notify = value => unwrap(send(stringify(value)));
    globalThis.yield_control = async () => wake();
    globalThis.exit = () => { throw new Error('HARNESSER_EXIT'); };
    // Harnesser exposes Markdown tools only. Unsupported APIs fail explicitly, never fake success.
    for (const name of ['setTimeout', 'clearTimeout', 'image', 'audio', 'generatedImage']) {
        globalThis[name] = () => { throw new Error(name + ' is not supported by the iOS Markdown runtime. Use text and the native note tools.'); };
    }
    for (const name of ['__call','__text','__store','__load','__yield','__notify','__metadata']) delete globalThis[name];
})();
