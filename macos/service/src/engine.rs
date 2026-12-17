use crate::Events;
use anyhow::{Context, Result, anyhow, bail};
use link_transport::RpcError;
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    env,
    path::{Path, PathBuf},
    process::Stdio,
    sync::Arc,
    time::{Duration, Instant},
};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader, Lines},
    process::{Child, ChildStdin, ChildStdout, Command},
    sync::{mpsc, oneshot},
    time::{sleep, timeout},
};
use zeroize::Zeroizing;

type Reply = oneshot::Sender<Result<Value>>;

enum CommandMessage {
    Call(String, Value, Reply),
    Stop(oneshot::Sender<()>),
}

#[derive(Clone)]
pub struct Engine(mpsc::Sender<CommandMessage>);

impl Engine {
    pub fn is_closed(&self) -> bool {
        self.0.is_closed()
    }

    pub async fn start(home: &Path, key: Zeroizing<String>, events: Events) -> Result<Self> {
        link_transport::private_dir(&home.join("pan"))?;
        let config = EngineConfig {
            binary: env::current_exe()?.with_file_name("pan-engine"),
            data: home.join("pan"),
            key,
            events,
        };
        let child = config.launch().await?;
        let (sender, receiver) = mpsc::channel(128);
        tokio::spawn(config.supervise(child, receiver));
        Ok(Self(sender))
    }

    pub async fn call(&self, method: &str, params: Value) -> Result<Value> {
        let (tx, rx) = oneshot::channel();
        self.0
            .send(CommandMessage::Call(method.to_owned(), params, tx))
            .await
            .map_err(|_| anyhow!("下载引擎已停止"))?;
        timeout(Duration::from_secs(150), rx)
            .await
            .context("引擎请求超时")?
            .context("引擎连接中断，请查询任务状态")?
    }

    pub async fn shutdown(&self) {
        let (tx, rx) = oneshot::channel();
        if self.0.send(CommandMessage::Stop(tx)).await.is_ok() {
            let _ = timeout(Duration::from_secs(10), rx).await;
        }
    }
}

struct EngineConfig {
    binary: PathBuf,
    data: PathBuf,
    key: Zeroizing<String>,
    events: Events,
}

struct Process {
    child: Child,
    input: ChildStdin,
    output: Lines<BufReader<ChildStdout>>,
}

impl EngineConfig {
    async fn launch(&self) -> Result<Process> {
        let mut child = Command::new(&self.binary)
            .arg("-data")
            .arg(&self.data)
            .arg("-app-version")
            .arg(env!("CARGO_PKG_VERSION"))
            .env("PAN_ENGINE_KEY", self.key.as_str())
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true)
            .spawn()
            .context("启动 pan-engine")?;
        let input = child.stdin.take().context("引擎输入管道")?;
        let mut output = BufReader::new(child.stdout.take().context("引擎输出管道")?).lines();
        timeout(Duration::from_secs(10), async {
            while let Some(line) = output.next_line().await? {
                let msg: Value = serde_json::from_str(&line)?;
                if msg["event"] == "fatal" {
                    bail!("pan-engine 启动失败，{}", msg["data"]);
                }
                let ready = msg["event"] == "ready";
                let _ = self.events.send(Arc::new(msg));
                if ready {
                    return Ok(());
                }
            }
            bail!("pan-engine 在就绪前退出")
        })
        .await
        .context("pan-engine 启动超时")??;
        Ok(Process {
            child,
            input,
            output,
        })
    }

    async fn supervise(self, mut proc: Process, mut calls: mpsc::Receiver<CommandMessage>) {
        let mut failures = 0;
        loop {
            let started = Instant::now();
            let exit = proc.pump(&mut calls, &self.events).await;
            drop(proc.input);
            if timeout(Duration::from_secs(8), proc.child.wait())
                .await
                .is_err()
            {
                let _ = proc.child.kill().await;
            }
            match exit {
                Ok(Some(done)) => {
                    let _ = done.send(());
                    return;
                }
                Ok(None) => return,
                Err(err) => eprintln!("引擎中断，{err}"),
            }
            if started.elapsed() > Duration::from_secs(60) {
                failures = 0;
            }
            // 故障前已经发出的写请求交由调用方查询结果，避免重复入队。
            proc = loop {
                if failures >= 4 {
                    let _ = self.events.send(Arc::new(
                        json!({"event":"fatal","data":"引擎连续退出，请重新启动服务"}),
                    ));
                    return;
                }
                failures += 1;
                sleep(Duration::from_millis(250 * failures)).await;
                match self.launch().await {
                    Ok(child) => break child,
                    Err(err) => eprintln!("恢复下载引擎失败，{err}"),
                }
            };
        }
    }
}

impl Process {
    async fn write(&mut self, message: Value) -> Result<()> {
        let mut payload = serde_json::to_vec(&message)?;
        payload.push(b'\n');
        self.input.write_all(&payload).await?;
        Ok(())
    }

    async fn pump(
        &mut self,
        calls: &mut mpsc::Receiver<CommandMessage>,
        events: &Events,
    ) -> Result<Option<oneshot::Sender<()>>> {
        let mut pending: HashMap<u64, Reply> = HashMap::new();
        let mut next_id = 0u64;
        let mut tick = tokio::time::interval(Duration::from_secs(1));
        loop {
            tokio::select! {
                message = calls.recv() => match message {
                    None => return Ok(None),
                    Some(CommandMessage::Stop(done)) => return Ok(Some(done)),
                    Some(CommandMessage::Call(method, params, reply)) => {
                        if reply.is_closed() {
                            continue;
                        }
                        next_id += 1;
                        self.write(json!({"id":next_id,"method":method,"params":params})).await?;
                        pending.insert(next_id, reply);
                    }
                },
                line = self.output.next_line() => {
                    let line = line?.context("pan-engine 的输出流已关闭")?;
                    let mut msg: Value = serde_json::from_str(&line)?;
                    if msg.get("event").is_some() {
                        let _ = events.send(Arc::new(msg));
                    } else if let Some(id) = msg["id"].as_u64()
                        && let Some(reply) = pending.remove(&id) {
                        let result = if let Some(message) = msg["error"].as_str() {
                            Err(RpcError {
                                message: message.to_owned(),
                                code: msg["code"].as_str().unwrap_or("request_failed").to_owned(),
                            }.into())
                        } else {
                            Ok(msg["result"].take())
                        };
                        let _ = reply.send(result);
                    }
                },
                _ = tick.tick(), if !pending.is_empty() => {
                    let expired: Vec<_> = pending.extract_if(|_, reply| reply.is_closed()).map(|(id, _)| id).collect();
                    for id in expired {
                        self.write(json!({"id":0,"method":"cancel","params":{"request":id}})).await?;
                    }
                },
            }
        }
    }
}
