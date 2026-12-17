use anyhow::{Context, Result, anyhow, ensure};
use ring::aead::{AES_256_GCM, Aad, LessSafeKey, Nonce, UnboundKey};
use security_framework::passwords::{PasswordOptions, generic_password, set_generic_password};
use std::{fmt::Write, path::Path};
use zeroize::Zeroizing;

const SERVICE: &str = "io.github.Proton1917.LinkDownloader";
const ITEM_NOT_FOUND: i32 = -25300;

pub struct Keys {
    pub engine: Zeroizing<String>,
    pub video: VideoKey,
}

impl Keys {
    pub fn load(home: &Path) -> Result<Self> {
        let account = home.to_str().context("数据目录需要 UTF-8 路径")?;
        let options = PasswordOptions::new_generic_password(SERVICE, account);
        let bytes = match generic_password(options) {
            Ok(key) => Zeroizing::new(key),
            Err(err) if err.code() == ITEM_NOT_FOUND => {
                ensure!(
                    !home.join("pan/accounts.dat").is_file()
                        && !home.join("pan/telegram.dat").is_file()
                        && !home.join("videos.sqlite").is_file(),
                    "请先从钥匙串恢复此目录的原密钥"
                );
                let mut key = Zeroizing::new(vec![0; 64]);
                getrandom::fill(&mut key)?;
                set_generic_password(SERVICE, account, &key).context("保存下载服务密钥")?;
                key
            }
            Err(err) => return Err(err).context("读取下载服务钥匙串"),
        };
        ensure!(bytes.len() == 64, "钥匙串中的服务密钥长度异常");
        let mut engine = Zeroizing::new(String::with_capacity(64));
        for b in &bytes[..32] {
            write!(engine, "{b:02x}")?;
        }
        let key = UnboundKey::new(&AES_256_GCM, &bytes[32..])
            .map_err(|_| anyhow!("视频密钥初始化失败"))?;
        Ok(Self {
            engine,
            video: VideoKey(LessSafeKey::new(key)),
        })
    }
}

#[derive(Clone)]
pub struct VideoKey(LessSafeKey);

impl VideoKey {
    pub fn seal(&self, id: &str, url: &str) -> Result<Vec<u8>> {
        let mut nonce = [0u8; 12];
        getrandom::fill(&mut nonce)?;
        let mut encrypted = url.as_bytes().to_vec();
        self.0
            .seal_in_place_append_tag(
                Nonce::assume_unique_for_key(nonce),
                Aad::from(id),
                &mut encrypted,
            )
            .map_err(|_| anyhow!("视频链接加密失败"))?;
        let mut data = nonce.to_vec();
        data.extend_from_slice(&encrypted);
        Ok(data)
    }

    pub fn open(&self, id: &str, mut data: Vec<u8>) -> Result<String> {
        let (prefix, encrypted) = data
            .split_at_mut_checked(12)
            .context("视频链接记录已损坏")?;
        let nonce =
            Nonce::try_assume_unique_for_key(prefix).map_err(|_| anyhow!("视频链接记录已损坏"))?;
        let url = self
            .0
            .open_in_place(nonce, Aad::from(id), encrypted)
            .map_err(|_| anyhow!("视频链接解密失败"))?;
        Ok(std::str::from_utf8(url)?.to_owned())
    }
}
