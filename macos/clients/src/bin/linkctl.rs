use std::{
    io::{self, Write},
    process::ExitCode,
};

use anyhow::{Context, Result, ensure};
use clap::{Parser, Subcommand, ValueEnum, error::ErrorKind};
use link_clients::{
    DetectArgs, DownloadBatchArgs, FilterArgs, ListDirArgs, NoArgs, OpenShareArgs, SessionArgs,
    ShareDownloadArgs, TaskArgs, TreeArgs, VideoDownloadArgs, VideoFormatsArgs, request,
};
use serde_json::{Value, json};

#[derive(Parser)]
#[command(version, about = "Link Downloader 命令行客户端")]
struct Cli {
    #[command(subcommand)]
    command: Command,
}

#[derive(Subcommand)]
enum Command {
    /// 启动下载服务并等待它就绪。
    Ensure,
    /// 管理下载服务的登录时启动设置。
    Login { action: LoginAction },
    /// 从文字中识别分享链接和 HTTP 直链。
    Detect(DetectArgs),
    /// 用识别结果中的链接对象解析分享并取得 sessionId。
    OpenShare(OpenShareArgs),
    /// 查看一个分享目录。
    ListDir(ListDirArgs),
    /// 递归列出分享目录。
    ListTree(TreeArgs),
    /// 在分享目录中筛选文件。
    FilterFiles(FilterArgs),
    /// 释放分享会话。
    CloseShare(SessionArgs),
    /// 将一个或多个 HTTP 直链加入下载队列。
    Download(DownloadBatchArgs),
    /// 将选中的分享文件或目录加入下载队列。
    DownloadShare(ShareDownloadArgs),
    /// 查询视频页面提供的格式。
    VideoFormats(VideoFormatsArgs),
    /// 将指定格式的视频加入下载队列。
    DownloadVideo(VideoDownloadArgs),
    /// 查询下载队列中的所有任务。
    ListTasks,
    /// 按 ID 查询一个下载任务。
    Task(TaskArgs),
    /// 按 ID 暂停一个下载任务。
    Pause(TaskArgs),
    /// 按 ID 恢复一个下载任务。
    Resume(TaskArgs),
    /// 按 ID 重试一个下载任务。
    Retry(TaskArgs),
    /// 按 ID 取消一个下载任务。
    Cancel(TaskArgs),
    /// 查询网盘账号状态。
    Accounts,
    /// 查询下载服务设置。
    Settings,
    /// 持续输出下载服务的 JSON Lines 事件。
    Watch,
    /// 调用后端方法。参数填「-」时从标准输入读取 JSON。
    Call {
        method: String,
        params: Option<String>,
    },
}

#[derive(Clone, Copy, ValueEnum)]
enum LoginAction {
    Enable,
    Disable,
    Status,
}

impl LoginAction {
    fn as_str(self) -> &'static str {
        match self {
            Self::Enable => "enable",
            Self::Disable => "disable",
            Self::Status => "status",
        }
    }
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> ExitCode {
    let cli = match Cli::try_parse() {
        Ok(cli) => cli,
        Err(error)
            if matches!(
                error.kind(),
                ErrorKind::DisplayHelp | ErrorKind::DisplayVersion
            ) =>
        {
            return match error.print() {
                Ok(()) => ExitCode::SUCCESS,
                Err(error) => report_error(error, ExitCode::FAILURE),
            };
        }
        Err(error) => return report_error(error, ExitCode::from(2)),
    };

    match cli.command.run().await {
        Ok(()) => ExitCode::SUCCESS,
        Err(error) => {
            let value = match error.downcast_ref::<link_transport::RpcError>() {
                Some(error) => json!({"error": error.message, "code": error.code}),
                None => json!({"error": format!("{error:#}")}),
            };
            eprintln!("{value}");
            ExitCode::FAILURE
        }
    }
}

fn report_error(error: impl ToString, code: ExitCode) -> ExitCode {
    eprintln!("{}", json!({ "error": error.to_string() }));
    code
}

impl Command {
    async fn run(self) -> Result<()> {
        let result = match self {
            Self::Ensure => {
                link_transport::ensure().await?;
                json!({ "running": true })
            }
            Self::Login { action } => link_transport::login(action.as_str()).await?,
            Self::Detect(args) => request("detect", args).await?,
            Self::OpenShare(args) => request("openShare", args).await?,
            Self::ListDir(args) => request("listDir", args).await?,
            Self::ListTree(args) => request("listTree", args).await?,
            Self::FilterFiles(args) => request("filterFiles", args).await?,
            Self::CloseShare(args) => request("closeShare", args).await?,
            Self::Download(args) => request("download", args).await?,
            Self::DownloadShare(args) => request("addShareTasks", args).await?,
            Self::VideoFormats(args) => request("videoFormats", args).await?,
            Self::DownloadVideo(args) => request("downloadVideo", args).await?,
            Self::ListTasks => {
                let snapshot = link_clients::task_snapshot().await?;
                if !snapshot.issues.is_empty() {
                    eprintln!("{}", json!({"issues": snapshot.issues}));
                }
                ensure!(snapshot.issues.len() < 2, "下载队列读取失败");
                Value::Array(snapshot.tasks)
            }
            Self::Task(args) => request("task", args).await?,
            Self::Pause(args) => request("pause", args).await?,
            Self::Resume(args) => request("resume", args).await?,
            Self::Retry(args) => request("retry", args).await?,
            Self::Cancel(args) => request("cancelTask", args).await?,
            Self::Accounts => request("accounts", NoArgs {}).await?,
            Self::Settings => request("getSettings", NoArgs {}).await?,
            Self::Watch => return watch().await,
            Self::Call { method, params } => {
                link_transport::call(&method, read_call_params(params.as_deref())?).await?
            }
        };

        let mut stdout = io::stdout().lock();
        serde_json::to_writer(&mut stdout, &result)?;
        writeln!(stdout)?;
        Ok(())
    }
}

fn read_call_params(params: Option<&str>) -> Result<Value> {
    let value: Value = match params {
        Some("-") => {
            serde_json::from_reader(io::stdin().lock()).context("读取标准输入中的 JSON 参数")?
        }
        Some(json) => serde_json::from_str(json).context("解析 JSON 参数")?,
        None => json!({}),
    };
    ensure!(value.is_object(), "后端方法的 JSON 参数须为对象");
    Ok(value)
}

async fn watch() -> Result<()> {
    let mut events = link_transport::subscribe().await?;
    let mut stdout = io::stdout().lock();
    while let Some(line) = events.next_line().await? {
        writeln!(stdout, "{line}")?;
        stdout.flush()?;
    }
    Ok(())
}
