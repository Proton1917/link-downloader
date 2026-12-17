use std::time::Duration;

use link_clients::TaskSnapshot;
use rmcp::{
    ErrorData, RoleServer,
    model::{
        ListResourcesResult, MetaObject, ReadResourceResult, Resource, ResourceContents,
        ResourceUpdatedNotificationParam,
    },
    service::Peer,
};
use serde::Deserialize;
use serde_json::{Value, json};
use tokio::{sync::Mutex, task::JoinHandle, time::sleep};

use super::{public_task_error, rpc_error_detail};

const URI: &str = "linkdownloader://tasks";
const MIME_TYPE: &str = "application/json";
const RECONNECT_DELAY: Duration = Duration::from_millis(200);
const MAX_RECONNECT_DELAY: Duration = Duration::from_secs(5);

#[derive(Default)]
pub(super) struct TaskResource {
    listener: Mutex<Option<JoinHandle<()>>>,
}

#[derive(Deserialize)]
struct Event {
    event: String,
}

impl TaskResource {
    pub(super) fn list() -> ListResourcesResult {
        ListResourcesResult::with_all_items(vec![
            Resource::new(URI, "tasks")
                .with_title("下载任务")
                .with_description("下载任务的当前状态和进度。")
                .with_mime_type(MIME_TYPE),
        ])
    }

    pub(super) async fn read(uri: &str) -> Result<ReadResourceResult, ErrorData> {
        Self::check_uri(uri)?;
        let snapshot = list_tasks().await.map_err(service_error)?;
        let mut contents = ResourceContents::text(Value::Array(snapshot.tasks).to_string(), URI)
            .with_mime_type(MIME_TYPE);
        if !snapshot.issues.is_empty() {
            let mut meta = MetaObject::new();
            meta.0.insert(
                "unavailable".into(),
                json!(snapshot.issues.into_keys().collect::<Vec<_>>()),
            );
            contents = contents.with_meta(meta);
        }
        Ok(ReadResourceResult::new(vec![contents]))
    }

    pub(super) async fn subscribe(
        &self,
        uri: &str,
        peer: Peer<RoleServer>,
    ) -> Result<(), ErrorData> {
        Self::check_uri(uri)?;
        let mut listener = self.listener.lock().await;
        if listener.as_ref().is_some_and(|task| !task.is_finished()) {
            return Ok(());
        }
        let mut events = link_transport::subscribe().await.map_err(service_error)?;
        *listener = Some(tokio::spawn(async move {
            let mut delay = RECONNECT_DELAY;
            loop {
                while let Ok(Some(line)) = events.next_line().await {
                    let changed = serde_json::from_str::<Event>(&line).is_ok_and(|event| {
                        matches!(event.event.as_str(), "ready" | "tasks" | "progress")
                    });
                    if changed && !notify(&peer).await {
                        return;
                    }
                }
                events = loop {
                    sleep(delay).await;
                    if let Ok(stream) = link_transport::subscribe().await {
                        break stream;
                    }
                    delay = (delay * 2).min(MAX_RECONNECT_DELAY);
                };
                delay = RECONNECT_DELAY;
                // 断线期间可能错过更新，重连后让客户端重新读取快照。
                if !notify(&peer).await {
                    return;
                }
            }
        }));
        Ok(())
    }

    pub(super) async fn unsubscribe(&self, uri: &str) -> Result<(), ErrorData> {
        Self::check_uri(uri)?;
        let mut listener = self.listener.lock().await;
        if let Some(task) = listener.take() {
            task.abort();
            let _ = task.await;
        }
        Ok(())
    }

    fn check_uri(uri: &str) -> Result<(), ErrorData> {
        if uri == URI {
            Ok(())
        } else {
            Err(ErrorData::resource_not_found("资源不存在。", None))
        }
    }
}

impl Drop for TaskResource {
    fn drop(&mut self) {
        if let Some(task) = self.listener.get_mut().take() {
            task.abort();
        }
    }
}

pub(super) async fn list_tasks() -> anyhow::Result<TaskSnapshot> {
    let mut snapshot = link_clients::task_snapshot().await?;
    for task in &mut snapshot.tasks {
        public_task_error(task);
    }
    Ok(snapshot)
}

async fn notify(peer: &Peer<RoleServer>) -> bool {
    peer.notify_resource_updated(ResourceUpdatedNotificationParam::new(URI))
        .await
        .is_ok()
}

fn service_error(error: anyhow::Error) -> ErrorData {
    let (code, message) = rpc_error_detail(&error);
    ErrorData::internal_error(message, Some(json!({ "code": code })))
}
