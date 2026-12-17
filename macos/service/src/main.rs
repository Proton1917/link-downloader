mod engine;
mod secrets;
mod service;
mod video;

use anyhow::{Context, Result, ensure};
use link_transport::{RpcError, data_dir, private_dir};
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    fs::{self, File},
    os::unix::fs::{FileTypeExt, PermissionsExt},
    path::Path,
    sync::Arc,
    time::Duration,
};
use tokio::{
    io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader},
    net::{UnixListener, UnixStream},
    signal::unix::{SignalKind, signal},
    sync::broadcast,
};

type Events = broadcast::Sender<Arc<Value>>;

#[derive(Deserialize)]
struct Request {
    id: u64,
    method: String,
    #[serde(default = "empty_params")]
    params: Value,
}

fn empty_params() -> Value {
    json!({})
}

fn failure(id: u64, error: anyhow::Error) -> Value {
    let code = error.downcast_ref::<RpcError>();
    match code {
        Some(err) => json!({"id":id, "code":err.code, "error":err.message}),
        None => json!({"id":id, "code":"request_failed", "error":format!("{error:#}")}),
    }
}

async fn send(stream: &mut UnixStream, value: &Value) -> Result<()> {
    let mut bytes = serde_json::to_vec(value)?;
    bytes.push(b'\n');
    tokio::time::timeout(Duration::from_secs(15), stream.write_all(&bytes)).await??;
    Ok(())
}

async fn serve(stream: UnixStream, service: Arc<service::Service>) -> Result<()> {
    ensure!(
        stream.peer_cred()?.uid() == unsafe { libc::geteuid() },
        "仅限当前用户连接"
    );
    let mut reader = BufReader::new(stream);
    let mut bytes = Vec::new();
    loop {
        bytes.clear();
        let count = (&mut reader)
            .take(16 * 1024 * 1024)
            .read_until(b'\n', &mut bytes)
            .await?;
        if count == 0 {
            return Ok(());
        }
        let stream = reader.get_mut();
        if bytes.last() != Some(&b'\n') {
            return send(stream, &failure(0, anyhow::anyhow!("请求过长或缺少换行符"))).await;
        }
        let req: Request = match serde_json::from_slice(&bytes) {
            Ok(req) => req,
            Err(e) => {
                send(stream, &failure(0, e.into())).await?;
                continue;
            }
        };
        let id = req.id;
        if req.method == "subscribe" {
            let mut events = service.events.subscribe();
            send(stream, &json!({"id":id, "result":true})).await?;
            loop {
                let mut probe = [0];
                tokio::select! {
                    // 订阅独占连接。消费方落后时主动断开，重连后重新拉取快照。
                    event = events.recv() => send(stream, event?.as_ref()).await?,
                    _ = stream.read(&mut probe) => return Ok(()),
                }
            }
        }
        let reply = match service.dispatch(&req.method, req.params).await {
            Ok(result) => json!({"id":id, "result":result}),
            Err(err) => failure(id, err),
        };
        send(stream, &reply).await?;
    }
}

fn bind(path: &Path) -> Result<UnixListener> {
    if let Ok(meta) = path.symlink_metadata() {
        ensure!(meta.file_type().is_socket(), "服务地址已被普通文件占用");
        fs::remove_file(path)?;
    }
    let listener = UnixListener::bind(path).context("请检查 Unix socket 路径长度")?;
    fs::set_permissions(path, fs::Permissions::from_mode(0o600))?;
    Ok(listener)
}

#[tokio::main(worker_threads = 3)]
async fn main() -> Result<()> {
    let home = data_dir()?;
    private_dir(&home)?;
    let lock = File::options()
        .read(true)
        .write(true)
        .create(true)
        .truncate(false)
        .open(home.join("service.lock"))?;
    lock.try_lock().context("此目录已有下载服务")?;
    let mut terminate = signal(SignalKind::terminate())?;
    let mut interrupt = signal(SignalKind::interrupt())?;
    let path = home.join("service.sock");
    let service = Arc::new(service::Service::new(&home)?);
    let listener = bind(&path)?;
    let startup = service.clone();
    let restore = tokio::spawn(async move { startup.restore().await });
    loop {
        tokio::select! {
            _ = terminate.recv() => break,
            _ = interrupt.recv() => break,
            client = listener.accept() => {
                let (stream, _) = client?;
                let service = service.clone();
                tokio::spawn(async move {
                    // 单个客户端退出只释放它自己的请求和订阅。
                    let _ = serve(stream, service).await;
                });
            }
        }
    }
    drop(listener);
    restore.abort();
    service.shutdown().await;
    fs::remove_file(path)?;
    Ok(())
}
