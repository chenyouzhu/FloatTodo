# 浮窗待办（Windows 版 1.5.0）· 给 Claude Code 的说明

这台电脑的主人在试用「浮窗待办」：一个一直浮在屏幕右上角的待办清单，上面还有「AI 对话」（Claude Code、Codex、Antigravity 的对话进度）和「资源监控」（本机和服务器的 CPU、GPU / 显卡、内存、磁盘；点哪个数能看是哪些程序或哪些用户在用）两栏。这份说明告诉你（Claude Code）怎么帮用户往浮窗里加待办、读清单、设置服务器监控、排查问题。用户跟你说「帮我记一下」「把这几件事加到浮窗里」「我明天有什么安排」时，按这里的做法来。

## 一、先确认装好了

程序装在 `%LOCALAPPDATA%\Programs\FloatTodo`，清单数据在 `%APPDATA%\FloatTodo`。在 Git Bash 里检查：

```bash
FT_HOME="$(cygpath -u "$LOCALAPPDATA")/Programs/FloatTodo"
ls "$FT_HOME/FloatTodo.exe" && "$FT_HOME/floattodo" help
```

PowerShell 里：

```powershell
& "$env:LOCALAPPDATA\Programs\FloatTodo\floattodo.cmd" help
```

- 安装时把这个文件夹加进了用户的 PATH，所以**新开的**终端里直接 `floattodo help` 就行（Git Bash 和 cmd / PowerShell 都是 `floattodo`）。你的终端如果是安装前打开的，PATH 还没更新，用上面的完整路径。
- 没装：让用户解压下载的压缩包，双击里面的 `install.cmd`（会改 PATH、建开始菜单快捷方式，**先问用户**，不要自己去跑安装）。只解压没安装的话，命令行在解压出来的文件夹里：`<那个文件夹>\floattodo.cmd`。
- 浮窗没开也没关系：交过去的待办会在它下次打开时加进去。要打开它，请用户在开始菜单搜「浮窗待办」，或者在 PowerShell 里 `Start-Process "$env:LOCALAPPDATA\Programs\FloatTodo\FloatTodo.exe"`。
- **优先用 Git Bash 跑这些命令**（中文输入输出都是 UTF-8，不会乱码）。在 Windows PowerShell 5.1 里：先执行 `[Console]::OutputEncoding = [Text.Encoding]::UTF8`，否则读到的中文是乱码；不要用管道把中文传给 `floattodo`（会变成问号），用 `--file`；用 `Set-Content` 写 JSON 文件时加 `-Encoding UTF8`。

## 二、往浮窗里加待办

加的待办不直接写进清单文件，而是交给浮窗：放进 `%APPDATA%\FloatTodo\inbox`，开着的浮窗马上收进清单（并在浮窗上提示「收到 N 条」）。**不要直接改 `todos.json`**：浮窗开着时每次改动都会整个重写它，你写的会被覆盖。

### 方法 1：一句话一条（最简单）

```bash
floattodo add "跑 Western #实验 @明天 9-12点" "回复审稿意见 @下周三前 !!" "订抗体"
```

写法和浮窗输入栏一样（见第三节）。命令会先打印读成了什么，例如：

```
已交给浮窗 3 条：
  · 跑 Western  [明天 09:00–12:00] #实验
  · 回复审稿意见  [截止 周三] !!
  · 订抗体  [不定时间]
```

**把这几行念给用户确认**：日期、类型、紧急有没有读对。读错了就改写法再加一次，然后让用户在浮窗里删掉错的那条（右键 → 删除），你不能删。

一件事下面要分几样做（**子项**）时，一行一条写进文本文件，往里缩进（空格或 Tab，前面可以带 `- `）的行是上一条的子项，再缩进一层是子项的子项（连同待办本身最多三级）：

```bash
cat > /tmp/floattodo-tasks.txt <<'EOF'
订实验用品 #实验 @明天
  - 抗体
    - β-actin
    - HRP 二抗
  - 枪头
回邮件
EOF
floattodo add --file /tmp/floattodo-tasks.txt
```

命令会把子项也缩进着列出来（`☐ 抗体` …），一样念给用户确认。

### 方法 2：整理好的 JSON（推荐：几件事、要精确的日期时间时）

先把待办写成 JSON 文件，再交给浮窗：

```bash
cat > /tmp/floattodo-tasks.json <<'EOF'
{"tasks": [
  {"title": "组会", "kind": "plan", "date": "2026-12-07", "start": "14:00", "end": "16:00"},
  {"title": "回复审稿意见", "kind": "deadline", "date": "2026-12-09", "category": "文章", "urgent": true},
  {"title": "订实验用品", "kind": "todo", "category": "实验",
   "children": [{"title": "抗体", "children": ["β-actin", "HRP 二抗"]}, "枪头"]},
  {"title": "整理实验记录", "kind": "todo", "daily": true}
], "note": "可选：一句话说明"}
EOF
floattodo add --file /tmp/floattodo-tasks.json
```

（Git Bash 的 `/tmp` 就是 Windows 的临时文件夹，传给 `floattodo` 时会自动换成 Windows 路径。）在 Git Bash 里也可以从标准输入交：`cat tasks.json | floattodo add`。文件要是 UTF-8 编码（开头带不带 BOM 都行）。

**不要把 JSON 直接写在命令参数里**（`floattodo add '{"tasks":…}'`）：经过 `floattodo.cmd` 时 cmd 会把引号弄乱。文字里有 `&`、`|`、`%`、`^`、`<`、`>` 的也一样，改用 JSON 文件。

### 方法 3：直接往 inbox 里写文件（不用命令行时）

用你的写文件工具，把同样格式的 JSON 写到 `%APPDATA%\FloatTodo\inbox\` 下面，文件名随便、以 `.json` 结尾（比如 `claude-20261204-1530.json`），UTF-8 编码。浮窗读完会删掉它；看不懂的会改名成 `.bad` 留着（打开看看哪里写错了）。在 Git Bash 里这个文件夹是 `"$(cygpath -u "$APPDATA")/FloatTodo/inbox"`。

### JSON 每一条的字段

| 字段 | 写法 | 说明 |
|---|---|---|
| `title` | 文字，必填 | 简短的标题。日期、时间、紧急这些单独填，不要再写进标题 |
| `kind` | `"plan"` / `"deadline"` / `"todo"` | 见下面 |
| `date` | `"YYYY-MM-DD"` | 也认「明天」「周五」「下周一」，但最好换算成具体日期 |
| `start`、`end` | `"HH:MM"`，24 小时制 | 几点开始、到几点。截止的只填 `start`（截止时刻） |
| `category` | 已有的类型名 | 按名字对上（不分大小写）；对不上的当作不分类，不会新建类型 |
| `urgent` | `true` / `false` | 用户明确说紧急、很急、尽快时才是 `true` |
| `daily` | `true` / `false` | 每天都要做的事 |
| `children` | 数组 | 子项（可选）：每一项写一句话，或者 `{"title": "抗体", "children": ["β-actin"]}`；连同待办本身最多三级，再深的放到第三级。也认 `subtasks`。只有用户说了具体的几样、或者让你拆成步骤时才写 |
| `text` | 文字 | 代替上面所有字段：按输入栏的写法读，例如 `{"text": "跑胶 #实验 @明天 15:00"}`（也可以带 `children`） |

三种 `kind`，用户看到的效果很不一样，要分清：

- **`plan` 安排**：安排在某一天（某个时间段）去做的事。**到那天才出现**在清单最上面的「今天的安排」里；之前只在「日程」里看得到。没写 `date` 只写了 `start` 的：今天还没到这个点就是今天，过了就是明天。
- **`deadline` 截止**：要在某天之前做完的事（「周五前交稿」「12 号截止」）。**一直显示**，写着「截止 周五」，过期了变红。
- **`todo` 待办**：没有具体日子、随时要做的事。一直显示。不要给它填日期。

用户说「帮我排一下时间」时才替他们挑时间段（一般 9:00–18:00，避开已经排了的）；没让排、也没说几点的，就不要自己加时间。

换算日期前先看今天是几号、星期几：`date "+%Y-%m-%d %A %H:%M"`（Git Bash）或 `Get-Date`（PowerShell）。浮窗的规则是：「周五」是今天或之后最近的那个周五（今天就是周五的话就是今天）；「下周五」是下一周（周一开始算）的周五；「12-5」这种今年已经过了的算明年。拿不准的就问用户，或者用 JSON 写具体日期。

## 三、一句话的写法（方法 1 和输入栏）

开头或结尾的标记会被认出来，中间的不算（`把 #实验 的结果发给老师` 原样保留）。

| 写法 | 意思 | 例子 → 结果 |
|---|---|---|
| `#类型名` | 归类（必须是已有的类型，默认有「实验」「文章」） | `跑胶 #实验` |
| `!!` 或单独一个 `!` | 紧急 | `交报告 !!` |
| `@明天` `@周五` `@12-5` `@12月5日` `@下周一` | 安排在那天（plan） | `组会 @周四` |
| `@15:00` `@下午3点` `@9-11点` `@14:00-16:00` `@下午2点到4点` | 几点 / 时间段（plan） | `@9-11点 上课` |
| `@明天 14:00-16:00`（中间可以有空格） | 那天的那段时间 | `组会 @周五 14:00-16:00` |
| `@周五前` `@12-10截止` `@明天之前` | 截止日期（deadline） | `交稿 @周五前` |

不是日期的 `@张三` 和没带 `@` 的时间（`开会 15:00`）都原样当标题。全角的 `＃ ！ ＠` 也认。

## 四、读清单

```bash
floattodo list          # 给人看
floattodo list --json   # 给程序读
```

`--json` 的输出（还没做完的，按「今天的安排、待办、以后的安排」排）：

```json
{"tasks": [
  {"title": "回复审稿意见", "urgent": true, "kind": "deadline", "date": "2026-12-09"},
  {"title": "订实验用品", "category": "实验", "kind": "todo",
   "children": [{"title": "抗体", "done": true, "children": [{"title": "β-actin", "done": true}]}, {"title": "枪头"}]},
  {"title": "整理实验记录", "category": "实验", "daily": true, "kind": "todo"},
  {"title": "跑 Western", "category": "实验", "kind": "plan", "date": "2026-12-05", "start": "09:00", "end": "12:00"}
]}
```

子项在 `children` 里，做完的写 `"done": true`。不带 `--json` 时写成「订实验用品  （子项 1/2）」，下面缩进列出子项（☑ 做完的、☐ 没做完的）。

用户问「明天有什么」「这周要交什么」时用它回答。加之前也看一眼，别重复加已经有的事。

只读的话也可以直接看 `%APPDATA%\FloatTodo\todos.json`（格式和 Mac 版一样：`items` 里每条有 `title`、`done`、`due`（如 `"2026-12-05 09:00-12:00"`）、`dueKind`、`category`（类型的 id）、`urgent`、`daily`，有子项的还有 `children`（每项 `id`、`title`、`done`，可能再有 `children`）；`categories` 里是类型的 id、名字和颜色）。**只读，不要写**。

## 五、你能做和不该做的

- 可以：用 `floattodo add` 或 inbox 加待办；用 `floattodo list` 读清单；用户让你设置服务器监控时改 `servers.json`（见第六节）；跑 `floattodo selftest` / `floattodo uitest` 自检；看数据文件夹里的文件帮忙排查。
- 不要：改或删 `todos.json`、`history.md`、`settings.json`、`sync.json`、`sync-state.json`；碰同步的密钥（`%LOCALAPPDATA%\FloatTodo\sync-secrets.json`，加密的）；把配对链接（`floattodo://pair?…`，里面带着同步的密钥）发到别处或写进文件；删用户的待办（让用户自己在浮窗里删）；碰 API Key（`%LOCALAPPDATA%\FloatTodo\keys.json` 是加密的，只有浮窗能解开；Key 让用户自己在浮窗的「AI 安排 → 设置…」里填）；替用户跑 `install.cmd` / `uninstall.cmd`（要先问）。
- 用户的待办是私人的：不要把清单内容发到别的地方。
- 同步（浮窗 ⋯ →「同步（手机、电脑）…」）让用户自己在那个窗口里连：粘贴配对链接点「加入」，或者填自己的服务器地址点「新建同步」。连上以后，你用 `floattodo add` / inbox 加的待办也会自动同步到用户的别的设备上。

## 六、帮用户设置服务器监控

用户说「帮我在浮窗里监控 X 服务器」时：

1. **先看能不能免密码登录**（Git Bash 或 PowerShell 都行）：

   ```bash
   ssh -o BatchMode=yes -o ConnectTimeout=10 主机名 echo ok
   ```

   打印 `ok` 就可以直接做第 3 步。
2. **不能的话，帮用户配好密钥登录**（每一步先跟用户说清楚再做）：
   - 没有密钥（`%USERPROFILE%\.ssh\id_ed25519` 不存在）：`ssh-keygen -t ed25519`。要不要设密钥口令让用户自己决定；设了口令的话要开 Windows 的 ssh-agent 服务，浮窗才能用。
   - 把公钥放到服务器上。Windows 没有 `ssh-copy-id`，在 PowerShell 里：
     `type $env:USERPROFILE\.ssh\id_ed25519.pub | ssh 用户名@服务器 "mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys"`
     这一步要输一次服务器密码：**让用户自己在终端里跑**，不要替用户输密码。
   - 想用短名字的话，可以在 `%USERPROFILE%\.ssh\config` 里加一段（改之前先问用户，这个文件别的程序也在用）：

     ```
     Host lab-server
         HostName 服务器地址
         User 用户名
     ```

   - 再跑一次第 1 步，确认打印 `ok`。
3. **写进 `%APPDATA%\FloatTodo\servers.json`**（UTF-8；这个文件可以改，里面只有服务器列表）。先读出原来的内容，在后面加，不要把用户已有的服务器删掉：

   ```json
   [
     {"name": "实验室服务器", "host": "lab-server"}
   ]
   ```

   `name` 是浮窗上显示的名字；`host` 是 `ssh` 后面跟的那个（主机名、`.ssh\config` 里的 Host，或者 `用户名@地址`），不能有空格、不能以 `-` 开头。
4. **让用户退出浮窗再打开**（托盘图标右键 → 退出浮窗待办，再从开始菜单打开）。资源监控那一栏里会多一行；点某个数能看详情（CPU、内存、显卡会列出服务器上哪些用户在用）。

服务器那一行写着「连不上：…」时：

| 浮窗上写的 | 原因和办法 |
|---|---|
| 这台电脑上找不到 ssh | 没装 OpenSSH 客户端：设置 → 系统 → 可选功能 → 添加功能 →「OpenSSH 客户端」 |
| 登录被拒绝（需要能免密码登录） | 密钥登录没配好，回到第 2 步 |
| 不认识这台主机，先在终端里 ssh 连一次 | 让用户在终端里 `ssh 主机名` 连一次，确认主机指纹后输入 yes |
| 找不到这台主机 | 主机名拼错了，或者 `.ssh\config` 里没有这个 Host |
| 连接超时 / 网络不通 | 服务器要连学校或公司的 VPN 才能访问时，先连上 VPN |

浮窗在服务器上只运行查看 CPU、内存、磁盘、显卡占用的只读命令（每 5 秒一次），不会改动服务器上的任何东西。

## 七、帮用户试用、排查问题

自检（都只用临时文件夹，不碰用户的清单，不联网）：

```bash
floattodo selftest   # 时间解析、清单、inbox、AI 请求格式、命令行、资源监控、AI 对话、同步：最后一行应该是 PASS
floattodo uitest     # 在看不见的窗口里把界面点一遍（AI 用本机的假服务）：最后一行应该是 PASS
```

常见问题：

| 现象 | 怎么办 |
|---|---|
| 打开时「Windows 已保护你的电脑」 | 点「更多信息」→「仍要运行」。用 install.cmd 安装后从开始菜单打开就不会再弹 |
| 找不到浮窗 | 按 Ctrl+Alt+T；或者任务栏右下角托盘（可能藏在 ^ 里）左键点浮窗待办的图标 |
| 浮窗跑到屏幕外面了 | 退出浮窗（托盘右键 → 退出），删掉 `%APPDATA%\FloatTodo\settings.json` 里的 `"bounds"` 那一项，再打开 |
| Ctrl+Alt+T 没反应 | 被别的程序占用了，浮窗打开时会提示；用托盘图标 |
| 加了一条却没看到 | 很可能是安排在以后的（`plan` 且日期在明天以后），到那天才出现；点筛选里的「日程」能看到。浮窗下面也会写「以后还安排了 N 件」 |
| inbox 里有 `.bad` 文件 | JSON 写错了，打开看看；改好后把扩展名改回 `.json`，浮窗会再读 |
| 「AI 对话」那一栏没出现 | 电脑上装了 Claude Code、Codex 或 Antigravity（有 `%USERPROFILE%\.claude`、`.codex` 或 `.gemini\antigravity` 文件夹）才会显示；再看浮窗 ⋯ 里「显示 AI 对话」勾上没有 |
| 「资源监控」那一栏没出现 | 浮窗 ⋯ 里勾上「显示资源监控」 |
| AI 安排：401 / 403 | API Key 不对或没权限，让用户在设置里重新填 |
| AI 安排：404 | 模型名或接口地址写错了 |
| 同步：「暂时连不上，会自动重试」 | 网络、代理或者同步服务器没开。浮窗用 Windows 的系统代理设置；连上以后自动补传，改动不会丢 |
| 同步：「这台设备已经被移出同步」 | 在别的设备上被「移出」了：让用户点「断开同步…」，再用新的配对链接加入 |
| 同步：「服务器上的内容解不开」 | 配对链接不是这份同步的：断开，在已经连上的设备上重新「添加设备」拿一个新链接 |
| 同步：「这台服务器不能再新建同步」 | 服务器上已经有一份同步了：在已经连上的设备上点「添加设备」，用配对链接加入 |
| AI 安排：连不上 | 网络或代理问题。浮窗用 Windows 的系统代理设置；在国内连 Claude / GPT 一般要开代理，或者在设置里换成「兼容接口」用 DeepSeek（`https://api.deepseek.com`，模型 `deepseek-chat`）、通义千问等 |
| 别的问题 | 让用户截图，并把 `floattodo selftest` 的输出、Windows 版本（`winver`）一起发给作者 |

## 八、卸载

让用户双击 `%LOCALAPPDATA%\Programs\FloatTodo\uninstall.cmd`。它会删掉程序、开始菜单快捷方式、PATH 里的那一项、开机启动和加密存着的 Key；清单数据（`%APPDATA%\FloatTodo`）会先问要不要删，默认留着。
