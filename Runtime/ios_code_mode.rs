//! In-process iOS code-mode host. No filesystem, network, module loader or subprocess API.
//! Tool execution always goes through Codex's turn-scoped delegate, never around VaultStore.
use codex_code_mode::*;
use serde_json::{Value, json};
use std::collections::HashMap;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};
use tokio_util::sync::CancellationToken;

const MAX_SOURCE: usize = 256 * 1024;
const MAX_OUTPUT: usize = 1024 * 1024;
const MAX_STORE: usize = 1024 * 1024;
const DEFAULT_HEAP: usize = 32 * 1024 * 1024;
const MAX_SECONDS: u64 = 120;

type Store = Arc<Mutex<HashMap<String, Value>>>;

pub struct IosCodeModeProvider;
impl CodeModeSessionProvider for IosCodeModeProvider {
    fn create_session(&self) -> CodeModeSessionProviderFuture<'_> {
        self.create_session_with_limits(CodeModeSessionCellExecutionLimits::default())
    }
    fn create_session_with_limits<'a>(
        &'a self,
        limits: CodeModeSessionCellExecutionLimits,
    ) -> CodeModeSessionProviderFuture<'a> {
        Box::pin(async move {
            Ok(Arc::new(IosSession {
                cells: Arc::new(Mutex::new(HashMap::new())),
                store: Arc::new(Mutex::new(HashMap::new())),
                shutdown: CancellationToken::new(),
                heap: limits
                    .max_heap_size_bytes
                    .unwrap_or(DEFAULT_HEAP)
                    .min(DEFAULT_HEAP),
                max_yield: limits.max_yield_time_ms.unwrap_or(30_000).min(30_000),
            }) as Arc<dyn CodeModeSession>)
        })
    }
}
struct IosSession {
    cells: Arc<Mutex<HashMap<CellId, Arc<Cell>>>>,
    store: Store,
    shutdown: CancellationToken,
    heap: usize,
    max_yield: u64,
}
struct Cell {
    id: CellId,
    state: Mutex<CellOutput>,
    wake: tokio::sync::Notify,
    cancellation: CancellationToken,
    yield_requested: AtomicBool,
    observer: tokio::sync::Mutex<()>,
}
#[derive(Default)]
struct CellOutput {
    items: Vec<FunctionCallOutputContentItem>,
    total_bytes: usize,
    total_items: usize,
    terminal: Option<Result<(), String>>,
}
impl Cell {
    fn text(&self, text: String) -> Result<(), String> {
        if self.cancellation.is_cancelled() {
            return Err("Code execution cancelled".into());
        }
        let mut state = self.state.lock().unwrap();
        if state.total_items >= 1024 || text.len() > MAX_OUTPUT.saturating_sub(state.total_bytes) {
            return Err("Code output exceeded 1 MiB".into());
        }
        state.total_bytes += text.len();
        state.total_items += 1;
        state
            .items
            .push(FunctionCallOutputContentItem::InputText { text });
        Ok(())
    }
    async fn observe(&self, millis: u64, preempt: Option<CancellationToken>) -> RuntimeResponse {
        let _observer = self.observer.lock().await;
        let start = Instant::now();
        let deadline = tokio::time::sleep(Duration::from_millis(millis));
        tokio::pin!(deadline);
        let preempt = preempt.unwrap_or_default();
        loop {
            // Register before inspecting state so a completion cannot be missed.
            let wake = self.wake.notified();
            tokio::pin!(wake);
            wake.as_mut().enable();
            {
                let mut state = self.state.lock().unwrap();
                if let Some(result) = state.terminal.clone() {
                    let content_items = std::mem::take(&mut state.items);
                    return if self.cancellation.is_cancelled() {
                        RuntimeResponse::Terminated {
                            cell_id: self.id.clone(),
                            content_items,
                            code_mode_host_duration: Some(start.elapsed()),
                        }
                    } else {
                        RuntimeResponse::Result {
                            cell_id: self.id.clone(),
                            content_items,
                            error_text: result.err(),
                            code_mode_host_duration: Some(start.elapsed()),
                        }
                    };
                }
                if self.yield_requested.swap(false, Ordering::AcqRel) {
                    break;
                }
            }
            tokio::select! { _ = &mut wake => {}, _ = &mut deadline => break, _ = preempt.cancelled() => break }
        }
        RuntimeResponse::Yielded {
            cell_id: self.id.clone(),
            content_items: std::mem::take(&mut self.state.lock().unwrap().items),
            code_mode_host_duration: Some(start.elapsed()),
        }
    }
}
impl Drop for IosSession {
    fn drop(&mut self) {
        self.shutdown.cancel();
    }
}
impl IosSession {
    async fn observe(
        &self,
        id: CellId,
        millis: u64,
        preempt: Option<CancellationToken>,
    ) -> WaitOutcome {
        let cell = self.cells.lock().unwrap().get(&id).cloned();
        let Some(cell) = cell else {
            return WaitOutcome::MissingCell(RuntimeResponse::Result {
                cell_id: id,
                content_items: vec![],
                error_text: Some("Unknown or already collected code cell".into()),
                code_mode_host_duration: Some(Duration::ZERO),
            });
        };
        let result = cell.observe(millis.min(self.max_yield), preempt).await;
        if !matches!(result, RuntimeResponse::Yielded { .. }) {
            self.cells.lock().unwrap().remove(&id);
        }
        WaitOutcome::LiveCell(result)
    }
}
impl CodeModeSession for IosSession {
    fn execute<'a>(
        &'a self,
        request: ExecuteRequest,
        delegate: Arc<dyn CodeModeSessionDelegate>,
        preempt: Option<CancellationToken>,
    ) -> CodeModeSessionResultFuture<'a, StartedCell> {
        Box::pin(async move {
            if self.shutdown.is_cancelled() {
                return Err("Code session has shut down".into());
            }
            if request.source.len() > MAX_SOURCE {
                return Err("Code exceeds 256 KiB".into());
            }
            if request.enabled_tools.len() > 256 {
                return Err("Too many enabled tools".into());
            }
            let id = CellId::new(uuid::Uuid::new_v4().to_string());
            let cell = Arc::new(Cell {
                id: id.clone(),
                state: Mutex::new(CellOutput::default()),
                wake: tokio::sync::Notify::new(),
                cancellation: self.shutdown.child_token(),
                yield_requested: AtomicBool::new(false),
                observer: tokio::sync::Mutex::new(()),
            });
            {
                let mut cells = self.cells.lock().unwrap();
                if cells.len() >= 16 {
                    return Err("Too many uncollected code cells; wait or terminate first".into());
                }
                if cells
                    .values()
                    .filter(|c| c.state.lock().unwrap().terminal.is_none())
                    .count()
                    >= 4
                {
                    return Err("At most four code cells may run at once".into());
                }
                cells.insert(id.clone(), cell.clone());
            }
            let yield_ms = request.yield_time_ms.unwrap_or(10_000).min(self.max_yield);
            let runtime = tokio::runtime::Handle::current();
            let worker_cell = cell.clone();
            let store = self.store.clone();
            let heap = self.heap;
            let worker = std::thread::Builder::new()
                .name("harnesser-code-mode".into())
                .stack_size(4 * 1024 * 1024)
                .spawn(move || {
                    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                        run_cell(
                            request,
                            delegate.clone(),
                            worker_cell.clone(),
                            store,
                            runtime,
                            heap,
                        )
                    }))
                    .unwrap_or_else(|_| Err("Code interpreter failed".into()));
                    worker_cell.state.lock().unwrap().terminal = Some(result);
                    delegate.cell_closed(&worker_cell.id);
                    worker_cell.wake.notify_waiters();
                });
            if let Err(error) = worker {
                self.cells.lock().unwrap().remove(&id);
                return Err(format!("Could not start code interpreter: {error}"));
            }
            let cells = self.cells.clone();
            let cell_id = id.clone();
            Ok(StartedCell::from_future(id, async move {
                let response = cell.observe(yield_ms, preempt).await;
                if !matches!(response, RuntimeResponse::Yielded { .. }) {
                    cells.lock().unwrap().remove(&cell_id);
                }
                Ok(response)
            }))
        })
    }
    fn wait<'a>(
        &'a self,
        request: WaitRequest,
        preempt: Option<CancellationToken>,
    ) -> CodeModeSessionResultFuture<'a, WaitOutcome> {
        Box::pin(async move {
            Ok(self
                .observe(request.cell_id, request.yield_time_ms, preempt)
                .await)
        })
    }
    fn terminate<'a>(&'a self, cell_id: CellId) -> CodeModeSessionResultFuture<'a, WaitOutcome> {
        Box::pin(async move {
            if let Some(cell) = self.cells.lock().unwrap().get(&cell_id) {
                cell.cancellation.cancel();
            }
            Ok(self.observe(cell_id, self.max_yield, None).await)
        })
    }
    fn shutdown<'a>(&'a self) -> CodeModeSessionResultFuture<'a, ()> {
        Box::pin(async move {
            self.shutdown.cancel();
            let cells: Vec<_> = self.cells.lock().unwrap().values().cloned().collect();
            for cell in cells {
                let _ = cell.observe(self.max_yield, None).await;
            }
            self.cells.lock().unwrap().clear();
            Ok(())
        })
    }
}
fn envelope(result: Result<Value, String>) -> String {
    match result {
        Ok(value) => json!({"ok":true,"value":value}),
        Err(error) => json!({"ok":false,"error":error}),
    }
    .to_string()
}
fn run_cell(
    request: ExecuteRequest,
    delegate: Arc<dyn CodeModeSessionDelegate>,
    cell: Arc<Cell>,
    store: Store,
    handle: tokio::runtime::Handle,
    heap: usize,
) -> Result<(), String> {
    use rquickjs::{Context, Function, Runtime};
    let runtime = Runtime::new().map_err(|e| e.to_string())?;
    runtime.set_memory_limit(heap);
    runtime.set_max_stack_size(512 * 1024);
    let start = Instant::now();
    let interrupt = cell.cancellation.clone();
    runtime.set_interrupt_handler(Some(Box::new(move || {
        interrupt.is_cancelled() || start.elapsed() > Duration::from_secs(MAX_SECONDS)
    })));
    let context = Context::full(&runtime).map_err(|e| e.to_string())?;
    let metadata: Vec<_> = request
        .enabled_tools
        .iter()
        .map(|tool| json!({"name":tool.name,"description":tool.description}))
        .collect();
    let allowed: HashMap<_, _> = request
        .enabled_tools
        .into_iter()
        .map(|tool| (tool.name.clone(), tool))
        .collect();
    context.with(|ctx| -> Result<(), String> {
        let result = (|| -> rquickjs::Result<()> {
            let call_cell = cell.clone();
            let call_delegate = delegate.clone();
            let call_handle = handle.clone();
            ctx.globals().set("__call", Function::new(ctx.clone(), move |name: String, input: String| -> String {
                envelope((|| {
                    if call_cell.cancellation.is_cancelled() { return Err("Code execution cancelled".into()); }
                    if input.len() > MAX_SOURCE { return Err("Tool arguments exceed 256 KiB".into()); }
                    let tool = allowed.get(&name).ok_or("Tool is not enabled for this cell")?;
                    let input = serde_json::from_str(&input).map_err(|e| format!("Invalid tool arguments: {e}"))?;
                    let invocation = CodeModeNestedToolCall { cell_id: call_cell.id.clone(), runtime_tool_call_id: uuid::Uuid::new_v4().to_string(), tool_name: tool.tool_name.clone(), tool_kind: tool.kind, input: Some(input) };
                    call_handle.block_on(async {
                        tokio::select! {
                            biased;
                            _ = call_cell.cancellation.cancelled() => Err("Code execution cancelled".into()),
                            result = tokio::time::timeout(Duration::from_secs(MAX_SECONDS).saturating_sub(start.elapsed()), call_delegate.invoke_tool(invocation, call_cell.cancellation.clone())) => match result {
                                Ok(result) => result,
                                Err(_) => { call_cell.cancellation.cancel(); Err("Tool deadline exceeded".into()) }
                            },
                        }
                    })
                })())
            })?)?;
            let output_cell = cell.clone();
            ctx.globals().set("__text", Function::new(ctx.clone(), move |text: String| -> String { envelope(output_cell.text(text).map(|_| Value::Null)) })?)?;
            let store_write = store.clone();
            let store_cell = cell.clone();
            ctx.globals().set("__store", Function::new(ctx.clone(), move |key: String, value: String| -> String {
                envelope((|| {
                    if store_cell.cancellation.is_cancelled() { return Err("Code execution cancelled".into()); }
                    if key.len() > 1024 || value.len() > MAX_STORE { return Err("Stored value too large".into()); }
                    let value: Value = serde_json::from_str(&value).map_err(|e| e.to_string())?;
                    let mut values = store_write.lock().unwrap();
                    let size: usize = values.iter().filter(|(k, _)| **k != key).map(|(k,v)| k.len()+v.to_string().len()).sum();
                    if size + key.len() + value.to_string().len() > MAX_STORE || (!values.contains_key(&key) && values.len() >= 256) { return Err("Session store limit exceeded".into()); }
                    values.insert(key, value); Ok(Value::Null)
                })())
            })?)?;
            ctx.globals().set("__load", Function::new(ctx.clone(), move |key: String| -> String {
                let values = store.lock().unwrap();
                json!({"present":values.contains_key(&key),"value":values.get(&key)}).to_string()
            })?)?;
            let yield_cell = cell.clone();
            ctx.globals().set("__yield", Function::new(ctx.clone(), move || { yield_cell.yield_requested.store(true, Ordering::Release); yield_cell.wake.notify_waiters(); })?)?;
            let notify_cell = cell.clone();
            let tool_call_id = request.tool_call_id.clone();
            ctx.globals().set("__notify", Function::new(ctx.clone(), move |text: String| -> String {
                {
                    let mut state = notify_cell.state.lock().unwrap();
                    if state.total_items >= 1024 || text.len() > MAX_OUTPUT.saturating_sub(state.total_bytes) {
                        return envelope(Err("Notification/output limit exceeded".into()));
                    }
                    state.total_bytes += text.len();
                    state.total_items += 1;
                }
                envelope(handle.block_on(async {
                    tokio::select! {
                        biased;
                        _ = notify_cell.cancellation.cancelled() => Err("Code execution cancelled".into()),
                        result = tokio::time::timeout(Duration::from_secs(MAX_SECONDS).saturating_sub(start.elapsed()), delegate.notify(tool_call_id.clone(), notify_cell.id.clone(), text, notify_cell.cancellation.clone())) => match result {
                            Ok(result) => result.map(|_| Value::Null),
                            Err(_) => { notify_cell.cancellation.cancel(); Err("Notification deadline exceeded".into()) }
                        },
                    }
                }))
            })?)?;
            ctx.globals().set("__metadata", serde_json::to_string(&metadata).unwrap())?;
            ctx.eval::<(), _>(include_str!("ios_code_mode_bootstrap.js"))?;
            // Top-level await; a fresh context per cell and JSON-only store shared by the session.
            ctx.eval_promise(request.source)?.finish::<()>()?;
            Ok(())
        })();
        match result {
            Ok(()) => Ok(()),
            Err(error) => {
                if cell.cancellation.is_cancelled() { return Err("Code execution cancelled".into()); }
                if start.elapsed() > Duration::from_secs(MAX_SECONDS) { return Err("Code execution exceeded 120 seconds".into()); }
                let caught = ctx.catch();
                let message = caught.as_exception().and_then(|e| e.message()).unwrap_or_else(|| error.to_string());
                if message == "HARNESSER_EXIT" { Ok(()) } else { Err(message) }
            }
        }
    })
}
