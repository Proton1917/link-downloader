use crate::{Events, secrets::VideoKey};
use anyhow::{Context, Result, bail, ensure};
use rusqlite::{Connection, OptionalExtension, params};
use serde_json::{Value, json};
use std::{
    collections::HashMap,
    env, fs,
    path::{Path, PathBuf},
    process::Stdio,
    sync::Arc,
    time::{Duration, SystemTime, UNIX_EPOCH},
};
use tokio::{
    io::{AsyncBufReadExt, AsyncWriteExt, BufReader},
    process::Command,
    sync::{Mutex, Notify, Semaphore, oneshot},
    time::timeout,
};
use uuid::Uuid;

fn millis() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_millis() as u64
}

pub struct Videos {
    home: PathBuf,
    key: VideoKey,
    events: Events,
    store: Mutex<Store>,
    idle: Notify,
    probes: Semaphore,
}

struct Store {
    db: Connection,
    workers: HashMap<String, Option<oneshot::Sender<()>>>,
    limit: usize,
    closing: bool,
}

impl Store {
    fn task(&self, id: &str) -> Result<Option<Value>> {
        let raw: Option<String> = self
            .db
            .query_row("SELECT task FROM videos WHERE id=?1", [id], |r| r.get(0))
            .optional()?;
        Ok(raw.map(|s| serde_json::from_str(&s)).transpose()?)
    }

    fn save(&self, task: &Value) -> Result<()> {
        self.db.execute(
            "UPDATE videos SET task=?1 WHERE id=?2",
            params![task.to_string(), task["id"].as_str()],
        )?;
        Ok(())
    }

    fn stop(&mut self, id: &str) {
        if let Some(Some(cancel)) = self.workers.get_mut(id).map(Option::take) {
            let _ = cancel.send(());
        }
    }
}

impl Videos {
    pub async fn open(
        home: &Path,
        key: VideoKey,
        events: Events,
        limit: usize,
    ) -> Result<Arc<Self>> {
        link_transport::private_dir(&home.join("tmp"))?;
        let db = Connection::open(home.join("videos.sqlite"))?;
        db.busy_timeout(Duration::from_millis(500))?;
        db.execute_batch(
            "PRAGMA journal_mode=WAL;
             CREATE TABLE IF NOT EXISTS videos(
                id TEXT PRIMARY KEY, url BLOB NOT NULL, format TEXT NOT NULL, task TEXT NOT NULL
             );
             UPDATE videos SET task=json_set(task,'$.status','queued','$.speed',0,'$.phase','')
             WHERE json_extract(task,'$.status')='running';",
        )?;
        let service = Arc::new(Self {
            home: home.to_owned(),
            key,
            events,
            store: Mutex::new(Store {
                db,
                workers: HashMap::new(),
                limit,
                closing: false,
            }),
            idle: Notify::new(),
            probes: Semaphore::new(3),
        });
        {
            let mut store = service.store.lock().await;
            service.schedule(&mut store)?;
        }
        Ok(service)
    }

    pub async fn set_limit(self: &Arc<Self>, limit: usize) -> Result<()> {
        let mut store = self.store.lock().await;
        store.limit = limit;
        self.schedule(&mut store)
    }

    pub async fn list(&self) -> Result<Vec<Value>> {
        let store = self.store.lock().await;
        let mut statement = store
            .db
            .prepare("SELECT task FROM videos ORDER BY rowid DESC")?;
        let mut tasks = Vec::new();
        for row in statement.query_map([], |row| row.get::<_, String>(0))? {
            tasks.push(serde_json::from_str(&row?)?);
        }
        Ok(tasks)
    }

    pub async fn task(&self, id: &str) -> Result<Option<Value>> {
        self.store.lock().await.task(id)
    }

    pub async fn formats(&self, url: &str) -> Result<Value> {
        let _permit = self.probes.acquire().await?;
        let req = json!({"action":"formats","url":url});
        timeout(Duration::from_secs(100), self.run(req, None))
            .await
            .context("视频解析超时")?
    }

    pub async fn add(self: &Arc<Self>, url: &str, format: &str, dir: &str) -> Result<Value> {
        ensure!(
            url.starts_with("https://") || url.starts_with("http://"),
            "请输入 HTTP 或 HTTPS 网址"
        );
        let mut store = self.store.lock().await;
        ensure!(!store.closing, "正在关闭下载服务");
        let id = format!("v-{}", Uuid::new_v4());
        let task = json!({
            "id":id, "provider":"video", "name":"视频", "status":"queued",
            "size":-1, "downloaded":0, "speed":0, "eta":-1, "phase":"",
            "saveDir":dir, "filePath":"", "createdAt":millis(), "finishedAt":0, "error":""
        });
        store.db.execute(
            "INSERT INTO videos(id,url,format,task) VALUES(?,?,?,?)",
            params![id, self.key.seal(&id, url)?, format, task.to_string()],
        )?;
        self.updated(&task);
        self.schedule(&mut store)?;
        Ok(json!({"added":[task],"errors":[]}))
    }

    fn updated(&self, task: &Value) {
        let _ = self.events.send(Arc::new(
            json!({"event":"tasks","data":{"updated":[task],"removed":[]}}),
        ));
    }

    fn schedule(self: &Arc<Self>, store: &mut Store) -> Result<()> {
        while !store.closing && store.workers.len() < store.limit {
            let next = store.db.query_row(
                "SELECT id,url,format,task FROM videos WHERE json_extract(task,'$.status')='queued' ORDER BY rowid LIMIT 1",
                [], |r| Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?, r.get::<_, String>(2)?, r.get::<_, String>(3)?))
            ).optional()?;
            let Some((id, url, format, raw)) = next else {
                break;
            };
            if store.workers.contains_key(&id) {
                // 恢复操作可能紧跟在暂停之后，等原工作进程完全退出。
                break;
            }
            let mut task: Value = serde_json::from_str(&raw)?;
            let dir = task["saveDir"]
                .as_str()
                .context("视频任务缺少下载目录")?
                .to_owned();
            task["status"] = json!("running");
            task["phase"] = json!("解析中");
            store.save(&task)?;
            self.updated(&task);
            let (stop, cancel) = oneshot::channel();
            store.workers.insert(id.clone(), Some(stop));
            let videos = self.clone();
            tokio::spawn(async move {
                let result = match videos.key.open(&id, url) {
                    Ok(url) => {
                        let request = json!({"action":"download", "id":id, "url":url, "saveDir":dir, "format":format});
                        videos.run(request, Some(cancel)).await
                    }
                    Err(error) => Err(error),
                };
                let mut store = videos.store.lock().await;
                store.workers.remove(&id);
                if let Err(error) = videos.finish(&store, &id, &dir, result) {
                    eprintln!("记录视频结果失败，{error}");
                }
                if let Err(error) = videos.schedule(&mut store) {
                    eprintln!("调度视频任务失败，{error}");
                }
                if store.workers.is_empty() {
                    videos.idle.notify_one();
                }
            });
        }
        Ok(())
    }

    fn finish(&self, store: &Store, id: &str, dir: &str, result: Result<Value>) -> Result<()> {
        let Some(mut task) = store.task(id)? else {
            return cleanup(dir, id);
        };
        if task["status"] != "running" || store.closing {
            return Ok(());
        }
        task["speed"] = json!(0);
        task["phase"] = json!("");
        task["finishedAt"] = json!(millis());
        match result {
            Ok(mut data) => {
                task["status"] = json!("completed");
                task["filePath"] = data["filePath"].take();
                task["name"] = data["name"].take();
                task["downloaded"] = data["size"].clone();
                task["size"] = data["size"].take();
            }
            Err(error) => {
                task["status"] = json!("failed");
                task["error"] = json!(format!("{error:#}"));
            }
        }
        store.save(&task)?;
        self.updated(&task);
        if task["status"] == "completed" {
            cleanup(dir, id)?;
        }
        Ok(())
    }

    async fn progress(&self, id: &str, data: Value) -> Result<()> {
        let store = self.store.lock().await;
        let Some(mut task) = store.task(id)? else {
            return Ok(());
        };
        if task["status"] != "running" || store.closing {
            return Ok(());
        }
        let renamed = data["name"] != task["name"];
        for field in ["name", "size", "downloaded", "speed", "phase"] {
            task[field] = data[field].clone();
        }
        store.save(&task)?;
        if renamed {
            self.updated(&task);
        }
        let _ = self.events.send(Arc::new(
            json!({"event":"progress","data":{"items":[task]}}),
        ));
        Ok(())
    }

    pub async fn control(self: &Arc<Self>, id: &str, method: &str) -> Result<()> {
        let mut store = self.store.lock().await;
        let mut task = store.task(id)?.context("找不到该视频任务")?;
        let status = task["status"].as_str().context("视频任务状态异常")?;
        match method {
            "cancelTask" => {
                store.db.execute("DELETE FROM videos WHERE id=?", [id])?;
                store.stop(id);
                let _ = self.events.send(Arc::new(
                    json!({"event":"tasks","data":{"removed":[id],"updated":[]}}),
                ));
                if !store.workers.contains_key(id) {
                    cleanup(task["saveDir"].as_str().context("任务缺少下载目录")?, id)?;
                }
                return Ok(());
            }
            "pause" if matches!(status, "running" | "queued") => {
                task["status"] = json!("paused");
            }
            "resume" | "retry" if matches!(status, "paused" | "failed") => {
                task["status"] = json!("queued");
                task["finishedAt"] = json!(0);
                task["error"] = json!("");
            }
            _ => return Ok(()),
        }
        task["phase"] = json!("");
        task["speed"] = json!(0);
        store.save(&task)?;
        if method == "pause" {
            store.stop(id);
        }
        self.updated(&task);
        self.schedule(&mut store)
    }

    pub async fn shutdown(&self) {
        {
            let mut store = self.store.lock().await;
            store.closing = true;
            for stop in store.workers.values_mut().filter_map(Option::take) {
                let _ = stop.send(());
            }
        }
        if !self.store.lock().await.workers.is_empty() {
            let _ = timeout(Duration::from_secs(6), self.idle.notified()).await;
        }
    }

    async fn run(&self, request: Value, cancel: Option<oneshot::Receiver<()>>) -> Result<Value> {
        let bin = env::current_exe()?;
        let contents = bin
            .parent()
            .and_then(Path::parent)
            .context("应用程序路径异常")?;
        let video = contents.join("Resources/video");
        let (python, worker) = if bin
            .parent()
            .and_then(Path::file_name)
            .is_some_and(|name| name == "MacOS")
        {
            (video.join("python/bin/python3"), video.join("worker.py"))
        } else {
            let root = bin
                .ancestors()
                .find(|dir| dir.ends_with("build"))
                .and_then(Path::parent)
                .context("请使用 macos/build.sh 构建视频组件")?;
            (
                root.join("build/video-venv/bin/python"),
                root.join("macos/video/worker.py"),
            )
        };
        let mut child = Command::new(python)
            .arg("-I")
            .arg("-B")
            .arg(worker)
            .env("LINK_DOWNLOADER_VIDEO_DATA", &self.home)
            .env("LINK_DOWNLOADER_VIDEO_WATCH_STDIN", "1")
            .env("TMPDIR", self.home.join("tmp"))
            .process_group(0)
            .kill_on_drop(true)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .spawn()
            .context("启动视频解析组件，请检查 Python 运行时")?;
        let group = WorkerGroup(child.id().context("读取视频进程号")? as i32);
        let mut input = child.stdin.take().context("视频输入管道")?;
        let mut bytes = serde_json::to_vec(&request)?;
        bytes.push(b'\n');
        input.write_all(&bytes).await?;
        let mut lines = BufReader::new(child.stdout.take().context("视频输出管道")?).lines();
        let read = async {
            while let Some(line) = lines.next_line().await? {
                let mut msg: Value = serde_json::from_str(&line)?;
                if let Some(error) = msg["error"].as_str() {
                    bail!("{error}");
                }
                if msg["result"].is_object() {
                    return Ok(msg["result"].take());
                }
                if let Some(id) = request["id"].as_str() {
                    self.progress(id, msg["progress"].take()).await?;
                }
            }
            bail!("视频组件提前退出")
        };
        let result = if let Some(cancel) = cancel {
            tokio::select! {
                result = read => result,
                _ = cancel => {
                    drop(group);
                    child.wait().await?;
                    bail!("视频任务已停止")
                }
            }
        } else {
            read.await
        };
        let status = child.wait().await?;
        std::mem::forget(group);
        let result = result?;
        ensure!(status.success(), "视频组件退出异常");
        Ok(result)
    }
}

// 同时停止 yt-dlp 和由它启动的 FFmpeg。
struct WorkerGroup(i32);

impl Drop for WorkerGroup {
    fn drop(&mut self) {
        unsafe {
            libc::killpg(self.0, libc::SIGKILL);
        }
    }
}

fn cleanup(dir: &str, id: &str) -> Result<()> {
    let base = Path::new(dir).join(".link-downloader");
    ensure!(
        id.strip_prefix("v-")
            .and_then(|s| Uuid::parse_str(s).ok())
            .is_some(),
        "视频任务编号异常"
    );
    ensure!(!base.is_symlink(), "暂存目录指向其他位置");
    let stage = base.join(id);
    if stage.try_exists()? {
        fs::remove_dir_all(stage)?;
    }
    Ok(())
}
