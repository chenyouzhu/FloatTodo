# 浮窗待办 · 安装 / 卸载（只动当前用户，不需要管理员权限）
#   安装：把这个文件夹复制到 %LOCALAPPDATA%\Programs\FloatTodo，建开始菜单快捷方式，
#         把它加进当前用户的 PATH（新开的终端里可以直接用 floattodo 命令），然后打开浮窗。
#   卸载：-Uninstall。清单数据（%APPDATA%\FloatTodo）默认留着，会先问你。
param([switch]$Uninstall, [switch]$NoStart, [switch]$Desktop)

$ErrorActionPreference = 'Stop'
$source = Split-Path -Parent $MyInvocation.MyCommand.Path
$target = Join-Path $env:LOCALAPPDATA 'Programs\FloatTodo'
$exe = Join-Path $target 'FloatTodo.exe'
$startMenuLink = Join-Path ([Environment]::GetFolderPath('Programs')) '浮窗待办.lnk'
$desktopLink = Join-Path ([Environment]::GetFolderPath('Desktop')) '浮窗待办.lnk'
$dataDir = Join-Path $env:APPDATA 'FloatTodo'
$cacheDir = Join-Path $env:LOCALAPPDATA 'FloatTodo'

function Say($text, $color = 'Gray') { Write-Host $text -ForegroundColor $color }

function Stop-FloatTodo {
    $running = Get-Process -Name FloatTodo -ErrorAction SilentlyContinue |
        Where-Object { $_.Path -and $_.Path.StartsWith($target, [StringComparison]::OrdinalIgnoreCase) }
    if ($running) {
        Say '先关掉正在运行的浮窗（清单每次改动都已经存好了）…'
        $running | Stop-Process -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 800
    }
}

# 改当前用户的 PATH：直接读写注册表，保留原来的 %变量% 写法。
function Set-UserPath([bool]$add) {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
    $current = $key.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
    if ($current) { $kind = $key.GetValueKind('Path') }
    $parts = @($current -split ';' | Where-Object { $_ -and ($_.TrimEnd('\') -ine $target) })
    if ($add) { $parts += $target }
    $key.SetValue('Path', ($parts -join ';'), $kind)
    $key.Close()
    # 通知系统环境变量变了（新开的终端才看得到）。
    [Environment]::SetEnvironmentVariable('FLOATTODO_SETUP', '1', 'User')
    [Environment]::SetEnvironmentVariable('FLOATTODO_SETUP', $null, 'User')
}

function New-Link($path) {
    $shell = New-Object -ComObject WScript.Shell
    $link = $shell.CreateShortcut($path)
    $link.TargetPath = $exe
    $link.WorkingDirectory = $target
    $link.IconLocation = (Join-Path $target 'resources\app\assets\icon.ico') + ',0'
    $link.Description = '浮窗待办：一直浮在屏幕上的待办清单'
    $link.Save()
}

if ($Uninstall) {
    Say '卸载浮窗待办' 'Cyan'
    Stop-FloatTodo
    Remove-Item -LiteralPath $startMenuLink, $desktopLink -Force -ErrorAction SilentlyContinue
    Set-UserPath $false
    # 开机自动启动（浮窗菜单里打开的）
    Remove-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -Name 'local.floattodo' -ErrorAction SilentlyContinue
    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force }
    # 浏览器内核的缓存、加密存着的 API Key 和同步密钥
    if (Test-Path -LiteralPath $cacheDir) { Remove-Item -LiteralPath $cacheDir -Recurse -Force -ErrorAction SilentlyContinue }
    Say '程序已经删掉了（开始菜单、PATH、开机启动、缓存、存着的 API Key 和同步密钥也清掉了）。' 'Green'
    if (Test-Path -LiteralPath $dataDir) {
        $answer = Read-Host "清单数据在 $dataDir 。也删掉吗？输入 y 删除，直接回车保留"
        if ($answer -eq 'y' -or $answer -eq 'Y') {
            Remove-Item -LiteralPath $dataDir -Recurse -Force
            Say '清单数据已删除。' 'Yellow'
        } else {
            Say "清单数据留着：$dataDir（以后重新安装会接着用）。"
        }
    }
    exit 0
}

Say '安装浮窗待办' 'Cyan'
if (-not [Environment]::Is64BitOperatingSystem -or [Environment]::OSVersion.Version.Major -lt 10) {
    Say '需要 64 位的 Windows 10 或 Windows 11。' 'Red'
    exit 1
}
if (-not (Test-Path -LiteralPath (Join-Path $source 'FloatTodo.exe'))) {
    Say '找不到 FloatTodo.exe：请先把整个压缩包解压出来，再运行里面的 install.cmd。' 'Red'
    exit 1
}

Stop-FloatTodo
$sameFolder = (Resolve-Path -LiteralPath $source).Path.TrimEnd('\') -ieq $target.TrimEnd('\')
if (-not $sameFolder) {
    Say "复制到 $target …"
    New-Item -ItemType Directory -Force -Path $target | Out-Null
    # /MIR：和压缩包里的一模一样（升级时去掉旧版本多出来的文件）。清单数据不在这里，不受影响。
    robocopy $source $target /MIR /NFL /NDL /NJH /NJS /NP /R:2 /W:1 | Out-Null
    if ($LASTEXITCODE -ge 8) { Say "复制失败（robocopy 返回 $LASTEXITCODE）。" 'Red'; exit 1 }
}
# 从网上下载的文件带着「来自其他计算机」的标记，去掉，免得每次打开都被 SmartScreen 拦。
Get-ChildItem -LiteralPath $target -Recurse -File | Unblock-File -ErrorAction SilentlyContinue

New-Link $startMenuLink
if ($Desktop) { New-Link $desktopLink }
Set-UserPath $true

Say ''
Say '装好了。' 'Green'
Say "  程序：$target"
Say "  清单数据：$dataDir"
Say '  开始菜单里搜「浮窗待办」可以打开；Ctrl+Alt+T 随时叫出浮窗。'
Say '  想开机自动启动：浮窗右上角 ⋯ → 开机自动启动。'
Say '  命令行：新开一个终端，输入 floattodo help（Git Bash 里也是 floattodo）。'
if (-not $NoStart) { Start-Process -FilePath $exe -WorkingDirectory $target }
