# 随口记

说一段中文，随口记会拆成多条能分别勾选的待办。手机随手记，Mac 在桌面小组件上看。也可以只用浏览器。

**每个实例只有一份清单。** 想和朋友各用各的，请各自部署。任何拿到登录链接或成功配对的人，都能查看、修改、删除同一份清单，还能连接其他设备。请把本仓库的链接发给朋友，自己保管登录链接和连接码。

## 先把网页版跑起来

下面以一台 Ubuntu 24.04 服务器、普通用户和独立子域名为例。把子域名解析到服务器，开放 80、443 端口。示例中的 `todo.example.com` 换成你自己的域名。服务固定使用 `/voice-list/` 路径和北京时间。

录音在自己的服务器由 FFmpeg 和 SenseVoice 转成文字。自动整理会将文字、日期和星期交给你配置的 Codex 模型，使用你的账户额度，可能产生费用。原始音频不长期保存。整理失败时会保留文字草稿。使用「打字 → 记成一条」可直接入库，不调用模型。

### 1. 安装与初始化

```bash
sudo apt-get update
sudo apt-get install -y git python3-venv ffmpeg curl bzip2 caddy
git clone https://github.com/RecursiveEcho/voice-list-public.git "$HOME/voice-list"
cd "$HOME/voice-list"
python3 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt
export ORIGIN=https://todo.example.com
.venv/bin/python deploy/setup.py
```

初始化只执行一次。它会创建 `.env`、`data/owner-link.txt` 和运行目录。不要将这些文件上传到代码仓库或网站静态目录。已有实例更新时直接保留这些文件。

### 2. 准备语音模型和整理工具

在项目根目录下载 [sherpa-onnx 官方 SenseVoice 模型](https://k2-fsa.github.io/sherpa/onnx/sense-voice/pretrained.html)。仓库不包含模型权重。

```bash
model=sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17
curl -fL "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/$model.tar.bz2" -o "models/$model.tar.bz2"
tar -xjf "models/$model.tar.bz2" -C models --strip-components=1 "$model/model.int8.onnx" "$model/tokens.txt"
```

按 [Codex CLI 安装指南](https://developers.openai.com/codex/cli/) 安装 `codex`，用运行服务的用户为本实例单独登录。服务使用 [codex exec](https://developers.openai.com/codex/noninteractive/) 和 JSON Schema 提取任务。请确认你信任当前模型提供方。

```bash
export CODEX_HOME="$PWD/data/codex"
codex login --device-auth
codex login status
command -v codex
```

默认使用 CLI 当前模型。想指定模型，可在 `.env` 末尾加一行 `CODEX_MODEL=你有权限使用的模型名`。如果 `codex` 或 `node` 安装在 `~/.local/bin`、`/usr/local/bin`、`/usr/bin` 和 `/bin` 之外，需在下方用户服务文件的 `Environment=PATH=` 中加上对应的绝对目录。

### 3. 启动服务

```bash
cd "$HOME/voice-list"
mkdir -p "$HOME/.config/systemd/user"
cp deploy/voice-list*.service deploy/voice-list-backup.timer "$HOME/.config/systemd/user/"
systemctl --user daemon-reload
systemctl --user enable --now voice-list.service voice-list-backup.timer
sudo loginctl enable-linger "$USER"
systemctl --user is-active voice-list.service
curl -fsS http://127.0.0.1:39176/ | head -n 2
```

首次加载模型需要一些时间。如果没有启动，先看 `journalctl --user -u voice-list.service -n 40 --no-pager`。服务只监听本机，保持 39176 端口不对外开放。

### 4. 配置 HTTPS

把 `deploy/voice-list.caddy` 复制到服务器的 `/etc/caddy/voice-list.caddy`。将下面的站点块添加到 `/etc/caddy/Caddyfile`，已有同名站点就把 `import` 放进原站点。保留其他站点配置。

```caddyfile
todo.example.com {
    import /etc/caddy/voice-list.caddy
}
```

```bash
sudo install -m 644 deploy/voice-list.caddy /etc/caddy/voice-list.caddy
sudo caddy validate --config /etc/caddy/Caddyfile
sudo systemctl reload caddy
curl -fsS "$ORIGIN/voice-list/" | head -n 2
```

[反向代理配置](deploy/voice-list.caddy) 会去掉 `/voice-list` 前缀。使用其他反向代理时也要[移除这段前缀](https://caddyserver.com/docs/caddyfile/directives/handle_path)并覆盖 `X-Real-IP`。只代理应用，不把项目目录开放为文件服务器。

### 5. 登录并验证同步

1. 在私密终端中查看 `data/owner-link.txt`，用浏览器打开里面的完整链接，保留 `#pair=` 后面的内容。这是长期登录入口。
2. 点「打字」，输入「取快递」并选「记成一条」。在「我的设备」或「已配对」里生成一次性连接码。
3. 在自己的另一台设备打开 `https://todo.example.com/voice-list/`，输入 8 位码。连接码 5 分钟内有效，只能用一次。确认两端都能看到刚创建的任务，并试试勾选同步。
4. 点「说一段」，允许麦克风，试说「明早九点交报告，下午三点取快递，还有空改简历」。检查拆分结果。点标题编辑，点圆圈完成，左滑删除前会再次确认。

## 可选的原生客户端

客户端构建时使用相同的 `ORIGIN`，只含 HTTPS 域名，不含路径、端口、登录信息。客户端首次打开用网页版生成的连接码登录。请使用自己签名和构建的安装包。

### Mac 与桌面小组件

在 Apple Silicon、macOS 14 或更高版本上准备 Xcode 命令行工具和 Python 3。在本仓库根目录运行以下命令。

```bash
export ORIGIN=https://todo.example.com
bash mac/build.sh
```

将 `output/native/随口记.app` 拖到「应用程序」，运行后配对。在桌面的「编辑小组件」里搜索「随口记」。脚本使用本机临时签名，未经公证。系统不接受小组件时，可以在应用菜单栏显示备用桌面卡片。

### 安卓 APK

在 macOS 或 Linux 上准备 Python 3、JDK 17、OpenSSL、zip、Android SDK Platform 36 和 Build Tools 36.0.0。设置 `ANDROID_HOME` 指向 SDK 根目录。使用其他已安装的兼容构建工具版本时设置 `ANDROID_BUILD_TOOLS`。

首次创建自己的签名并离线备份整个密钥目录。以后必须沿用原密钥。

```bash
export VOICE_LIST_KEYS="$HOME/.config/voice-list/android"
(
  set -eu
  umask 077
  mkdir -p "$VOICE_LIST_KEYS"
  cd "$VOICE_LIST_KEYS"
  test ! -e release.p12 && test ! -e password || { echo '已有签名文件，停止生成'; exit 1; }
  openssl rand -hex 32 > password
  keytool -genkeypair -storetype PKCS12 -keystore release.p12 -alias voice-list \
    -storepass:file password -keyalg RSA -keysize 3072 -validity 10000 -dname "CN=Voice List"
)
```

在本仓库根目录构建 APK 并验证签名。

```bash
export ORIGIN=https://todo.example.com
bash android/build.sh
```

输出位于 `output/native/android/`。可将 `suikouji.apk` 直接传到自己的手机。要从 Mac 扫码安装或支持应用内更新，将 `suikouji.apk` 和 `latest.json` 一起放在服务器项目根目录，随后在服务器执行 `systemctl --user restart voice-list.service`。两份文件必须来自同一次构建。未发布安装包时，Mac 的配对二维码只用于登录网页版。

发布新版前，递增 `android/AndroidManifest.xml` 的 `versionCode`，更新 `versionName` 和 `android/changes.txt`。安卓端点击「检查更新」会校验文件、签名和版本，最后由系统确认安装。网页改动在重启服务后由客户端空闲时加载。

## 日常维护

- 数据在 `data/tasks.sqlite3`。备份定时器每天按服务器本地时间 04:20 运行，按星期轮换七份。请另存一份异机备份，妥善保管 `.env`、登录链接及签名文件。
- 更新前可运行 `systemctl --user start voice-list-backup.service`，更新代码和依赖后重启服务。不要重新运行初始化脚本。
- 登录链接泄露时，需更换 `OWNER_HASH` 对应的登录密钥和 `SESSION_SECRET`，作废旧会话并重新配对。退出当前设备不会撤销其他设备的访问权。
- 自检命令为 `.venv/bin/python -m unittest discover -s tests`、`node --check web/app.js` 和 `node --check web/sw.js`。自动化测试使用隔离数据，不会验证你的模型账户额度。
