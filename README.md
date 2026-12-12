# 浮窗待办 FloatTodo

一个可以拖到屏幕任何位置、始终浮在最上面的 macOS 待办小窗。除了待办，它还把 AI 编程助手的对话进度、本机和服务器的资源占用放在同一个小窗里。一次说好几件事，可以让 AI（Claude、GPT 或别的模型）帮你拆成待办、排好时间。

<p>
  <img src="docs/screenshot-dark.png" width="280" alt="深色模式">
  <img src="docs/screenshot-light.png" width="280" alt="浅色模式">
  <img src="docs/ai-plan.png" width="330" alt="AI 安排">
  <img src="docs/summary.png" width="300" alt="每周小结">
</p>

## 功能

- **浮窗**：始终置顶，在所有桌面和全屏应用上都看得到；点它不会抢走当前应用的键盘焦点；可以收起成一条。按住标题栏或清单下方的空白处拖动。
- **全局快捷键**：在任何应用里按 `⌃⌥⌘T`，浮窗出现，光标直接进到输入栏，打字、回车就加一条待办；再按一次或按 Esc，浮窗回到刚才的样子（原来收起的就收起，原来隐藏的就隐藏）。快捷键可以在右上角 ⋯ →「全局快捷键…」里改或停用，不需要任何系统权限。
- **待办**
  - 给待办标类型（默认有「实验」「文章」，可以自己改名、换颜色、增删），按类型分组、按颜色显示。
  - 标「紧急」：排在组内最前，带一面红旗。
  - 上方一排标签可以只看某个类型或只看紧急。
  - **不定时间的待办**一直显示，直到做完。
  - **安排在某天（某个时间段）做的事**：到那天才出现在清单最上面的「今天的安排」里，按时间排好，比如 `14:00–16:00`；正在进行的显示成绿色，过了时间还没做完的显示成红色，留在清单里直到做完。以后的安排先不占地方，清单下面会提示「以后还安排了几件」。
  - **截止日期**：一直显示，倒数到期限（「截止 周五」）。
  - 上方的「日程」标签按天列出所有排了时间的事，包括以后的。写了几点的事到点时，浮窗边框会闪几下并响一声。
  - 输入时在开头或结尾写 `#类型名` 直接归类，写 `!!` 标为紧急，写 `@明天`、`@周四 14:00-16:00`、`@明天 下午2点到4点` 安排时间，写 `@周五前`、`@12-5截止` 定截止日期，例如 `跑胶 #实验 @明天 9-11点 !!`。
  - **子项**：每条待办下面可以再分子项，子项下面还能再分一层（一共三级），比如「订实验用品」下面分「抗体」（再分「β-actin」「HRP 二抗」）、「枪头」。鼠标移到待办上点 ＋（或右键 →「添加子项」）开始输入：回车加一项接着输下一项，`Tab` 放到上一项下面，`⇧Tab` 回到上一级，`Esc` 结束。待办下面显示「做完几项 / 一共几项」，点一下可以收起；子项都勾完了，上一级自动勾上，直接勾待办等于把子项都勾上。子项右键可以上移下移、升一级降一级。
  - 每天重复的待办、拖动排序、点文字直接修改。
  - 每天零点自动整理：做完的写进 `history.md`，没做完的留到今天。
- **AI 安排**：在输入栏写一段话，按 `⌘↩`（或点输入栏右边的 ✨），也可以从右上角 ⋯ →「AI 安排…」打开。比如「明天上午跑 Western，下午两点到四点组会；周五前把审稿意见回了；抗体快用完了记得订；每天整理实验记录」，AI 会拆成一条条待办，标好类型、紧急、是安排还是截止、几点到几点。加进清单之前你可以先看一遍、改标题、去掉不要的。见下面的「设置 AI 安排」。
- **命令行**：别的程序（脚本、Claude Code 这类 AI 助手）也可以往浮窗里加待办、读清单，见下面的「命令行」。
- **每周小结**：右上角 ⋯ →「每周小结…」。这一周（周一到周日）做完了几件、每天几件、每个类型几件、具体是哪些事，可以往前翻看之前的周，也可以一键复制成文字贴进周报。它是直接从 `history.md` 统计出来的，不联网，也不用 AI。
- **AI 对话进度**：显示 Claude Code、Codex、Antigravity 里正在进行的对话；某个对话结束了、或者停下来等你处理时，浮窗会提醒（边框闪动、可选提示音、菜单栏图标上的数字）。这一栏顶上还有三个工具的用量：Codex 的 5 小时 / 每周额度用了多少、几点重置；Claude 用了百分之几、几点重置（数是 Claude 应用自己查到存在本机的：它只在你 24 小时内点开过菜单栏里的 Claude 图标时才每 15 分钟查一次，所以想要新的数，每天点一下那个图标）；撞到上限时写几点恢复；Antigravity 每组模型（Gemini、Claude）的额度用了多少、几点重置（Antigravity 开着时每分钟问一次它在本机跑的服务；关着时显示上次的数，工具名下面注明是多久以前的），还没问到过时写今天的对话数和步数。
- **同步**（1.5 起）：右上角 ⋯ →「同步…」，通过**你自己服务器上的同步服务**让几台 Mac、Windows 电脑上的清单保持一致。待办在设备上加密以后才上传，服务器看不到内容；断网照常用，联网后自动合并。第一台设备填服务地址点「新建同步」，别的设备在已连上的设备上点「添加设备」→ 复制配对链接粘贴过去。服务端只有一个 Python 文件，安装见 [`server/README.md`](server/README.md)。（iPhone 版还在做，配对二维码是给它准备的。）
- **资源监控**：本机的 CPU、GPU、内存、磁盘；以及你能用 ssh 免密码登录的服务器的 CPU、内存、磁盘、显卡占用。点哪个数就看哪一样的详情：本机列出占得最多的程序（磁盘看哪些程序在读写），服务器列出哪些用户在用 CPU、内存、显卡（磁盘只看各个盘的容量）。
- **TimePlanner（指尖时光）今日日程**：装了这个应用才会显示，只读。

不需要的栏目都可以在右上角 ⋯ 菜单里关掉。

## 安装

需要 macOS 14 或更新的系统，Apple 芯片和 Intel 芯片的 Mac 都可以。

**方式一：一行命令**（推荐）。打开「终端」，粘贴下面这行并回车：

```bash
curl -fsSL https://raw.githubusercontent.com/chenyouzhu/FloatTodo/main/install.sh | bash
```

它会下载最新的安装包，放进「应用程序」并打开。以后升级也是运行同一行。

**方式二：下载安装包**。下载 [FloatTodo.dmg](https://github.com/chenyouzhu/FloatTodo/releases/latest/download/FloatTodo.dmg)，打开后把「浮窗待办」拖进「应用程序」。

> 这个应用没有经过 Apple 的付费公证，所以用浏览器下载的安装包第一次打开时会被系统拦下，提示无法验证开发者。
> 这时到「系统设置 → 隐私与安全性」，在页面下方点「仍要打开」即可，只需要一次。用方式一安装不会遇到这一步。

**方式三：自己编译**。只需要 Xcode 命令行工具，不需要 Xcode：

```bash
xcode-select --install
```

```bash
git clone https://github.com/chenyouzhu/FloatTodo.git && cd FloatTodo && ./build.sh install
```

## 设置服务器监控

右上角 ⋯ →「编辑服务器列表…」，在打开的 `servers.json` 里按说明填写，每台一个名字加一个 ssh 主机名：

```json
[
  {"name": "实验室服务器", "host": "lab-server"},
  {"name": "云主机", "host": "me@203.0.113.10"}
]
```

要求你平时在终端里 `ssh 主机名` 就能直接登录（用密钥，不用输密码）。改完后重新打开浮窗待办生效。

## 设置 AI 安排

第一次打开「AI 安排」窗口时，在下面的设置里选用哪家，粘贴你自己的 API Key（只存在这台 Mac 的钥匙串里，不写进任何文件）：

| 选项 | Key 从哪来 | 默认模型 |
| --- | --- | --- |
| Claude | [platform.claude.com](https://platform.claude.com) → API Keys | `claude-opus-5-5`（也可以改成 `claude-sonnet-5-5`、`claude-fable-5-2` 等） |
| GPT（OpenAI） | [platform.openai.com](https://platform.openai.com) → API keys | `gpt-6.2-sol` |
| 其他（兼容 OpenAI 的接口） | 那家服务给的 Key | `deepseek-chat`，地址 `https://api.deepseek.com` |

「其他」适用于 DeepSeek、Kimi、通义等提供 OpenAI 兼容接口的服务，也可以用本机的 Ollama（地址填 `http://localhost:11434/v1`，不需要 Key）。模型名和地址都可以改。

用 AI 安排时，会把你写的那段话、类型名，以及（勾选「带上清单里已有的安排」时）清单里已有的安排和待办标题发给你选的服务，好让它避开已经占用的时间、不重复加。费用按那家服务的价格算在你自己的账户上。

## 命令行

应用本身就是一个命令行工具。为了方便，可以先在终端里起个短名字：

```bash
alias floattodo='/Applications/浮窗待办.app/Contents/MacOS/FloatTodo'
```

```bash
floattodo add "跑 Western #实验 @明天 9-12点" "回审稿意见 @周五前 !!" "订抗体"
```

```bash
floattodo add '{"tasks":[{"title":"组会","kind":"plan","date":"2026-12-04","start":"14:00","end":"16:00"}]}'
```

```bash
floattodo list
```

- `add` 后面可以写一条或几条文字（写法和浮窗输入栏一样），也可以给一段 JSON，或者从标准输入读。
- JSON 里每条的字段：`title`；`kind` 是 `todo`（不定时间）、`plan`（安排在那天/那段时间）或 `deadline`（截止日期）；`date` 写 `2026-12-04`（也认「明天」「周五」）；`start`、`end` 写 `14:00`；`category` 写已有的类型名；`urgent`、`daily` 写 `true`。`floattodo help` 有完整说明。
- 子项：JSON 里每条可以带 `children`，每一项写一句话，或者 `{"title": "抗体", "children": ["β-actin", "HRP 二抗"]}`。用文字写的话，往里缩进（空格或 Tab，前面可以带 `- `）的行是上一条的子项，再缩进一层是子项的子项：

  ```bash
  printf '订实验用品 #实验 @明天\n  - 抗体\n    - β-actin\n  - 枪头\n' | floattodo add
  ```
- `list --json` 用同样的格式输出清单（带上子项，做完的子项写 `"done": true`），方便程序读。
- 加的待办先放进数据文件夹里的 `inbox/`，浮窗开着时马上加进清单，没开的话下次打开时加，不会和正在用的浮窗抢着写文件。

所以在 Claude Code 里可以直接说「把这些事加到我的浮窗待办里」，它运行上面的命令就行。

## 它会读取和连接什么

- **待办数据**只保存在本机的 `~/Library/Application Support/FloatTodo/`。
- **AI 对话进度**来自这些工具保存在本机的状态记录，只读取标题和进行状态，不读对话内容，不修改任何文件：
  `~/.claude/sessions` 和 `~/.claude/projects`、`~/.codex/sessions` 和 `~/.codex/archived_sessions`、`~/.gemini/antigravity`。
  用量只从里面挑出额度那几个数（Codex 记下的百分比和重置时间、Claude 撞到上限时的恢复时间、Antigravity 每个对话的步数），Claude 的百分比读 Claude 应用自己存的 `~/Library/Application Support/Claude/plan-usage-history.json`；Antigravity 的额度是在它开着时，用它自己写在 `~/.gemini/antigravity/daemon/` 里的端口和访问令牌问本机 127.0.0.1 上它的服务（只读，不连外网；令牌不存也不显示，回答里的账号信息不用）。Antigravity 每天的步数起点和最近一次的额度存在浮窗自己数据文件夹里的 `ai-usage.json`。
- **服务器监控**用你自己的 ssh 配置和密钥连接你填写的服务器，只运行查看 CPU、内存、磁盘、显卡占用的只读命令（`/proc`、`ps`、`df`、`nvidia-smi`），每 10 秒按用户汇总一次各进程的用量。
- **本机各程序的用量**只在你点开本机的详情时才统计（用系统自带的 `ps` 和显卡驱动公开的计数），收起就停。
- **TimePlanner** 的日程从它导出给桌面小组件的文件里读取，第一次读取时系统会询问是否允许。
- **AI 安排**只在你点「让 AI 安排」时连接你选的 AI 服务，发送的内容见上面「设置 AI 安排」。API Key 存在钥匙串里。
- **同步**只在你连上以后连接你填的同步服务地址，传的是加密过的待办（AES-256-GCM），密钥只在你自己的设备之间传，服务器看不到内容。
- 除此之外，除了你填写的服务器，应用自己不发起任何网络连接，没有统计，没有上传。

## 你的数据在哪，换电脑怎么办

`~/Library/Application Support/FloatTodo/` 里有这些文件：

| 文件 | 内容 |
| --- | --- |
| `todos.json` | 待办、类型和颜色 |
| `history.md` | 每天做完了什么（每周小结从这里统计） |
| `servers.json` | 要监控的服务器列表 |
| `inbox/` | 命令行交过来、还没加进清单的待办（平时是空的） |
| `sync.json`、`sync-state.json` | 同步的服务地址和进度（没开同步就没有；密钥在钥匙串里） |
| `ai-usage.json` | AI 用量那一栏自己记的小数字（Antigravity 每天的起点和最近一次的额度、Claude 每周几点重置） |

换电脑时，在新电脑上装好应用，再把这个文件夹整个拷过去就行（AI 安排的 Key 在钥匙串里，要在新电脑上重新填一次）。卸载：退出应用，删掉「应用程序」里的「浮窗待办」和上面这个文件夹。

## Windows 版（试用）

`windows/` 里是给 Windows 用户试用的版本：同样的清单规则和文件格式（`todos.json` 两边通用），界面用 Electron（HTML + JavaScript）重写。有浮窗、子项（三级）、托盘图标、全局快捷键 Ctrl+Alt+T、到点提醒、「AI 安排」（Claude / GPT / 兼容接口，Key 用 Windows 自带的加密存在本机）、命令行 `floattodo` 和 inbox，以及和 Mac 版一样的「同步」「AI 对话」（Claude Code、Codex、Antigravity，连同用量）和「资源监控」（本机 + `servers.json` 里的服务器，用 Windows 自带的 OpenSSH）。暂时没有每周小结；TimePlanner 日程只有 Mac 版有。

在 Mac 上打包（不用 Windows，也不用装 Node）：

```bash
cd windows
./tools/build-win.sh   # 需要先把官方的 electron-v45.6.1-win32-x64.zip 放进 windows/.cache/
```

生成 `windows/dist/FloatTodo-<版本>-Windows-x64.zip`：解压后双击 `install.cmd` 安装（装到 `%LOCALAPPDATA%\Programs\FloatTodo`，清单数据在 `%APPDATA%\FloatTodo`）。压缩包里的 `README.md` 是给使用的人看的，`CLAUDE.md` 是给他们电脑上的 Claude Code 看的（怎么用命令行加待办、读清单）。

开发和测试（用 Mac 版的 Electron 跑同一份代码，只用临时数据）：

- `ELECTRON_RUN_AS_NODE=1 <Electron> windows/test/run.js`：时间解析、清单、inbox、AI 请求、命令行、资源监控、AI 对话的自检（服务器用 `windows/test/fake-ssh.js` 冒充 ssh）
- `<Electron> windows --uitest`：在看不见的窗口里模拟打字、点击、拖动，连「AI 安排」「AI 对话」「资源监控」一起测（AI 用本机临时起的假服务，AI 对话用临时文件夹里的假记录，服务器用 fake-ssh）
- `<Electron> windows --snapshot <png> --demo [--ai-demo] [--sys-demo] [--sys-expand] [--dark] [--view plan|edit]`：把界面画成图片

## 开发

```bash
./build.sh            # 编译到 build/，并运行自检
```

```bash
./build.sh install    # 编译后装到 /Applications 并重新打开
```

```bash
./build.sh release    # 编译通用版，在 dist/ 生成 zip、dmg 和安装脚本
```

- 源码在 `Sources/`，纯 Swift（AppKit + SwiftUI），用 `swiftc` 直接编译，没有第三方依赖。
- `build/浮窗待办.app/Contents/MacOS/FloatTodo --selftest` 运行全部逻辑自检；`--snapshot <png>` 把界面渲染成图片（加 `--view summary --summary-demo` 渲染每周小结，加 `--view hotkey` 渲染快捷键设置，加 `--view plan --plan-demo` 渲染「AI 安排」）；`--uitest --data-dir <空文件夹>` 用模拟的点击和键盘输入测试界面（再加 `--ai-key test-key --ai-endpoint http://127.0.0.1:<端口>` 可以接一个本机的模拟 AI 服务，连 AI 安排一起测）；`--hotkey-check` 检查全局快捷键能不能向系统登记。这些都只用临时数据和另一份设置，不碰真实的待办。
- **签名**：`Tools/make_signing_identity.sh` 会在 `Signing/` 里建一张只在本机使用的签名证书，`build.sh` 用它签名。这样每次编译出来的应用在系统眼里是同一个身份，重装后系统少问几次权限（实测不能完全避免：升级后系统仍可能再问一次是否允许读取 TimePlanner 的数据）。`Signing/` 里有私钥，已经在 `.gitignore` 里，不要提交。没有证书时 `build.sh` 会自动改用临时签名。
