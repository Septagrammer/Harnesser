//! On-device regression entry point. Exercises the production interpreter/provider without account traffic.
use super::ios_code_mode::IosCodeModeProvider;
use codex_code_mode::*;
use serde_json::{Value, json};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering},
};
use std::time::Duration;
use tokio_util::sync::CancellationToken;

struct ProbeDelegate {
    calls: AtomicUsize,
}
impl CodeModeSessionDelegate for ProbeDelegate {
    fn invoke_tool<'a>(
        &'a self,
        call: CodeModeNestedToolCall,
        cancellation: CancellationToken,
    ) -> ToolInvocationFuture<'a> {
        Box::pin(async move {
            if cancellation.is_cancelled() {
                return Err("cancelled".into());
            }
            self.calls.fetch_add(1, Ordering::SeqCst);
            if call.tool_name.name == "delay"
                && call
                    .input
                    .as_ref()
                    .is_some_and(|v| v["waitForCancellation"] == true)
            {
                cancellation.cancelled().await;
                return Err("cancelled".into());
            }
            if call.tool_name.name == "delay" {
                tokio::select! { _ = tokio::time::sleep(Duration::from_millis(100)) => {}, _ = cancellation.cancelled() => return Err("cancelled".into()) }
            }
            Ok(call.input.unwrap_or(Value::Null))
        })
    }
    fn notify<'a>(
        &'a self,
        _: String,
        _: CellId,
        _: String,
        _: CancellationToken,
    ) -> NotificationFuture<'a> {
        Box::pin(async { Ok(()) })
    }
    fn cell_closed(&self, _: &CellId) {}
}
fn request(source: &str, millis: u64) -> ExecuteRequest {
    ExecuteRequest {
        tool_call_id: "probe".into(),
        enabled_tools: ["echo", "delay"]
            .into_iter()
            .map(|name| ToolDefinition {
                name: name.into(),
                tool_name: codex_protocol::ToolName::plain(name),
                description: "Test echo".into(),
                kind: CodeModeToolKind::Function,
                input_schema: None,
                input_schema_max_bytes: None,
                output_schema: None,
            })
            .collect(),
        source: source.into(),
        yield_time_ms: Some(millis),
        max_output_tokens: Some(1000),
    }
}
fn output(response: RuntimeResponse) -> Result<String, String> {
    match response {
        RuntimeResponse::Result {
            content_items,
            error_text: None,
            ..
        } => Ok(content_items
            .into_iter()
            .filter_map(|item| match item {
                FunctionCallOutputContentItem::InputText { text } => Some(text),
                _ => None,
            })
            .collect::<Vec<_>>()
            .join("\n")),
        other => Err(format!("Unexpected response: {other:?}")),
    }
}
async fn execute(
    session: &Arc<dyn CodeModeSession>,
    delegate: &Arc<ProbeDelegate>,
    source: &str,
) -> Result<RuntimeResponse, String> {
    session
        .execute(request(source, 1000), delegate.clone(), None)
        .await?
        .initial_response()
        .await
}
async fn probe(scenario: u32) -> Result<(), String> {
    let session = IosCodeModeProvider.create_session().await?;
    let delegate = Arc::new(ProbeDelegate {
        calls: AtomicUsize::new(0),
    });
    match scenario {
        0 => {
            let result = output(execute(&session, &delegate, "const results = await Promise.all([tools.echo({value:20}), tools.echo({value:22})]); text(results.reduce((sum, r) => sum+r.value,0));").await?)?;
            if result != "42" || delegate.calls.load(Ordering::SeqCst) != 2 {
                return Err("Async tool composition failed".into());
            }
        }
        1 => {
            output(execute(&session, &delegate, "store('value', {a:42}); text(typeof process + ',' + typeof fetch + ',' + typeof __call);").await?).and_then(|v| if v == "undefined,undefined,undefined" { Ok(v) } else { Err(v) })?;
            if output(execute(&session, &delegate, "text(load('value').a)").await?)? != "42" {
                return Err("Store was lost".into());
            }
            let other = IosCodeModeProvider.create_session().await?;
            if output(execute(&other, &delegate, "text(load('value'))").await?)? != "undefined" {
                return Err("Cross-session value leak".into());
            }
            other.shutdown().await?;
            if !matches!(
                execute(&session, &delegate, "await tools.not_enabled({})").await?,
                RuntimeResponse::Result {
                    error_text: Some(_),
                    ..
                }
            ) {
                return Err("Unknown tool accepted".into());
            }
        }
        2 => {
            let started = session
                .execute(request("while(true) {}", 10), delegate.clone(), None)
                .await?;
            let id = started.cell_id.clone();
            if !matches!(
                started.initial_response().await?,
                RuntimeResponse::Yielded { .. }
            ) {
                return Err("CPU loop did not yield".into());
            }
            if !matches!(
                session.terminate(id).await?,
                WaitOutcome::LiveCell(RuntimeResponse::Terminated { .. })
            ) {
                return Err("CPU loop did not terminate".into());
            }
            if output(execute(&session, &delegate, "text('recovered')").await?)? != "recovered" {
                return Err("Session unusable after cancellation".into());
            }
        }
        3 => {
            for source in [
                "text('x'.repeat(1024*1024+1))",
                "const a=[]; while(true) a.push(new Array(10000).fill('memory'));",
                "throw new Error('intentional')",
                "await new Promise(() => {})",
            ] {
                if !matches!(
                    execute(&session, &delegate, source).await?,
                    RuntimeResponse::Result {
                        error_text: Some(_),
                        ..
                    }
                ) {
                    return Err("Resource/failure case reported success".into());
                }
            }
            if output(execute(&session, &delegate, "text('alive')").await?)? != "alive" {
                return Err("Error poisoned session".into());
            }
        }
        4 => {
            let started = session.execute(request("text('first'); await yield_control(); await tools.delay({}); text('last');", 1000), delegate.clone(), None).await?;
            let id = started.cell_id.clone();
            let first = started.initial_response().await?;
            match first {
                RuntimeResponse::Yielded { content_items, .. }
                    if content_items
                        == vec![FunctionCallOutputContentItem::InputText {
                            text: "first".into(),
                        }] => {}
                other => return Err(format!("Unexpected yield: {other:?}")),
            }
            if output(
                session
                    .wait(
                        WaitRequest {
                            cell_id: id.clone(),
                            yield_time_ms: 1000,
                        },
                        None,
                    )
                    .await?
                    .into(),
            )? != "last"
            {
                return Err("Wait replayed or lost output".into());
            }
            if !matches!(
                session
                    .wait(
                        WaitRequest {
                            cell_id: id,
                            yield_time_ms: 0
                        },
                        None
                    )
                    .await?,
                WaitOutcome::MissingCell(_)
            ) {
                return Err("Collected cell remained live".into());
            }
        }
        5 => {
            let started = session
                .execute(
                    request(
                        "await tools.delay({waitForCancellation:true}); await tools.echo({});",
                        5,
                    ),
                    delegate.clone(),
                    None,
                )
                .await?;
            let id = started.cell_id.clone();
            if !matches!(
                started.initial_response().await?,
                RuntimeResponse::Yielded { .. }
            ) {
                return Err("Pending tool did not yield".into());
            }
            // Wait for actual dispatch, not a wall-clock assumption about interpreter startup.
            tokio::time::timeout(Duration::from_secs(2), async {
                while delegate.calls.load(Ordering::SeqCst) == 0 {
                    tokio::time::sleep(Duration::from_millis(1)).await;
                }
            })
            .await
            .map_err(|_| "First tool never dispatched".to_string())?;
            session.terminate(id).await?;
            if delegate.calls.load(Ordering::SeqCst) != 1 {
                return Err("A tool dispatched after cancellation".into());
            }
        }
        _ => return Err("Unknown probe scenario".into()),
    }
    session.shutdown().await?;
    Ok(())
}
#[unsafe(no_mangle)]
pub extern "C" fn harnesser_code_mode_probe(scenario: u32) -> *mut std::ffi::c_char {
    let result = std::thread::Builder::new()
        .stack_size(4 * 1024 * 1024)
        .spawn(move || {
            let runtime = tokio::runtime::Builder::new_multi_thread()
                .worker_threads(2)
                .enable_all()
                .build()
                .map_err(|e| e.to_string())?;
            runtime.block_on(async {
                tokio::time::timeout(Duration::from_secs(15), probe(scenario))
                    .await
                    .map_err(|_| "Probe timed out".to_string())?
            })
        })
        .map_err(|e| e.to_string())
        .and_then(|t| t.join().map_err(|_| "Probe panicked".to_string()))
        .and_then(|v| v);
    let value = match result {
        Ok(()) => json!({"success":true,"text":"verified"}),
        Err(error) => json!({"success":false,"text":error}),
    };
    std::ffi::CString::new(value.to_string())
        .unwrap()
        .into_raw()
}
