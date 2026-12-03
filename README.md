# 浮窗待办 FloatTodo

一个可以拖到屏幕任何位置、始终浮在最上面的 macOS 待办小窗。除了待办，它还把 AI 编程助手的对话进度、本机和服务器的资源占用放在同一个小窗里。

<p>
  <img src="docs/screenshot-dark.png" width="280" alt="深色模式">
  <img src="docs/screenshot-light.png" width="280" alt="浅色模式">
  <img src="docs/summary.png" width="300" alt="每周小结">
</p>

## 功能

- **浮窗**：始终置顶，在所有桌面和全屏应用上都看得到；点它不会抢走当前应用的键盘焦点；可以收起成一条。按住标题栏或清单下方的空白处拖动。
- **全局快捷键**：在任何应用里按 `⌃⌥⌘T`，浮窗出现，光标直接进到输入栏，打字、回车就加一条待办；再按一次或按 Esc，浮窗回到刚才的样子（原来收起的就收起，原来隐藏的就隐藏）。快捷键可以在右上角 ⋯ →「全局快捷键…」里改或停用，不需要任何系统权限。
- **待办**
  - 给待办标类型（默认有「实验」「文章」，可以自己改名、换颜色、增删），按类型分组、按颜色显示。
  - 标「紧急」：排在组内最前，带一面红旗。
  - 上方一排标签可以只看某个类型或只看紧急。
  - 定到期时间：可以只定哪一天，也可以具体到几点。今天到期的显示成橙色，过期的显示成红色；上方的「到期」标签只看今天到期和已过期的。写了几点的待办到点时，浮窗边框会闪几下并响一声。
  - 输入时在开头或结尾写 `#类型名` 直接归类，写 `!!` 标为紧急，写 `@明天`、`@周五 15:00`、`@12-5` 定到期时间，例如 `跑胶 #实验 @明天 15:00 !!`。
  - 每天重复的待办、拖动排序、点文字直接修改。
  - 每天零点自动整理：做完的写进 `history.md`，没做完的留到今天。
- **每周小结**：右上角 ⋯ →「每周小结…」。这一周（周一到周日）做完了几件、每天几件、每个类型几件、具体是哪些事，可以往前翻看之前的周，也可以一键复制成文字贴进周报。它是直接从 `history.md` 统计出来的，不联网，也不用 AI。
- **AI 对话进度**：显示 Claude Code、Codex、Antigravity 里正在进行的对话；某个对话结束了、或者停下来等你处理时，浮窗会提醒（边框闪动、可选提示音、菜单栏图标上的数字）。
- **资源监控**：本机的 CPU、内存、磁盘；以及你能用 ssh 免密码登录的服务器的 CPU、内存、磁盘、显卡占用。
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

## 它会读取和连接什么

- **待办数据**只保存在本机的 `~/Library/Application Support/FloatTodo/`。
- **AI 对话进度**来自这些工具保存在本机的状态记录，只读取标题和进行状态，不读对话内容，不修改任何文件：
  `~/.claude/sessions` 和 `~/.claude/projects`、`~/.codex/sessions`、`~/.gemini/antigravity`。
- **服务器监控**用你自己的 ssh 配置和密钥连接你填写的服务器，只运行查看 CPU、内存、磁盘、显卡占用的只读命令。
- **TimePlanner** 的日程从它导出给桌面小组件的文件里读取，第一次读取时系统会询问是否允许。
- 除了你填写的服务器，应用自己不发起任何网络连接，没有统计，没有上传。

## 你的数据在哪，换电脑怎么办

`~/Library/Application Support/FloatTodo/` 里有三个文件：

| 文件 | 内容 |
| --- | --- |
| `todos.json` | 待办、类型和颜色 |
| `history.md` | 每天做完了什么（每周小结从这里统计） |
| `servers.json` | 要监控的服务器列表 |

换电脑时，在新电脑上装好应用，再把这个文件夹整个拷过去就行。卸载：退出应用，删掉「应用程序」里的「浮窗待办」和上面这个文件夹。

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
- `build/浮窗待办.app/Contents/MacOS/FloatTodo --selftest` 运行全部逻辑自检；`--snapshot <png>` 把界面渲染成图片（加 `--view summary --summary-demo` 渲染每周小结，加 `--view hotkey` 渲染快捷键设置）；`--uitest --data-dir <空文件夹>` 用模拟的点击和键盘输入测试界面；`--hotkey-check` 检查全局快捷键能不能向系统登记。这些都只用临时数据和另一份设置，不碰真实的待办。
- **签名**：`Tools/make_signing_identity.sh` 会在 `Signing/` 里建一张只在本机使用的签名证书，`build.sh` 用它签名。这样每次编译出来的应用在系统眼里是同一个身份，重装后系统少问几次权限（实测不能完全避免：升级后系统仍可能再问一次是否允许读取 TimePlanner 的数据）。`Signing/` 里有私钥，已经在 `.gitignore` 里，不要提交。没有证书时 `build.sh` 会自动改用临时签名。
