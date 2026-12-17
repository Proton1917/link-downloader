mod launch;

use anyhow::{Context, Result, bail, ensure};
pub use launch::{data_dir, login, private_dir};
use serde_json::{Value, json};
use std::{fmt, io::ErrorKind, time::Duration};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines},
    net::UnixStream,
    time::{sleep, timeout},
};

#[derive(Debug)]
pub struct RpcError {
    pub code: String,
    pub message: String,
}

impl fmt::Display for RpcError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} ({})", self.message, self.code)
    }
}

impl std::error::Error for RpcError {}

async fn connect() -> Result<UnixStream> {
    static STARTING: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());
    let home = data_dir()?;
    let path = home.join("service.sock");
    let _startup;
    match UnixStream::connect(&path).await {
        Ok(stream) => return Ok(stream),
        Err(err)
            if matches!(
                err.kind(),
                ErrorKind::NotFound | ErrorKind::ConnectionRefused
            ) =>
        {
            _startup = STARTING.lock().await;
            if let Ok(stream) = UnixStream::connect(&path).await {
                return Ok(stream);
            }
            launch::start(&home).await?;
        }
        Err(err) => return Err(err.into()),
    }
    let mut delay = 20;
    for _ in 0..60 {
        sleep(Duration::from_millis(delay)).await;
        match UnixStream::connect(&path).await {
            Ok(stream) => return Ok(stream),
            Err(err)
                if matches!(
                    err.kind(),
                    ErrorKind::NotFound | ErrorKind::ConnectionRefused
                ) =>
            {
                delay = (delay * 2).min(250);
            }
            Err(err) => return Err(err.into()),
        }
    }
    bail!(
        "下载服务启动超时，请检查钥匙串和 {}",
        home.join("service.log").display()
    )
}

async fn request(method: &str, params: Value) -> Result<(Value, Lines<BufReader<UnixStream>>)> {
    let mut stream = connect().await?;
    let mut bytes = serde_json::to_vec(&json!({"id": 1, "method": method, "params": params}))?;
    bytes.push(b'\n');
    stream.write_all(&bytes).await?;
    let mut lines = BufReader::new(stream).lines();
    let line = lines.next_line().await?.context("下载服务已断开")?;
    let mut reply: Value = serde_json::from_str(&line)?;
    ensure!(reply["id"] == 1, "下载服务应答编号异常");
    if let Some(message) = reply["error"].as_str() {
        return Err(RpcError {
            message: message.to_owned(),
            code: reply["code"]
                .as_str()
                .unwrap_or("request_failed")
                .to_owned(),
        }
        .into());
    }
    Ok((reply["result"].take(), lines))
}

pub async fn call(method: &str, params: Value) -> Result<Value> {
    let (result, _) = timeout(Duration::from_secs(180), request(method, params)).await??;
    Ok(result)
}

pub async fn subscribe() -> Result<Lines<BufReader<UnixStream>>> {
    let (_, lines) = timeout(Duration::from_secs(25), request("subscribe", json!({}))).await??;
    Ok(lines)
}

pub async fn ensure() -> Result<()> {
    call("serviceVersion", json!({})).await?;
    Ok(())
}
