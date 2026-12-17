use crate::{Events, engine::Engine, secrets::Keys, video::Videos};
use anyhow::{Context, Result, bail, ensure};
use link_transport::RpcError;
use serde::Deserialize;
use serde_json::{Map, Value, json};
use std::{
    collections::HashSet,
    env, fs,
    path::{Path, PathBuf},
    sync::Arc,
    time::Duration,
};
use tokio::{
    sync::{Mutex, OnceCell, broadcast},
    time::timeout,
};

pub struct Service {
    home: PathBuf,
    keys: Keys,
    pan: Mutex<Option<Engine>>,
    videos: OnceCell<Arc<Videos>>,
    pub events: Events,
}

impl Service {
    pub fn new(home: &Path) -> Result<Self> {
        let (events, _) = broadcast::channel(256);
        Ok(Self {
            home: home.to_owned(),
            keys: Keys::load(home)?,
            pan: Mutex::new(None),
            videos: OnceCell::new(),
            events,
        })
    }

    pub async fn restore(&self) {
        // 登录时主动恢复已有队列。初始化失败的组件可在下一次请求时重试。
        let (pan, videos) = tokio::join!(self.engine(), self.video_queue());
        if let Err(error) = pan {
            eprintln!("启动网盘和直链引擎失败，{error:#}");
        }
        if let Err(error) = videos {
            eprintln!("打开视频队列失败，{error:#}");
        }
    }

    async fn engine(&self) -> Result<Engine> {
        let mut pan = self.pan.lock().await;
        if let Some(engine) = pan.as_ref().filter(|e| !e.is_closed()) {
            return Ok(engine.clone());
        }
        let engine =
            Engine::start(&self.home, self.keys.engine.clone(), self.events.clone()).await?;
        *pan = Some(engine.clone());
        Ok(engine)
    }

    async fn video_queue(&self) -> Result<&Arc<Videos>> {
        self.videos
            .get_or_try_init(|| async {
                let limit = self
                    .saved_settings()
                    .and_then(|prefs| concurrency(&prefs))
                    .unwrap_or_else(|error| {
                        eprintln!("读取下载设置失败，视频队列暂用单任务模式，{error:#}");
                        1
                    });
                Videos::open(
                    &self.home,
                    self.keys.video.clone(),
                    self.events.clone(),
                    limit,
                )
                .await
            })
            .await
    }

    // settings.json 由 Go 队列独占写入。视频启动与入队只使用已提交的配置。
    fn saved_settings(&self) -> Result<Value> {
        let path = self.home.join("pan/settings.json");
        if path.try_exists()? {
            return Ok(serde_json::from_slice(&fs::read(path)?)?);
        }
        let downloads =
            PathBuf::from(env::var_os("HOME").context("请设置 HOME")?).join("Downloads");
        Ok(json!({"downloadDir":downloads,"maxConcurrent":3}))
    }

    pub async fn shutdown(&self) {
        let videos = async {
            if let Some(queue) = self.videos.get() {
                queue.shutdown().await;
            }
        };
        let pan = async {
            if let Some(engine) = self.pan.lock().await.take() {
                engine.shutdown().await;
            }
        };
        tokio::join!(pan, videos);
    }

    async fn snapshot(&self) -> (Vec<Value>, Map<String, Value>) {
        let pan = async {
            let value = self.engine().await?.call("listTasks", json!({})).await?;
            Ok::<Vec<Value>, anyhow::Error>(serde_json::from_value(value)?)
        };
        let video = async { self.video_queue().await?.list().await };
        let limit = Duration::from_secs(3);
        let (pan, video) = tokio::join!(timeout(limit, pan), timeout(limit, video));
        let mut tasks = Vec::new();
        let mut issues = Map::new();
        for (name, result) in [("pan", pan), ("video", video)] {
            match result.context("任务列表读取超时").and_then(|rows| rows) {
                Ok(rows) => tasks.extend(rows),
                Err(error) => {
                    issues.insert(name.to_owned(), json!(format!("{error:#}")));
                }
            }
        }
        tasks.sort_by_key(|task| std::cmp::Reverse(task["createdAt"].as_u64()));
        (tasks, issues)
    }

    async fn control(&self, method: &str, id: &str) -> Result<()> {
        if id.starts_with("v-") {
            return self.video_queue().await?.control(id, method).await;
        }
        let (method, params) = match method {
            "cancelTask" => ("removeMany", json!({"ids":[id], "deleteFile":false})),
            "retry" => ("resume", json!({"id":id})),
            _ => (method, json!({"id":id})),
        };
        self.engine().await?.call(method, params).await?;
        Ok(())
    }

    async fn group(&self, method: &str, mut params: Value) -> Result<Value> {
        let explicit = method.ends_with("Many");
        let mut targets = Vec::new();
        if explicit {
            let ids: Vec<String> = serde_json::from_value(params["ids"].take())?;
            let (video_ids, pan_ids): (Vec<_>, Vec<_>) =
                ids.into_iter().partition(|id| id.starts_with("v-"));
            targets = video_ids;
            ensure!(
                targets.is_empty() || params["deleteFile"] != true,
                "视频任务支持移除记录，成品文件请在 Finder 中管理"
            );
            params["ids"] = json!(pan_ids);
        }
        let pan = async {
            if explicit && params["ids"].as_array().is_some_and(Vec::is_empty) {
                return Ok(Value::Null);
            }
            self.engine().await?.call(method, params).await
        };
        let video = async {
            if explicit && targets.is_empty() {
                return Ok::<_, anyhow::Error>(0);
            }
            let queue = self.video_queue().await?;
            if !explicit {
                for task in queue.list().await? {
                    let include = match method {
                        "clearCompleted" => task["status"] == "completed",
                        "retryFailed" => task["status"] == "failed",
                        _ => true,
                    };
                    if include {
                        targets.push(required(&task, "id")?.to_owned());
                    }
                }
            }
            let action = match method {
                "pauseMany" | "pauseAll" => "pause",
                "removeMany" | "clearCompleted" => "cancelTask",
                _ => "resume",
            };
            for id in &targets {
                queue.control(id, action).await?;
            }
            Ok(targets.len() as u64)
        };
        let (pan, video) = tokio::join!(pan, video);
        let result = pan.context("网盘和直链操作失败，请刷新任务列表")?;
        let count = video.context("视频操作失败，请刷新任务列表")?;
        if method == "retryFailed" {
            return Ok(json!(result.as_u64().context("重试计数异常")? + count));
        }
        Ok(result)
    }

    pub async fn dispatch(&self, method: &str, mut params: Value) -> Result<Value> {
        ensure!(params.is_object(), "params 应为 JSON 对象");
        if let Some(dir) = params["saveDir"].as_str().filter(|s| !s.is_empty()) {
            ensure!(Path::new(dir).is_absolute(), "保存目录须为绝对路径");
        }
        match method {
            "serviceVersion" => Ok(json!(env!("CARGO_PKG_VERSION"))),
            "download" => {
                let urls: Vec<String> = serde_json::from_value(params["urls"].take())?;
                ensure!(!urls.is_empty(), "请提供至少一个下载链接");
                params["ids"] = json!(urls);
                self.engine().await?.call("addDirect", params).await
            }
            "listTasks" | "taskSnapshot" => {
                let (tasks, issues) = self.snapshot().await;
                if method == "taskSnapshot" {
                    return Ok(json!({"tasks":tasks, "issues":issues}));
                }
                ensure!(issues.len() < 2, "下载队列读取失败，{issues:?}");
                Ok(Value::Array(tasks))
            }
            "task" => {
                let id = required(&params, "id")?;
                let task = if id.starts_with("v-") {
                    self.video_queue().await?.task(id).await?
                } else {
                    let row = self.engine().await?.call("getTask", params).await?;
                    (!row.is_null()).then_some(row)
                };
                task.ok_or_else(|| {
                    RpcError {
                        code: "not_found".into(),
                        message: "找不到该下载任务".into(),
                    }
                    .into()
                })
            }
            "pause" | "resume" | "retry" | "cancelTask" => {
                self.control(method, required(&params, "id")?).await?;
                Ok(Value::Null)
            }
            "pauseMany" | "resumeMany" | "removeMany" | "pauseAll" | "resumeAll"
            | "clearCompleted" | "retryFailed" => self.group(method, params).await,
            "listTree" | "filterFiles" => {
                if params["ids"].is_null() || params["ids"].as_array().is_some_and(Vec::is_empty) {
                    params["ids"] = json!([""]);
                }
                let tree = self
                    .engine()
                    .await?
                    .call(
                        "listTree",
                        json!({
                            "sessionId":required(&params,"sessionId")?, "ids":params["ids"]
                        }),
                    )
                    .await?;
                if method == "filterFiles" {
                    let filter: Filter = serde_json::from_value(params)?;
                    filter.apply(tree)
                } else {
                    Ok(tree)
                }
            }
            "videoFormats" => {
                self.video_queue()
                    .await?
                    .formats(required(&params, "url")?)
                    .await
            }
            "downloadVideo" => {
                let dir = match params["saveDir"].as_str().filter(|s| !s.is_empty()) {
                    Some(dir) => dir.to_owned(),
                    None => required(&self.saved_settings()?, "downloadDir")?.to_owned(),
                };
                self.video_queue()
                    .await?
                    .add(
                        required(&params, "url")?,
                        params["format"].as_str().unwrap_or("best"),
                        &dir,
                    )
                    .await
            }
            "saveSettings" => {
                let dir = required(&params["settings"], "downloadDir")?;
                ensure!(Path::new(dir).is_absolute(), "下载目录须为绝对路径");
                let settings = self.engine().await?.call(method, params).await?;
                if let Some(videos) = self.videos.get() {
                    videos.set_limit(concurrency(&settings)?).await?;
                }
                let _ = self
                    .events
                    .send(Arc::new(json!({"event":"settings","data":settings})));
                Ok(settings)
            }
            // 请求编号以及子进程生命周期由服务独占。
            "shutdown" | "cancel" | "debugStacks" => bail!("此方法仅供引擎内部使用"),
            _ => self.engine().await?.call(method, params).await,
        }
    }
}

fn required<'a>(input: &'a Value, key: &str) -> Result<&'a str> {
    input[key]
        .as_str()
        .filter(|v| !v.is_empty())
        .with_context(|| format!("请提供 {key}"))
}

fn concurrency(settings: &Value) -> Result<usize> {
    Ok(settings["maxConcurrent"].as_u64().context("缺少并发设置")? as usize)
}

#[derive(Deserialize, Default)]
#[serde(default, rename_all = "camelCase")]
struct Filter {
    pattern: String,
    extensions: Vec<String>,
    min_size: Option<u64>,
    max_size: Option<u64>,
}

impl Filter {
    fn apply(self, tree: Value) -> Result<Value> {
        ensure!(
            tree["failed"].as_u64().unwrap_or(0) == 0 && tree["truncated"] != true,
            "目录树只读取了一部分，请指定更小的目录范围"
        );
        let pattern = self.pattern.to_lowercase();
        let extensions: HashSet<_> = self
            .extensions
            .iter()
            .map(|e| e.trim_start_matches('.').to_lowercase())
            .collect();
        let mut files = Vec::new();
        for entries in tree["dirs"].as_object().context("目录结构异常")?.values() {
            for entry in entries.as_array().context("目录条目异常")? {
                if entry["isDir"] == true {
                    continue;
                }
                let name = required(entry, "name")?.to_lowercase();
                let ext = Path::new(&name).extension().and_then(|ext| ext.to_str());
                let size = entry["size"].as_u64();
                if name.contains(&pattern)
                    && (extensions.is_empty() || ext.is_some_and(|e| extensions.contains(e)))
                    && self
                        .min_size
                        .is_none_or(|min| size.is_some_and(|bytes| bytes >= min))
                    && self
                        .max_size
                        .is_none_or(|max| size.is_some_and(|bytes| bytes <= max))
                {
                    files.push(entry.clone());
                }
            }
        }
        Ok(Value::Array(files))
    }
}
