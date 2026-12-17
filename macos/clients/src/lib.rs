use std::collections::BTreeMap;

use clap::Args;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize, de::DeserializeOwned};
use serde_json::Value;

pub async fn request(method: &str, params: impl Serialize) -> anyhow::Result<Value> {
    link_transport::call(method, serde_json::to_value(params)?).await
}

#[derive(Deserialize)]
pub struct TaskSnapshot {
    pub tasks: Vec<Value>,
    pub issues: BTreeMap<String, String>,
}

pub async fn task_snapshot() -> anyhow::Result<TaskSnapshot> {
    Ok(serde_json::from_value(
        request("taskSnapshot", NoArgs {}).await?,
    )?)
}

#[derive(Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NoArgs {}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DetectArgs {
    /// 待识别的分享文字或 URL。
    pub text: String,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ShareLink {
    pub provider: String,
    pub id: String,
    pub url: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub provider_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pwd: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub extra: Option<BTreeMap<String, String>>,
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct OpenShareArgs {
    /// 链接识别结果 shares 中的单个对象。
    #[arg(value_name = "LINK_JSON", value_parser = parse_json::<ShareLink>)]
    pub link: ShareLink,
    /// 分享链接的提取码或解密密钥。
    #[arg(long)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pwd: Option<String>,
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct SessionArgs {
    /// 解析分享后返回的 sessionId。
    pub session_id: String,
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ListDirArgs {
    /// 解析分享后返回的 sessionId。
    pub session_id: String,
    /// 目录 ID，省略时列出根目录。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub dir_id: Option<String>,
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct TreeArgs {
    /// 解析分享后返回的 sessionId。
    pub session_id: String,
    /// 要递归遍历的目录 ID，省略时从根目录开始。
    #[arg(value_name = "DIR_ID", default_value = "")]
    #[serde(default = "root_ids")]
    pub ids: Vec<String>,
}

fn root_ids() -> Vec<String> {
    vec![String::new()]
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct FilterArgs {
    /// 解析分享后返回的 sessionId。
    pub session_id: String,
    /// 要筛选的目录 ID，省略时从根目录开始。
    #[arg(value_name = "DIR_ID")]
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub ids: Vec<String>,
    /// 文件名包含的文本，匹配时忽略大小写。
    #[arg(long)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub pattern: Option<String>,
    /// 扩展名，例如 mp4。可重复指定。
    #[arg(long = "extension", value_name = "EXT")]
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub extensions: Vec<String>,
    /// 文件大小下限，单位为字节。
    #[arg(long)]
    #[serde(skip_serializing_if = "Option::is_none")]
    #[schemars(range(min = 0))]
    pub min_size: Option<i64>,
    /// 文件大小上限，单位为字节。
    #[arg(long)]
    #[serde(skip_serializing_if = "Option::is_none")]
    #[schemars(range(min = 0))]
    pub max_size: Option<i64>,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct Entry {
    pub id: String,
    pub name: String,
    pub size: i64,
    pub is_dir: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub path: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mod_time: Option<i64>,
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct ShareDownloadArgs {
    /// 解析分享后返回的 sessionId。
    pub session_id: String,
    /// 列目录或筛选文件返回的条目组成的 JSON 数组。
    #[arg(value_name = "ENTRIES_JSON", value_parser = parse_json::<Entries>)]
    pub entries: Entries,
    /// 保存目录，省略时使用应用设置中的默认目录。
    #[arg(long)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub save_dir: Option<String>,
}

#[derive(Clone, Serialize, Deserialize, JsonSchema)]
#[serde(transparent)]
pub struct Entries(pub Vec<Entry>);

fn parse_json<T: DeserializeOwned>(json: &str) -> Result<T, serde_json::Error> {
    serde_json::from_str(json)
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct DownloadBatchArgs {
    /// 要下载的 HTTP 或 HTTPS 直链。
    #[arg(required = true, value_name = "URL")]
    #[schemars(length(min = 1))]
    pub urls: Vec<String>,
    /// 保存目录，省略时使用应用设置中的默认目录。
    #[arg(long)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub save_dir: Option<String>,
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TaskArgs {
    /// 提交下载时返回的任务 ID。
    pub id: String,
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct VideoFormatsArgs {
    /// 视频页面的 URL。
    pub url: String,
}

#[derive(Args, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub struct VideoDownloadArgs {
    /// 视频页面的 URL。
    pub url: String,
    /// 视频格式查询返回的格式 ID，省略时使用默认格式。
    #[arg(long)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub format: Option<String>,
    /// 保存目录，省略时使用应用设置中的默认目录。
    #[arg(long)]
    #[serde(skip_serializing_if = "Option::is_none")]
    pub save_dir: Option<String>,
}
