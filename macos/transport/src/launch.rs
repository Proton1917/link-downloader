use anyhow::{Context, Result, bail, ensure};
use serde::Serialize;
use serde_json::{Value, json};
use std::{
    env, fs,
    os::unix::fs::{DirBuilderExt, MetadataExt, PermissionsExt},
    path::{Path, PathBuf},
    process::Stdio,
};
use tokio::process::Command;

const LABEL: &str = "io.github.Proton1917.LinkDownloader.service";

fn user_home() -> Result<PathBuf> {
    Ok(env::var_os("HOME").context("请设置 HOME")?.into())
}

pub fn data_dir() -> Result<PathBuf> {
    let root = match env::var_os("LINK_DOWNLOADER_HOME") {
        Some(path) => PathBuf::from(path),
        None => user_home()?.join("Library/Application Support/LinkDownloader"),
    };
    ensure!(root.is_absolute(), "服务目录须使用绝对路径");
    Ok(root)
}

pub fn private_dir(path: &Path) -> Result<()> {
    fs::DirBuilder::new()
        .recursive(true)
        .mode(0o700)
        .create(path)?;
    let meta = path.symlink_metadata()?;
    ensure!(
        meta.is_dir() && meta.uid() == unsafe { libc::geteuid() },
        "服务目录须由当前用户持有"
    );
    ensure!(
        meta.permissions().mode() & 0o077 == 0,
        "请将服务目录权限设为 700"
    );
    Ok(())
}

#[derive(Serialize)]
#[serde(rename_all = "PascalCase")]
struct Agent {
    label: String,
    program_arguments: Vec<PathBuf>,
    run_at_load: bool,
    keep_alive: KeepAlive,
    standard_error_path: PathBuf,
    environment_variables: std::collections::BTreeMap<String, PathBuf>,
}

#[derive(Serialize)]
struct KeepAlive {
    #[serde(rename = "SuccessfulExit")]
    successful_exit: bool,
}

impl Agent {
    fn new(home: &Path) -> Result<Self> {
        let client = env::current_exe()?.canonicalize()?;
        let binary = client.with_file_name("linkd");
        ensure!(
            binary.is_file(),
            "请在 {} 同目录安装 linkd",
            client.display()
        );
        let mut vars = std::collections::BTreeMap::new();
        let mut label = LABEL.to_owned();
        if env::var_os("LINK_DOWNLOADER_HOME").is_some() {
            // 独立数据目录可与正式安装同时运行。
            label = format!("{}.{}", LABEL, home.metadata()?.ino());
            vars.insert("LINK_DOWNLOADER_HOME".into(), home.to_owned());
        }
        Ok(Self {
            label,
            program_arguments: vec![binary],
            run_at_load: true,
            keep_alive: KeepAlive {
                successful_exit: false,
            },
            standard_error_path: home.join("service.log"),
            environment_variables: vars,
        })
    }

    fn write(&self, path: &Path) -> Result<()> {
        let temp = path.with_extension(format!("{}.new", std::process::id()));
        plist::to_file_xml(&temp, self)?;
        fs::rename(temp, path)?;
        Ok(())
    }
}

pub async fn login(action: &str) -> Result<Value> {
    let home = data_dir()?;
    private_dir(&home)?;
    let agent = Agent::new(&home)?;
    let dir = user_home()?.join("Library/LaunchAgents");
    let file = dir.join(format!("{}.plist", agent.label));
    match action {
        "enable" => {
            fs::create_dir_all(&dir)?;
            agent.write(&file)?;
        }
        "disable" if file.try_exists()? => fs::remove_file(&file)?,
        "status" | "disable" => return Ok(json!({"enabled": file.try_exists()?})),
        _ => bail!("登录启动操作应为 enable、disable 或 status"),
    }
    Ok(json!({"enabled": file.try_exists()?}))
}

pub async fn start(home: &Path) -> Result<()> {
    private_dir(home)?;
    let agent = Agent::new(home)?;
    let domain = format!("gui/{}", unsafe { libc::geteuid() });
    let file = home.join("service.plist");
    agent.write(&file)?;
    let status = Command::new("/bin/launchctl")
        .arg("bootstrap")
        .arg(&domain)
        .arg(&file)
        .output()
        .await?;
    if !status.status.success() {
        // 多个客户端同时冷启动时，仅有一份作业会注册成功。
        let kick = Command::new("/bin/launchctl")
            .arg("kickstart")
            .arg(format!("{domain}/{}", agent.label))
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .status()
            .await?;
        if !kick.success() {
            bail!(
                "launchd 启动失败，{}",
                String::from_utf8_lossy(&status.stderr).trim()
            );
        }
    }
    Ok(())
}
