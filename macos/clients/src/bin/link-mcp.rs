#[path = "link-mcp/tasks.rs"]
mod tasks;

use link_clients::{
    DetectArgs, DownloadBatchArgs, FilterArgs, ListDirArgs, NoArgs, OpenShareArgs, SessionArgs,
    ShareDownloadArgs, TaskArgs, TreeArgs, VideoDownloadArgs, VideoFormatsArgs, request,
};
use link_transport::RpcError;
use rmcp::{
    ErrorData, RoleServer, ServerHandler, ServiceExt,
    handler::server::{router::tool::ToolRouter, wrapper::Parameters},
    model::{
        CallToolResult, Implementation, ListResourcesResult, PaginatedRequestParams,
        ProtocolVersion, ReadResourceRequestParams, ReadResourceResponse, ServerCapabilities,
        ServerConfig, SubscribeRequestParams, UnsubscribeRequestParams,
    },
    service::RequestContext,
    tool, tool_handler, tool_router,
    transport::stdio,
};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::borrow::Cow;
use tasks::{TaskResource, list_tasks};

struct LinkDownloader {
    tool_router: ToolRouter<Self>,
    tasks: TaskResource,
}

#[derive(Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct DownloadArgs {
    /// 要下载的 HTTP 或 HTTPS 直链。
    url: String,
    /// 保存目录，省略时使用应用设置中的默认目录。
    save_dir: Option<String>,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct AccountStatus {
    provider: String,
    provider_name: String,
    logged_in: bool,
    expired: bool,
    checked: bool,
    is_vip: bool,
    expires_at: i64,
    can_login: bool,
}

#[derive(Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
struct TelegramStatus {
    logged_in: bool,
    has_api: bool,
}

#[tool_router]
impl LinkDownloader {
    #[tool(
        description = "识别分享链接和 HTTP 直链。分享链接对象可直接交给 open_share。",
        annotations(read_only_hint = true, open_world_hint = false)
    )]
    async fn detect(&self, Parameters(args): Parameters<DetectArgs>) -> CallToolResult {
        run("detect", args).await
    }

    #[tool(
        description = "打开分享并返回 sessionId 与根目录条目。pwd 用于分享提取码或解密密钥。",
        annotations(read_only_hint = true)
    )]
    async fn open_share(&self, Parameters(args): Parameters<OpenShareArgs>) -> CallToolResult {
        run("openShare", args).await
    }

    #[tool(
        description = "查看分享目录。dirId 省略时查看根目录。",
        annotations(read_only_hint = true)
    )]
    async fn list_dir(&self, Parameters(args): Parameters<ListDirArgs>) -> CallToolResult {
        run("listDir", args).await
    }

    #[tool(
        description = "递归遍历分享目录。结果 dirs 按目录 ID 索引，failed 和 truncated 反映遍历范围。",
        annotations(read_only_hint = true)
    )]
    async fn list_tree(&self, Parameters(args): Parameters<TreeArgs>) -> CallToolResult {
        run("listTree", args).await
    }

    #[tool(
        description = "在分享中按名称、扩展名和文件大小筛选文件。返回条目可提交给 download_share。",
        annotations(read_only_hint = true)
    )]
    async fn filter_files(&self, Parameters(args): Parameters<FilterArgs>) -> CallToolResult {
        run("filterFiles", args).await
    }

    #[tool(
        description = "释放分享会话。已创建的任务继续执行。",
        annotations(
            destructive_hint = false,
            idempotent_hint = true,
            open_world_hint = false
        )
    )]
    async fn close_share(&self, Parameters(args): Parameters<SessionArgs>) -> CallToolResult {
        run("closeShare", args).await
    }

    #[tool(
        description = "将一个 HTTP 直链加入下载队列，并返回 added 中的任务 ID。",
        annotations(destructive_hint = false)
    )]
    async fn download(&self, Parameters(args): Parameters<DownloadArgs>) -> CallToolResult {
        let batch = DownloadBatchArgs {
            urls: vec![args.url],
            save_dir: args.save_dir,
        };
        queue_download("download", batch).await
    }

    #[tool(
        description = "批量将 HTTP 直链加入下载队列，并返回 added 中的任务 ID 和入队错误。",
        annotations(destructive_hint = false)
    )]
    async fn download_batch(
        &self,
        Parameters(args): Parameters<DownloadBatchArgs>,
    ) -> CallToolResult {
        queue_download("download", args).await
    }

    #[tool(
        description = "将列目录或筛选返回的文件条目加入下载队列，并返回 added 中的任务 ID。要下载整个目录时，先用 filter_files 展开目录中的文件。"
    )]
    async fn download_share(
        &self,
        Parameters(args): Parameters<ShareDownloadArgs>,
    ) -> CallToolResult {
        if args.entries.0.iter().any(|entry| entry.is_dir) {
            return failure(
                "files_required",
                "请先用 filter_files 遍历目录，然后提交返回的文件条目。",
            );
        }
        queue_download("addShareTasks", args).await
    }

    #[tool(
        description = "列出视频网页可下载的格式和格式 ID。",
        annotations(read_only_hint = true)
    )]
    async fn video_formats(
        &self,
        Parameters(args): Parameters<VideoFormatsArgs>,
    ) -> CallToolResult {
        run("videoFormats", args).await
    }

    #[tool(
        description = "按 video_formats 返回的格式 ID 添加视频任务。format 省略时使用默认格式。"
    )]
    async fn download_video(
        &self,
        Parameters(args): Parameters<VideoDownloadArgs>,
    ) -> CallToolResult {
        queue_download("downloadVideo", args).await
    }

    #[tool(
        description = "查询所有下载任务及状态。",
        annotations(read_only_hint = true, open_world_hint = false)
    )]
    async fn list_tasks(&self, Parameters(_): Parameters<NoArgs>) -> CallToolResult {
        tool_result(list_tasks().await.map(|snapshot| {
            let mut result = json!({"result":snapshot.tasks});
            if !snapshot.issues.is_empty() {
                result["unavailable"] = json!(snapshot.issues.into_keys().collect::<Vec<_>>());
            }
            result
        }))
    }

    #[tool(
        description = "按任务 ID 查询当前状态、进度及保存路径。",
        annotations(read_only_hint = true, open_world_hint = false)
    )]
    async fn task(&self, Parameters(args): Parameters<TaskArgs>) -> CallToolResult {
        tool_result(request("task", args).await.map(|mut task| {
            public_task_error(&mut task);
            task
        }))
    }

    #[tool(
        description = "按任务 ID 暂停下载，保留已有进度。",
        annotations(
            destructive_hint = false,
            idempotent_hint = true,
            open_world_hint = false
        )
    )]
    async fn pause(&self, Parameters(args): Parameters<TaskArgs>) -> CallToolResult {
        run("pause", args).await
    }

    #[tool(
        description = "按任务 ID 恢复下载。",
        annotations(destructive_hint = false)
    )]
    async fn resume(&self, Parameters(args): Parameters<TaskArgs>) -> CallToolResult {
        run("resume", args).await
    }

    #[tool(
        description = "按任务 ID 重试下载。",
        annotations(destructive_hint = false)
    )]
    async fn retry(&self, Parameters(args): Parameters<TaskArgs>) -> CallToolResult {
        run("retry", args).await
    }

    #[tool(description = "按任务 ID 取消下载。")]
    async fn cancel(&self, Parameters(args): Parameters<TaskArgs>) -> CallToolResult {
        run("cancelTask", args).await
    }

    #[tool(
        description = "查询各网盘的登录状态和有效期。账号登录在 Link Downloader 界面完成。",
        annotations(read_only_hint = true, open_world_hint = false)
    )]
    async fn accounts(&self, Parameters(args): Parameters<NoArgs>) -> CallToolResult {
        tool_result(account_status::<Vec<AccountStatus>>("accounts", args).await)
    }

    #[tool(
        description = "查询 Telegram 登录状态及 API 配置是否可用。",
        annotations(read_only_hint = true, open_world_hint = false)
    )]
    async fn telegram_status(&self, Parameters(args): Parameters<NoArgs>) -> CallToolResult {
        tool_result(account_status::<TelegramStatus>("tgStatus", args).await)
    }
}

#[tool_handler(router = self.tool_router)]
impl ServerHandler for LinkDownloader {
    fn get_info(&self) -> ServerConfig {
        let capabilities = ServerCapabilities::builder()
            .enable_tools()
            .enable_resources()
            .enable_resources_subscribe()
            .build();
        ServerConfig::new(capabilities)
            .with_server_info(Implementation::new("link-mcp", env!("CARGO_PKG_VERSION")))
            .with_instructions("下载工具提交异步任务，使用 task 查询 added 中的 ID，或订阅 linkdownloader://tasks。网盘登录在 Link Downloader 界面完成。Telegram 配置和登录使用 linkctl 的 tg 系列调用。")
    }

    fn supported_protocol_versions(&self) -> Cow<'static, [ProtocolVersion]> {
        Cow::Borrowed(ProtocolVersion::known_up_to(&ProtocolVersion::V_2025_11_25))
    }

    async fn list_resources(
        &self,
        _: Option<PaginatedRequestParams>,
        _: RequestContext<RoleServer>,
    ) -> Result<ListResourcesResult, ErrorData> {
        Ok(TaskResource::list())
    }

    async fn read_resource(
        &self,
        request: ReadResourceRequestParams,
        _: RequestContext<RoleServer>,
    ) -> Result<ReadResourceResponse, ErrorData> {
        TaskResource::read(&request.uri).await.map(Into::into)
    }

    async fn subscribe(
        &self,
        request: SubscribeRequestParams,
        context: RequestContext<RoleServer>,
    ) -> Result<(), ErrorData> {
        self.tasks.subscribe(&request.uri, context.peer).await
    }

    async fn unsubscribe(
        &self,
        request: UnsubscribeRequestParams,
        _: RequestContext<RoleServer>,
    ) -> Result<(), ErrorData> {
        self.tasks.unsubscribe(&request.uri).await
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> anyhow::Result<()> {
    let service = LinkDownloader {
        tool_router: LinkDownloader::tool_router(),
        tasks: TaskResource::default(),
    }
    .serve(stdio())
    .await?;
    service.waiting().await?;
    Ok(())
}

async fn run(method: &str, args: impl Serialize) -> CallToolResult {
    tool_result(request(method, args).await)
}

async fn account_status<T: serde::de::DeserializeOwned + Serialize>(
    method: &str,
    args: NoArgs,
) -> anyhow::Result<Value> {
    let state: T = serde_json::from_value(request(method, args).await?)?;
    Ok(serde_json::to_value(state)?)
}

async fn queue_download(method: &str, args: impl Serialize) -> CallToolResult {
    tool_result(request(method, args).await.map(|mut result| {
        // 入队错误可能带含授权参数的原始 URL，详细信息留给本地客户端。
        if let Some(errors) = result.get_mut("errors").and_then(Value::as_array_mut) {
            for error in errors {
                *error = json!("有一项未加入队列，可用 linkctl 查看原因。");
            }
        }
        if let Some(added) = result.get_mut("added").and_then(Value::as_array_mut) {
            for task in added {
                public_task_error(task);
            }
        }
        result
    }))
}

fn public_task_error(task: &mut Value) {
    if task
        .get("error")
        .and_then(Value::as_str)
        .is_some_and(|error| !error.is_empty())
    {
        let (code, message) = error_detail(task.get("code").and_then(Value::as_str));
        task["code"] = json!(code);
        task["error"] = json!(message);
    }
}

fn tool_result(result: anyhow::Result<Value>) -> CallToolResult {
    match result {
        Ok(value) if value.is_object() => CallToolResult::structured(value),
        Ok(value) => CallToolResult::structured(json!({ "result": value })),
        Err(error) => {
            let (code, message) = rpc_error_detail(&error);
            failure(code, message)
        }
    }
}

fn failure(code: &str, message: &str) -> CallToolResult {
    CallToolResult::structured_error(json!({ "code": code, "error": message }))
}

fn rpc_error_detail(error: &anyhow::Error) -> (&'static str, &'static str) {
    error_detail(
        error
            .downcast_ref::<RpcError>()
            .map(|error| error.code.as_str()),
    )
}

fn error_detail(code: Option<&str>) -> (&'static str, &'static str) {
    match code {
        Some("session_expired") => ("session_expired", "分享会话已过期，请重新打开分享。"),
        Some("not_found") => ("not_found", "后端未找到指定资源。"),
        Some("password_required") => ("password_required", "请检查分享提取码或解密密钥。"),
        Some("login_required") => ("login_required", "请在 Link Downloader 中登录对应平台。"),
        Some("login_expired") => (
            "login_expired",
            "登录已过期，请在 Link Downloader 中重新登录。",
        ),
        Some("api_required") => ("api_required", "请在 Link Downloader 中配置 Telegram API。"),
        Some("proxy") => ("proxy", "请检查 Link Downloader 的代理设置。"),
        Some("network") => ("network", "连接服务失败，请检查网络。"),
        Some("http") => ("http", "远端服务返回 HTTP 错误。"),
        Some("cloud_full") => ("cloud_full", "网盘空间不足。"),
        Some("disk_full") => ("disk_full", "磁盘空间不足。"),
        Some("disk_write") => ("disk_write", "写入目标磁盘失败。"),
        Some("cancelled") => ("cancelled", "请求已取消。"),
        _ => (
            "request_failed",
            "下载服务调用失败，请在 Link Downloader 或 linkctl 中查看详情。",
        ),
    }
}
