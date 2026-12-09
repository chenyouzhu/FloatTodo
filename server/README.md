# 浮窗待办 · 同步服务

让 Mac、Windows（以后还有 iPhone，正在做）上的浮窗待办保持同步。服务装在自己的服务器上，只用 Python 3 自带的库，一个文件。

- **服务器看不到内容。** 待办在设备上用 AES-256-GCM 加密以后才上传。密钥只在自己的设备之间传（配对二维码 / 配对链接），不经过服务器。服务器上存的是一串串密文，再加上设备名。
- **每台设备都有完整的一份。** 断网照常用，联网后自动合并。合并以字段为单位：手机上改标题、电脑上打勾，两个都保留；两边改同一处，以后改的为准。
- **只监听本机地址。** 对外由反向代理或 Cloudflare Tunnel 转进来，HTTPS 在那一层。

## 安装

```bash
mkdir -p ~/floattodo-sync
cp floattodo_sync.py ~/floattodo-sync/
mkdir -p ~/.config/systemd/user
cp floattodo-sync.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now floattodo-sync
curl -s http://127.0.0.1:8790/v1/health    # {"ok":true,"protocol":1,"open":false}
```

账号没登录时也要一直跑的话，需要打开 linger：`loginctl enable-linger $USER`。很多服务器上这一步要管理员来开。

然后把一个 HTTPS 地址转到 `http://127.0.0.1:8790`。

- **Cloudflare Tunnel：** 在 Zero Trust → Networks → Tunnels → 这台服务器的隧道 → Public Hostname 里加一条，比如 `todo.example.com`，类型选 HTTP，地址填 `localhost:8790`。
  - 这个地址不要加 Cloudflare Access 的登录保护。App 用自己的设备凭证鉴权，过不了浏览器登录页。
- **nginx 等反向代理：** `proxy_read_timeout` 至少 60 秒。App 会挂着一个请求等新改动，最长 30 秒。

## 第一台设备

服务默认不允许新建同步空间。准备好以后，打开一个名额：

```bash
python3 ~/floattodo-sync/floattodo_sync.py allow-spaces --data ~/floattodo-sync/data 1
```

然后在 Mac 上操作：浮窗右上角「…」→「同步」→ 填地址 →「新建同步」。

名额用掉以后，服务器自动关上，别人不能再建。以后的设备都用配对加入：在已连上的设备上点「添加设备」，iPhone 扫二维码，Windows 粘贴配对链接。配对码只能用一次，10 分钟过期。

## 日常维护

```bash
python3 ~/floattodo-sync/floattodo_sync.py status --data ~/floattodo-sync/data         # 几个空间、几台设备（不显示密钥）
python3 ~/floattodo-sync/floattodo_sync.py revoke --data ~/floattodo-sync/data DEVICE  # 收回一台设备（手机丢了）
journalctl --user -u floattodo-sync -n 50                                              # 看日志
```

- **备份：** 每天自动备份一份到 `data/backups/`，保留 7 份。备份里也都是密文。
- **数据库：** 改动包攒多了，某台设备会上传一份整理好的全量快照（也是加密的），服务器随后删掉旧的改动包。

## 测试

```bash
python3 -I server/test_floattodo_sync.py
```

Mac 版的 `--selftest` 会在本机起一个这个服务，用两台模拟设备真的同步一遍。
