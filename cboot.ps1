# ============================================
# 🔧 可配置项 - 在这里修改你的配置路径
# ============================================
# 默认使用用户目录下的 .claude 目录
# 如需使用其他路径，修改下面的值：
$CUSTOM_CONFIG_DIR = "$env:USERPROFILE\.claude"
# ============================================

# 确定配置目录
$CONFIG_DIR = $CUSTOM_CONFIG_DIR

$configPath = Join-Path $CONFIG_DIR "claude-config.json"

# CLI 参数直启（-Account/-Model/-Project/-Permission 跳过菜单；cboot.cmd 的 %* 经 $args 端到端透传）
$script:DirectLaunchArgs = $null
# 启动提示（如旧版配置自动迁移完成），由主菜单 footer 或直启路径展示一次
$script:StartupNotice = $null
# 配置工作缓存（热路径复用内存对象 + 按路径/文件戳失效；公开 Get-Config 仍每次读盘）
$script:ConfigWorkingCache = $null
$script:LastSaveSucceeded = $false
$script:Utf8NoBom = [System.Text.UTF8Encoding]::new($false)
# Format-Json 常用缩进缓存（避免每行重复字符串乘法）
$script:JsonIndentTable = @('')
for ($ji = 1; $ji -le 32; $ji++) { $script:JsonIndentTable += ('  ' * $ji) }
# 屏幕渲染状态（快速控制台增量更新用；无控制台/重定向时自动回退旧渲染）
$script:ScreenState = $null
$script:ScreenFrameKeys = $null
$script:FastConsoleMode = $null
$script:ScreenAnsiModeCache = $null
$script:ScreenUtf8Active = $false
$script:ScreenOrigEncoding = $null
if ($args.Count -gt 0) {
    $dl = @{ account = $null; model = $null; project = $null; permission = $null }
    for ($i = 0; $i -lt $args.Count; $i++) {
        $a = [string]$args[$i]
        if ($a -ieq '-Account') { $i++; if ($i -lt $args.Count) { $dl.account = [string]$args[$i] } }
        elseif ($a -ieq '-Model') { $i++; if ($i -lt $args.Count) { $dl.model = [string]$args[$i] } }
        elseif ($a -ieq '-Project') { $i++; if ($i -lt $args.Count) { $dl.project = [string]$args[$i] } }
        elseif ($a -ieq '-Permission') { $i++; if ($i -lt $args.Count) { $dl.permission = [string]$args[$i] } }
        else { Write-Warning "未知参数: $a（支持 -Account/-Model/-Project/-Permission）" }
    }
    $script:DirectLaunchArgs = $dl
}

# 格式化 JSON：2 空格缩进，冒号后单空格（StringBuilder 单趟拼接 + 缩进表，避免数组 += 的 O(n²)）
function Format-Json {
    [CmdletBinding()]
    param([Parameter(ValueFromPipeline=$true)][string]$Json)
    process {
        $Json = $Json -replace ':  +', ': '
        $indent = 0
        $sb = [System.Text.StringBuilder]::new(($Json.Length * 2) + 16)
        $closeChars = [char[]]@('}', ']')
        $indentTable = $script:JsonIndentTable
        foreach ($line in $Json.Replace("`r`n", "`n").Replace("`r", "`n").Split([char]10)) {
            $t = $line.Trim()
            if ($t.Length -eq 0) { continue }
            $first = $t[0]
            if ($first -eq '}' -or $first -eq ']') { if ($indent -gt 0) { $indent-- } }
            if ($indent -gt 0) {
                if ($indent -lt $indentTable.Count) { [void]$sb.Append($indentTable[$indent]) }
                else { [void]$sb.Append('  ' * $indent) }
            }
            [void]$sb.Append($t)
            [void]$sb.Append("`r`n")
            $last = $t[$t.Length - 1]
            if (($last -eq '{' -or $last -eq '[') -and $t.IndexOfAny($closeChars) -lt 0) { $indent++ }
        }
        if ($sb.Length -eq 0) { [void]$sb.Append("`r`n") }
        $sb.ToString()
    }
}

# 读取键盘输入的函数（支持循环选择）
# 快速渲染模式下方向键在函数内部直接增量重绘并继续等待，避免主循环整屏重建；
# 回车/ESC/H 返回并清空 ScreenState（下一次整屏渲染重新开始）。
function Read-KeyInput {
    param(
        [int]$selectedIndex,
        [int]$maxIndex
    )

    $useFastKeys = $script:FastConsoleMode
    if ($null -eq $useFastKeys) { $useFastKeys = Test-FastConsole }
    while ($true) {
        $vk = 0
        if ($useFastKeys) {
            try {
                $ck = [Console]::ReadKey($true)
                $k = $ck.Key
                if ($k -eq [ConsoleKey]::UpArrow) { $vk = 38 }
                elseif ($k -eq [ConsoleKey]::DownArrow) { $vk = 40 }
                elseif ($k -eq [ConsoleKey]::Enter) { $vk = 13 }
                elseif ($k -eq [ConsoleKey]::Escape) { $vk = 27 }
                elseif ($k -eq [ConsoleKey]::H) { $vk = 72 }
            } catch {
                $useFastKeys = $false
            }
        }
        if (-not $useFastKeys) {
            $key = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
            $vk = $key.VirtualKeyCode
        }

        if ($vk -eq 38 -or $vk -eq 40) { # 向上/向下箭头
            $oldIndex = $selectedIndex
            if ($vk -eq 38) {
                if ($selectedIndex -gt 0) { $selectedIndex-- } else { $selectedIndex = $maxIndex }
            } else {
                if ($selectedIndex -lt $maxIndex) { $selectedIndex++ } else { $selectedIndex = 0 }
            }
            if (Update-ScreenSelection -OldIndex $oldIndex -NewIndex $selectedIndex) { continue }
            Clear-ScreenState
            return $selectedIndex, $false
        }
        if ($vk -eq 13) { # 回车键
            Clear-ScreenState
            return $selectedIndex, $true
        }
        if ($vk -eq 27) { # ESC键
            Clear-ScreenState
            return -1, $true
        }
        if ($vk -eq 72) { # H键
            Clear-ScreenState
            return -2, $true
        }
    }
}

# 读取配置（公开契约：每次读盘，返回新解析对象；测试/外部改写立即可见）
function Get-Config {
    try {
        $configContent = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8)
        return ConvertFrom-Json $configContent
    } catch {
        return $null
    }
}

# 保存配置（静默失败；写入失败记录到 $script:LastSaveSucceeded 供缓存层判断）
function Save-Config {
    param($config)
    $script:LastSaveSucceeded = $false
    try {
        $configJson = $config | ConvertTo-Json -Depth 10 | Format-Json
        [System.IO.File]::WriteAllText($configPath, $configJson, $script:Utf8NoBom)
        $script:LastSaveSucceeded = $true
    } catch {
        # 静默失败
    }
}

# 将对象登记为当前 configPath 的工作缓存快照（文件戳 = LastWriteTimeUtc + Length）
function Set-WorkingConfigCache {
    param($Config)
    try {
        $fi = [System.IO.FileInfo]::new($configPath)
        if (-not $fi.Exists) { $script:ConfigWorkingCache = $null; return }
        $stamp = "$($fi.LastWriteTimeUtc.Ticks):$($fi.Length)"
    } catch {
        $script:ConfigWorkingCache = $null
        return
    }
    $script:ConfigWorkingCache = @{
        Path = [string]$configPath
        Stamp = $stamp
        Config = $Config
    }
}

# 热路径读取配置：命中缓存返回同一对象（可原地修改后批量保存），文件被外部改写自动重载
function Get-WorkingConfig {
    param([switch]$ForceReload)
    if ([string]::IsNullOrEmpty($configPath)) { return $null }
    $pathStr = [string]$configPath
    $cache = $script:ConfigWorkingCache
    # 快速路径：仅用 FileInfo 获取文件戳；命中则不读盘不解析
    $stamp = $null
    try {
        $fi = [System.IO.FileInfo]::new($configPath)
        if (-not $fi.Exists) { $script:ConfigWorkingCache = $null; return $null }
        $stamp = "$($fi.LastWriteTimeUtc.Ticks):$($fi.Length)"
    } catch {
        $script:ConfigWorkingCache = $null
        return $null
    }
    if (-not $ForceReload -and $cache -and $cache.Path -eq $pathStr -and $cache.Stamp -eq $stamp) {
        return $cache.Config
    }
    try {
        $configContent = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8)
        $cfg = ConvertFrom-Json $configContent
    } catch {
        $script:ConfigWorkingCache = $null
        return $null
    }
    $script:ConfigWorkingCache = @{
        Path = $pathStr
        Stamp = $stamp
        Config = $cfg
    }
    return $cfg
}

# 保存并同步工作缓存；失败时保留当前缓存对象（供调用方重试/回滚，避免重读磁盘丢待落盘变更）
function Save-WorkingConfig {
    param($Config)
    Save-Config $Config
    if ($script:LastSaveSucceeded) {
        Set-WorkingConfigCache -Config $Config
    }
}

# 删除配置文件及关联的 settings 文件（账号级 + 兼容旧版扁平模型）
function Remove-ConfigAndSettings {
    param([string]$configFilePath)
    $cfg = $null
    try {
        $cfg = Get-Content -LiteralPath $configFilePath -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {}
    if ($cfg) {
        $settingsFiles = @()
        $accounts = Get-ObjectProperty -Object $cfg -Name 'accounts'
        if ($accounts) {
            foreach ($a in @($accounts)) {
                $cf = [string](Get-ObjectProperty -Object $a -Name 'configFile')
                if ($cf) { $settingsFiles += $cf }
            }
        }
        $legacyModels = Get-ObjectProperty -Object $cfg -Name 'models'
        if ($legacyModels) {
            foreach ($m in @($legacyModels)) {
                $cf = [string](Get-ObjectProperty -Object $m -Name 'configFile')
                if ($cf) { $settingsFiles += $cf }
            }
        }
        foreach ($cf in @($settingsFiles | Select-Object -Unique)) {
            $settingsPath = Join-Path $CONFIG_DIR $cf
            Remove-Item -LiteralPath $settingsPath -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-Item -LiteralPath $configFilePath -Force -ErrorAction SilentlyContinue
}

# 自定义输入函数：支持空行取消（返回 $null 表示取消）
function Read-HostWithCancel {
    param(
        [string]$prompt,
        [string]$defaultValue = $null
    )

    Write-Host $prompt -NoNewline -ForegroundColor Yellow
    if ($defaultValue) {
        Write-Host " [默认: $defaultValue]" -NoNewline -ForegroundColor DarkGray
    }
    Write-Host ": "

    $userInput = Read-Host

    # 空行处理
    if ([string]::IsNullOrWhiteSpace($userInput)) {
        if ($defaultValue) {
            return $defaultValue
        }
        # 无默认值时，空行表示取消
        return $null
    }

    return $userInput
}

# 确认取消操作
function Confirm-Cancel {
    Clear-ScreenState
    $selectedIndex = 0
    $selected = $false

    while (-not $selected) {
        Clear-Host
        Write-Host "确认取消?" -ForegroundColor Yellow
        Write-Host ""
        if ($selectedIndex -eq 0) {
            Write-Host "  是，取消操作" -ForegroundColor Green -BackgroundColor Black
            Write-Host "  否，继续输入" -ForegroundColor White
        } else {
            Write-Host "  是，取消操作" -ForegroundColor Red
            Write-Host "  否，继续输入" -ForegroundColor Green -BackgroundColor Black
        }
        Write-Host ""
        Write-Host "使用方向键导航，回车选择" -ForegroundColor Gray

        $newIndex, $selected = Read-KeyInput -selectedIndex $selectedIndex -maxIndex 1
        if ($selected -and $newIndex -eq -2) { # H - 显示帮助后返回确认页
            Show-Help
            $selected = $false
            continue
        }
        if ($selected -and $newIndex -eq -1) { return $false }
        $selectedIndex = $newIndex
    }

    return ($selectedIndex -eq 0)
}

# 解析上下文窗口大小
function Parse-ContextWindow {
    param([string]$ContextInput)

    if ([string]::IsNullOrWhiteSpace($ContextInput)) {
        return @{ size = 1000000; original = "1M" }
    }

    $ContextInput = $ContextInput.Trim().ToUpper()

    if ($ContextInput -match '^(\d+(?:\.\d+)?)\s*K$') {
        $value = [double]$Matches[1]
        return @{ size = [math]::Floor($value * 1000); original = "$($value)K" }
    }

    if ($ContextInput -match '^(\d+(?:\.\d+)?)\s*M$') {
        $value = [double]$Matches[1]
        return @{ size = [math]::Floor($value * 1000000); original = "$($value)M" }
    }

    return $null
}

# 按上下文窗口大小设置/移除 1M 相关 env 字段（兼容 hashtable 与 PSCustomObject）
# 语义（2026-10-28 验证记录，见 docs/reports）：
#   - CLAUDE_CODE_DISABLE_1M_CONTEXT=1 会把 1M 原生模型的有效窗口压回 200K，并与 AUTO_COMPACT_WINDOW 组合出「窗口 200K 而压缩阈值 500K」的矛盾配置
#   - 仅当用户显式选择 200K 时写 DISABLE_1M_CONTEXT 并清除 AUTO_COMPACT_WINDOW（压缩阈值交回默认逻辑）
#   - 其余窗口只写 AUTO_COMPACT_WINDOW=size（压缩阈值=窗口大小，1M 能力保留）
function Set-ContextWindowEnv {
    param(
        [object]$EnvObject,
        [int]$ContextWindowSize
    )

    if ($EnvObject -is [hashtable]) {
        # hashtable 类型：通过 key 索引赋值，Remove 移除
        if ($ContextWindowSize -eq 200000) {
            $EnvObject['CLAUDE_CODE_DISABLE_1M_CONTEXT'] = "1"
            $EnvObject.Remove('CLAUDE_CODE_AUTO_COMPACT_WINDOW') | Out-Null
        } else {
            $EnvObject.Remove('CLAUDE_CODE_DISABLE_1M_CONTEXT') | Out-Null
            $EnvObject['CLAUDE_CODE_AUTO_COMPACT_WINDOW'] = "$ContextWindowSize"
        }
    } else {
        # PSCustomObject 类型：Add-Member -Force 覆盖属性，PSObject.Properties 判存在后 Remove
        if ($ContextWindowSize -eq 200000) {
            $EnvObject | Add-Member -MemberType NoteProperty -Name 'CLAUDE_CODE_DISABLE_1M_CONTEXT' -Value "1" -Force
            if ($EnvObject.PSObject.Properties['CLAUDE_CODE_AUTO_COMPACT_WINDOW']) {
                $EnvObject.PSObject.Properties.Remove('CLAUDE_CODE_AUTO_COMPACT_WINDOW')
            }
        } else {
            if ($EnvObject.PSObject.Properties['CLAUDE_CODE_DISABLE_1M_CONTEXT']) {
                $EnvObject.PSObject.Properties.Remove('CLAUDE_CODE_DISABLE_1M_CONTEXT')
            }
            $EnvObject | Add-Member -MemberType NoteProperty -Name 'CLAUDE_CODE_AUTO_COMPACT_WINDOW' -Value "$ContextWindowSize" -Force
        }
    }
}

# 兼容 PSCustomObject / Hashtable / OrderedDictionary 的属性读写辅助
function Get-ObjectProperty {
    param(
        [object]$Object,
        [string]$Name,
        $Default = $null
    )
    if ($null -eq $Object) { return $Default }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { return $Object[$Name] }
        return $Default
    }
    $prop = $Object.PSObject.Properties[$Name]
    if ($prop) { return $prop.Value }
    return $Default
}

function Set-ObjectProperty {
    param(
        [object]$Object,
        [string]$Name,
        $Value
    )
    if ($Object -is [System.Collections.IDictionary]) {
        $Object[$Name] = $Value
    } else {
        $Object | Add-Member -MemberType NoteProperty -Name $Name -Value $Value -Force
    }
}

function Remove-ObjectProperty {
    param(
        [object]$Object,
        [string]$Name
    )
    if ($null -eq $Object) { return }
    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) { $Object.Remove($Name) | Out-Null }
    } elseif ($Object.PSObject.Properties[$Name]) {
        $Object.PSObject.Properties.Remove($Name)
    }
}

# 将 env 块（PSCustomObject 或字典）转为普通 hashtable 方便遍历/比较
function ConvertTo-EnvHashtable {
    param([object]$EnvObject)
    $result = @{}
    if ($null -eq $EnvObject) { return $result }
    if ($EnvObject -is [System.Collections.IDictionary]) {
        foreach ($k in $EnvObject.Keys) { $result[[string]$k] = $EnvObject[$k] }
    } else {
        foreach ($p in $EnvObject.PSObject.Properties) { $result[$p.Name] = $p.Value }
    }
    return $result
}

# 模型条目实际传给 Claude 的模型名（可选 model 字段，缺省同 id）
function Get-ModelActualId {
    param([object]$Model)
    $actual = Get-ObjectProperty -Object $Model -Name 'model'
    if (-not [string]::IsNullOrWhiteSpace([string]$actual)) { return [string]$actual }
    return [string](Get-ObjectProperty -Object $Model -Name 'id')
}

function Get-AccountModelsList {
    param([object]$Account)
    $models = Get-ObjectProperty -Object $Account -Name 'models'
    if ($null -eq $models) { return ,@() }
    return ,@($models)
}

function Find-Account {
    param(
        [object]$Config,
        [string]$AccountName
    )
    if ($null -eq $Config -or [string]::IsNullOrWhiteSpace($AccountName)) { return $null }
    $accounts = Get-ObjectProperty -Object $Config -Name 'accounts'
    if (-not $accounts) { return $null }
    foreach ($a in @($accounts)) {
        $name = [string](Get-ObjectProperty -Object $a -Name 'name')
        if ($name.Trim() -ieq $AccountName.Trim()) { return $a }
    }
    return $null
}

function Find-ModelInAccount {
    param(
        [object]$Account,
        [string]$ModelId
    )
    if ($null -eq $Account -or [string]::IsNullOrWhiteSpace($ModelId)) { return $null }
    foreach ($m in (Get-AccountModelsList -Account $Account)) {
        $id = [string](Get-ObjectProperty -Object $m -Name 'id')
        if ($id -ieq $ModelId) { return $m }
    }
    return $null
}

# 可选字段：fallbackModel（字符串或数组）→ 去空后的列表
function Get-ModelFallbackList {
    param([object]$Model)
    $fb = Get-ObjectProperty -Object $Model -Name 'fallbackModel'
    if ($null -eq $fb) { return ,@() }
    if ($fb -is [string]) {
        return ,@($fb -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    }
    $list = @()
    foreach ($item in @($fb)) {
        $s = if ($null -ne $item) { [string]$item } else { "" }
        $s = $s.Trim()
        if ($s) { $list += $s }
    }
    return ,@($list)
}

function Get-ModelLabel {
    param([object]$Model)
    $id = [string](Get-ObjectProperty -Object $Model -Name 'id')
    $name = [string](Get-ObjectProperty -Object $Model -Name 'name')
    $actual = Get-ModelActualId -Model $Model
    $base = if ([string]::IsNullOrWhiteSpace($name) -or $name -eq $id) { $id } else { "$name ($id)" }
    if ($actual -and $actual -ne $id) { return "$base → $actual" }
    return $base
}

function Get-ModelProfileLabel {
    param(
        [object]$Account,
        [object]$Model
    )
    $accountName = [string](Get-ObjectProperty -Object $Account -Name 'name')
    $modelName = [string](Get-ObjectProperty -Object $Model -Name 'name')
    if ([string]::IsNullOrWhiteSpace($modelName)) { $modelName = [string](Get-ObjectProperty -Object $Model -Name 'id') }
    if ($accountName -and $modelName) { return "$accountName/$modelName" }
    if ($modelName) { return $modelName }
    return $accountName
}

# 账号 settings 中由 cboot 按所选模型动态注入的 env 键（账号基础 settings 中应剥离）
$script:PerModelEnvKeys = @(
    'ANTHROPIC_DEFAULT_OPUS_MODEL',
    'ANTHROPIC_DEFAULT_SONNET_MODEL',
    'ANTHROPIC_DEFAULT_FABLE_MODEL',
    'CLAUDE_PROFILE',
    'CLAUDE_CODE_SUBAGENT_MODEL',
    'CLAUDE_CODE_SUBAGENT_MODEL_FORCE',
    'CLAUDE_CODE_AUTO_COMPACT_WINDOW',
    'CLAUDE_CODE_DISABLE_1M_CONTEXT'
)

# 迁移 env 差异比较时忽略的键（凭据/账号级/按模型动态注入）
$script:MigrationIgnoredEnvKeys = @(
    'ANTHROPIC_AUTH_TOKEN',
    'ANTHROPIC_BASE_URL',
    'ANTHROPIC_DEFAULT_HAIKU_MODEL'
) + $script:PerModelEnvKeys

# 校验账号 settings 配置文件名：必须为 .json 叶子文件名且不能占用配置/全局 settings 保留名
function Test-ValidAccountConfigFileName {
    param([string]$FileName)
    if ([string]::IsNullOrWhiteSpace($FileName)) { return $false }
    $name = $FileName.Trim()
    if ($name -match '[\\/]') { return $false }
    if ($name -eq '.' -or $name -eq '..') { return $false }
    if ($name -notmatch '\.json$') { return $false }
    $reserved = @('claude-config.json', 'settings.json', 'settings.local.json')
    foreach ($r in $reserved) {
        if ($name -ieq $r) { return $false }
    }
    if ($name -match '^claude-config\.json\.') { return $false }
    $cfgLeaf = Split-Path $configPath -Leaf
    if ($cfgLeaf -and $name -ieq $cfgLeaf) { return $false }
    return $true
}

# modelPicker 配置：按账号 models 生成 /model 选择器选项（按实际模型 id 去重）
function Get-ModelPickerConfig {
    param([object]$Account)
    $models = Get-AccountModelsList -Account $Account
    $options = @()
    $seenActual = @{}
    foreach ($m in $models) {
        $actual = Get-ModelActualId -Model $m
        if ([string]::IsNullOrWhiteSpace($actual)) { continue }
        # 按实际模型 id 去重（不同模型条目可能指向同一实际模型，例如仅上下文窗口不同）
        $actualKey = $actual.ToLowerInvariant()
        if ($seenActual.ContainsKey($actualKey)) { continue }
        $seenActual[$actualKey] = $true
        $name = [string](Get-ObjectProperty -Object $m -Name 'name')
        $label = if ([string]::IsNullOrWhiteSpace($name)) { $actual } else { $name }
        $row = [ordered]@{ model = $actual; label = $label }
        $descParts = @()
        $cw = [string](Get-ObjectProperty -Object $m -Name 'contextWindow')
        if (-not [string]::IsNullOrWhiteSpace($cw)) { $descParts += "$cw 上下文" }
        $effort = [string](Get-ObjectProperty -Object $m -Name 'effort')
        if (-not [string]::IsNullOrWhiteSpace($effort)) { $descParts += "effort $effort" }
        if ($descParts.Count -gt 0) { $row['description'] = ($descParts -join ' · ') }
        $behavesAs = [string](Get-ObjectProperty -Object $m -Name 'behavesAs')
        if (-not [string]::IsNullOrWhiteSpace($behavesAs)) { $row['behavesAs'] = $behavesAs }
        $options += $row
    }
    return [ordered]@{
        replaceBuiltInOptions = $true
        options = @($options)
    }
}

# 同步账号 settings 文件中的 model 默认值与 modelPicker（不改动其他字段）
function Sync-AccountSettings {
    param([object]$Account)
    if ($null -eq $Account) { return $false }
    $configFile = [string](Get-ObjectProperty -Object $Account -Name 'configFile')
    if ([string]::IsNullOrWhiteSpace($configFile)) { return $false }
    $settingsPath = Join-Path $CONFIG_DIR $configFile
    if (-not (Test-Path -LiteralPath $settingsPath)) { return $false }
    try {
        $settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $models = Get-AccountModelsList -Account $Account
        if ($models.Count -gt 0) {
            Set-ObjectProperty -Object $settings -Name 'model' -Value (Get-ModelActualId -Model $models[0])
        }
        Set-ObjectProperty -Object $settings -Name 'modelPicker' -Value (Get-ModelPickerConfig -Account $Account)
        $json = $settings | ConvertTo-Json -Depth 10 | Format-Json
        Set-Content -LiteralPath $settingsPath -Value $json -Encoding UTF8
        return $true
    } catch {
        return $false
    }
}

# 生成账号级 settings 模板（凭据 + 公共配置 + modelPicker；不含按模型 env）
function New-AccountSettingsTemplate {
    param(
        [string]$AccountName,
        [string]$configFile,
        [string]$authToken,
        [string]$baseUrl,
        [string]$haikuModel = "glm-5.3-flash[1m]",
        [array]$Models = @()
    )

    if (-not (Test-ValidAccountConfigFileName -FileName $configFile)) { return $false }
    $settingsPath = Join-Path $CONFIG_DIR $configFile
    $template = $null

    # 1. 优先复用目标文件自身（若已存在），否则复用任意已有 settings-*.json 作为公共配置模板
    $templatePaths = @()
    if (Test-Path -LiteralPath $settingsPath -PathType Leaf) { $templatePaths += $settingsPath }
    $otherFiles = @(Get-ChildItem -Path $CONFIG_DIR -Filter "settings-*.json" -ErrorAction SilentlyContinue |
                    Where-Object { $_.FullName -ne $settingsPath })
    if ($otherFiles.Count -gt 0) { $templatePaths += $otherFiles[0].FullName }

    foreach ($tplPath in $templatePaths) {
        try {
            $templateContent = Get-Content -LiteralPath $tplPath -Raw -Encoding UTF8
            $candidate = $templateContent | ConvertFrom-Json
            if ($candidate) { $template = $candidate; break }
        } catch {
            $template = $null
        }
    }

    if (-not $template) {
        $template = @{
            hooks = @{
                PostToolUse = @(
                    @{
                        matcher = "Agent|TeamCreate|TaskCreate|TaskUpdate"
                        hooks = @(
                            @{
                                type = "command"
                                command = "ccstatusline"
                                async = $true
                                timeout = 5000
                            }
                        )
                    }
                )
            }
            env = @{
                API_TIMEOUT_MS = "3000000"
                CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS = "1"
                CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC = "1"
                CLAUDE_CODE_ATTRIBUTION_HEADER = "0"
                ENABLE_TOOL_SEARCH = "false"
                CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK = "1"
                CLAUDE_CODE_DISABLE_EXPERIMENTAL_BETAS = "1"
            }
            permissions = @{
                allow = @(
                    "Bash(ls *)", "Bash(ls)", "Bash(cat *)", "Bash(grep *)",
                    "Bash(find *)", "Bash(mkdir *)", "Bash(cp *)", "Bash(mv *)",
                    "Bash(rm *)", "Bash(touch *)", "Bash(echo *)", "Bash(pwd)",
                    "Bash(which *)", "Bash(git status)", "Bash(git status *)",
                    "Bash(git add *)", "Bash(git commit *)", "Bash(git pull)",
                    "Bash(git push)", "Bash(git branch *)", "Bash(git checkout *)",
                    "Bash(git log *)", "Bash(git diff *)", "Bash(git remote *)",
                    "Bash(mvn *)", "Bash(npm *)", "Bash(node *)", "Bash(curl *)",
                    "Bash(head *)", "Bash(tail *)", "Bash(wc *)", "Bash(sort *)",
                    "Bash(uniq *)", "Bash(sed *)", "Bash(awk *)", "Bash(xargs *)",
                    "Bash(chmod *)", "Bash(java -version)", "Bash(java *)",
                    "Bash(* --help)", "Bash(* --version)", "Bash(* -h)", "Bash(* -v)"
                )
                deny = @(
                    "Bash(rm -rf /*)", "Bash(rm -rf /)", "Bash(dd if=*)",
                    "Bash(> /dev/sda*)", "Bash(mkfs *)"
                )
            }
            enabledPlugins = @{
                "document-skills@anthropic-agent-skills" = $true
                "example-skills@anthropic-agent-skills" = $true
            }
            language = "中文"
            autoUpdatesChannel = "latest"
            skipDangerousModePermissionPrompt = $true
            autoDreamEnabled = $true
            statusLine = @{
                type = "command"
                command = "ccstatusline"
                refreshInterval = 10
            }
        }
    }

    # 2. 清理模板中可能残留的按模型键，保留公共设置
    $envObj = Get-ObjectProperty -Object $template -Name 'env'
    if ($null -eq $envObj) {
        $envObj = [pscustomobject]@{}
        Set-ObjectProperty -Object $template -Name 'env' -Value $envObj
    }
    foreach ($k in $script:PerModelEnvKeys) { Remove-ObjectProperty -Object $envObj -Name $k }
    Remove-ObjectProperty -Object $template -Name 'fallbackModel'
    Remove-ObjectProperty -Object $template -Name 'modelPicker'

    # 3. 写入账号级 env 与默认模型（按模型 env 由启动时 Build-EffectiveSettings 生成）
    Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_AUTH_TOKEN' -Value $authToken
    Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_BASE_URL' -Value $baseUrl
    if (-not [string]::IsNullOrWhiteSpace($haikuModel)) {
        Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_DEFAULT_HAIKU_MODEL' -Value $haikuModel
    }

    $accountObj = [ordered]@{ name = $AccountName; models = @($Models) }
    $firstModel = if ($Models.Count -gt 0) { $Models[0] } else { $null }
    if ($firstModel) {
        Set-ObjectProperty -Object $template -Name 'model' -Value (Get-ModelActualId -Model $firstModel)
    } else {
        Remove-ObjectProperty -Object $template -Name 'model'
    }
    Set-ObjectProperty -Object $template -Name 'modelPicker' -Value (Get-ModelPickerConfig -Account $accountObj)

    try {
        $templateJson = $template | ConvertTo-Json -Depth 10 | Format-Json
        Set-Content -LiteralPath $settingsPath -Value $templateJson -Encoding UTF8
        return $true
    } catch {
        return $false
    }
}

# 按账号基础 settings + 所选模型生成实际启动用 settings 对象（纯内存，不改文件）
function Build-EffectiveSettings {
    param(
        [object]$Account,
        [object]$Model
    )
    $configFile = [string](Get-ObjectProperty -Object $Account -Name 'configFile')
    if ([string]::IsNullOrWhiteSpace($configFile)) { throw "账号缺少 configFile" }
    $settingsPath = Join-Path $CONFIG_DIR $configFile
    if (-not [System.IO.File]::Exists($settingsPath)) { throw "账号配置文件不存在: $settingsPath" }

    $settings = [System.IO.File]::ReadAllText($settingsPath, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
    $envObj = Get-ObjectProperty -Object $settings -Name 'env'
    if ($null -eq $envObj) {
        $envObj = [pscustomobject]@{}
        Set-ObjectProperty -Object $settings -Name 'env' -Value $envObj
    }

    $actualModel = Get-ModelActualId -Model $Model
    if ([string]::IsNullOrWhiteSpace($actualModel)) { throw "模型缺少 id" }

    # 0. 剥离账号基础 settings 中可能残留的按模型受管键（如迁移回退沿用的旧 per-model settings）
    foreach ($k in $script:PerModelEnvKeys) { Remove-ObjectProperty -Object $envObj -Name $k }

    # 1. 模型级 env 覆盖（迁移保留的差异项；值为 null 表示移除）
    $overrides = Get-ObjectProperty -Object $Model -Name 'envOverrides'
    if ($overrides) {
        $overrideMap = ConvertTo-EnvHashtable -EnvObject $overrides
        foreach ($k in @($overrideMap.Keys)) {
            if ($null -eq $overrideMap[$k]) {
                Remove-ObjectProperty -Object $envObj -Name $k
            } else {
                Set-ObjectProperty -Object $envObj -Name $k -Value ([string]$overrideMap[$k])
            }
        }
    }

    # 2. 动态模型映射与标记（固定覆盖账号模板中的旧值）
    Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_DEFAULT_OPUS_MODEL' -Value $actualModel
    Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_DEFAULT_SONNET_MODEL' -Value $actualModel
    Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_DEFAULT_FABLE_MODEL' -Value $actualModel

    $haikuOverride = [string](Get-ObjectProperty -Object $Model -Name 'haikuModel')
    if (-not [string]::IsNullOrWhiteSpace($haikuOverride)) {
        Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_DEFAULT_HAIKU_MODEL' -Value $haikuOverride
    }

    $subagentModel = [string](Get-ObjectProperty -Object $Model -Name 'subagentModel')
    if (-not [string]::IsNullOrWhiteSpace($subagentModel)) {
        $subForce = $subagentModel.EndsWith('!')
        $subValue = if ($subForce) { $subagentModel.TrimEnd('!') } else { $subagentModel }
        Set-ObjectProperty -Object $envObj -Name 'CLAUDE_CODE_SUBAGENT_MODEL' -Value $subValue
        if ($subForce) {
            Set-ObjectProperty -Object $envObj -Name 'CLAUDE_CODE_SUBAGENT_MODEL_FORCE' -Value "1"
        } else {
            Remove-ObjectProperty -Object $envObj -Name 'CLAUDE_CODE_SUBAGENT_MODEL_FORCE'
        }
    }

    $contextWindowText = [string](Get-ObjectProperty -Object $Model -Name 'contextWindow')
    $parsedWindow = Parse-ContextWindow -ContextInput $contextWindowText
    $windowSize = if ($parsedWindow) { [int]$parsedWindow.size } else { 1000000 }
    Set-ContextWindowEnv -EnvObject $envObj -ContextWindowSize $windowSize

    # 若账号基础或 envOverrides 中存在 CLAUDE_CODE_MAX_CONTEXT_TOKENS（如 ninfer 迁移保留），与所选窗口保持同步
    if ($envObj -is [hashtable]) {
        if ($envObj.ContainsKey('CLAUDE_CODE_MAX_CONTEXT_TOKENS')) { $envObj['CLAUDE_CODE_MAX_CONTEXT_TOKENS'] = "$windowSize" }
    } elseif ($envObj.PSObject.Properties['CLAUDE_CODE_MAX_CONTEXT_TOKENS']) {
        Set-ObjectProperty -Object $envObj -Name 'CLAUDE_CODE_MAX_CONTEXT_TOKENS' -Value "$windowSize"
    }

    Set-ObjectProperty -Object $envObj -Name 'CLAUDE_PROFILE' -Value (Get-ModelProfileLabel -Account $Account -Model $Model)

    # 3. 顶层 model / fallbackModel / modelPicker
    Set-ObjectProperty -Object $settings -Name 'model' -Value $actualModel
    $fallbacks = Get-ModelFallbackList -Model $Model
    if ($fallbacks.Count -gt 0) {
        Set-ObjectProperty -Object $settings -Name 'fallbackModel' -Value @($fallbacks)
    } else {
        Remove-ObjectProperty -Object $settings -Name 'fallbackModel'
    }
    Set-ObjectProperty -Object $settings -Name 'modelPicker' -Value (Get-ModelPickerConfig -Account $Account)

    return $settings
}

# 将有效 settings 写入临时文件供 claude --settings 使用（调用方负责清理）
# 临时文件仅被 claude 解析，无需格式化缩进 → 直接压缩输出，省去 Format-Json 开销
function Write-EffectiveSettingsFile {
    param(
        [object]$Account,
        [object]$Model
    )
    $settings = Build-EffectiveSettings -Account $Account -Model $Model
    $json = $settings | ConvertTo-Json -Depth 10 -Compress
    $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) 'cboot'
    [void][System.IO.Directory]::CreateDirectory($tempDir)
    # 清扫 >24h 的残留临时 settings（进程被强杀时 finally 不会执行；文件含凭据，不得无限期滞留）
    try {
        $cutoff = [DateTime]::UtcNow.AddHours(-24)
        foreach ($oldFile in [System.IO.Directory]::EnumerateFiles($tempDir, 'settings-*.json')) {
            try {
                if ([System.IO.File]::GetLastWriteTimeUtc($oldFile) -lt $cutoff) {
                    [System.IO.File]::Delete($oldFile)
                }
            } catch {}
        }
    } catch {}
    $tempFile = Join-Path $tempDir ("settings-" + [guid]::NewGuid().ToString('N') + ".json")
    [System.IO.File]::WriteAllText($tempFile, $json, $script:Utf8NoBom)
    return $tempFile
}

# 生成文件名/账号 slug 用（保留 ASCII 字母数字，其他折叠为连字符）
function Get-SlugFromText {
    param(
        [string]$Text,
        [string]$Fallback = ""
    )
    $slug = ([string]$Text).Trim().ToLowerInvariant()
    $slug = $slug -replace '[^a-z0-9]+', '-'
    $slug = $slug.Trim('-')
    if ([string]::IsNullOrWhiteSpace($slug)) { return $Fallback }
    return $slug
}

# 生成不与磁盘现有文件及保留集合冲突的 settings 文件名
function Find-FreeConfigFile {
    param(
        [string]$PreferredName,
        [hashtable]$Reserved = $null
    )
    if ([string]::IsNullOrWhiteSpace($PreferredName)) { $PreferredName = "settings-account.json" }
    if (-not $PreferredName.EndsWith('.json')) { $PreferredName += '.json' }
    $base = [System.IO.Path]::GetFileNameWithoutExtension($PreferredName)
    $candidate = $PreferredName
    $n = 2
    while ($true) {
        $exists = Test-Path -LiteralPath (Join-Path $CONFIG_DIR $candidate)
        $reservedHit = ($Reserved -and $Reserved.ContainsKey($candidate.ToLowerInvariant()))
        if (-not $exists -and -not $reservedHit) { return $candidate }
        $candidate = "$base-$n.json"
        $n++
    }
}

function Get-AccountConfigFileSuggestion {
    param([string]$AccountName)
    $slug = Get-SlugFromText -Text $AccountName -Fallback ''
    if ([string]::IsNullOrWhiteSpace($slug)) {
        return (Find-FreeConfigFile -PreferredName 'settings-account.json')
    }
    return (Find-FreeConfigFile -PreferredName "settings-account-$slug.json")
}

function Get-UrlIdentity {
    param([string]$BaseUrl)
    $hostName = ''
    $port = 0
    if (-not [string]::IsNullOrWhiteSpace($BaseUrl)) {
        try {
            $u = [System.Uri]$BaseUrl.Trim()
            $hostName = $u.Host
            if (-not $u.IsDefaultPort) { $port = $u.Port }
        } catch {
            $hostName = ''
        }
    }
    if ([string]::IsNullOrWhiteSpace($hostName)) {
        return @{ Slug = 'account'; Name = '未命名账号' }
    }
    $lower = $hostName.ToLowerInvariant()
    switch ($lower) {
        'open.bigmodel.cn' { return @{ Slug = 'zhipu'; Name = '智谱' } }
        'api.anthropic.com' { return @{ Slug = 'anthropic'; Name = 'Anthropic' } }
        'opencode.ai' { return @{ Slug = 'opencode'; Name = 'OpenCode' } }
        'localhost' {
            $suffix = if ($port -gt 0) { [string]$port } else { '' }
            return @{ Slug = if ($suffix) { "local-$suffix" } else { 'local' }; Name = if ($suffix) { "本地 $suffix" } else { '本地' } }
        }
        '127.0.0.1' {
            $suffix = if ($port -gt 0) { [string]$port } else { '' }
            return @{ Slug = if ($suffix) { "local-$suffix" } else { 'local' }; Name = if ($suffix) { "本地 $suffix" } else { '本地' } }
        }
        default {
            $slug = Get-SlugFromText -Text ($lower -replace '\.', '-') -Fallback 'account'
            return @{ Slug = $slug; Name = $hostName }
        }
    }
}

function Get-LegacyModelSettingsInfo {
    param([object]$LegacyModel)
    $result = @{
        Readable = $false
        Settings = $null
        EnvMap = @{}
        BaseUrl = ''
        Token = ''
        Model = ''
        Haiku = ''
        Subagent = ''
        SubagentForce = $false
        Fallback = $null
        ConfigFile = [string](Get-ObjectProperty -Object $LegacyModel -Name 'configFile')
    }
    if ([string]::IsNullOrWhiteSpace($result.ConfigFile)) { return $result }
    $path = Join-Path $CONFIG_DIR $result.ConfigFile
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { return $result }
    try {
        $settings = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
    } catch {
        return $result
    }
    if (-not $settings) { return $result }
    $envMap = ConvertTo-EnvHashtable -EnvObject (Get-ObjectProperty -Object $settings -Name 'env')
    $result.Readable = $true
    $result.Settings = $settings
    $result.EnvMap = $envMap
    $result.BaseUrl = ([string]$envMap['ANTHROPIC_BASE_URL']).Trim()
    $result.Token = [string]$envMap['ANTHROPIC_AUTH_TOKEN']
    $result.Model = [string](Get-ObjectProperty -Object $settings -Name 'model')
    $result.Haiku = [string]$envMap['ANTHROPIC_DEFAULT_HAIKU_MODEL']
    $result.Subagent = [string]$envMap['CLAUDE_CODE_SUBAGENT_MODEL']
    $result.SubagentForce = ([string]$envMap['CLAUDE_CODE_SUBAGENT_MODEL_FORCE'] -eq '1')
    $result.Fallback = Get-ObjectProperty -Object $settings -Name 'fallbackModel'
    return $result
}

# fallbackModel（字符串/数组）归一为逗号分隔字符串（保留原顺序）
function ConvertTo-FallbackString {
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [string]) {
        $parts = @($Value -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        if ($parts.Count -eq 0) { return $null }
        return ($parts -join ',')
    }
    $parts = @()
    foreach ($item in @($Value)) {
        $s = if ($null -ne $item) { [string]$item } else { "" }
        $s = $s.Trim()
        if ($s) { $parts += $s }
    }
    if ($parts.Count -eq 0) { return $null }
    return ($parts -join ',')
}

# 旧版扁平 models[] 配置 → 账号 accounts[] 结构（写账号 settings 文件、备份旧配置并保存新配置）
function Convert-LegacyConfig {
    param([object]$Config)
    $legacyModels = Get-ObjectProperty -Object $Config -Name 'models'
    if ($null -eq $legacyModels) { return $false }
    $legacyList = @($legacyModels)

    # 1. 收集旧条目与其 settings 信息，按凭据（baseUrl + token）分组；缺凭据/不可读条目单独成组
    $groups = @()
    for ($i = 0; $i -lt $legacyList.Count; $i++) {
        $m = $legacyList[$i]
        if ($null -eq $m) { continue }
        $info = Get-LegacyModelSettingsInfo -LegacyModel $m
        $groupKey = $null
        if ($info.Readable -and -not [string]::IsNullOrWhiteSpace($info.BaseUrl) -and -not [string]::IsNullOrWhiteSpace($info.Token)) {
            $groupKey = "cred|" + $info.BaseUrl.TrimEnd('/') + "|" + $info.Token
        } else {
            $groupKey = "single|$i"
        }
        $record = @{
            Index = $i
            Legacy = $m
            Info = $info
            LegacyId = [string](Get-ObjectProperty -Object $m -Name 'id')
            LegacyName = [string](Get-ObjectProperty -Object $m -Name 'name')
        }
        $grp = $null
        foreach ($g in $groups) { if ($g.Key -ceq $groupKey) { $grp = $g; break } }
        if ($null -eq $grp) {
            $grp = @{ Key = $groupKey; Records = @() }
            $groups += $grp
        }
        $grp.Records += $record
    }
    if ($groups.Count -eq 0) { return $false }

    # 备份旧配置（冲突避让；备份失败则放弃迁移，不覆盖原配置）。
    # 必须先于任何账号 settings 文件落盘执行：迁移中止时不能留下含凭据的孤儿文件
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $backupPath = $configPath + ".bak-legacy-" + $stamp
    $backupSuffix = 2
    while (Test-Path -LiteralPath $backupPath) {
        $backupPath = $configPath + ".bak-legacy-" + $stamp + "-" + $backupSuffix
        $backupSuffix++
    }
    try {
        Copy-Item -LiteralPath $configPath -Destination $backupPath -Force -ErrorAction Stop
    } catch {
        Write-Warning "旧配置备份失败，已取消自动迁移: $_"
        return $false
    }

    # 默认模型所在组排在最前，使默认账号获得基础名称（如 智谱）
    $legacyDefaultModel = [string](Get-ObjectProperty -Object $Config -Name 'defaultModel')
    $defaultGroupIdx = -1
    if (-not [string]::IsNullOrWhiteSpace($legacyDefaultModel)) {
        for ($gi = 0; $gi -lt $groups.Count; $gi++) {
            $hit = $false
            foreach ($r in $groups[$gi].Records) { if ($r.LegacyId -ieq $legacyDefaultModel) { $hit = $true; break } }
            if ($hit) { $defaultGroupIdx = $gi; break }
        }
    }
    if ($defaultGroupIdx -gt 0) {
        $ordered = @($groups[$defaultGroupIdx])
        for ($gi = 0; $gi -lt $groups.Count; $gi++) {
            if ($gi -ne $defaultGroupIdx) { $ordered += $groups[$gi] }
        }
        $groups = $ordered
    }

    $accounts = @()
    $usedNames = @{}
    $usedConfigFiles = @{}
    $legacyMap = @{}
    $legacyConfigFileMap = @{}

    foreach ($grp in $groups) {
        $records = @($grp.Records)
        $baseRecord = $records[0]
        $baseInfo = $baseRecord.Info
        foreach ($r in $records) {
            if ($r.LegacyId -ieq $legacyDefaultModel -and $r.Info.Readable) { $baseRecord = $r; $baseInfo = $r.Info; break }
        }
        $readable = [bool]$baseInfo.Readable

        # 账号内模型实际名（settings.model 优先，缺省用旧 id）
        $actualList = @()
        foreach ($r in $records) {
            $actual = if ($r.Info.Readable -and -not [string]::IsNullOrWhiteSpace($r.Info.Model)) { $r.Info.Model } else { $r.LegacyId }
            $actualList += [string]$actual
        }

        # 预判旧 id 集合，避免规范化 max 后与组内已有 id 冲突
        $legacyIdSet = @{}
        foreach ($r in $records) { if ($r.LegacyId) { $legacyIdSet[$r.LegacyId] = $true } }

        $usedModelIds = @{}
        $groupModels = @()
        $normalizedMaxCount = 0
        for ($ri = 0; $ri -lt $records.Count; $ri++) {
            $r = $records[$ri]
            $m = $r.Legacy
            $legacyId = $r.LegacyId
            if ([string]::IsNullOrWhiteSpace($legacyId)) { continue }
            $legacyName = $r.LegacyName
            if ([string]::IsNullOrWhiteSpace($legacyName)) { $legacyName = $legacyId }
            $actual = $actualList[$ri]

            $candidateId = $legacyId
            $normalizedMax = $false
            if (-not [string]::IsNullOrWhiteSpace($actual) -and $legacyId -match '^(.+)max$' -and $Matches[1] -ieq $actual) {
                # 新 id 使用 settings 中的真实模型名（保留其大小写），旧 id 记入 aliases
                $targetId = $actual
                $collides = $usedModelIds.ContainsKey($targetId.ToLowerInvariant())
                $otherLegacy = ($targetId -ine $legacyId) -and $legacyIdSet.ContainsKey($targetId)
                if (-not $collides -and -not $otherLegacy) {
                    $candidateId = $targetId
                    $normalizedMax = $true
                }
            }
            $baseCandidate = $candidateId
            $suffix = 2
            while ($usedModelIds.ContainsKey($candidateId.ToLowerInvariant())) {
                $candidateId = "$baseCandidate-$suffix"
                $suffix++
            }
            $usedModelIds[$candidateId.ToLowerInvariant()] = $true

            $newName = $legacyName
            if ($normalizedMax -and $legacyName -ieq $legacyId) { $newName = $actual }

            $entry = [ordered]@{
                id = $candidateId
                name = $newName
            }
            if (-not [string]::IsNullOrWhiteSpace($actual) -and $actual -cne $candidateId) {
                $entry['model'] = $actual
            }
            $ctx = [string](Get-ObjectProperty -Object $m -Name 'contextWindow')
            if (-not [string]::IsNullOrWhiteSpace($ctx)) { $entry['contextWindow'] = $ctx }
            $effort = [string](Get-ObjectProperty -Object $m -Name 'effort')
            if (-not [string]::IsNullOrWhiteSpace($effort)) { $entry['effort'] = $effort }

            # fallback：配置条目优先，缺省取该模型 settings 顶层 fallbackModel
            $fbRaw = Get-ObjectProperty -Object $m -Name 'fallbackModel'
            $fb = ConvertTo-FallbackString -Value $fbRaw
            if ([string]::IsNullOrWhiteSpace($fb) -and $r.Info.Readable) {
                $fb = ConvertTo-FallbackString -Value $r.Info.Fallback
            }
            if (-not [string]::IsNullOrWhiteSpace($fb)) { $entry['fallbackModel'] = $fb }

            # 子代理模型（含 ! 严格标记）
            if ($r.Info.Readable -and -not [string]::IsNullOrWhiteSpace($r.Info.Subagent)) {
                $sub = $r.Info.Subagent
                if ($r.Info.SubagentForce) { $sub = $sub.TrimEnd('!') + '!' }
                $entry['subagentModel'] = $sub
            }

            # 账号级 Haiku 槽确定后再对比（见下方）；先保留本模型值，post 处理
            $entry['_modelHaiku'] = if ($r.Info.Readable) { $r.Info.Haiku } else { '' }

            # 非受管 env 差异保存为 envOverrides（null 表示移除）
            if ($r.Info.Readable -and $baseInfo.Readable) {
                $baseEnv = $baseInfo.EnvMap
                $modelEnv = $r.Info.EnvMap
                $overrides = [ordered]@{}
                $allKeys = @()
                foreach ($k in $baseEnv.Keys) { if ($allKeys -notcontains $k) { $allKeys += $k } }
                foreach ($k in $modelEnv.Keys) { if ($allKeys -notcontains $k) { $allKeys += $k } }
                foreach ($k in $allKeys) {
                    if ($script:MigrationIgnoredEnvKeys -contains $k) { continue }
                    # 凭据类 env（ANTHROPIC_API_KEY / CUSTOM_HEADERS / 含 TOKEN|SECRET|PASSWORD 等）一律不入 envOverrides：
                    # claude-config.json 与其备份不得出现任何密钥值（progress §4.1/§8 安全契约）
                    if ($k -imatch 'TOKEN|SECRET|PASSWORD|API_KEY|CUSTOM_HEADERS|BEARER|AUTHORIZATION') { continue }
                    $inBase = $baseEnv.ContainsKey($k)
                    $inModel = $modelEnv.ContainsKey($k)
                    if ($inModel -and $inBase) {
                        if ([string]$baseEnv[$k] -cne [string]$modelEnv[$k]) { $overrides[$k] = [string]$modelEnv[$k] }
                    } elseif ($inModel -and -not $inBase) {
                        $overrides[$k] = [string]$modelEnv[$k]
                    } elseif ($inBase -and -not $inModel) {
                        $overrides[$k] = $null
                    }
                }
                if ($overrides.Count -gt 0) { $entry['envOverrides'] = $overrides }
            }

            $usage = Get-ObjectProperty -Object $m -Name 'usageCount'
            $usageVal = if ($null -ne $usage) { [int]$usage } else { 0 }
            $entry['usageCount'] = $usageVal

            if ($normalizedMax -or ($legacyId -ine $candidateId -and $legacyId)) {
                $entry['aliases'] = @($legacyId)
                if ($normalizedMax) { $normalizedMaxCount++ }
            }
            $groupModels += $entry
        }

        if ($groupModels.Count -eq 0) { continue }

        # 默认模型条目排到账号首位，使账号 settings 顶层 model 与 defaultModel 保持一致
        if (-not [string]::IsNullOrWhiteSpace($legacyDefaultModel)) {
            $defModelIdx = -1
            for ($mi = 0; $mi -lt $groupModels.Count; $mi++) {
                $gId = [string]$groupModels[$mi]['id']
                $gAliases = @($groupModels[$mi]['aliases'])
                if ($gId -ieq $legacyDefaultModel -or $gAliases -contains $legacyDefaultModel) { $defModelIdx = $mi; break }
            }
            if ($defModelIdx -gt 0) {
                $reorderedModels = @($groupModels[$defModelIdx])
                for ($mi = 0; $mi -lt $groupModels.Count; $mi++) {
                    if ($mi -ne $defModelIdx) { $reorderedModels += $groupModels[$mi] }
                }
                $groupModels = $reorderedModels
            }
        }

        $majorityMax = ($normalizedMaxCount * 2 -gt $groupModels.Count)

        # 账号命名与文件名（唯一）
        if (-not [string]::IsNullOrWhiteSpace($baseInfo.BaseUrl)) {
            $identity = Get-UrlIdentity -BaseUrl $baseInfo.BaseUrl
        } else {
            $identity = @{ Slug = "account-$($accounts.Count + 1)"; Name = "账号 $($accounts.Count + 1)" }
        }
        $accountName = $identity.Name
        $accountSlug = $identity.Slug
        if ($usedNames.ContainsKey($accountName.ToLowerInvariant())) {
            $picked = $false
            if ($majorityMax) {
                $tryName = "$($identity.Name) max"
                if (-not $usedNames.ContainsKey($tryName.ToLowerInvariant())) {
                    $accountName = $tryName
                    $accountSlug = "$($identity.Slug)-max"
                    $picked = $true
                }
            }
            $n = 2
            while (-not $picked) {
                $tryName = "$($identity.Name) $n"
                if (-not $usedNames.ContainsKey($tryName.ToLowerInvariant())) {
                    $accountName = $tryName
                    $accountSlug = "$($identity.Slug)-$n"
                    $picked = $true
                } else {
                    $n++
                }
            }
        }
        $usedNames[$accountName.ToLowerInvariant()] = $true

        if ($readable) {
            $preferred = Find-FreeConfigFile -PreferredName "settings-account-$accountSlug.json" -Reserved $usedConfigFiles
        } else {
            $legacyCfg = [string](Get-ObjectProperty -Object $baseRecord.Legacy -Name 'configFile')
            if (-not [string]::IsNullOrWhiteSpace($legacyCfg) -and
                (Test-ValidAccountConfigFileName -FileName $legacyCfg) -and
                (-not $usedConfigFiles.ContainsKey($legacyCfg.ToLowerInvariant()))) {
                $preferred = $legacyCfg
            } else {
                $preferred = Find-FreeConfigFile -PreferredName "settings-account-$accountSlug.json" -Reserved $usedConfigFiles
            }
        }
        $usedConfigFiles[$preferred.ToLowerInvariant()] = $true

        $accountObj = [ordered]@{
            name = $accountName
            configFile = $preferred
            usageCount = 0
            models = @($groupModels)
        }

        # 账号级 Haiku 槽：仅取基础模型值（不从其他模型借用）；各模型差异写入 haikuModel 覆盖
        $accountHaiku = $baseInfo.Haiku
        foreach ($me in $groupModels) {
            $mh = [string]$me['_modelHaiku']
            $me.Remove('_modelHaiku') | Out-Null
            if (-not [string]::IsNullOrWhiteSpace($mh) -and $mh -cne $accountHaiku) {
                $me['haikuModel'] = $mh
            }
        }

        # 生成账号 settings 文件（从 base 模型 settings 克隆，剥离按模型 env）
        if ($readable) {
            $written = $false
            try {
                $settings = Get-Content -LiteralPath (Join-Path $CONFIG_DIR $baseInfo.ConfigFile) -Raw -Encoding UTF8 | ConvertFrom-Json
                $envObj = Get-ObjectProperty -Object $settings -Name 'env'
                if ($null -eq $envObj) {
                    $envObj = [pscustomobject]@{}
                    Set-ObjectProperty -Object $settings -Name 'env' -Value $envObj
                }
                foreach ($k in $script:PerModelEnvKeys) { Remove-ObjectProperty -Object $envObj -Name $k }
                Remove-ObjectProperty -Object $settings -Name 'fallbackModel'
                Remove-ObjectProperty -Object $settings -Name 'modelPicker'
                if (-not [string]::IsNullOrWhiteSpace($baseInfo.Token)) { Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_AUTH_TOKEN' -Value $baseInfo.Token }
                if (-not [string]::IsNullOrWhiteSpace($baseInfo.BaseUrl)) { Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_BASE_URL' -Value $baseInfo.BaseUrl }
                if (-not [string]::IsNullOrWhiteSpace($accountHaiku)) {
                    Set-ObjectProperty -Object $envObj -Name 'ANTHROPIC_DEFAULT_HAIKU_MODEL' -Value $accountHaiku
                } else {
                    Remove-ObjectProperty -Object $envObj -Name 'ANTHROPIC_DEFAULT_HAIKU_MODEL'
                }
                $firstActual = Get-ModelActualId -Model $groupModels[0]
                Set-ObjectProperty -Object $settings -Name 'model' -Value $firstActual
                Set-ObjectProperty -Object $settings -Name 'modelPicker' -Value (Get-ModelPickerConfig -Account $accountObj)
                $json = $settings | ConvertTo-Json -Depth 10 | Format-Json
                Set-Content -LiteralPath (Join-Path $CONFIG_DIR $preferred) -Value $json -Encoding UTF8
                $written = $true
            } catch {
                Write-Warning "生成账号配置文件失败（$accountName）: $_"
            }
            if (-not $written) {
                # 回退：继续使用旧模型 settings 文件作为账号基础（启动时有效 settings 会按模型覆盖受管 env）
                $fallbackCfg = [string](Get-ObjectProperty -Object $baseRecord.Legacy -Name 'configFile')
                if (-not [string]::IsNullOrWhiteSpace($fallbackCfg)) {
                    $accountObj['configFile'] = $fallbackCfg
                    $usedConfigFiles[$fallbackCfg.ToLowerInvariant()] = $true
                }
            }
        }

        # 账号使用次数迁移：取组内模型历史使用次数之和（仅用于排序）
        $sumUsage = 0
        foreach ($me in $groupModels) { $sumUsage += [int]$me['usageCount'] }
        $accountObj['usageCount'] = $sumUsage

        $accounts += $accountObj

        foreach ($me in $groupModels) {
            $legacyRecord = $null
            foreach ($r in $records) {
                # 按旧 id 匹配（考虑 max 规范化后的 aliases）
                $aliases = @(Get-ObjectProperty -Object $me -Name 'aliases')
                if ($r.LegacyId -ieq [string]$me['id'] -or ($aliases -contains $r.LegacyId)) { $legacyRecord = $r; break }
            }
            if ($null -eq $legacyRecord) { continue }
            $mapVal = @{
                AccountName = $accountName
                ModelId = [string]$me['id']
                ModelName = [string]$me['name']
                ConfigFile = [string]$accountObj['configFile']
            }
            if ($legacyRecord.LegacyId) { $legacyMap[$legacyRecord.LegacyId.ToLowerInvariant()] = $mapVal }
            $oldCfg = [string](Get-ObjectProperty -Object $legacyRecord.Legacy -Name 'configFile')
            if ($oldCfg) { $legacyConfigFileMap[$oldCfg.ToLowerInvariant()] = $mapVal }
        }
    }

    if ($accounts.Count -eq 0) { return $false }

    # 默认账号/模型
    $defaultAccount = [string]$accounts[0]['name']
    $defaultModel = [string]$accounts[0]['models'][0]['id']
    if (-not [string]::IsNullOrWhiteSpace($legacyDefaultModel)) {
        $mapped = $legacyMap[$legacyDefaultModel.ToLowerInvariant()]
        if ($mapped) {
            $defaultAccount = $mapped.AccountName
            $defaultModel = $mapped.ModelId
        }
    }

    # 项目目录
    $projects = @()
    $legacyProjects = Get-ObjectProperty -Object $Config -Name 'projects'
    if ($legacyProjects) {
        foreach ($p in @($legacyProjects)) {
            if ($p -is [string]) {
                $projects += [ordered]@{ path = $p; usageCount = 0 }
            } elseif ($p) {
                $entry = [ordered]@{
                    path = [string](Get-ObjectProperty -Object $p -Name 'path')
                    usageCount = [int](Get-ObjectProperty -Object $p -Name 'usageCount' -Default 0)
                }
                $projects += $entry
            }
        }
    }

    $newConfig = [ordered]@{
        configVersion = 2
        accounts = @($accounts)
        defaultAccount = $defaultAccount
        defaultModel = $defaultModel
        defaultPermission = [string](Get-ObjectProperty -Object $Config -Name 'defaultPermission')
        projects = @($projects)
    }

    # lastLaunch 重映射
    $legacyLastLaunch = Get-ObjectProperty -Object $Config -Name 'lastLaunch'
    if ($legacyLastLaunch) {
        $oldModelId = [string](Get-ObjectProperty -Object $legacyLastLaunch -Name 'modelId')
        $oldConfigFile = [string](Get-ObjectProperty -Object $legacyLastLaunch -Name 'configFile')
        $mapped = $null
        if ($oldModelId) { $mapped = $legacyMap[$oldModelId.ToLowerInvariant()] }
        if (-not $mapped -and $oldConfigFile) { $mapped = $legacyConfigFileMap[$oldConfigFile.ToLowerInvariant()] }
        if ($mapped) {
            $newConfig['lastLaunch'] = [ordered]@{
                accountName = $mapped.AccountName
                modelId = $mapped.ModelId
                modelName = $mapped.ModelName
                configFile = $mapped.ConfigFile
                projectPath = [string](Get-ObjectProperty -Object $legacyLastLaunch -Name 'projectPath')
                permissionMode = [string](Get-ObjectProperty -Object $legacyLastLaunch -Name 'permissionMode')
                timestamp = [string](Get-ObjectProperty -Object $legacyLastLaunch -Name 'timestamp')
            }
        }
    }

    # 写入新配置（显式检测写失败，避免 Save-Config 静默吞错导致假成功）
    try {
        $newConfigJson = $newConfig | ConvertTo-Json -Depth 10 | Format-Json
        Set-Content -LiteralPath $configPath -Value $newConfigJson -Encoding UTF8 -ErrorAction Stop
    } catch {
        Write-Warning "新配置写入失败，已保留旧配置: $_"
        return $false
    }
    return $true
}

# 初始化配置文件（交互式引导：账号 + 首个模型）
function Initialize-Config {
    while ($true) {
        Clear-Host
        Write-Host "=== 欢迎使用 cboot ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "未找到配置文件，即将引导您完成初始配置。" -ForegroundColor Yellow
        Write-Host "提示: 在输入步骤按回车（空行）可取消，项目路径步骤空行跳过" -ForegroundColor DarkGray
        Write-Host ""

        # 步骤 1/5: 账号信息与 API 参数
        Write-Host "步骤 1/5: 配置账号信息与 API 参数" -ForegroundColor Cyan
        Write-Host ""
        $def = Read-NewAccountDefinition -ExistingAccounts @()
        if ($null -eq $def) {
            Clear-Host
            Write-Host "已取消初始配置，已退出。" -ForegroundColor Yellow
            Start-Sleep -Milliseconds 800
            exit
        }
        Write-Host ""

        # 步骤 2/5: 首个模型
        Write-Host "步骤 2/5: 配置首个模型" -ForegroundColor Cyan
        Write-Host ""
        $firstModel = Read-NewModelEntry -ExistingModels @()
        if ($null -eq $firstModel) {
            Clear-Host
            Write-Host "已取消初始配置，已退出。" -ForegroundColor Yellow
            Start-Sleep -Milliseconds 800
            exit
        }
        Write-Host ""

        # 步骤 3/5: 默认权限
        Write-Host "步骤 3/5: 默认权限" -ForegroundColor Cyan
        Write-Host ""
        $defaultPermission = ""
        while ($defaultPermission -notin @("yes", "no")) {
            $permInput = Read-Host "默认权限模式（Y = bypassPermissions 跳过 Permission 检查 / n = default 手动确认）(Y/n)"
            if ([string]::IsNullOrWhiteSpace($permInput) -or $permInput -eq "y" -or $permInput -eq "Y") {
                $defaultPermission = "yes"
            } elseif ($permInput -eq "n" -or $permInput -eq "N") {
                $defaultPermission = "no"
            } else {
                Write-Host "请输入 Y 或 n" -ForegroundColor Red
            }
        }
        Write-Host ""

        # 步骤 4/5: 项目目录
        Write-Host "步骤 4/5: 项目目录" -ForegroundColor Cyan
        Write-Host ""
        $projectPath = Read-HostWithCancel "请输入项目目录路径（留空跳过）"
        if ([string]::IsNullOrWhiteSpace($projectPath)) { $projectPath = $null }
        Write-Host ""

        # 步骤 5/5: 确认并保存
        $confirmIndex = 0
        $confirmSelected = $false
        while (-not $confirmSelected) {
            Clear-Host
            Write-Host "=== 请确认配置信息 ===" -ForegroundColor Green
            Write-Host ""
            Write-Host "  账号名称:     $($def.name)" -ForegroundColor White
            Write-Host "  配置文件:     $($def.configFile)" -ForegroundColor White
            Write-Host "  API 密钥:     $(Get-MaskedToken -Token $def.authToken)" -ForegroundColor White
            Write-Host "  Base URL:     $($def.baseUrl)" -ForegroundColor White
            Write-Host "  Haiku 模型:   $($def.haikuModel)" -ForegroundColor White
            Write-Host ""
            Write-Host "  首个模型 ID:  $($firstModel['id'])" -ForegroundColor White
            Write-Host "  模型名称:     $($firstModel['name'])" -ForegroundColor White
            Write-Host "  上下文窗口:   $($firstModel['contextWindow'])" -ForegroundColor White
            Write-Host ""
            Write-Host "  默认权限:     $(if ($defaultPermission -eq 'yes') { '允许所有操作' } else { '需要确认' })" -ForegroundColor White
            Write-Host "  项目目录:     $(if ([string]::IsNullOrWhiteSpace($projectPath)) { '（未设置）' } else { $projectPath })" -ForegroundColor White
            Write-Host ""
            if ($confirmIndex -eq 0) {
                Write-Host "  确认并保存" -ForegroundColor Green -BackgroundColor Black
                Write-Host "  重新输入" -ForegroundColor White
            } else {
                Write-Host "  确认并保存" -ForegroundColor Yellow
                Write-Host "  重新输入" -ForegroundColor Green -BackgroundColor Black
            }
            Write-Host ""
            Write-Host "使用方向键选择，回车确认" -ForegroundColor Gray
            $newConfirmIndex, $newConfirmSelected = Read-KeyInput -selectedIndex $confirmIndex -maxIndex 1
            if ($newConfirmSelected -and $newConfirmIndex -eq -2) { # H - 显示帮助后回到确认页（不丢已输入数据）
                Show-Help
                continue
            }
            if ($newConfirmSelected -and $newConfirmIndex -eq -1) {
                $newConfirmIndex = 1
                $newConfirmSelected = $true
            }
            $confirmIndex = $newConfirmIndex
            $confirmSelected = $newConfirmSelected
        }

        if ($confirmIndex -eq 0) { break }
    } # end while

    $accountEntry = [ordered]@{
        name = $def.name
        configFile = $def.configFile
        usageCount = 0
        models = @($firstModel)
    }
    $projects = @()
    $projectSkipped = $false
    if (-not [string]::IsNullOrWhiteSpace($projectPath)) {
        if (Test-Path -LiteralPath $projectPath -PathType Container) {
            $projects += [ordered]@{ path = $projectPath; usageCount = 0 }
        } else {
            $projectSkipped = $true
        }
    }
    $newConfig = [ordered]@{
        configVersion = 2
        accounts = @($accountEntry)
        defaultAccount = $def.name
        defaultModel = [string]$firstModel['id']
        defaultPermission = $defaultPermission
        projects = @($projects)
    }

    # 保存配置文件
    try {
        $configJson = $newConfig | ConvertTo-Json -Depth 10 | Format-Json
        Set-Content -LiteralPath $configPath -Value $configJson -Encoding UTF8
    } catch {
        Clear-Host
        Write-Host "=== 配置错误 ===" -ForegroundColor Red
        Write-Host ""
        Write-Host "配置文件保存失败: $_" -ForegroundColor Red
        Write-Host ""
        Write-Host "按任意键退出..." -ForegroundColor Yellow
        $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        exit
    }

    $templateCreated = New-AccountSettingsTemplate -AccountName $def.name -configFile $def.configFile `
        -authToken $def.authToken -baseUrl $def.baseUrl -haikuModel $def.haikuModel -Models @($firstModel)

    Clear-Host
    Write-Host "✅ 配置文件已生成！" -ForegroundColor Green
    Write-Host ""
    if ($projectSkipped) {
        Write-Host "警告: 项目目录不存在，已跳过: $projectPath" -ForegroundColor Yellow
    }
    if ($templateCreated) {
        Write-Host "已生成 $($def.configFile) 模板，API 配置与 modelPicker 已填入。" -ForegroundColor Green
        Write-Host "配置文件位置: $(Join-Path $CONFIG_DIR $def.configFile)" -ForegroundColor Gray
    } else {
        Write-Host "settings 模板生成失败，请手动创建" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "按任意键继续..." -ForegroundColor Yellow
    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

# Bootstrap：配置加载、旧版迁移与验证（缺失字段可逐项修复），返回标准化后的配置
function Bootstrap {
    while ($true) {
        if (-not (Test-Path -LiteralPath $configPath)) {
            Initialize-Config
        }

        $config = Get-WorkingConfig -ForceReload
        $configNeedsSave = $false

        # 读取失败 → 只能重新初始化
        if (-not $config) {
            $si = 0
            while ($true) {
                Clear-Host
                Write-Host "=== 配置错误 ===" -ForegroundColor Red
                Write-Host ""
                Write-Host "配置文件读取失败或为空" -ForegroundColor Red
                Write-Host ""
                if ($si -eq 0) {
                    Write-Host "  重新初始化配置" -ForegroundColor Green -BackgroundColor Black
                    Write-Host "  退出程序" -ForegroundColor White
                } else {
                    Write-Host "  重新初始化配置" -ForegroundColor Yellow
                    Write-Host "  退出程序" -ForegroundColor Green -BackgroundColor Black
                }
                Write-Host ""
                Write-Host "使用方向键选择，回车确认（ESC 退出）" -ForegroundColor Gray
                $newSi, $siSelected = Read-KeyInput -selectedIndex $si -maxIndex 1
                if (-not $siSelected) { $si = $newSi; continue }
                if ($newSi -eq -1) { exit }
                if ($newSi -eq -2) { continue }
                $si = $newSi
                break
            }
            if ($si -eq 0) { Remove-ConfigAndSettings $configPath; continue }
            exit
        }

        # 旧版扁平 models[] 配置 → 自动迁移为账号结构
        $accountsProp = Get-ObjectProperty -Object $config -Name 'accounts'
        $modelsProp = Get-ObjectProperty -Object $config -Name 'models'
        if (-not $accountsProp -and $modelsProp) {
            $migratedOk = $false
            try {
                $migratedOk = Convert-LegacyConfig -Config $config
            } catch {
                Write-Warning "旧版配置迁移失败: $_"
            }
            if (-not $migratedOk) {
                Clear-Host
                Write-Host "=== 配置迁移失败 ===" -ForegroundColor Red
                Write-Host ""
                Write-Host "旧版配置自动迁移失败，原 claude-config.json 未被覆盖。" -ForegroundColor Yellow
                Write-Host "请检查配置目录写权限后重试，或手动修正后重新运行。" -ForegroundColor White
                Write-Host ""
                Write-Host "按任意键退出..." -ForegroundColor Yellow
                $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                exit
            }
            $config = Get-WorkingConfig -ForceReload
            $script:StartupNotice = "已自动迁移旧版配置为账号结构（原 claude-config.json 已备份）"
        }

        # 检测所有问题
        $problems = @()
        $unrecoverable = $false

        $accountsValue = $config.accounts
        if (-not $accountsValue -or $accountsValue -isnot [array] -or $accountsValue.Count -eq 0) {
            $problems += "accounts 为空或不存在"
            $unrecoverable = $true
        }

        if (-not $unrecoverable) {
            $validAccountNames = @()
            $seenAccountNames = @{}
            for ($i = 0; $i -lt $config.accounts.Count; $i++) {
                $a = $config.accounts[$i]
                $aName = [string](Get-ObjectProperty -Object $a -Name 'name')
                if ([string]::IsNullOrWhiteSpace($aName)) {
                    $problems += "accounts[$i] 缺少 name"
                } else {
                    $nameKey = $aName.Trim().ToLowerInvariant()
                    if ($seenAccountNames.ContainsKey($nameKey)) {
                        $problems += "accounts[$i] 账号名称重复: $($aName.Trim())"
                    } else {
                        $seenAccountNames[$nameKey] = $true
                        $validAccountNames += $aName
                    }
                }
                if ([string]::IsNullOrWhiteSpace([string](Get-ObjectProperty -Object $a -Name 'configFile'))) {
                    $problems += "accounts[$i] 缺少 configFile"
                }
                $aModels = $a.models
                if (-not $aModels -or $aModels -isnot [array] -or $aModels.Count -eq 0) {
                    $problems += "accounts[$i] 缺少 models 或为空"
                } else {
                    $seenModelIds = @{}
                    for ($j = 0; $j -lt $aModels.Count; $j++) {
                        $m = $aModels[$j]
                        $mId = [string](Get-ObjectProperty -Object $m -Name 'id')
                        if ([string]::IsNullOrWhiteSpace($mId)) {
                            $problems += "accounts[$i].models[$j] 缺少 id"
                        } elseif ($seenModelIds.ContainsKey($mId.ToLowerInvariant())) {
                            $problems += "accounts[$i] 模型 id 重复: $mId"
                        } else {
                            $seenModelIds[$mId.ToLowerInvariant()] = $true
                        }
                        if ([string]::IsNullOrWhiteSpace([string](Get-ObjectProperty -Object $m -Name 'name'))) {
                            $problems += "accounts[$i].models[$j] 缺少 name"
                        }
                    }
                }
            }

            $defaultAccount = [string](Get-ObjectProperty -Object $config -Name 'defaultAccount')
            $defaultModel = [string](Get-ObjectProperty -Object $config -Name 'defaultModel')
            if ([string]::IsNullOrWhiteSpace($defaultAccount)) {
                $problems += "缺少 defaultAccount"
            } elseif ($defaultAccount -notin $validAccountNames) {
                $problems += "defaultAccount '$defaultAccount' 不存在于 accounts 中"
            } else {
                $defAccountObj = Find-Account -Config $config -AccountName $defaultAccount
                $defModelIds = @()
                foreach ($dm in (Get-AccountModelsList -Account $defAccountObj)) {
                    $dmId = [string](Get-ObjectProperty -Object $dm -Name 'id')
                    if (-not [string]::IsNullOrWhiteSpace($dmId)) { $defModelIds += $dmId }
                }
                if ([string]::IsNullOrWhiteSpace($defaultModel)) {
                    $problems += "缺少 defaultModel"
                } elseif ($defaultModel -notin $defModelIds) {
                    $problems += "defaultModel '$defaultModel' 不存在于账号 '$defaultAccount' 中"
                }
            }
            if ($config.defaultPermission -notin @("yes", "no")) {
                $problems += "defaultPermission 无效或缺失"
            }
        }

        # 无问题 → 补全 usageCount 后返回
        if ($problems.Count -eq 0) {
            $needsSave = $false
            foreach ($a in @($config.accounts)) {
                if ($null -eq $a.usageCount) {
                    Set-ObjectProperty -Object $a -Name 'usageCount' -Value 0
                    $needsSave = $true
                }
                foreach ($m in (Get-AccountModelsList -Account $a)) {
                    if ($null -eq $m.usageCount) {
                        Set-ObjectProperty -Object $m -Name 'usageCount' -Value 0
                        $needsSave = $true
                    }
                }
            }
            if ($needsSave) { $configNeedsSave = $true }
            break
        }

        # 显示问题摘要并选择操作
        if ($unrecoverable) {
            $si = 0
            while ($true) {
                Clear-Host
                Write-Host "=== 配置错误 ===" -ForegroundColor Red
                Write-Host ""
                foreach ($p in $problems) { Write-Host "  - $p" -ForegroundColor Red }
                Write-Host ""
                if ($si -eq 0) {
                    Write-Host "  重新初始化配置" -ForegroundColor Green -BackgroundColor Black
                    Write-Host "  退出程序" -ForegroundColor White
                } else {
                    Write-Host "  重新初始化配置" -ForegroundColor Yellow
                    Write-Host "  退出程序" -ForegroundColor Green -BackgroundColor Black
                }
                Write-Host ""
                Write-Host "使用方向键选择，回车确认（ESC 退出）" -ForegroundColor Gray
                $newSi, $siSelected = Read-KeyInput -selectedIndex $si -maxIndex 1
                if (-not $siSelected) { $si = $newSi; continue }
                if ($newSi -eq -1) { exit }
                if ($newSi -eq -2) { continue }
                $si = $newSi
                break
            }
            if ($si -eq 0) { Remove-ConfigAndSettings $configPath; continue }
            exit
        }

        $si = 0
        while ($true) {
            Clear-Host
            Write-Host "=== 配置错误 ===" -ForegroundColor Red
            Write-Host ""
            foreach ($p in $problems) { Write-Host "  - $p" -ForegroundColor Red }
            Write-Host ""
            $fixOptions = @("逐项修复", "重新初始化配置", "退出程序")
            for ($fi = 0; $fi -lt $fixOptions.Count; $fi++) {
                if ($fi -eq $si) {
                    Write-Host "  $($fixOptions[$fi])" -ForegroundColor Green -BackgroundColor Black
                } else {
                    $color = if ($fi -eq 0) { "Yellow" } else { "White" }
                    Write-Host "  $($fixOptions[$fi])" -ForegroundColor $color
                }
            }
            Write-Host ""
            Write-Host "使用方向键选择，回车确认（ESC 退出）" -ForegroundColor Gray
            $newSi, $siSelected = Read-KeyInput -selectedIndex $si -maxIndex 2
            if (-not $siSelected) { $si = $newSi; continue }
            if ($newSi -eq -1) { exit }
            if ($newSi -eq -2) { continue }
            $si = $newSi
            break
        }

        if ($si -eq 1) { Remove-ConfigAndSettings $configPath; continue }
        if ($si -eq 2) { exit }

        # --- 逐项修复 ---
        $accounts = @(Get-ObjectProperty -Object $config -Name 'accounts')
        for ($i = 0; $i -lt $accounts.Count; $i++) {
            $a = $accounts[$i]

            # 账号名称：缺失或与其他账号重复时提示补全/重命名（大小写不敏感去重）
            $needNameFix = $false
            $curName = [string](Get-ObjectProperty -Object $a -Name 'name')
            if ([string]::IsNullOrWhiteSpace($curName)) {
                $needNameFix = $true
            } else {
                for ($k = 0; $k -lt $accounts.Count; $k++) {
                    if ($k -eq $i) { continue }
                    $otherName = [string](Get-ObjectProperty -Object $accounts[$k] -Name 'name')
                    if (-not [string]::IsNullOrWhiteSpace($otherName) -and $otherName.Trim() -ieq $curName.Trim()) { $needNameFix = $true; break }
                }
            }
            if ($needNameFix) {
                while ($true) {
                    Clear-Host
                    Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
                    if ([string]::IsNullOrWhiteSpace($curName)) {
                        Write-Host "accounts[$i] 缺少 name" -ForegroundColor Red
                    } else {
                        Write-Host "accounts[$i] 账号名称重复: $curName" -ForegroundColor Red
                    }
                    Write-Host ""
                    $v = Read-RequiredValue -Prompt "请输入唯一账号名称"
                    if ($null -eq $v) { break }
                    $vt = $v.Trim()
                    if ([string]::IsNullOrWhiteSpace($vt)) { continue }
                    $dupName = $false
                    for ($k = 0; $k -lt $accounts.Count; $k++) {
                        if ($k -eq $i) { continue }
                        $otherName = [string](Get-ObjectProperty -Object $accounts[$k] -Name 'name')
                        if (-not [string]::IsNullOrWhiteSpace($otherName) -and $otherName.Trim() -ieq $vt) { $dupName = $true; break }
                    }
                    if ($dupName) {
                        Write-Host "账号名称 '$vt' 已存在!" -ForegroundColor Red
                        Start-Sleep -Milliseconds 600
                        continue
                    }
                    Set-ObjectProperty -Object $a -Name 'name' -Value $vt
                    break
                }
            }

            if ([string]::IsNullOrWhiteSpace([string](Get-ObjectProperty -Object $a -Name 'configFile'))) {
                $v = $null
                while ($true) {
                    Clear-Host
                    Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
                    Write-Host "accounts[$i] ($([string](Get-ObjectProperty -Object $a -Name 'name'))) 缺少 configFile" -ForegroundColor Red
                    Write-Host ""
                    $v = Read-RequiredValue -Prompt "请输入账号 settings 配置文件名（如 settings-account-zhipu.json）"
                    if ($null -eq $v) { break }
                    $v = $v.Trim()
                    if (-not (Test-ValidAccountConfigFileName -FileName $v)) {
                        Write-Host "配置文件名无效：需为 .json 文件名且不能使用 claude-config.json / settings.json 等保留名!" -ForegroundColor Red
                        Start-Sleep -Milliseconds 600
                        continue
                    }
                    $vPath = Join-Path $CONFIG_DIR $v
                    if (-not (Test-Path -LiteralPath $vPath -PathType Leaf)) {
                        Write-Host "警告: 文件 '$v' 不存在于 $CONFIG_DIR，后续启动 Claude 时可能会报错。" -ForegroundColor Yellow
                        $choice = Read-Host "输入 y 重新输入文件名，直接回车继续使用此文件名"
                        if ($choice -eq 'y' -or $choice -eq 'Y') { continue }
                    }
                    break
                }
                if ($v) { Set-ObjectProperty -Object $a -Name 'configFile' -Value $v }
            }

            $aModels = $a.models
            if (-not $aModels -or $aModels -isnot [array] -or $aModels.Count -eq 0) {
                Clear-Host
                Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
                Write-Host "accounts[$i] ($([string](Get-ObjectProperty -Object $a -Name 'name'))) 缺少 models 或为空" -ForegroundColor Red
                Write-Host ""
                Write-Host "请添加该账号的首个模型:" -ForegroundColor Cyan
                $newModel = Read-NewModelEntry -ExistingModels @()
                if ($newModel) {
                    Set-ObjectProperty -Object $a -Name 'models' -Value @($newModel)
                    $aModels = @($newModel)
                }
            }

            if ($aModels -and $aModels.Count -gt 0) {
                for ($j = 0; $j -lt $aModels.Count; $j++) {
                    $m = $aModels[$j]
                    if ([string]::IsNullOrWhiteSpace([string](Get-ObjectProperty -Object $m -Name 'id'))) {
                        while ($true) {
                            Clear-Host
                            Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
                            Write-Host "accounts[$i].models[$j] 缺少 id" -ForegroundColor Red
                            Write-Host ""
                            $v = Read-RequiredValue -Prompt "请输入模型 ID"
                            if ($null -eq $v) { break }
                            $vt = $v.Trim()
                            if ([string]::IsNullOrWhiteSpace($vt)) { continue }
                            $dupId = $false
                            for ($k = 0; $k -lt $aModels.Count; $k++) {
                                if ($k -eq $j) { continue }
                                if ([string](Get-ObjectProperty -Object $aModels[$k] -Name 'id') -ieq $vt) { $dupId = $true; break }
                            }
                            if ($dupId) {
                                Write-Host "模型 ID '$vt' 在该账号中已存在!" -ForegroundColor Red
                                Start-Sleep -Milliseconds 600
                                continue
                            }
                            Set-ObjectProperty -Object $m -Name 'id' -Value $vt
                            break
                        }
                    }
                    if ([string]::IsNullOrWhiteSpace([string](Get-ObjectProperty -Object $m -Name 'name'))) {
                        Clear-Host
                        Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
                        Write-Host "accounts[$i].models[$j] ($([string](Get-ObjectProperty -Object $m -Name 'id'))) 缺少 name" -ForegroundColor Red
                        Write-Host ""
                        $v = Read-RequiredValue -Prompt "请输入模型显示名称"
                        if ($v) { Set-ObjectProperty -Object $m -Name 'name' -Value $v.Trim() }
                    }
                }

                # 修复重复模型 ID（保留首个，后续重复项提示重命名）
                $seenModelIds = @{}
                for ($j = 0; $j -lt $aModels.Count; $j++) {
                    $m = $aModels[$j]
                    $mid = [string](Get-ObjectProperty -Object $m -Name 'id')
                    if ([string]::IsNullOrWhiteSpace($mid)) { continue }
                    $midKey = $mid.Trim().ToLowerInvariant()
                    if (-not $seenModelIds.ContainsKey($midKey)) {
                        $seenModelIds[$midKey] = $true
                        continue
                    }
                    while ($true) {
                        Clear-Host
                        Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
                        Write-Host "accounts[$i].models[$j] 模型 id 重复: $mid" -ForegroundColor Red
                        Write-Host ""
                        $v = Read-RequiredValue -Prompt "请输入新的模型 ID（不可与该账号其他模型重复）"
                        if ($null -eq $v) { break }
                        $vt = $v.Trim()
                        if ([string]::IsNullOrWhiteSpace($vt)) { continue }
                        if ($seenModelIds.ContainsKey($vt.ToLowerInvariant())) {
                            Write-Host "模型 ID '$vt' 在该账号中已存在!" -ForegroundColor Red
                            Start-Sleep -Milliseconds 600
                            continue
                        }
                        Set-ObjectProperty -Object $m -Name 'id' -Value $vt
                        $seenModelIds[$vt.ToLowerInvariant()] = $true
                        break
                    }
                }
            }
        }

        # 修复 defaultAccount
        $accounts = @(Get-ObjectProperty -Object $config -Name 'accounts')
        $validAccountNames = @()
        foreach ($a in $accounts) {
            $n = [string](Get-ObjectProperty -Object $a -Name 'name')
            if (-not [string]::IsNullOrWhiteSpace($n)) { $validAccountNames += $n }
        }
        if ($validAccountNames.Count -eq 0) {
            Save-WorkingConfig $config
            continue
        }
        $defaultAccount = [string](Get-ObjectProperty -Object $config -Name 'defaultAccount')
        if ([string]::IsNullOrWhiteSpace($defaultAccount) -or $defaultAccount -notin $validAccountNames) {
            Clear-Host
            Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
            if ([string]::IsNullOrWhiteSpace($defaultAccount)) { Write-Host "缺少 defaultAccount" -ForegroundColor Red }
            else { Write-Host "defaultAccount '$defaultAccount' 不存在于 accounts 中" -ForegroundColor Red }
            Write-Host ""
            Write-Host "可用账号:" -ForegroundColor Cyan
            for ($j = 0; $j -lt $validAccountNames.Count; $j++) { Write-Host "  $($j+1). $($validAccountNames[$j])" -ForegroundColor White }
            Write-Host ""
            $selected = $null
            while (-not $selected) {
                $input = Read-Host "请选择默认账号（输入序号或账号名称）"
                $num = 0
                if ([int]::TryParse($input, [ref]$num) -and $num -ge 1 -and $num -le $validAccountNames.Count) {
                    $selected = $validAccountNames[$num - 1]
                } elseif ($input -in $validAccountNames) {
                    $selected = $input
                } else {
                    Write-Host "无效选择，请重新输入" -ForegroundColor Red
                }
            }
            Set-ObjectProperty -Object $config -Name 'defaultAccount' -Value $selected
            $defaultAccount = $selected
        }

        # 修复 defaultModel（在 defaultAccount 内选择）
        $defAccountObj = Find-Account -Config $config -AccountName $defaultAccount
        $defModelIds = @()
        foreach ($dm in (Get-AccountModelsList -Account $defAccountObj)) {
            $dmId = [string](Get-ObjectProperty -Object $dm -Name 'id')
            if (-not [string]::IsNullOrWhiteSpace($dmId)) { $defModelIds += $dmId }
        }
        $defaultModel = [string](Get-ObjectProperty -Object $config -Name 'defaultModel')
        if ($defModelIds.Count -gt 0 -and ([string]::IsNullOrWhiteSpace($defaultModel) -or $defaultModel -notin $defModelIds)) {
            Clear-Host
            Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
            if ([string]::IsNullOrWhiteSpace($defaultModel)) { Write-Host "缺少 defaultModel" -ForegroundColor Red }
            else { Write-Host "defaultModel '$defaultModel' 不存在于账号 '$defaultAccount' 中" -ForegroundColor Red }
            Write-Host ""
            Write-Host "可用模型（账号 $defaultAccount）:" -ForegroundColor Cyan
            for ($j = 0; $j -lt $defModelIds.Count; $j++) { Write-Host "  $($j+1). $($defModelIds[$j])" -ForegroundColor White }
            Write-Host ""
            $selected = $null
            while (-not $selected) {
                $input = Read-Host "请选择默认模型（输入序号或模型 ID）"
                $num = 0
                if ([int]::TryParse($input, [ref]$num) -and $num -ge 1 -and $num -le $defModelIds.Count) {
                    $selected = $defModelIds[$num - 1]
                } elseif ($input -in $defModelIds) {
                    $selected = $input
                } else {
                    Write-Host "无效选择，请重新输入" -ForegroundColor Red
                }
            }
            Set-ObjectProperty -Object $config -Name 'defaultModel' -Value $selected
        }

        # 修复 defaultPermission
        if ($config.defaultPermission -notin @("yes", "no")) {
            Clear-Host
            Write-Host "=== 修复配置 ===" -ForegroundColor Yellow
            Write-Host "defaultPermission 无效或缺失" -ForegroundColor Red
            Write-Host ""
            $permValue = ""
            while ($permValue -notin @("yes", "no")) {
                $permInput = Read-Host "默认权限模式（Y = bypassPermissions 跳过权限检查 / n = default 手动确认）(Y/n)"
                if ([string]::IsNullOrWhiteSpace($permInput) -or $permInput -eq "y" -or $permInput -eq "Y") {
                    $permValue = "yes"
                } elseif ($permInput -eq "n" -or $permInput -eq "N") {
                    $permValue = "no"
                } else {
                    Write-Host "请输入 Y 或 n" -ForegroundColor Red
                }
            }
            Set-ObjectProperty -Object $config -Name 'defaultPermission' -Value $permValue
        }

        Save-WorkingConfig $config
        continue
    }

    # 确保 projects 是数组并补全 usageCount
    # 注意直接检查属性存在性：Get-ObjectProperty 经管道返回空数组会被展开成 $null
    $projectsProp = $config.PSObject.Properties['projects']
    if (-not $projectsProp) {
        Set-ObjectProperty -Object $config -Name 'projects' -Value @()
        $configNeedsSave = $true
    } elseif ($config.projects -isnot [array]) {
        Set-ObjectProperty -Object $config -Name 'projects' -Value @($config.projects)
        $configNeedsSave = $true
    }

    for ($i = 0; $i -lt $config.projects.Count; $i++) {
        $project = $config.projects[$i]
        # 兼容旧格式（纯字符串路径）
        if ($project -is [string]) {
            $config.projects[$i] = @{
                path = $project
                usageCount = 0
            }
            $configNeedsSave = $true
        } elseif ($null -eq (Get-ObjectProperty -Object $project -Name 'usageCount')) {
            Set-ObjectProperty -Object $project -Name 'usageCount' -Value 0
            $configNeedsSave = $true
        }
    }

    # 仅在确有补全/归一化时写盘；已规范配置启动时不重复序列化整份 JSON
    if ($configNeedsSave) { Save-WorkingConfig $config }
    return $config
}

# 更新账号使用次数（账号按名称唯一标识，不区分大小写）
function Update-AccountUsage {
    param(
        [string]$AccountName,
        [int]$delta,
        [switch]$NoSave
    )
    $config = Get-WorkingConfig
    $account = Find-Account -Config $config -AccountName $AccountName
    if (-not $account) { return }
    $currentCount = Get-ObjectProperty -Object $account -Name 'usageCount'
    $current = if ($null -ne $currentCount) { [int]$currentCount } else { 0 }
    Set-ObjectProperty -Object $account -Name 'usageCount' -Value ([Math]::Max(0, $current + $delta))
    if (-not $NoSave) { Save-WorkingConfig $config }
}

# 更新模型使用次数（账号作用域：不同账号可能配置同名模型 id）
function Update-ModelUsage {
    param(
        [string]$AccountName,
        [string]$ModelId,
        [int]$delta,
        [switch]$NoSave
    )
    $config = Get-WorkingConfig
    $account = Find-Account -Config $config -AccountName $AccountName
    if (-not $account) { return }
    $model = Find-ModelInAccount -Account $account -ModelId $ModelId
    if (-not $model) { return }
    $currentCount = Get-ObjectProperty -Object $model -Name 'usageCount'
    $current = if ($null -ne $currentCount) { [int]$currentCount } else { 0 }
    Set-ObjectProperty -Object $model -Name 'usageCount' -Value ([Math]::Max(0, $current + $delta))
    if (-not $NoSave) { Save-WorkingConfig $config }
}

# 更新项目使用次数
function Update-ProjectUsage {
    param(
        [string]$projectPath,
        [int]$delta,
        [switch]$NoSave
    )

    $config = Get-WorkingConfig
    for ($i = 0; $i -lt $config.projects.Count; $i++) {
        $p = $config.projects[$i]
        $path = if ($p -is [string]) { $p } else { $p.path }
        if ($path -eq $projectPath) {
            $currentProp = Get-ObjectProperty -Object $p -Name 'usageCount'
            $currentCount = if ($null -ne $currentProp) { [int]$currentProp } else { 0 }
            $newCount = [Math]::Max(0, $currentCount + $delta)
            if ($p -is [string]) {
                # 旧格式纯字符串条目归一化为标准对象（字符串上 Add-Member 不会写回数组元素）
                $config.projects[$i] = @{ path = $p; usageCount = $newCount }
            } else {
                # 用 Set-ObjectProperty 兼容 hashtable（内存归一化产物）与 PSCustomObject：
                # 对 hashtable 用 Add-Member -Force 只会加影子 NoteProperty，底层键不会更新，落盘丢失增量
                Set-ObjectProperty -Object $config.projects[$i] -Name 'usageCount' -Value $newCount
            }
            if (-not $NoSave) { Save-WorkingConfig $config }
            break
        }
    }
}

# 记录被清理的目录数量
$script:removedProjectsCount = 0

# 获取按使用次数排序的项目列表（同时清理无效目录）
function Get-SortedProjects {
    $config = Get-WorkingConfig
    $validProjects = @()
    $removedCount = 0

    foreach ($p in $config.projects) {
        $path = if ($p -is [string]) { $p } else { $p.path }
        # 缺/空 path 的畸形条目显式按无效目录清理：直接 Test-Path -LiteralPath $null 时
        # PS7 终止单条语句静默改写配置、PS5.1 终止迭代体静默吞条目，两运行时行为分歧
        if ([string]::IsNullOrEmpty($path)) {
            $removedCount++
            continue
        }
        if ([System.IO.Directory]::Exists($path)) {
            if ($p -is [string]) {
                $validProjects += @{ path = $p; usageCount = 0 }
            } else {
                $validProjects += $p
            }
        } else {
            $removedCount++
        }
    }

    if ($removedCount -gt 0) {
        $config.projects = $validProjects
        Save-WorkingConfig $config
    }

    $script:removedProjectsCount = $removedCount
    return ,@($validProjects | Sort-Object -Property usageCount -Descending)
}

# ============================================================
# 屏幕渲染引擎：控制台直写 + 方向键增量高亮 + 非控制台回退
# 设计：全屏只在进入/切换菜单时绘制一次；方向键由 Read-KeyInput 内部
# 调用 Update-ScreenSelection 仅重绘旧/新两行，避免 Clear-Host + 全量 Write-Host。
# ============================================================

# ANSI 颜色码表（Windows Terminal / VS Code 终端等支持 VT 的宿主）
$script:AnsiFgCodes = @{
    Black = 30; DarkRed = 31; DarkGreen = 32; DarkYellow = 33; DarkBlue = 34; DarkMagenta = 35; DarkCyan = 36; Gray = 37
    DarkGray = 90; Red = 91; Green = 92; Yellow = 93; Blue = 94; Magenta = 95; Cyan = 96; White = 97
}
$script:AnsiBgCodes = @{
    Black = 40; DarkRed = 41; DarkGreen = 42; DarkYellow = 43; DarkBlue = 44; DarkMagenta = 45; DarkCyan = 46; Gray = 47
    DarkGray = 100; Red = 101; Green = 102; Yellow = 103; Blue = 104; Magenta = 105; Cyan = 106; White = 107
}
$script:ConsoleColorMap = @{
    Black = [ConsoleColor]::Black; DarkRed = [ConsoleColor]::DarkRed; DarkGreen = [ConsoleColor]::DarkGreen; DarkYellow = [ConsoleColor]::DarkYellow
    DarkBlue = [ConsoleColor]::DarkBlue; DarkMagenta = [ConsoleColor]::DarkMagenta; DarkCyan = [ConsoleColor]::DarkCyan; Gray = [ConsoleColor]::Gray
    DarkGray = [ConsoleColor]::DarkGray; Red = [ConsoleColor]::Red; Green = [ConsoleColor]::Green; Yellow = [ConsoleColor]::Yellow
    Blue = [ConsoleColor]::Blue; Magenta = [ConsoleColor]::Magenta; Cyan = [ConsoleColor]::Cyan; White = [ConsoleColor]::White
}
$script:AnsiPrefixCache = @{}
$script:EmptyScreenLine = $null

function Test-FastConsole {
    if ($null -ne $script:FastConsoleMode) { return $script:FastConsoleMode }
    $script:FastConsoleMode = $false
    try {
        if ([Console]::IsOutputRedirected -or [Console]::IsInputRedirected) { return $false }
        $w = [Console]::WindowWidth
        $h = [Console]::WindowHeight
        if ($w -lt 20 -or $h -lt 5) { return $false }
        $script:FastConsoleMode = $true
    } catch {
        $script:FastConsoleMode = $false
    }
    return $script:FastConsoleMode
}

# 终端支持 VT 时启用 ANSI 批量帧路径：Win11 conhost / Windows Terminal / VS Code 终端
function Test-ScreenAnsiMode {
    if ($null -ne $script:ScreenAnsiModeCache) { return $script:ScreenAnsiModeCache }
    $script:ScreenAnsiModeCache = $false
    if (-not (Test-FastConsole)) { return $false }
    if ($env:WT_SESSION) { $script:ScreenAnsiModeCache = $true; return $true }
    if ($env:TERM_PROGRAM -eq 'vscode' -or $env:TERM_PROGRAM -eq 'Windows_Terminal') { $script:ScreenAnsiModeCache = $true; return $true }
    try {
        if ($Host.UI.PSObject.Properties['SupportsVirtualTerminal'] -and $Host.UI.SupportsVirtualTerminal) {
            $script:ScreenAnsiModeCache = $true
        }
    } catch {
        $script:ScreenAnsiModeCache = $false
    }
    return $script:ScreenAnsiModeCache
}

# 快速渲染通过 [Console]::Write 输出：切到 UTF-8 防止非 GBK 字符（emoji/生僻字）变问号；
# 启动子进程/退出前恢复原编码，避免污染调用方终端。
function Enable-ScreenUtf8 {
    if ($script:ScreenUtf8Active) { return }
    try {
        $curEnc = [Console]::OutputEncoding
        if ($curEnc.CodePage -ne 65001) {
            $script:ScreenOrigEncoding = $curEnc
            [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
            $script:ScreenUtf8Active = $true
        }
    } catch {}
}

function Restore-ScreenEncoding {
    if ($script:ScreenUtf8Active -and $null -ne $script:ScreenOrigEncoding) {
        try { [Console]::OutputEncoding = $script:ScreenOrigEncoding } catch {}
    }
    $script:ScreenUtf8Active = $false
    $script:ScreenOrigEncoding = $null
}

# 退出屏幕状态并恢复控制台默认颜色（仅在确认键/回退时调用，方向键期间保持高亮色）
function Clear-ScreenState {
    $s = $script:ScreenState
    if ($s -and $s.Mode -eq 'console') {
        try {
            [Console]::ForegroundColor = $s.OrigFg
            [Console]::BackgroundColor = $s.OrigBg
        } catch {}
    }
    $script:ScreenState = $null
}

# 将字符串或 {Text/Fg/Bg/Parts} 行描述统一为可渲染的行对象
# 快路径：单段文本行（菜单绝大多数行）直接构造，避免 List/try-catch/重复 ANSI 拼接
function ConvertTo-ScreenLine {
    param([object]$Line)
    $colorMap = $script:ConsoleColorMap
    $prefixCache = $script:AnsiPrefixCache

    # 纯文本行（空串复用静态对象）
    if ($Line -is [string]) {
        if ($Line.Length -eq 0) {
            if ($null -eq $script:EmptyScreenLine) {
                $emptyPart = @{ Text = ''; Fg = 'White'; Bg = $null; FgColor = [ConsoleColor]::White; BgColor = $null; Ansi = "$([char]27)[0;97m" }
                $script:EmptyScreenLine = @{ Parts = @($emptyPart); Text = '' }
            }
            return $script:EmptyScreenLine
        }
        $prefix = $prefixCache['White|']
        if ($null -eq $prefix) {
            $prefix = "$([char]27)[0;97m"
            $prefixCache['White|'] = $prefix
        }
        $part = @{ Text = $Line; Fg = 'White'; Bg = $null; FgColor = [ConsoleColor]::White; BgColor = $null; Ansi = $prefix }
        return @{ Parts = @($part); Text = $Line }
    }
    if ($null -eq $Line) { return (ConvertTo-ScreenLine -Line '') }

    $isDict = $Line -is [System.Collections.IDictionary]
    if ($isDict -and -not $Line.Contains('Parts')) {
        $text = ''
        if ($Line.Contains('Text') -and $null -ne $Line['Text']) { $text = [string]$Line['Text'] }
        $fg = 'White'; $bg = $null
        if ($Line.Contains('Fg') -and $Line['Fg']) { $fg = [string]$Line['Fg'] }
        if ($Line.Contains('Bg') -and $Line['Bg']) { $bg = [string]$Line['Bg'] }
        $fgColor = $colorMap[$fg]
        if ($null -eq $fgColor) { $fgColor = [ConsoleColor]::White }
        $bgColor = $null
        if ($bg) { $bgColor = $colorMap[$bg] }
        $cacheKey = "$fg|$bg"
        $ansi = $prefixCache[$cacheKey]
        if ($null -eq $ansi) {
            $fgCode = if ($script:AnsiFgCodes.ContainsKey($fg)) { $script:AnsiFgCodes[$fg] } else { 37 }
            $esc = [char]27
            if ($null -ne $bgColor) {
                $bgCode = if ($script:AnsiBgCodes.ContainsKey($bg)) { $script:AnsiBgCodes[$bg] } else { 49 }
                $ansi = "$esc[0;${fgCode};${bgCode}m"
            } else {
                $ansi = "$esc[0;${fgCode}m"
            }
            $prefixCache[$cacheKey] = $ansi
        }
        $part = @{ Text = $text; Fg = $fg; Bg = $bg; FgColor = $fgColor; BgColor = $bgColor; Ansi = $ansi }
        return @{ Parts = @($part); Text = $text }
    }

    # 多段行（「已选择」摘要）：$Line = @{ Parts = @(...) }
    if ($isDict) { return (ConvertTo-ScreenLineParts -Parts $Line['Parts']) }
    return (ConvertTo-ScreenLineParts -Parts @([string]$Line))
}

# 多段行归一化（摘要等少数组件使用；独立函数让首屏快路径不必编译这段代码）
function ConvertTo-ScreenLineParts {
    param([object]$Parts)
    $colorMap = $script:ConsoleColorMap
    $prefixCache = $script:AnsiPrefixCache
    $rawParts = @()
    foreach ($p in @($Parts)) {
        if ($p -is [string]) { $rawParts += @{ Text = $p } }
        elseif ($p -is [System.Collections.IDictionary]) { $rawParts += $p }
        else { $rawParts += @{ Text = [string]$p } }
    }
    $outParts = @()
    $textSb = [System.Text.StringBuilder]::new()
    $esc = [char]27
    foreach ($rp in $rawParts) {
        $text = ''; $fg = 'White'; $bg = $null
        if ($rp -is [System.Collections.IDictionary]) {
            if ($rp.Contains('Text') -and $null -ne $rp['Text']) { $text = [string]$rp['Text'] }
            if ($rp.Contains('Fg') -and $rp['Fg']) { $fg = [string]$rp['Fg'] }
            if ($rp.Contains('Bg') -and $rp['Bg']) { $bg = [string]$rp['Bg'] }
        }
        $fgColor = $colorMap[$fg]
        if ($null -eq $fgColor) { $fgColor = [ConsoleColor]::White }
        $bgColor = $null
        if ($bg) { $bgColor = $colorMap[$bg] }
        $cacheKey = "$fg|$bg"
        $ansi = $prefixCache[$cacheKey]
        if ($null -eq $ansi) {
            $fgCode = if ($script:AnsiFgCodes.ContainsKey($fg)) { $script:AnsiFgCodes[$fg] } else { 37 }
            if ($null -ne $bgColor) {
                $bgCode = if ($script:AnsiBgCodes.ContainsKey($bg)) { $script:AnsiBgCodes[$bg] } else { 49 }
                $ansi = "$esc[0;${fgCode};${bgCode}m"
            } else {
                $ansi = "$esc[0;${fgCode}m"
            }
            $prefixCache[$cacheKey] = $ansi
        }
        [void]$textSb.Append($text)
        $outParts += @{ Text = $text; Fg = $fg; Bg = $bg; FgColor = $fgColor; BgColor = $bgColor; Ansi = $ansi }
    }
    return @{ Parts = $outParts; Text = $textSb.ToString() }
}

# 渲染整屏。$Selectable 每项：@{ Row=行号; Text=文本; NormalFg/NormalBg/SelectedFg/SelectedBg=颜色名 }
function Show-ScreenFrame {
    param(
        [array]$Lines = @(),
        [array]$Selectable = @(),
        [int]$SelectedIndex = -1
    )

    $normalized = New-Object System.Collections.Generic.List[object]
    $maxLen = 0
    foreach ($line in @($Lines)) {
        $n = ConvertTo-ScreenLine -Line $line
        [void]$normalized.Add($n)
        if ($n.Text.Length -gt $maxLen) { $maxLen = $n.Text.Length }
    }
    $count = $normalized.Count
    $fast = Test-FastConsole
    $w = 0; $h = 0
    if ($fast) {
        try { $w = [Console]::WindowWidth; $h = [Console]::WindowHeight } catch { $fast = $false }
    }
    if ($fast -and ($count -gt $h -or $h -lt 5)) { $fast = $false }
    if ($fast) {
        foreach ($n in $normalized) {
            # 制表符宽度不定：直接回退旧渲染，避免行回绕/列错位
            if ($n.Text.IndexOf("`t") -ge 0) { $fast = $false; break }
        }
    }
    if ($fast -and $maxLen * 2 -ge $w) {
        foreach ($n in $normalized) {
            if ($n.Text.Length * 2 -ge $w) {
                $text = $n.Text
                # 保守估算：>= U+1100 的字符一律按双宽计（覆盖 CJK/全角/BMP emoji 与代理对）
                $wide = [regex]::Matches($text, '[\u1100-\uFFFF]').Count
                if (($text.Length + $wide) -ge $w) { $fast = $false; break }
            }
        }
    }

    if (-not $fast) {
        # 非交互控制台 / 重定向 / 行超宽 / 超高：回退旧渲染，保证输出与换行行为一致
        Write-ScreenFrameLegacy -Lines $normalized
        return
    }

    $selNorm = @($Selectable)

    $useAnsi = Test-ScreenAnsiMode
    Enable-ScreenUtf8
    $origFg = [ConsoleColor]::Gray
    $origBg = [ConsoleColor]::Black
    try { $origFg = [Console]::ForegroundColor; $origBg = [Console]::BackgroundColor } catch {}
    $cursorRow = [Math]::Min($count, $h - 1)

    if ($useAnsi) {
        $esc = [char]27
        $sb = [System.Text.StringBuilder]::new(1024)
        # ESC[2J ESC[3J ESC[H 与 Clear-Host 一致（含清滚动缓冲，避免只清视口导致视口错位）
        [void]$sb.Append("$esc[2J$esc[3J$esc[H")
        for ($i = 0; $i -lt $count; $i++) {
            if ($i -gt 0) { [void]$sb.Append("$esc[$($i + 1);1H") }
            foreach ($p in $normalized[$i].Parts) {
                [void]$sb.Append($p.Ansi)
                [void]$sb.Append($p.Text)
            }
        }
        [void]$sb.Append("$esc[0m$esc[$($cursorRow + 1);1H")
        try { [Console]::Write($sb.ToString()) } catch {
            $script:ScreenState = $null
            return
        }
    } elseif (-not (Write-ScreenFrameConsole -Lines $normalized -Height $h -Width $w -OrigFg $origFg -OrigBg $origBg -CursorRow $cursorRow)) {
        $script:ScreenState = $null
        return
    }

    $script:ScreenState = @{
        Active = $true
        Mode = if ($useAnsi) { 'ansi' } else { 'console' }
        OrigFg = $origFg
        OrigBg = $origBg
        CurrentFg = $origFg
        CurrentBg = $origBg
        Width = $w
        Height = $h
        CursorRow = $cursorRow
        Selectable = $selNorm
        SelectedIndex = $SelectedIndex
    }
}

# 旧渲染回退（非控制台/重定向/超宽超高）：保持与原 Write-Host 行为逐字一致
function Write-ScreenFrameLegacy {
    param([array]$Lines)
    Clear-ScreenState
    Clear-Host
    foreach ($n in $Lines) {
        $parts = $n.Parts
        for ($pi = 0; $pi -lt $parts.Count; $pi++) {
            $p = $parts[$pi]
            $noNewline = $pi -lt ($parts.Count - 1)
            if ($p.Bg) {
                if ($noNewline) { Write-Host $p.Text -NoNewline -ForegroundColor $p.Fg -BackgroundColor $p.Bg }
                else { Write-Host $p.Text -ForegroundColor $p.Fg -BackgroundColor $p.Bg }
            } else {
                if ($noNewline) { Write-Host $p.Text -NoNewline -ForegroundColor $p.Fg }
                else { Write-Host $p.Text -ForegroundColor $p.Fg }
            }
        }
    }
}

# 控制台 API 整屏绘制（终端无 VT 时使用；ANSI 可用时不会编译/调用本函数）
function Write-ScreenFrameConsole {
    param([array]$Lines, [int]$Height, [int]$Width, [ConsoleColor]$OrigFg, [ConsoleColor]$OrigBg, [int]$CursorRow)
    try {
        $blank = ' ' * $Width
        # 单次写入整屏空白：避免逐行 SetCursorPosition 循环（约 1.6ms → 0.7ms）
        $bigBlank = $blank + (("`r`n" + $blank) * ($Height - 1))
        [Console]::SetCursorPosition(0, 0)
        [Console]::Write($bigBlank)
        $curFg = $OrigFg
        $curBg = $OrigBg
        for ($i = 0; $i -lt $Lines.Count; $i++) {
            [Console]::SetCursorPosition(0, $i)
            foreach ($p in $Lines[$i].Parts) {
                if ($p.FgColor -ne $curFg) { [Console]::ForegroundColor = $p.FgColor; $curFg = $p.FgColor }
                $wantBg = if ($null -ne $p.BgColor) { $p.BgColor } else { $OrigBg }
                if ($wantBg -ne $curBg) { [Console]::BackgroundColor = $wantBg; $curBg = $wantBg }
                [Console]::Write($p.Text)
            }
        }
        [Console]::SetCursorPosition(0, $CursorRow)
        if ($curFg -ne $OrigFg) { [Console]::ForegroundColor = $OrigFg }
        if ($curBg -ne $OrigBg) { [Console]::BackgroundColor = $OrigBg }
        return $true
    } catch {
        try { [Console]::ForegroundColor = $OrigFg; [Console]::BackgroundColor = $OrigBg } catch {}
        return $false
    }
}

# 方向键增量更新（轻量入口：按渲染模式分派，首键只编译当前模式所需实现）
function Update-ScreenSelection {
    param([int]$OldIndex, [int]$NewIndex)

    $state = $script:ScreenState
    if ($null -eq $state -or -not $state.Active) { return $false }
    if ($state.SelectedIndex -ne $OldIndex) { return $false }
    $sel = $state.Selectable
    if ($null -eq $sel -or $OldIndex -lt 0 -or $NewIndex -lt 0 -or $OldIndex -ge $sel.Count -or $NewIndex -ge $sel.Count) { return $false }
    if ($OldIndex -eq $NewIndex) { return $true }
    # 窗口尺寸变化后行列布局失效：返回 false 交由调用方整屏重绘
    try {
        if ([Console]::WindowWidth -ne $state.Width -or [Console]::WindowHeight -ne $state.Height) { return $false }
    } catch { return $false }
    $oldEntry = $sel[$OldIndex]
    $newEntry = $sel[$NewIndex]
    if ($state.Mode -eq 'ansi') {
        return (Update-ScreenSelectionAnsi -State $state -OldEntry $oldEntry -NewEntry $newEntry -NewIndex $NewIndex)
    }
    return (Update-ScreenSelectionConsole -State $state -OldEntry $oldEntry -NewEntry $newEntry -NewIndex $NewIndex)
}

# ANSI 路径：两行合并为单次写入（Windows Terminal / Win11 conhost 默认 VT）
function Update-ScreenSelectionAnsi {
    param($State, $OldEntry, $NewEntry, [int]$NewIndex)
    $oldRow = [int]$OldEntry.Row
    $newRow = [int]$NewEntry.Row
    $oldText = [string]$OldEntry.Text
    $newText = [string]$NewEntry.Text
    $oldFg = [string]$OldEntry.NormalFg
    $oldBg = $OldEntry.NormalBg
    $newFg = [string]$NewEntry.SelectedFg
    $newBg = $NewEntry.SelectedBg
    $esc = [char]27
    $prefixCache = $script:AnsiPrefixCache
    $oldKey = "$oldFg|$oldBg"
    $oldAnsi = $prefixCache[$oldKey]
    if ($null -eq $oldAnsi) {
        $fgCode = if ($script:AnsiFgCodes.ContainsKey($oldFg)) { $script:AnsiFgCodes[$oldFg] } else { 37 }
        if ($oldBg) {
            $bgCode = if ($script:AnsiBgCodes.ContainsKey($oldBg)) { $script:AnsiBgCodes[$oldBg] } else { 49 }
            $oldAnsi = "$esc[0;${fgCode};${bgCode}m"
        } else { $oldAnsi = "$esc[0;${fgCode}m" }
        $prefixCache[$oldKey] = $oldAnsi
    }
    $newKey = "$newFg|$newBg"
    $newAnsi = $prefixCache[$newKey]
    if ($null -eq $newAnsi) {
        $fgCode = if ($script:AnsiFgCodes.ContainsKey($newFg)) { $script:AnsiFgCodes[$newFg] } else { 37 }
        if ($newBg) {
            $bgCode = if ($script:AnsiBgCodes.ContainsKey($newBg)) { $script:AnsiBgCodes[$newBg] } else { 49 }
            $newAnsi = "$esc[0;${fgCode};${bgCode}m"
        } else { $newAnsi = "$esc[0;${fgCode}m" }
        $prefixCache[$newKey] = $newAnsi
    }
    $sb = [System.Text.StringBuilder]::new(192)
    [void]$sb.Append("$esc[$($oldRow + 1);1H")
    [void]$sb.Append($oldAnsi)
    [void]$sb.Append($oldText)
    [void]$sb.Append("$esc[$($newRow + 1);1H")
    [void]$sb.Append($newAnsi)
    [void]$sb.Append($newText)
    [void]$sb.Append("$esc[0m$esc[$($State.CursorRow + 1);1H")
    try { [Console]::Write($sb.ToString()) } catch { $script:ScreenState = $null; return $false }
    $State.SelectedIndex = $NewIndex
    return $true
}

# 控制台 API 路径（终端不支持 VT 时使用）
function Update-ScreenSelectionConsole {
    param($State, $OldEntry, $NewEntry, [int]$NewIndex)
    $oldRow = [int]$OldEntry.Row
    $newRow = [int]$NewEntry.Row
    $oldText = [string]$OldEntry.Text
    $newText = [string]$NewEntry.Text
    $colorMap = $script:ConsoleColorMap
    $oldFgColor = $colorMap[[string]$OldEntry.NormalFg]
    if ($null -eq $oldFgColor) { $oldFgColor = [ConsoleColor]::White }
    $newFgColor = $colorMap[[string]$NewEntry.SelectedFg]
    if ($null -eq $newFgColor) { $newFgColor = [ConsoleColor]::White }
    $oldBgColor = if ($OldEntry.NormalBg) { $colorMap[[string]$OldEntry.NormalBg] } else { $null }
    $newBgColor = if ($NewEntry.SelectedBg) { $colorMap[[string]$NewEntry.SelectedBg] } else { $null }
    $origBg = $State.OrigBg
    $curFg = $State.CurrentFg
    $curBg = $State.CurrentBg
    try {
        [Console]::SetCursorPosition(0, $oldRow)
        if ($oldFgColor -ne $curFg) { [Console]::ForegroundColor = $oldFgColor; $curFg = $oldFgColor }
        $wantOldBg = if ($null -ne $oldBgColor) { $oldBgColor } else { $origBg }
        if ($wantOldBg -ne $curBg) { [Console]::BackgroundColor = $wantOldBg; $curBg = $wantOldBg }
        [Console]::Write($oldText)
        if ($newRow -eq ($oldRow + 1)) {
            [Console]::Write("`r`n")
        } else {
            [Console]::SetCursorPosition(0, $newRow)
        }
        if ($newFgColor -ne $curFg) { [Console]::ForegroundColor = $newFgColor; $curFg = $newFgColor }
        $wantNewBg = if ($null -ne $newBgColor) { $newBgColor } else { $origBg }
        if ($wantNewBg -ne $curBg) { [Console]::BackgroundColor = $wantNewBg; $curBg = $wantNewBg }
        [Console]::Write($newText)
        [Console]::SetCursorPosition(0, $State.CursorRow)
    } catch {
        try { [Console]::ForegroundColor = $State.OrigFg; [Console]::BackgroundColor = $State.OrigBg } catch {}
        $script:ScreenState = $null
        return $false
    }
    $State.CurrentFg = $curFg
    $State.CurrentBg = $curBg
    $State.SelectedIndex = $NewIndex
    return $true
}

# 显示带选择的菜单函数
function Show-MenuWithSelection {
    param(
        [string]$title,
        [array]$items,
        [int]$selectedIndex,
        [string]$footer = ""
    )

    $lines = @()
    $selectable = @()
    $lines += @{ Text = "=== Claude 启动器 ==="; Fg = "Green" }
    $lines += ""
    $lines += @{ Text = $title; Fg = "Yellow" }
    $lines += ""

    for ($i = 0; $i -lt $items.Count; $i++) {
        $normal = @{ Text = "  $($items[$i])"; Fg = "White" }
        $selected = @{ Text = "  $($items[$i])"; Fg = "Green"; Bg = "Black" }
        $selectable += @{ Row = $lines.Count; Text = $normal.Text; NormalFg = "White"; NormalBg = $null; SelectedFg = "Green"; SelectedBg = "Black" }
        if ($i -eq $selectedIndex) { $lines += $selected } else { $lines += $normal }
    }

    $lines += ""
    if ($footer) { $lines += @{ Text = $footer; Fg = "Cyan" } }
    $lines += @{ Text = "使用方向键导航，回车选择，ESC取消，H获取帮助"; Fg = "Gray" }
    Show-ScreenFrame -Lines $lines -Selectable $selectable -SelectedIndex $selectedIndex
}

# 权限模式定义（--permission-mode 合法取值，按菜单展示顺序；manual 为 default 的 CLI 别名，不单列）
$script:PermissionModes = @(
    @{ mode = "default";           label = "default           - 手动审查：每个权限逐一确认（Claude Code 默认）" },
    @{ mode = "acceptEdits";       label = "acceptEdits       - 自动接受文件编辑及常见文件命令，其余仍需确认" },
    @{ mode = "plan";              label = "plan              - 只读计划模式：研究与提案，不修改文件" },
    @{ mode = "auto";              label = "auto              - 常规操作直接执行，分类器模型后台审查拦截高危动作" },
    @{ mode = "bypassPermissions"; label = "bypassPermissions - 跳过所有权限检查（高危，建议仅限容器/VM）" },
    @{ mode = "dontAsk";           label = "dontAsk           - 未预授权的操作直接拒绝，会话永不等待（适合 CI）" }
)

# defaultPermission（yes/no）向后兼容映射为菜单默认选中索引（yes→bypassPermissions、no/default→default）
function ConvertTo-PermissionModeIndex {
    param([string]$DefaultPermission)
    $target = if ($DefaultPermission -eq "yes") { "bypassPermissions" } else { "default" }
    for ($i = 0; $i -lt $script:PermissionModes.Count; $i++) {
        if ($script:PermissionModes[$i].mode -eq $target) { return $i }
    }
    return 0
}

# 必填输入：空行触发取消确认；若继续则循环直到非空
function Read-RequiredValue {
    param(
        [string]$Prompt,
        [string]$DefaultValue = $null,
        [string]$EmptyMessage = "输入不能为空!"
    )
    $value = Read-HostWithCancel -Prompt $Prompt -DefaultValue $DefaultValue
    if ([string]::IsNullOrWhiteSpace($value)) {
        if (Confirm-Cancel) { return $null }
        while ([string]::IsNullOrWhiteSpace($value)) {
            $value = Read-Host $Prompt
            if ([string]::IsNullOrWhiteSpace($value)) {
                if (-not [string]::IsNullOrWhiteSpace($DefaultValue)) {
                    $value = $DefaultValue
                } else {
                    Write-Host $EmptyMessage -ForegroundColor Red
                }
            }
        }
    }
    return $value
}

function Get-MaskedToken {
    param([string]$Token)
    if ([string]::IsNullOrEmpty($Token)) { return "" }
    if ($Token.Length -le 4) { return "****" }
    return "****" + $Token.Substring($Token.Length - 4)
}

function Get-AccountLabel {
    param([object]$Account)
    $name = [string](Get-ObjectProperty -Object $Account -Name 'name')
    if ([string]::IsNullOrWhiteSpace($name)) {
        $name = [string](Get-ObjectProperty -Object $Account -Name 'configFile')
    }
    return $name
}

# 读取新模型条目字段（不落盘）
function Read-NewModelEntry {
    param(
        [array]$ExistingModels = @(),
        [switch]$AskAdvanced
    )

    $modelId = $null
    while ($true) {
        $inputVal = Read-RequiredValue -Prompt "输入模型 ID（如 glm-5.3[1m]）"
        if ($null -eq $inputVal) { return $null }
        $trimmed = $inputVal.Trim()
        $dup = $false
        foreach ($em in $ExistingModels) {
            if ([string](Get-ObjectProperty -Object $em -Name 'id') -ieq $trimmed) { $dup = $true; break }
        }
        if ($dup) {
            Write-Host "模型 ID '$trimmed' 在该账号中已存在!" -ForegroundColor Red
            continue
        }
        $modelId = $trimmed
        break
    }

    $modelName = Read-HostWithCancel -Prompt "输入模型显示名称（默认同 ID）" -DefaultValue $modelId
    if ([string]::IsNullOrWhiteSpace($modelName)) { $modelName = $modelId }

    $contextWindowSize = 0
    $contextWindowOriginal = ""
    while ($contextWindowSize -eq 0) {
        $windowInput = Read-Host "输入上下文窗口大小（如 200K、500K、1M，默认 1M）"
        if ([string]::IsNullOrWhiteSpace($windowInput)) {
            $contextWindowSize = 1000000
            $contextWindowOriginal = "1M"
        } else {
            $parsed = Parse-ContextWindow -ContextInput $windowInput
            if ($parsed) {
                $contextWindowSize = $parsed.size
                $contextWindowOriginal = $parsed.original
            } else {
                Write-Host "无效输入，请重新输入（格式：200K、500K、1M）" -ForegroundColor Red
            }
        }
    }

    $entry = [ordered]@{
        id = $modelId
        name = $modelName.Trim()
        contextWindow = $contextWindowOriginal
        usageCount = 0
    }

    if ($AskAdvanced) {
        Write-Host ""
        Write-Host "--- 可选模型参数（留空跳过） ---" -ForegroundColor Cyan
        $effort = Read-HostWithCancel -Prompt "输入 effort（留空跳过，如 high/max）"
        if (-not [string]::IsNullOrWhiteSpace($effort)) { $entry['effort'] = $effort.Trim() }
        $fallback = Read-HostWithCancel -Prompt "输入 fallbackModel（留空跳过，多个用逗号分隔）"
        if (-not [string]::IsNullOrWhiteSpace($fallback)) { $entry['fallbackModel'] = $fallback.Trim() }
        $subagent = Read-HostWithCancel -Prompt "输入子代理模型（留空跳过，值尾加 ! 表示严格生效）"
        if (-not [string]::IsNullOrWhiteSpace($subagent)) { $entry['subagentModel'] = $subagent.Trim() }
    }

    return $entry
}

# 读取新账号基础字段（不落盘；token 仅返回给模板生成用，不写入 claude-config.json）
function Read-NewAccountDefinition {
    param([array]$ExistingAccounts = @())

    $accountName = $null
    while ($true) {
        $inputVal = Read-RequiredValue -Prompt "输入账号名称（如 智谱pro）"
        if ($null -eq $inputVal) { return $null }
        $trimmed = $inputVal.Trim()
        $dup = $false
        foreach ($a in $ExistingAccounts) {
            if ([string](Get-ObjectProperty -Object $a -Name 'name') -ieq $trimmed) { $dup = $true; break }
        }
        if ($dup) {
            Write-Host "账号 '$trimmed' 已存在!" -ForegroundColor Red
            continue
        }
        $accountName = $trimmed
        break
    }

    $usedConfigFiles = @{}
    foreach ($a in $ExistingAccounts) {
        $cf = [string](Get-ObjectProperty -Object $a -Name 'configFile')
        if (-not [string]::IsNullOrWhiteSpace($cf)) { $usedConfigFiles[$cf.ToLowerInvariant()] = $true }
    }
    $defaultConfigFile = Get-AccountConfigFileSuggestion -AccountName $accountName
    $configFile = $null
    while ($true) {
        $cfInput = Read-HostWithCancel -Prompt "输入账号 settings 配置文件名" -DefaultValue $defaultConfigFile
        if ([string]::IsNullOrWhiteSpace($cfInput)) { $cfInput = $defaultConfigFile }
        $cfInput = $cfInput.Trim()
        if ($cfInput -match '[\\\/]') {
            Write-Host "配置文件名不能包含路径分隔符!" -ForegroundColor Red
            continue
        }
        if (-not (Test-ValidAccountConfigFileName -FileName $cfInput)) {
            Write-Host "配置文件名无效：需为 .json 文件名且不能使用 claude-config.json / settings.json 等保留名!" -ForegroundColor Red
            continue
        }
        if ($usedConfigFiles.ContainsKey($cfInput.ToLowerInvariant())) {
            Write-Host "配置文件名 '$cfInput' 已被其他账号使用，请换一个!" -ForegroundColor Red
            continue
        }
        if (Test-Path -LiteralPath (Join-Path $CONFIG_DIR $cfInput)) {
            if ($cfInput -notmatch '^settings.*\.json$') {
                Write-Host "已存在的 '$cfInput' 不是 settings 文件，请换一个文件名!" -ForegroundColor Red
                continue
            }
            Write-Host "提示: 配置文件 '$cfInput' 已存在，将复用其公共设置并更新账号字段。" -ForegroundColor Yellow
        }
        $configFile = $cfInput
        break
    }

    $authToken = Read-RequiredValue -Prompt "输入 ANTHROPIC_AUTH_TOKEN（API 密钥）" -EmptyMessage "API 密钥不能为空!"
    if ($null -eq $authToken) { return $null }

    $defaultBaseUrl = "https://open.bigmodel.cn/api/anthropic"
    $baseUrl = Read-HostWithCancel -Prompt "输入 ANTHROPIC_BASE_URL" -DefaultValue $defaultBaseUrl
    if ([string]::IsNullOrWhiteSpace($baseUrl)) { $baseUrl = $defaultBaseUrl }

    $defaultHaiku = "glm-5.3-flash[1m]"
    $haikuModel = Read-HostWithCancel -Prompt "输入 ANTHROPIC_DEFAULT_HAIKU_MODEL（后台任务槽，建议 flash 级模型）" -DefaultValue $defaultHaiku
    if ([string]::IsNullOrWhiteSpace($haikuModel)) { $haikuModel = $defaultHaiku }

    return [ordered]@{
        name = $accountName
        configFile = $configFile
        authToken = $authToken.Trim()
        baseUrl = $baseUrl.Trim()
        haikuModel = $haikuModel.Trim()
        defaultConfigFile = $defaultConfigFile
    }
}

# 通用交互选择列表（返回索引；ESC/取消返回 -1，H 帮助）
function Select-IndexFromMenu {
    param(
        [string]$Title,
        [string]$PromptLabel = "",
        [string[]]$Labels,
        [string]$AccentColor = "Green"
    )
    if (-not $Labels -or $Labels.Count -eq 0) { return -1 }
    $idx = 0
    while ($true) {
        $lines = @()
        $selectable = @()
        $lines += @{ Text = "=== $Title ==="; Fg = "Green" }
        $lines += ""
        if ($PromptLabel) {
            $lines += @{ Text = $PromptLabel; Fg = "Yellow" }
            $lines += ""
        }
        for ($i = 0; $i -lt $Labels.Count; $i++) {
            $normal = @{ Text = "  $($Labels[$i])"; Fg = "White" }
            $selected = @{ Text = "  $($Labels[$i])"; Fg = $AccentColor; Bg = "Black" }
            $selectable += @{ Row = $lines.Count; Text = $normal.Text; NormalFg = "White"; NormalBg = $null; SelectedFg = $AccentColor; SelectedBg = "Black" }
            if ($i -eq $idx) { $lines += $selected } else { $lines += $normal }
        }
        $lines += ""
        $lines += @{ Text = "使用方向键导航，回车选择，ESC取消，H获取帮助"; Fg = "Gray" }
        Show-ScreenFrame -Lines $lines -Selectable $selectable -SelectedIndex $idx
        $newIdx, $selected = Read-KeyInput -selectedIndex $idx -maxIndex ($Labels.Count - 1)
        if ($selected) {
            if ($newIdx -eq -1) { return -1 }
            if ($newIdx -eq -2) { Show-Help; continue }
            return $newIdx
        }
        $idx = $newIdx
    }
}

function Select-AccountMenu {
    param(
        [array]$Accounts,
        [string]$Title = "选择账号",
        [string]$PromptLabel = "选择账号:",
        [string]$AccentColor = "Green"
    )
    if (-not $Accounts -or $Accounts.Count -eq 0) { return $null }
    $labels = @()
    foreach ($a in $Accounts) { $labels += (Get-AccountLabel -Account $a) }
    $idx = Select-IndexFromMenu -Title $Title -PromptLabel $PromptLabel -Labels $labels -AccentColor $AccentColor
    if ($idx -lt 0) { return $null }
    return $Accounts[$idx]
}

function Select-ModelMenu {
    param(
        [array]$Models,
        [string]$Title = "选择模型",
        [string]$PromptLabel = "选择模型:",
        [string]$AccentColor = "Green"
    )
    if (-not $Models -or $Models.Count -eq 0) { return $null }
    $labels = @()
    foreach ($m in $Models) { $labels += (Get-ModelLabel -Model $m) }
    $idx = Select-IndexFromMenu -Title $Title -PromptLabel $PromptLabel -Labels $labels -AccentColor $AccentColor
    if ($idx -lt 0) { return $null }
    return $Models[$idx]
}

# 按使用次数排序获取账号/模型
function Get-SortedAccounts {
    $config = Get-WorkingConfig
    $accounts = Get-ObjectProperty -Object $config -Name 'accounts'
    if (-not $accounts) { return ,@() }
    return ,@($accounts | Sort-Object -Property usageCount -Descending)
}

function Get-SortedModels {
    param([string]$AccountName)
    if ([string]::IsNullOrWhiteSpace($AccountName)) { return ,@() }
    $config = Get-WorkingConfig
    $account = Find-Account -Config $config -AccountName $AccountName
    if (-not $account) { return ,@() }
    $models = Get-AccountModelsList -Account $account
    return ,@($models | Sort-Object -Property usageCount -Descending)
}

# 生成「已选择」摘要行（供各选择菜单复用）
function Get-SelectionSummaryLines {
    param(
        [string]$accountName = "",
        [string]$modelName = "",
        [string]$projectPath = ""
    )

    $lines = @()
    $lines += @{ Text = "── 已选择 ──"; Fg = "DarkGray" }
    $accountPart = if ($accountName) { @{ Text = $accountName; Fg = "Cyan" } } else { @{ Text = "(未选择)"; Fg = "DarkGray" } }
    $lines += @{ Parts = @(@{ Text = "  账号: "; Fg = "Gray" }, $accountPart) }
    if ($accountName -or $modelName) {
        $modelPart = if ($modelName) { @{ Text = $modelName; Fg = "Cyan" } } else { @{ Text = "(未选择)"; Fg = "DarkGray" } }
        $lines += @{ Parts = @(@{ Text = "  模型: "; Fg = "Gray" }, $modelPart) }
    }
    if ($projectPath) {
        $shortPath = $projectPath
        if ($projectPath.Length -gt 50) {
            $start = $projectPath.Length - 47
            # 避免从 UTF-16 代理对中间截断（长路径含 emoji 等非 BMP 字符）
            if ($start -gt 0 -and $start -lt $projectPath.Length -and
                [char]::IsHighSurrogate($projectPath[$start - 1]) -and [char]::IsLowSurrogate($projectPath[$start])) {
                $start++
            }
            $shortPath = "..." + $projectPath.Substring($start)
        }
        $lines += @{ Parts = @(@{ Text = "  项目: "; Fg = "Gray" }, @{ Text = $shortPath; Fg = "Cyan" }) }
    }
    $lines += ""
    return ,$lines
}

# 显示状态摘要的函数（保留兼容入口）
function Show-SelectionSummary {
    param(
        [string]$accountName = "",
        [string]$modelName = "",
        [string]$projectPath = ""
    )
    $lines = Get-SelectionSummaryLines -accountName $accountName -modelName $modelName -projectPath $projectPath
    Show-ScreenFrame -Lines $lines
}

function Show-AccountSelection {
    param(
        [int]$selectedIndex,
        [array]$sortedAccounts
    )

    $lines = @()
    $selectable = @()
    $lines += @{ Text = "=== Claude 启动器 ==="; Fg = "Green" }
    $lines += ""
    $lines += (Get-SelectionSummaryLines)
    $lines += @{ Text = "选择账号:"; Fg = "Yellow" }
    $lines += ""

    if ($sortedAccounts.Count -eq 0) {
        $lines += @{ Text = "  没有配置的账号"; Fg = "Red" }
        $lines += ""
        $lines += @{ Text = "按回车键返回主菜单..."; Fg = "Yellow" }
        Show-ScreenFrame -Lines $lines
        return
    }

    for ($i = 0; $i -lt $sortedAccounts.Count; $i++) {
        $account = $sortedAccounts[$i]
        $label = Get-AccountLabel -Account $account
        $modelCount = (Get-AccountModelsList -Account $account).Count
        $text = "  $label  ·  $modelCount 个模型"
        $normal = @{ Text = $text; Fg = "White" }
        $selected = @{ Text = $text; Fg = "Green"; Bg = "Black" }
        $selectable += @{ Row = $lines.Count; Text = $normal.Text; NormalFg = "White"; NormalBg = $null; SelectedFg = "Green"; SelectedBg = "Black" }
        if ($i -eq $selectedIndex) { $lines += $selected } else { $lines += $normal }
    }

    $lines += ""
    $lines += @{ Text = "使用方向键导航，回车选择，ESC取消，H获取帮助"; Fg = "Gray" }
    Show-ScreenFrame -Lines $lines -Selectable $selectable -SelectedIndex $selectedIndex
}

function Show-DirectorySelection {
    param(
        [int]$selectedIndex,
        [string]$accountName = "",
        [string]$modelName = "",
        [array]$sortedProjects
    )

    $lines = @()
    $selectable = @()
    $lines += @{ Text = "=== Claude 启动器 ==="; Fg = "Green" }
    $lines += ""
    $lines += (Get-SelectionSummaryLines -accountName $accountName -modelName $modelName)
    $lines += @{ Text = "选择项目目录:"; Fg = "Yellow" }
    $lines += ""

    if ($sortedProjects.Count -eq 0) {
        $lines += @{ Text = "  没有配置的目录"; Fg = "Red" }
        $lines += ""
        $lines += @{ Text = "按回车键返回主菜单..."; Fg = "Yellow" }
        Show-ScreenFrame -Lines $lines
        return
    }

    for ($i = 0; $i -lt $sortedProjects.Count; $i++) {
        $projectInfo = $sortedProjects[$i]
        $path = $projectInfo.path
        $text = "  $($i+1). $path"
        $normal = @{ Text = $text; Fg = "White" }
        $selected = @{ Text = $text; Fg = "Green"; Bg = "Black" }
        $selectable += @{ Row = $lines.Count; Text = $normal.Text; NormalFg = "White"; NormalBg = $null; SelectedFg = "Green"; SelectedBg = "Black" }
        if ($i -eq $selectedIndex) { $lines += $selected } else { $lines += $normal }
    }

    $lines += ""
    $lines += @{ Text = "使用方向键导航，回车选择，ESC取消，H获取帮助"; Fg = "Gray" }
    if ($script:removedProjectsCount -gt 0) {
        $lines += @{ Text = "已清理 $($script:removedProjectsCount) 个无效目录"; Fg = "DarkGray" }
    }
    Show-ScreenFrame -Lines $lines -Selectable $selectable -SelectedIndex $selectedIndex
}

# 显示模型选择的函数（账号内按使用次数排序）
function Show-ModelSelection {
    param(
        [int]$selectedIndex,
        [array]$sortedModels,
        [string]$accountName = ""
    )

    $lines = @()
    $selectable = @()
    $lines += @{ Text = "=== Claude 启动器 ==="; Fg = "Green" }
    $lines += ""
    $lines += (Get-SelectionSummaryLines -accountName $accountName)
    $lines += @{ Text = "选择模型:"; Fg = "Yellow" }
    $lines += ""

    if ($sortedModels.Count -eq 0) {
        $lines += @{ Text = "  该账号没有配置的模型"; Fg = "Red" }
        $lines += ""
        $lines += @{ Text = "按回车键返回账号选择..."; Fg = "Yellow" }
        Show-ScreenFrame -Lines $lines
        return
    }

    for ($i = 0; $i -lt $sortedModels.Count; $i++) {
        $model = $sortedModels[$i]
        $displayText = Get-ModelLabel -Model $model
        $text = "  $displayText"
        $normal = @{ Text = $text; Fg = "White" }
        $selected = @{ Text = $text; Fg = "Green"; Bg = "Black" }
        $selectable += @{ Row = $lines.Count; Text = $normal.Text; NormalFg = "White"; NormalBg = $null; SelectedFg = "Green"; SelectedBg = "Black" }
        if ($i -eq $selectedIndex) { $lines += $selected } else { $lines += $normal }
    }

    $lines += ""
    $lines += @{ Text = "使用方向键导航，回车选择，ESC取消，H获取帮助"; Fg = "Gray" }
    Show-ScreenFrame -Lines $lines -Selectable $selectable -SelectedIndex $selectedIndex
}

function Show-PermissionSelection {
    param(
        [int]$selectedIndex,
        [string]$accountName = "",
        [string]$modelName = "",
        [string]$projectPath = ""
    )

    $lines = @()
    $selectable = @()
    $lines += @{ Text = "=== Claude 启动器 ==="; Fg = "Green" }
    $lines += ""
    $lines += (Get-SelectionSummaryLines -accountName $accountName -modelName $modelName -projectPath $projectPath)
    $lines += @{ Text = "选择权限模式:"; Fg = "Yellow" }
    $lines += ""

    for ($i = 0; $i -lt $script:PermissionModes.Count; $i++) {
        $text = "  $($script:PermissionModes[$i].label)"
        $normal = @{ Text = $text; Fg = "White" }
        $selected = @{ Text = $text; Fg = "Green"; Bg = "Black" }
        $selectable += @{ Row = $lines.Count; Text = $normal.Text; NormalFg = "White"; NormalBg = $null; SelectedFg = "Green"; SelectedBg = "Black" }
        if ($i -eq $selectedIndex) { $lines += $selected } else { $lines += $normal }
    }

    $lines += ""
    $lines += @{ Text = "使用方向键导航，回车选择，ESC取消，H获取帮助"; Fg = "Gray" }
    Show-ScreenFrame -Lines $lines -Selectable $selectable -SelectedIndex $selectedIndex
}

# 显示帮助信息的函数
function Show-Help {
    $lines = @()
    $lines += @{ Text = "=== 帮助信息 ==="; Fg = "Green" }
    $lines += ""
    $lines += @{ Text = "Claude 启动器使用说明:"; Fg = "Yellow" }
    $lines += ""
    $lines += @{ Text = "控制键:"; Fg = "White" }
    $lines += @{ Text = "  方向键     - 导航菜单选项"; Fg = "White" }
    $lines += @{ Text = "  回车键     - 选择当前选项 (使用次数+1)"; Fg = "White" }
    $lines += @{ Text = "  ESC键      - 取消/返回上一级 (使用次数-1)"; Fg = "White" }
    $lines += @{ Text = "  H键        - 显示此帮助"; Fg = "White" }
    $lines += ""
    $lines += @{ Text = "功能:"; Fg = "White" }
    $lines += @{ Text = "  - 四步启动：账号 → 模型 → 项目目录 → 权限模式"; Fg = "White" }
    $lines += @{ Text = "  - 账号级 settings + modelPicker 列出该账号支持的模型（会话中 /model 可切换）"; Fg = "White" }
    $lines += @{ Text = "  - 按使用次数智能排序（账号、模型、项目）"; Fg = "White" }
    $lines += @{ Text = "  - 账号/模型管理与项目目录管理"; Fg = "White" }
    $lines += @{ Text = "  - 权限模式六选一（default/acceptEdits/plan/auto/bypassPermissions/dontAsk）"; Fg = "White" }
    $lines += @{ Text = "  - 继续上次会话（账号+模型+项目+权限，一键 -c 续接）"; Fg = "White" }
    $lines += @{ Text = "  - 自动配置保存/加载；CLAUDE_PROFILE 标记当前账号/模型"; Fg = "White" }
    $lines += ""
    $lines += @{ Text = "配置文件位置:"; Fg = "Cyan" }
    $lines += @{ Text = "  $configPath"; Fg = "White" }
    $lines += ""
    $lines += @{ Text = "按任意键返回..."; Fg = "Yellow" }
    Show-ScreenFrame -Lines $lines
    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

function Wait-KeyPress {
    $script:ScreenState = $null
    Write-Host ""
    Write-Host "按任意键继续..." -ForegroundColor Yellow
    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

function Confirm-YesNoMenu {
    param(
        [string]$Title,
        [string[]]$Lines,
        [string]$YesLabel = "是，继续",
        [string]$NoLabel = "否，取消"
    )
    $idx = 0
    while ($true) {
        $frameLines = @()
        $selectable = @()
        $frameLines += @{ Text = "=== $Title ==="; Fg = "Red" }
        $frameLines += ""
        foreach ($l in $Lines) { $frameLines += @{ Text = $l; Fg = "White" } }
        $frameLines += ""
        $yesNormal = @{ Text = "  $YesLabel"; Fg = "Red" }
        $yesSelected = @{ Text = "  $YesLabel"; Fg = "Red"; Bg = "Black" }
        $noNormal = @{ Text = "  $NoLabel"; Fg = "White" }
        $noSelected = @{ Text = "  $NoLabel"; Fg = "Green"; Bg = "Black" }
        $selectable += @{ Row = $frameLines.Count; Text = $yesNormal.Text; NormalFg = "Red"; NormalBg = $null; SelectedFg = "Red"; SelectedBg = "Black" }
        if ($idx -eq 0) { $frameLines += $yesSelected } else { $frameLines += $yesNormal }
        $selectable += @{ Row = $frameLines.Count; Text = $noNormal.Text; NormalFg = "White"; NormalBg = $null; SelectedFg = "Green"; SelectedBg = "Black" }
        if ($idx -eq 1) { $frameLines += $noSelected } else { $frameLines += $noNormal }
        $frameLines += ""
        $frameLines += @{ Text = "使用方向键导航，回车选择"; Fg = "Gray" }
        Show-ScreenFrame -Lines $frameLines -Selectable $selectable -SelectedIndex $idx
        $newIdx, $selected = Read-KeyInput -selectedIndex $idx -maxIndex 1
        if ($selected) {
            if ($newIdx -eq -1) { return $false }
            if ($newIdx -eq -2) { continue }
            return ($newIdx -eq 0)
        }
        $idx = $newIdx
    }
}

# 写账号 settings 文件 env 字段（保留其余内容）
function Set-AccountSettingsEnv {
    param(
        [object]$Account,
        [string]$EnvName,
        [string]$Value
    )
    $settingsPath = Join-Path $CONFIG_DIR ([string](Get-ObjectProperty -Object $Account -Name 'configFile'))
    if (-not (Test-Path -LiteralPath $settingsPath -PathType Leaf)) { return $false }
    try {
        $settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $envObj = Get-ObjectProperty -Object $settings -Name 'env'
        if ($null -eq $envObj) {
            $envObj = [pscustomobject]@{}
            Set-ObjectProperty -Object $settings -Name 'env' -Value $envObj
        }
        Set-ObjectProperty -Object $envObj -Name $EnvName -Value $Value
        $json = $settings | ConvertTo-Json -Depth 10 | Format-Json
        Set-Content -LiteralPath $settingsPath -Value $json -Encoding UTF8
        return $true
    } catch {
        return $false
    }
}

# 更新配置中某账号下某模型的字段并保存
function Set-ModelField {
    param(
        [string]$AccountName,
        [string]$ModelId,
        [string]$Field,
        $Value = $null,
        [switch]$Remove
    )
    $config = Get-Config
    $account = Find-Account -Config $config -AccountName $AccountName
    if (-not $account) { return $false }
    $model = Find-ModelInAccount -Account $account -ModelId $ModelId
    if (-not $model) { return $false }
    if ($Remove) {
        Remove-ObjectProperty -Object $model -Name $Field
    } else {
        Set-ObjectProperty -Object $model -Name $Field -Value $Value
    }
    Save-Config $config
    return $true
}

# 添加账号（含首个模型）
function Add-Account {
    $config = Get-Config
    $accounts = @(Get-ObjectProperty -Object $config -Name 'accounts')

    Clear-Host
    Write-Host "=== 添加账号 ===" -ForegroundColor Green
    Write-Host ""
    Write-Host "当前配置的账号:" -ForegroundColor Cyan
    if ($accounts.Count -gt 0) {
        foreach ($a in $accounts) {
            Write-Host "  - $(Get-AccountLabel -Account $a)（$((Get-AccountModelsList -Account $a).Count) 个模型）" -ForegroundColor White
        }
    } else {
        Write-Host "  没有配置的账号" -ForegroundColor Yellow
    }
    Write-Host ""

    $def = Read-NewAccountDefinition -ExistingAccounts $accounts
    if ($null -eq $def) { return }

    Write-Host ""
    Write-Host "--- 配置首个模型 ---" -ForegroundColor Cyan
    Write-Host ""
    $firstModel = Read-NewModelEntry -ExistingModels @() -AskAdvanced
    if ($null -eq $firstModel) { return }

    $newAccount = [ordered]@{
        name = $def.name
        configFile = $def.configFile
        usageCount = 0
        models = @($firstModel)
    }
    $updatedAccounts = @($accounts) + $newAccount
    Set-ObjectProperty -Object $config -Name 'accounts' -Value $updatedAccounts
    if ($updatedAccounts.Count -eq 1 -or [string]::IsNullOrWhiteSpace([string](Get-ObjectProperty -Object $config -Name 'defaultAccount'))) {
        Set-ObjectProperty -Object $config -Name 'defaultAccount' -Value $def.name
        Set-ObjectProperty -Object $config -Name 'defaultModel' -Value ([string]$firstModel['id'])
    }
    Save-Config $config

    $templateCreated = New-AccountSettingsTemplate -AccountName $def.name -configFile $def.configFile `
        -authToken $def.authToken -baseUrl $def.baseUrl -haikuModel $def.haikuModel -Models @($firstModel)

    Write-Host ""
    if ($templateCreated) {
        Write-Host "✅ 账号添加成功! 已生成 $($def.configFile) 模板，API 配置与 modelPicker 已填入。" -ForegroundColor Green
    } else {
        Write-Host "账号已保存，但 settings 模板生成失败，请检查配置文件路径与权限。" -ForegroundColor Yellow
    }
    Wait-KeyPress
}

# 添加模型到已有账号
function Add-Model {
    $config = Get-Config
    $accounts = @(Get-ObjectProperty -Object $config -Name 'accounts')
    if ($accounts.Count -eq 0) {
        Clear-Host
        Write-Host "=== 添加模型 ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "没有配置的账号，请先添加账号!" -ForegroundColor Yellow
        Wait-KeyPress
        return
    }

    $account = Select-AccountMenu -Accounts $accounts -Title "添加模型 - 选择账号"
    if ($null -eq $account) { return }
    $existingModels = Get-AccountModelsList -Account $account

    Clear-Host
    Write-Host "=== 添加模型 - $(Get-AccountLabel -Account $account) ===" -ForegroundColor Green
    Write-Host ""
    Write-Host "当前账号的模型:" -ForegroundColor Cyan
    if ($existingModels.Count -gt 0) {
        foreach ($m in $existingModels) {
            Write-Host "  - $(Get-ModelLabel -Model $m)" -ForegroundColor White
        }
    } else {
        Write-Host "  没有配置的模型" -ForegroundColor Yellow
    }
    Write-Host ""

    $newModel = Read-NewModelEntry -ExistingModels $existingModels -AskAdvanced
    if ($null -eq $newModel) { return }

    $config = Get-Config
    $account = Find-Account -Config $config -AccountName ([string](Get-ObjectProperty -Object $account -Name 'name'))
    if (-not $account) { return }
    $models = Get-AccountModelsList -Account $account
    $models += $newModel
    Set-ObjectProperty -Object $account -Name 'models' -Value $models
    Save-Config $config
    $synced = Sync-AccountSettings -Account $account

    Write-Host ""
    Write-Host "✅ 模型添加成功!" -ForegroundColor Green
    if (-not $synced) {
        Write-Host "警告: modelPicker 同步失败（账号 settings 文件不存在或不可写）: $([string]$account.configFile)" -ForegroundColor Yellow
    } else {
        Write-Host "已同步 modelPicker（$($models.Count) 个模型）。" -ForegroundColor Green
    }
    Wait-KeyPress
}

# 移除账号（连带删除器 settings 文件，若未被其他账号引用）
function Remove-Account {
    $config = Get-Config
    $accounts = @(Get-ObjectProperty -Object $config -Name 'accounts')
    if ($accounts.Count -eq 0) {
        Clear-Host
        Write-Host "=== 移除账号 ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "没有配置的账号!" -ForegroundColor Yellow
        Wait-KeyPress
        return
    }
    if ($accounts.Count -le 1) {
        Clear-Host
        Write-Host "=== 移除账号 ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "至少需要保留一个账号!" -ForegroundColor Yellow
        Wait-KeyPress
        return
    }

    $account = Select-AccountMenu -Accounts $accounts -Title "移除账号" -AccentColor Red
    if ($null -eq $account) { return }
    $models = Get-AccountModelsList -Account $account
    $accountLabel = Get-AccountLabel -Account $account
    $cfgFile = [string](Get-ObjectProperty -Object $account -Name 'configFile')

    $lines = @(
        "你确定要移除以下账号吗:",
        "",
        "  $accountLabel（$($models.Count) 个模型）",
        "  配置文件: $cfgFile",
        "",
        "此操作无法撤销，账号 settings 文件也将从磁盘删除。"
    )
    if (-not (Confirm-YesNoMenu -Title "确认移除" -Lines $lines -YesLabel "是，移除账号" -NoLabel "否，取消")) { return }

    $accountName = [string](Get-ObjectProperty -Object $account -Name 'name')
    $config = Get-Config
    $account = Find-Account -Config $config -AccountName $accountName
    if (-not $account) { return }
    $removedName = [string](Get-ObjectProperty -Object $account -Name 'name')
    $removedCfg = [string](Get-ObjectProperty -Object $account -Name 'configFile')
    $remaining = @()
    foreach ($a in @(Get-ObjectProperty -Object $config -Name 'accounts')) {
        if ([string](Get-ObjectProperty -Object $a -Name 'name') -ine $removedName) { $remaining += $a }
    }
    Set-ObjectProperty -Object $config -Name 'accounts' -Value $remaining

    $curDefault = [string](Get-ObjectProperty -Object $config -Name 'defaultAccount')
    if ($curDefault -ieq $removedName -or -not (Find-Account -Config $config -AccountName $curDefault)) {
        $newDefault = $remaining[0]
        Set-ObjectProperty -Object $config -Name 'defaultAccount' -Value ([string]$newDefault.name)
        $defModels = Get-AccountModelsList -Account $newDefault
        $newDefaultModel = if ($defModels.Count -gt 0) { [string]$defModels[0].id } else { "" }
        Set-ObjectProperty -Object $config -Name 'defaultModel' -Value $newDefaultModel
    }

    $ll = Get-ObjectProperty -Object $config -Name 'lastLaunch'
    if ($ll -and [string](Get-ObjectProperty -Object $ll -Name 'accountName') -ieq $removedName) {
        Remove-ObjectProperty -Object $config -Name 'lastLaunch'
    }
    Save-Config $config

    $referenced = $false
    foreach ($a in $remaining) {
        if ([string](Get-ObjectProperty -Object $a -Name 'configFile') -ieq $removedCfg) { $referenced = $true; break }
    }
    if (-not $referenced -and -not [string]::IsNullOrWhiteSpace($removedCfg)) {
        $settingsPath = Join-Path $CONFIG_DIR $removedCfg
        if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
            Remove-Item -LiteralPath $settingsPath -Force -ErrorAction SilentlyContinue
        }
    }

    Clear-Host
    Write-Host "账号 '$removedName' 移除成功!" -ForegroundColor Green
    Wait-KeyPress
}

# 移除模型
function Remove-Model {
    $config = Get-Config
    $accounts = @(Get-ObjectProperty -Object $config -Name 'accounts')
    if ($accounts.Count -eq 0) {
        Clear-Host
        Write-Host "=== 移除模型 ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "没有配置的账号!" -ForegroundColor Yellow
        Wait-KeyPress
        return
    }

    $account = Select-AccountMenu -Accounts $accounts -Title "移除模型 - 选择账号" -AccentColor Red
    if ($null -eq $account) { return }
    $models = Get-AccountModelsList -Account $account
    if ($models.Count -le 1) {
        Clear-Host
        Write-Host "=== 移除模型 ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "账号 '$(Get-AccountLabel -Account $account)' 至少需要保留一个模型!" -ForegroundColor Yellow
        Write-Host "如需删除整个账号，请使用主菜单「移除账号」。" -ForegroundColor White
        Wait-KeyPress
        return
    }

    $model = Select-ModelMenu -Models $models -Title "移除模型 - $(Get-AccountLabel -Account $account)" -AccentColor Red
    if ($null -eq $model) { return }

    $modelId = [string](Get-ObjectProperty -Object $model -Name 'id')
    $modelLabel = Get-ModelLabel -Model $model
    $lines = @(
        "你确定要移除以下模型吗:",
        "",
        "  $modelLabel",
        "",
        "此操作无法撤销（账号 settings 文件保留，modelPicker 将同步更新）。"
    )
    if (-not (Confirm-YesNoMenu -Title "确认移除" -Lines $lines -YesLabel "是，移除它" -NoLabel "否，取消")) { return }

    $config = Get-Config
    $account = Find-Account -Config $config -AccountName ([string](Get-ObjectProperty -Object $account -Name 'name'))
    if (-not $account) { return }
    $accountName = [string](Get-ObjectProperty -Object $account -Name 'name')
    $remainingModels = @()
    foreach ($m in (Get-AccountModelsList -Account $account)) {
        if ([string](Get-ObjectProperty -Object $m -Name 'id') -ine $modelId) { $remainingModels += $m }
    }
    if ($remainingModels.Count -eq 0) { return }
    Set-ObjectProperty -Object $account -Name 'models' -Value $remainingModels

    # 若删除的是默认模型，回退到同账号首个剩余模型
    if ([string](Get-ObjectProperty -Object $config -Name 'defaultAccount') -ieq $accountName -and
        [string](Get-ObjectProperty -Object $config -Name 'defaultModel') -ieq $modelId) {
        Set-ObjectProperty -Object $config -Name 'defaultModel' -Value ([string](Get-ObjectProperty -Object $remainingModels[0] -Name 'id'))
    }

    # 若上次启动引用的正是该模型，同步清除 lastLaunch 续接记录
    $ll = Get-ObjectProperty -Object $config -Name 'lastLaunch'
    if ($ll -and
        ([string](Get-ObjectProperty -Object $ll -Name 'accountName') -ieq $accountName) -and
        ([string](Get-ObjectProperty -Object $ll -Name 'modelId') -ieq $modelId)) {
        Remove-ObjectProperty -Object $config -Name 'lastLaunch'
    }
    Save-Config $config
    Sync-AccountSettings -Account $account | Out-Null

    Clear-Host
    Write-Host "模型移除成功!" -ForegroundColor Green
    Wait-KeyPress
}

# 修改账号设置（返回当前账号名称，可能已重命名）
function Edit-AccountFields {
    param([string]$AccountName)
    while ($true) {
        $config = Get-Config
        $account = Find-Account -Config $config -AccountName $AccountName
        if (-not $account) { return $AccountName }
        $settingsPath = Join-Path $CONFIG_DIR ([string](Get-ObjectProperty -Object $account -Name 'configFile'))
        $envObj = $null
        $settingsError = $false
        if (Test-Path -LiteralPath $settingsPath -PathType Leaf) {
            try {
                $settings = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8 | ConvertFrom-Json
                $envObj = Get-ObjectProperty -Object $settings -Name 'env'
            } catch {
                $settingsError = $true
            }
        } else {
            $settingsError = $true
        }
        $tokenDisplay = if ($settingsError) { "（无法读取 settings）" } else { Get-MaskedToken -Token ([string](Get-ObjectProperty -Object $envObj -Name 'ANTHROPIC_AUTH_TOKEN')) }
        $baseUrlDisplay = if ($settingsError) { "" } else { [string](Get-ObjectProperty -Object $envObj -Name 'ANTHROPIC_BASE_URL') }
        $haikuDisplay = if ($settingsError) { "" } else { [string](Get-ObjectProperty -Object $envObj -Name 'ANTHROPIC_DEFAULT_HAIKU_MODEL') }

        $labels = @(
            "$(Get-AccountLabel -Account $account)  [账号名称]",
            "API 密钥   : $tokenDisplay",
            "Base URL   : $baseUrlDisplay",
            "Haiku 模型 : $haikuDisplay",
            "返回"
        )
        $idx = Select-IndexFromMenu -Title "账号设置 - $(Get-AccountLabel -Account $account)" -PromptLabel "选择要修改的字段:" -Labels $labels
        if ($idx -lt 0 -or $idx -eq 4) { return $AccountName }

        if ($settingsError -and $idx -ge 1 -and $idx -le 3) {
            Clear-Host
            Write-Host "=== 账号设置 ===" -ForegroundColor Red
            Write-Host ""
            Write-Host "无法读取账号配置文件: $settingsPath" -ForegroundColor Red
            Wait-KeyPress
            continue
        }

        switch ($idx) {
            0 {
                Clear-Host
                Write-Host "=== 修改账号名称 ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前账号名称: $AccountName" -ForegroundColor Cyan
                $newValue = Read-Host "输入新账号名称（留空保持不变）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    $newName = $newValue.Trim()
                    $dup = $false
                    foreach ($a in @(Get-ObjectProperty -Object $config -Name 'accounts')) {
                        if ([string](Get-ObjectProperty -Object $a -Name 'name') -ieq $newName -and [string](Get-ObjectProperty -Object $a -Name 'name') -ine $AccountName) { $dup = $true; break }
                    }
                    if ($dup) {
                        Clear-Host
                        Write-Host "账号名称 '$newName' 已存在!" -ForegroundColor Red
                        Wait-KeyPress
                        break
                    }
                    $cfg2 = Get-Config
                    $acc2 = Find-Account -Config $cfg2 -AccountName $AccountName
                    if ($acc2) {
                        Set-ObjectProperty -Object $acc2 -Name 'name' -Value $newName
                        if ([string](Get-ObjectProperty -Object $cfg2 -Name 'defaultAccount') -ieq $AccountName) {
                            Set-ObjectProperty -Object $cfg2 -Name 'defaultAccount' -Value $newName
                        }
                        $ll = Get-ObjectProperty -Object $cfg2 -Name 'lastLaunch'
                        if ($ll -and [string](Get-ObjectProperty -Object $ll -Name 'accountName') -ieq $AccountName) {
                            Set-ObjectProperty -Object $ll -Name 'accountName' -Value $newName
                        }
                        Save-Config $cfg2
                        $AccountName = $newName
                        Clear-Host
                        Write-Host "✅ 账号名称已更新!" -ForegroundColor Green
                        Wait-KeyPress
                    }
                }
            }
            1 {
                Clear-Host
                Write-Host "=== 修改 API 密钥 ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $tokenDisplay" -ForegroundColor Cyan
                $newValue = Read-Host "输入新 API 密钥（留空保持不变）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    $ok = Set-AccountSettingsEnv -Account $account -EnvName 'ANTHROPIC_AUTH_TOKEN' -Value $newValue.Trim()
                    Clear-Host
                    if ($ok) { Write-Host "✅ API 密钥已保存!" -ForegroundColor Green } else { Write-Host "保存失败: 无法写入账号 settings 文件" -ForegroundColor Red }
                    Wait-KeyPress
                }
            }
            2 {
                Clear-Host
                Write-Host "=== 修改 Base URL ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $baseUrlDisplay" -ForegroundColor Cyan
                $newValue = Read-Host "输入新 Base URL（留空保持不变）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    $ok = Set-AccountSettingsEnv -Account $account -EnvName 'ANTHROPIC_BASE_URL' -Value $newValue.Trim()
                    Clear-Host
                    if ($ok) { Write-Host "✅ Base URL 已保存!" -ForegroundColor Green } else { Write-Host "保存失败: 无法写入账号 settings 文件" -ForegroundColor Red }
                    Wait-KeyPress
                }
            }
            3 {
                Clear-Host
                Write-Host "=== 修改 Haiku 模型 ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $haikuDisplay" -ForegroundColor Cyan
                Write-Host "（Haiku 槽跑后台任务，建议 flash 级模型）" -ForegroundColor DarkGray
                $newValue = Read-Host "输入新 Haiku 模型（留空保持不变）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    $ok = Set-AccountSettingsEnv -Account $account -EnvName 'ANTHROPIC_DEFAULT_HAIKU_MODEL' -Value $newValue.Trim()
                    Clear-Host
                    if ($ok) { Write-Host "✅ Haiku 模型已保存!" -ForegroundColor Green } else { Write-Host "保存失败: 无法写入账号 settings 文件" -ForegroundColor Red }
                    Wait-KeyPress
                }
            }
        }
    }
}

# 修改模型设置
function Edit-ModelFields {
    param(
        [string]$AccountName,
        [string]$ModelId
    )
    while ($true) {
        $config = Get-Config
        $account = Find-Account -Config $config -AccountName $AccountName
        if (-not $account) { return }
        $model = Find-ModelInAccount -Account $account -ModelId $ModelId
        if (-not $model) { return }

        $name = [string](Get-ObjectProperty -Object $model -Name 'name')
        $modelRaw = [string](Get-ObjectProperty -Object $model -Name 'model')
        $actual = Get-ModelActualId -Model $model
        $context = [string](Get-ObjectProperty -Object $model -Name 'contextWindow')
        if ([string]::IsNullOrWhiteSpace($context)) { $context = "1M" }
        $effort = [string](Get-ObjectProperty -Object $model -Name 'effort')
        $effortDisplay = if ([string]::IsNullOrWhiteSpace($effort)) { "（未设置）" } else { $effort }
        $fb = ConvertTo-FallbackString -Value (Get-ObjectProperty -Object $model -Name 'fallbackModel')
        $fbDisplay = if ([string]::IsNullOrWhiteSpace($fb)) { "（未设置）" } else { $fb }
        $sub = [string](Get-ObjectProperty -Object $model -Name 'subagentModel')
        $subDisplay = if ([string]::IsNullOrWhiteSpace($sub)) { "（未设置）" } else { $sub }
        $haikuOv = [string](Get-ObjectProperty -Object $model -Name 'haikuModel')
        $haikuDisplay = if ([string]::IsNullOrWhiteSpace($haikuOv)) { "（账号默认）" } else { $haikuOv }
        $modelField = if ([string]::IsNullOrWhiteSpace($modelRaw)) { "（同 ID）" } else { $modelRaw }

        $labels = @(
            "显示名称    : $name",
            "实际模型名  : $modelField",
            "上下文窗口  : $context",
            "effort      : $effortDisplay",
            "fallback    : $fbDisplay",
            "子代理模型  : $subDisplay",
            "Haiku 模型  : $haikuDisplay",
            "返回"
        )
        $idx = Select-IndexFromMenu -Title "模型设置 - $(Get-ModelLabel -Model $model)" -PromptLabel "选择要修改的字段:" -Labels $labels
        if ($idx -lt 0 -or $idx -eq 7) { return }

        $changed = $false
        $needSync = $false
        switch ($idx) {
            0 {
                Clear-Host
                Write-Host "=== 修改显示名称 ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $name" -ForegroundColor Cyan
                $newValue = Read-Host "输入新显示名称（留空保持不变）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'name' -Value $newValue.Trim()
                    $needSync = $true
                }
            }
            1 {
                Clear-Host
                Write-Host "=== 修改实际模型名 ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $actual" -ForegroundColor Cyan
                $newValue = Read-Host "输入新实际模型名（留空保持不变，输入 null 清除回同 ID）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    $v = $newValue.Trim()
                    if ($v -eq 'null' -or $v -ieq [string](Get-ObjectProperty -Object $model -Name 'id')) {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'model' -Remove
                    } else {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'model' -Value $v
                    }
                    $needSync = $true
                }
            }
            2 {
                Clear-Host
                Write-Host "=== 修改上下文窗口 ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $context" -ForegroundColor Cyan
                Write-Host ""
                $newSize = 0
                $newOriginal = ""
                while ($true) {
                    $windowInput = Read-Host "输入新值（如 200K、500K、1M，留空保持不变）"
                    if ([string]::IsNullOrWhiteSpace($windowInput)) { break }
                    $parsed = Parse-ContextWindow -ContextInput $windowInput
                    if ($parsed) {
                        $newSize = $parsed.size
                        $newOriginal = $parsed.original
                        break
                    }
                    Write-Host "无效输入，请重新输入（格式：200K、500K、1M）" -ForegroundColor Red
                }
                if ($newSize -gt 0) {
                    $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'contextWindow' -Value $newOriginal
                    $needSync = $true
                }
            }
            3 {
                Clear-Host
                Write-Host "=== 修改 effort ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $effortDisplay" -ForegroundColor Cyan
                $newValue = Read-Host "输入新值（留空保持不变，输入 null 清除）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    if ($newValue.Trim() -eq 'null') {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'effort' -Remove
                    } else {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'effort' -Value $newValue.Trim()
                    }
                    $needSync = $true
                }
            }
            4 {
                Clear-Host
                Write-Host "=== 修改 fallbackModel ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $fbDisplay" -ForegroundColor Cyan
                $newValue = Read-Host "输入新值（留空保持不变，输入 null 清除，多个用逗号分隔）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    if ($newValue.Trim() -eq 'null') {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'fallbackModel' -Remove
                    } else {
                        $fbNorm = ConvertTo-FallbackString -Value $newValue
                        if ([string]::IsNullOrWhiteSpace($fbNorm)) {
                            $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'fallbackModel' -Remove
                        } else {
                            $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'fallbackModel' -Value $fbNorm
                        }
                    }
                }
            }
            5 {
                Clear-Host
                Write-Host "=== 修改子代理模型 ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $subDisplay" -ForegroundColor Cyan
                $newValue = Read-Host "输入新值（留空保持不变，输入 null 清除，值尾加 ! 表示严格生效）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    if ($newValue.Trim() -eq 'null') {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'subagentModel' -Remove
                    } else {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'subagentModel' -Value $newValue.Trim()
                    }
                }
            }
            6 {
                Clear-Host
                Write-Host "=== 修改模型专属 Haiku 模型 ===" -ForegroundColor Green
                Write-Host ""
                Write-Host "当前值: $haikuDisplay" -ForegroundColor Cyan
                $newValue = Read-Host "输入新值（留空保持不变，输入 null 清除使用账号默认）"
                if (-not [string]::IsNullOrWhiteSpace($newValue)) {
                    if ($newValue.Trim() -eq 'null') {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'haikuModel' -Remove
                    } else {
                        $changed = Set-ModelField -AccountName $AccountName -ModelId $ModelId -Field 'haikuModel' -Value $newValue.Trim()
                    }
                }
            }
        }

        if ($changed) {
            $syncFailed = $false
            if ($needSync) {
                $cfgNow = Get-Config
                $accNow = Find-Account -Config $cfgNow -AccountName $AccountName
                if ($accNow) {
                    if (-not (Sync-AccountSettings -Account $accNow)) { $syncFailed = $true }
                }
            }
            Clear-Host
            Write-Host "✅ 配置已保存!" -ForegroundColor Green
            if ($syncFailed) { Write-Host "警告: modelPicker 同步失败（账号 settings 文件缺失或不可写）" -ForegroundColor Yellow }
            Wait-KeyPress
        }
    }
}

# 修改配置：账号 → 账号设置/模型
function Edit-ModelConfig {
    while ($true) {
        $config = Get-Config
        $accounts = @(Get-ObjectProperty -Object $config -Name 'accounts')
        if ($accounts.Count -eq 0) {
            Clear-Host
            Write-Host "=== 修改配置 ===" -ForegroundColor Green
            Write-Host ""
            Write-Host "没有配置的账号!" -ForegroundColor Yellow
            Wait-KeyPress
            return
        }
        $account = Select-AccountMenu -Accounts $accounts -Title "修改配置 - 选择账号"
        if ($null -eq $account) { return }
        $accountName = [string](Get-ObjectProperty -Object $account -Name 'name')

        while ($true) {
            $config = Get-Config
            $account = Find-Account -Config $config -AccountName $accountName
            if (-not $account) { break }
            $models = Get-AccountModelsList -Account $account
            $labels = @("账号设置: $(Get-AccountLabel -Account $account)")
            foreach ($m in $models) { $labels += "模型配置: $(Get-ModelLabel -Model $m)" }
            $labels += "返回"

            $idx = Select-IndexFromMenu -Title "修改配置 - $(Get-AccountLabel -Account $account)" -PromptLabel "选择要修改的账号设置或模型:" -Labels $labels
            if ($idx -lt 0 -or $idx -eq ($labels.Count - 1)) { break }
            if ($idx -eq 0) {
                $accountName = Edit-AccountFields -AccountName $accountName
            } else {
                $model = $models[$idx - 1]
                Edit-ModelFields -AccountName $accountName -ModelId ([string](Get-ObjectProperty -Object $model -Name 'id'))
            }
        }
    }
}

# 添加项目目录的函数
function Add-ProjectDirectory {
    $config = Get-Config

    Clear-Host
    Write-Host "=== 添加项目目录 ===" -ForegroundColor Green
    Write-Host ""
    Write-Host "当前配置的目录:" -ForegroundColor Cyan
    if ($config.projects.Count -gt 0) {
        foreach ($p in $config.projects) {
            $path = if ($p -is [string]) { $p } else { $p.path }
            Write-Host "  - $path" -ForegroundColor White
        }
    } else {
        Write-Host "  没有配置的目录" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "输入项目目录的完整路径:" -ForegroundColor Yellow
    Write-Host "(你可以将文件夹拖拽到这里)" -ForegroundColor Gray
    Write-Host ""

    $newPath = Read-Host "路径"

    if ([string]::IsNullOrWhiteSpace($newPath)) {
        Write-Host "路径不能为空!" -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }

    if (Test-Path -LiteralPath $newPath -PathType Container) {
        # 检查是否已存在
        $exists = $false
        foreach ($p in $config.projects) {
            $path = if ($p -is [string]) { $p } else { $p.path }
            if ($path -eq $newPath) {
                $exists = $true
                break
            }
        }

        if (-not $exists) {
            $config.projects += @{
                path = $newPath
                usageCount = 0
            }
            Save-Config $config
            Write-Host "目录添加成功!" -ForegroundColor Green
        } else {
            Write-Host "目录已存在!" -ForegroundColor Yellow
        }
    } else {
        Write-Host "目录不存在，请检查路径!" -ForegroundColor Red
    }

    Write-Host ""
    Write-Host "按任意键继续..." -ForegroundColor Yellow
    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

# 移除项目目录的函数
function Remove-ProjectDirectory {
    $config = Get-Config

    if ($config.projects.Count -eq 0) {
        Clear-Host
        Write-Host "=== 移除项目目录 ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "没有可移除的目录!" -ForegroundColor Yellow
        Write-Host ""
        Write-Host "按任意键继续..." -ForegroundColor Yellow
        $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
        return
    }

    $selectedIndex = 0
    $maxIndex = $config.projects.Count - 1

    while ($true) {
        $config = Get-Config
        $maxIndex = $config.projects.Count - 1
        if ($selectedIndex -gt $maxIndex) { $selectedIndex = $maxIndex }
        Clear-Host
        Write-Host "=== 移除项目目录 ===" -ForegroundColor Green
        Write-Host ""
        Write-Host "选择要移除的目录:" -ForegroundColor Yellow
        Write-Host ""

        for ($i = 0; $i -lt $config.projects.Count; $i++) {
            $p = $config.projects[$i]
            $path = if ($p -is [string]) { $p } else { $p.path }
            if ($i -eq $selectedIndex) {
                Write-Host "  $($i+1). $path" -ForegroundColor Red -BackgroundColor Black
            } else {
                Write-Host "  $($i+1). $path" -ForegroundColor White
            }
        }

        Write-Host ""
        Write-Host "使用方向键导航，回车选择，ESC取消" -ForegroundColor Gray

        $newProjectIndex, $selected = Read-KeyInput -selectedIndex $selectedIndex -maxIndex $maxIndex
        if (-not $selected) { $selectedIndex = $newProjectIndex; continue }
        if ($newProjectIndex -eq -1) { # ESC
            return
        }
        if ($newProjectIndex -eq -2) { # H - 显示帮助后回到本页
            Show-Help
            continue
        }
        $selectedIndex = $newProjectIndex

        if ($selected) {
            # 确认移除（复用 Confirm-YesNoMenu：修复原手写确认框不重绘选中高亮的问题）
            $p = $config.projects[$selectedIndex]
            $removedPath = if ($p -is [string]) { $p } else { $p.path }
            $confirmLines = @(
                "你确定要移除以下目录吗:",
                "",
                "  $removedPath",
                "",
                "此操作无法撤销。"
            )
            if (-not (Confirm-YesNoMenu -Title "确认移除" -Lines $confirmLines -YesLabel "是，移除它" -NoLabel "否，取消")) {
                return
            }

            $config = Get-Config
            $newProjects = @()
            foreach ($p in $config.projects) {
                $path = if ($p -is [string]) { $p } else { $p.path }
                if ($path -ne $removedPath) {
                    $newProjects += $p
                }
            }
            $config.projects = $newProjects
            Save-Config $config
            Clear-Host
            Write-Host "目录移除成功!" -ForegroundColor Green
            Write-Host ""
            Write-Host "按任意键继续..." -ForegroundColor Yellow
            $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
            return
        }
    }
}

# 在指定账号内按模型选择器匹配模型（不区分大小写；匹配优先级：id > aliases > 实际模型名 > 显示名称）
function Find-ModelsBySelectorInAccount {
    param(
        [object]$Account,
        [string]$Selector
    )
    if ($null -eq $Account -or [string]::IsNullOrWhiteSpace($Selector)) { return ,@() }
    $sel = $Selector.Trim()
    $byId = @()
    $byAlias = @()
    $byActual = @()
    $byName = @()
    foreach ($m in (Get-AccountModelsList -Account $Account)) {
        $id = [string](Get-ObjectProperty -Object $m -Name 'id')
        if ($id -ieq $sel) { $byId += $m; continue }
        $aliasHit = $false
        foreach ($al in @(Get-ObjectProperty -Object $m -Name 'aliases')) {
            if ([string]$al -ieq $sel) { $aliasHit = $true; break }
        }
        if ($aliasHit) { $byAlias += $m; continue }
        if ((Get-ModelActualId -Model $m) -ieq $sel) { $byActual += $m; continue }
        $name = [string](Get-ObjectProperty -Object $m -Name 'name')
        if ($name -ieq $sel) { $byName += $m; continue }
    }
    if ($byId.Count -gt 0) { return ,@($byId) }
    if ($byAlias.Count -gt 0) { return ,@($byAlias) }
    if ($byActual.Count -gt 0) { return ,@($byActual) }
    return ,@($byName)
}

# 解析 CLI 直启目标（纯函数，不输出到控制台）：返回 @{ Success; Error; Available; Account; Model }
# - 账号按名称匹配（去空白、不区分大小写）；未指定时使用 defaultAccount
# - 模型在账号内按 id > aliases > 实际模型名 > 显示名称 匹配
# - 未指定 -Account 且模型跨账号重名时，优先 defaultAccount 内的唯一匹配，否则报歧义提示 -Account
function Resolve-LaunchTarget {
    param(
        [object]$Config,
        [string]$AccountSelector = $null,
        [string]$ModelSelector = $null
    )
    $result = [pscustomobject]@{
        Success = $false
        Error = $null
        Available = $null
        Account = $null
        Model = $null
    }
    $accounts = @(Get-ObjectProperty -Object $Config -Name 'accounts')
    if ($accounts.Count -eq 0) {
        $result.Error = "配置中没有账号"
        return $result
    }

    $accSel = if ([string]::IsNullOrWhiteSpace($AccountSelector)) { $null } else { $AccountSelector.Trim() }
    $modelSel = if ([string]::IsNullOrWhiteSpace($ModelSelector)) { $null } else { $ModelSelector.Trim() }

    $defaultAccountName = [string](Get-ObjectProperty -Object $Config -Name 'defaultAccount')
    $defaultAccount = Find-Account -Config $Config -AccountName $defaultAccountName

    # 1. 解析账号（显式指定或默认回退）
    $targetAccount = $null
    $accountExplicit = $false
    if ($accSel) {
        $accountExplicit = $true
        $targetAccount = Find-Account -Config $Config -AccountName $accSel
        if ($null -eq $targetAccount) {
            $names = @($accounts | ForEach-Object { [string](Get-ObjectProperty -Object $_ -Name 'name') })
            $result.Error = "账号不存在: $accSel"
            $result.Available = "可用账号: $($names -join ', ')"
            return $result
        }
    } else {
        $targetAccount = $defaultAccount
        if ($null -eq $targetAccount) { $targetAccount = $accounts[0] }
    }
    $targetAccountName = [string](Get-ObjectProperty -Object $targetAccount -Name 'name')

    # 2. 解析模型
    $targetModel = $null
    if ($modelSel) {
        if ($accountExplicit) {
            $matches = Find-ModelsBySelectorInAccount -Account $targetAccount -Selector $modelSel
            if ($matches.Count -eq 0) {
                $ids = @((Get-AccountModelsList -Account $targetAccount) | ForEach-Object { [string](Get-ObjectProperty -Object $_ -Name 'id') })
                $result.Error = "账号 '$targetAccountName' 中不存在模型: $modelSel"
                $result.Available = "可用模型: $($ids -join ', ')"
                return $result
            }
            if ($matches.Count -gt 1) {
                $ids = @($matches | ForEach-Object { [string](Get-ObjectProperty -Object $_ -Name 'id') })
                $result.Error = "模型选择器 '$modelSel' 在账号 '$targetAccountName' 中匹配到多个模型，请改用模型 ID"
                $result.Available = "匹配模型: $($ids -join ', ')"
                return $result
            }
            $targetModel = $matches[0]
        } else {
            # 跨账号搜索：默认账号优先（仅当其内唯一匹配）；否则唯一命中可用，多重命中报歧义
            $hits = @()
            foreach ($a in $accounts) {
                $matched = Find-ModelsBySelectorInAccount -Account $a -Selector $modelSel
                foreach ($hit in $matched) {
                    $hits += @{ Account = $a; Model = $hit }
                }
            }
            if ($hits.Count -eq 0) {
                $allLabels = @()
                foreach ($a in $accounts) {
                    $aName = [string](Get-ObjectProperty -Object $a -Name 'name')
                    foreach ($am in (Get-AccountModelsList -Account $a)) {
                        $amId = [string](Get-ObjectProperty -Object $am -Name 'id')
                        $allLabels += "$aName/$amId"
                    }
                }
                $result.Error = "模型不存在: $modelSel"
                $result.Available = "可用模型: $($allLabels -join ', ')"
                return $result
            }
            if ($hits.Count -eq 1) {
                $targetAccount = $hits[0].Account
                $targetAccountName = [string](Get-ObjectProperty -Object $targetAccount -Name 'name')
                $targetModel = $hits[0].Model
            } else {
                # 同账号多个模型命中：直接提示改用模型 ID（加 -Account 也无法消歧）
                $distinctAccounts = @()
                foreach ($h in $hits) {
                    $hNameNow = [string](Get-ObjectProperty -Object $h.Account -Name 'name')
                    $seenNameNow = $false
                    foreach ($dn in $distinctAccounts) {
                        if ($dn -ieq $hNameNow) { $seenNameNow = $true; break }
                    }
                    if (-not $seenNameNow) { $distinctAccounts += $hNameNow }
                }
                if ($distinctAccounts.Count -eq 1) {
                    $ids = @($hits | ForEach-Object { [string](Get-ObjectProperty -Object $_.Model -Name 'id') })
                    $result.Error = "模型选择器 '$modelSel' 在账号 '$($distinctAccounts[0])' 中匹配到多个模型，请改用模型 ID"
                    $result.Available = "匹配模型: $($ids -join ', ')"
                    return $result
                }
                $defaultHits = @()
                if ($defaultAccount) {
                    $defaultNameNow = [string](Get-ObjectProperty -Object $defaultAccount -Name 'name')
                    foreach ($h in $hits) {
                        $hName = [string](Get-ObjectProperty -Object $h.Account -Name 'name')
                        if ($hName -ieq $defaultNameNow) { $defaultHits += $h }
                    }
                }
                if ($defaultHits.Count -eq 1) {
                    $targetAccount = $defaultHits[0].Account
                    $targetAccountName = [string](Get-ObjectProperty -Object $targetAccount -Name 'name')
                    $targetModel = $defaultHits[0].Model
                } elseif ($defaultHits.Count -gt 1) {
                    $ids = @($defaultHits | ForEach-Object { [string](Get-ObjectProperty -Object $_.Model -Name 'id') })
                    $result.Error = "模型选择器 '$modelSel' 在默认账号 '$targetAccountName' 中匹配到多个模型，请改用模型 ID"
                    $result.Available = "匹配模型: $($ids -join ', ')"
                    return $result
                } else {
                    $hitLabels = @($hits | ForEach-Object {
                        $hn = [string](Get-ObjectProperty -Object $_.Account -Name 'name')
                        $hid = [string](Get-ObjectProperty -Object $_.Model -Name 'id')
                        "$hn/$hid"
                    })
                    $result.Error = "模型 '$modelSel' 存在于多个账号中，请使用 -Account 指定账号"
                    $result.Available = "匹配: $($hitLabels -join ', ')"
                    return $result
                }
            }
        }
    } else {
        # 未指定模型：默认账号取 defaultModel；其他账号取首个模型
        $defaultModelId = [string](Get-ObjectProperty -Object $Config -Name 'defaultModel')
        $isDefaultAccount = $defaultAccount -and ($targetAccountName -ieq [string](Get-ObjectProperty -Object $defaultAccount -Name 'name'))
        if ($isDefaultAccount -and -not [string]::IsNullOrWhiteSpace($defaultModelId)) {
            $targetModel = Find-ModelInAccount -Account $targetAccount -ModelId $defaultModelId
        }
        if ($null -eq $targetModel) {
            $modelList = Get-AccountModelsList -Account $targetAccount
            if ($modelList.Count -gt 0) { $targetModel = $modelList[0] }
        }
        if ($null -eq $targetModel) {
            $result.Error = "账号 '$targetAccountName' 没有配置模型"
            $result.Available = "请先通过主菜单「添加模型」为该账号添加模型"
            return $result
        }
    }

    $result.Success = $true
    $result.Account = $targetAccount
    $result.Model = $targetModel
    return $result
}

# 启动 Claude 的函数：按账号基础 settings + 所选模型生成临时 effective settings 后启动
function Start-Claude {
    param(
        [object]$Account,
        [object]$Model,
        [string]$ProjectPath,
        [string]$PermissionMode,
        [switch]$Continue,
        [string[]]$ExtraArgs = @()
    )

    # 启动结果上报（语句级变量，不捕获输出）：Invoke-DirectLaunch 据此决定是否计入直启成功
    $script:LaunchSucceeded = $false
    $script:LastLaunchSaved = $false

    # 检查项目目录是否存在
    if (-not [System.IO.Directory]::Exists($ProjectPath)) {
        Write-Host "项目目录不存在!" -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }

    # 检查账号 settings 文件是否存在
    $configFile = [string](Get-ObjectProperty -Object $Account -Name 'configFile')
    $fullConfigPath = if ($configFile) { Join-Path $CONFIG_DIR $configFile } else { "" }
    if ([string]::IsNullOrWhiteSpace($configFile) -or -not [System.IO.File]::Exists($fullConfigPath)) {
        Write-Host "账号配置文件不存在: $fullConfigPath" -ForegroundColor Red
        Write-Host "请确保账号 settings 文件已正确创建。" -ForegroundColor Yellow
        Start-Sleep -Seconds 2
        return
    }

    # 生成本次启动用 effective settings 临时文件（账号 settings + 模型级 env/fallback/modelPicker）
    $effectiveSettingsPath = $null
    try {
        $effectiveSettingsPath = Write-EffectiveSettingsFile -Account $Account -Model $Model
    } catch {
        Write-Host "生成启动配置失败: $_" -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }

    # 切换到项目目录
    try {
        Set-Location -LiteralPath $ProjectPath
    } catch {
        if ($effectiveSettingsPath) { Remove-Item -LiteralPath $effectiveSettingsPath -Force -ErrorAction SilentlyContinue }
        Write-Host "切换目录失败: $_" -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    }

    # 检查 claude 命令是否可用
    $claudeCmd = Get-Command claude -ErrorAction SilentlyContinue
    if (-not $claudeCmd) {
        if ($effectiveSettingsPath) { Remove-Item -LiteralPath $effectiveSettingsPath -Force -ErrorAction SilentlyContinue }
        Write-Host "未找到 claude 命令" -ForegroundColor Red
        Write-Host "请确保 Claude 已正确安装并配置环境变量" -ForegroundColor Yellow
        Start-Sleep -Seconds 2
        return
    }

    try {
        $accountName = [string](Get-ObjectProperty -Object $Account -Name 'name')
        $modelId = [string](Get-ObjectProperty -Object $Model -Name 'id')
        $modelName = [string](Get-ObjectProperty -Object $Model -Name 'name')
        if ([string]::IsNullOrWhiteSpace($modelName)) { $modelName = $modelId }
        $actualModel = Get-ModelActualId -Model $Model

        # 记录本次启动参数（主菜单「继续上次会话」的数据源；预检全部通过后写入）
        # 复用工作缓存：与 Main/直启的待落盘 usage 计数合并为单次整份保存
        $llConfig = Get-WorkingConfig
        if ($llConfig -and $accountName -and $modelId) {
            $ll = @{
                accountName = $accountName
                modelId = $modelId
                modelName = $modelName
                configFile = $configFile
                projectPath = $ProjectPath
                permissionMode = $PermissionMode
                timestamp = (Get-Date).ToString("yyyy-MM-dd HH:mm:ss")
            }
            Set-ObjectProperty -Object $llConfig -Name 'lastLaunch' -Value $ll
            Save-WorkingConfig $llConfig
            $script:LastLaunchSaved = [bool]$script:LastSaveSucceeded
        }

        # 使用本地安装的 Claude 命令启动（在当前窗口）：--settings 有效配置 + --model 实际模型
        # 透传 effort / fallbackModel（models[] 可选字段，留空不拼接）；-Continue 时拼接 -c 续接最近会话
        $claudeArgs = @("--settings", $effectiveSettingsPath, "--model", $actualModel, "--permission-mode", $PermissionMode)
        $effort = Get-ObjectProperty -Object $Model -Name 'effort'
        if (-not [string]::IsNullOrWhiteSpace([string]$effort)) { $claudeArgs += @("--effort", [string]$effort) }
        $fallbackList = Get-ModelFallbackList -Model $Model
        if ($fallbackList.Count -gt 0) { $claudeArgs += @("--fallback-model", ($fallbackList -join ',')) }
        if ($Continue) { $claudeArgs += "-c" }
        if ($ExtraArgs.Count -gt 0) { $claudeArgs += $ExtraArgs }
        # 语句级直调（严禁携带管道，也严禁上游赋值/if 捕获本调用链）：claude 必须继承
        # 控制台 stdout（TTY）。stdout 一旦变成管道（| Out-Host 或 $x = 捕获），claude
        # 会判定非交互环境切入 --print 模式，无 prompt 时报 "Input must be provided..."
        # 瞬间退出（2026-10-28 录屏复盘，详见 tests 回归用例）
        Restore-ScreenEncoding
        & claude @claudeArgs
        $script:LaunchSucceeded = $true

    } catch {
        Write-Host "启动 Claude 失败: $_" -ForegroundColor Red
        Start-Sleep -Seconds 2
        return
    } finally {
        if ($effectiveSettingsPath -and [System.IO.File]::Exists($effectiveSettingsPath)) {
            Remove-Item -LiteralPath $effectiveSettingsPath -Force -ErrorAction SilentlyContinue
        }
    }
}

# CLI 参数直启：解析 -Account/-Model/-Project/-Permission，任一未提供时回退默认值；校验失败回退主菜单
function Invoke-DirectLaunch {
    # 启动结果经 $script:DirectLaunchLaunched 上报：本函数必须被语句级调用，
    # 返回值会打到控制台（True/False），上游赋值捕获更会破坏 claude 的 TTY 继承
    $script:DirectLaunchLaunched = $false
    if ($script:StartupNotice) {
        Write-Host $script:StartupNotice -ForegroundColor Yellow
        $script:StartupNotice = $null
    }
    $config = Get-WorkingConfig
    $dl = $script:DirectLaunchArgs

    # 解析账号与模型：显式指定 → 校验存在/唯一；未提供 → 默认值；失败 → 回退主菜单
    $target = Resolve-LaunchTarget -Config $config -AccountSelector $dl.account -ModelSelector $dl.model
    if (-not $target.Success) {
        Write-Host $target.Error -ForegroundColor Red
        if ($target.Available) { Write-Host $target.Available }
        return
    }
    $account = $target.Account
    $modelEntry = $target.Model
    $accountName = [string](Get-ObjectProperty -Object $account -Name 'name')
    $modelId = [string](Get-ObjectProperty -Object $modelEntry -Name 'id')

    # 解析项目目录：显式指定 → 校验存在；未提供 → 使用次数最高的有效项目
    $projectPath = $null
    if ($dl.project) {
        if ([System.IO.Directory]::Exists($dl.project)) {
            $projectPath = $dl.project
        } else {
            Write-Host "项目目录不存在: $($dl.project)" -ForegroundColor Red
            return
        }
    } else {
        $sortedProjects = Get-SortedProjects
        if ($sortedProjects.Count -gt 0) { $projectPath = $sortedProjects[0].path }
    }

    if (-not $projectPath) {
        Write-Host "无可用项目目录（用主菜单「添加项目目录」或 -Project 指定）" -ForegroundColor Red
        return
    }

    # 解析权限模式：显式合法 → 采用；显式非法 → 提示并回退主菜单；未提供 → defaultPermission 映射
    $mode = $null
    if ($dl.permission) {
        foreach ($pm in $script:PermissionModes) {
            if ($pm.mode -eq $dl.permission) { $mode = $pm.mode; break }
        }
        if (-not $mode) {
            Write-Host "无效权限模式: $($dl.permission)（合法取值: $(($script:PermissionModes | ForEach-Object { $_.mode }) -join '/')）"
            return
        }
    }
    if (-not $mode) {
        $mode = $script:PermissionModes[(ConvertTo-PermissionModeIndex -DefaultPermission $config.defaultPermission)].mode
    }

    # usage 计数 +1 并启动：三处计数合并、随 Start-Claude 的 lastLaunch 一次落盘
    Update-AccountUsage -AccountName $accountName -delta 1 -NoSave
    Update-ModelUsage -AccountName $accountName -ModelId $modelId -delta 1 -NoSave
    Update-ProjectUsage -projectPath $projectPath -delta 1 -NoSave
    Write-Host "直启: $accountName / $modelId @ $projectPath ($mode)"
    Start-Claude -Account $account -Model $modelEntry -ProjectPath $projectPath -PermissionMode $mode
    if ($script:LaunchSucceeded) {
        # 极端情况下（如磁盘写失败）lastLaunch 未落盘：用同一内存对象补写，避免重载旧盘配置丢计数
        if (-not $script:LastLaunchSaved) { Save-WorkingConfig $config }
        $script:DirectLaunchLaunched = $true
    } else {
        # 晚期预检失败（账号 settings 缺失 / claude 不可用 / 切目录失败等）：
        # 回滚使用计数并保持 DirectLaunchLaunched=$false，由入口回退主菜单
        Update-AccountUsage -AccountName $accountName -delta -1 -NoSave
        Update-ModelUsage -AccountName $accountName -ModelId $modelId -delta -1 -NoSave
        Update-ProjectUsage -projectPath $projectPath -delta -1 -NoSave
        # 若预检未写盘则磁盘本就未变，无需回写；仅当 lastLaunch 已写入后调用失败才需要覆盖保存
        if ($script:LastLaunchSaved) {
            Save-WorkingConfig $config
        } else {
            # lastLaunch 保存失败时内存对象可能残留 lastLaunch，但磁盘没有：清除以保持二者一致
            Remove-ObjectProperty -Object $config -Name 'lastLaunch'
        }
    }
    return
}

# settings 废弃键清单（新增废弃键时在此追加）
$script:DeprecatedSettingsKeys = @(
    @{ key = "teammateDefaultModel"; scope = "top"; reason = "Claude Code v2.1.234 已移除，残留无效果" },
    @{ key = "teammateMode"; scope = "top"; reason = "Claude Code v2.1.234 已移除，残留无效果" }
)

# env 块废弃/非法取值清单
$script:DeprecatedEnvValues = @(
    @{ key = "ENABLE_TOOL_SEARCH"; bad = "0"; reason = "非官方取值（官方关闭值为 false）" }
)

# 环境体检：claude 版本比较、settings 废弃键扫描、登录状态检测
function Invoke-EnvironmentCheck {
    Restore-ScreenEncoding
    Clear-Host
    Write-Host "=== 环境体检 ===" -ForegroundColor Green
    Write-Host ""

    # 1. claude 版本与最新版比较
    $claudeCmd = Get-Command claude -ErrorAction SilentlyContinue
    if ($claudeCmd) {
        $vRaw = (& claude --version 2>$null) -join " "
        $localVersion = $null
        if ($vRaw -match '(\d+\.\d+\.\d+)') { $localVersion = $Matches[1] }
        $shownV = if ($localVersion) { $localVersion } else { $vRaw }
        Write-Host ("[版本] 本机 claude: " + $shownV) -ForegroundColor White
        if ($localVersion) {
            $job = Start-Job { & npm view @anthropic-ai/claude-code version 2>$null }
            if (Wait-Job $job -Timeout 12) {
                $latestRaw = (Receive-Job $job) -join ""
                Remove-Job $job
                if ($latestRaw -match '(\d+\.\d+\.\d+)') {
                    $latest = $Matches[1]
                    try { $isNewer = [version]$latest -gt [version]$localVersion } catch { $isNewer = $null }
                    if ($isNewer) {
                        Write-Host ("[版本] 最新版: $latest（可更新: npm install -g @anthropic-ai/claude-code@latest）") -ForegroundColor Yellow
                    } else {
                        Write-Host ("[版本] 最新版: $latest（已是最新）") -ForegroundColor Green
                    }
                } else {
                    Write-Host "[版本] 无法获取最新版（npm 查询结果异常）" -ForegroundColor DarkGray
                }
            } else {
                Stop-Job $job
                Remove-Job $job -Force
                Write-Host "[版本] 无法获取最新版（npm 查询超时）" -ForegroundColor DarkGray
            }
        }
    } else {
        Write-Host "[版本] 未找到 claude 命令" -ForegroundColor Red
    }
    Write-Host ""

    # 2. settings-*.json 废弃键扫描
    $scanCount = 0
    $deprecatedHits = 0
    $scanFiles = @(Get-ChildItem -Path $CONFIG_DIR -Filter "settings-*.json" -ErrorAction SilentlyContinue | Where-Object { $_.Name -notlike "*.example.json" })
    foreach ($f in $scanFiles) {
        $scanCount++
        try {
            $s = Get-Content -LiteralPath $f.FullName -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
            Write-Host ("[废弃键] " + $f.Name + ": 无法解析（JSON 损坏，跳过）") -ForegroundColor Yellow
            continue
        }
        foreach ($d in $script:DeprecatedSettingsKeys) {
            if ($s.PSObject.Properties[$d.key]) {
                $deprecatedHits++
                Write-Host ("[废弃键] " + $f.Name + ": " + $d.key + " — " + $d.reason) -ForegroundColor Yellow
            }
        }
        foreach ($d in $script:DeprecatedEnvValues) {
            if ($s.env -and $s.env.PSObject.Properties[$d.key]) {
                $val = [string]$s.env.($d.key)
                if ($val -eq $d.bad) {
                    $deprecatedHits++
                    Write-Host ("[废弃值] " + $f.Name + ": env." + $d.key + "=" + $val + " — " + $d.reason) -ForegroundColor Yellow
                }
            }
        }
    }
    if ($scanCount -eq 0) {
        Write-Host "[废弃键] $CONFIG_DIR 下未找到 settings-*.json" -ForegroundColor DarkGray
    } elseif ($deprecatedHits -eq 0) {
        Write-Host ("[废弃键] " + $scanCount + " 个配置文件均无废弃键") -ForegroundColor Green
    }
    Write-Host ""

    # 3. 登录状态（claude auth status；旧版无此子命令时降级为提示）
    if ($claudeCmd) {
        $authRaw = (& claude auth status 2>&1) -join " "
        if ($LASTEXITCODE -eq 0 -and $authRaw) {
            try { $auth = $authRaw | ConvertFrom-Json } catch { $auth = $null }
            if ($auth -and $null -ne $auth.loggedIn) {
                if ($auth.loggedIn) {
                    Write-Host ("[登录] 已登录（" + $auth.authMethod + " / " + $auth.apiProvider + "）") -ForegroundColor Green
                } else {
                    Write-Host "[登录] 未登录" -ForegroundColor Yellow
                }
            } else {
                Write-Host "[登录] claude auth status 输出无法解析" -ForegroundColor DarkGray
            }
        } else {
            Write-Host "[登录] 当前 claude 版本不支持 auth status 子命令，无法检测" -ForegroundColor DarkGray
        }
    }
    Write-Host ""

    Write-Host "按任意键返回主菜单..." -ForegroundColor Yellow
    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
}

# Main：主菜单循环
function Main {
    try {
    while ($true) {
        # 动态构建主菜单：lastLaunch 有效时显示「继续上次会话」，失效时清除并提示
        $menuItems = @("使用 Claude")
        $continueIndex = -1
        $invalidLastLaunch = $false
        $config = Get-WorkingConfig
        if ($config.lastLaunch) {
            $ll = $config.lastLaunch
            $llAccountName = [string](Get-ObjectProperty -Object $ll -Name 'accountName')
            $llModelId = [string](Get-ObjectProperty -Object $ll -Name 'modelId')
            $llAccount = Find-Account -Config $config -AccountName $llAccountName
            $llModel = if ($llAccount) { Find-ModelInAccount -Account $llAccount -ModelId $llModelId } else { $null }
            $llConfigFile = if ($llAccount) { [string](Get-ObjectProperty -Object $llAccount -Name 'configFile') } else { "" }
            $llSettingsFile = if ($llConfigFile) { Join-Path $CONFIG_DIR $llConfigFile } else { $null }
            $llProjectPath = [string](Get-ObjectProperty -Object $ll -Name 'projectPath')
            $llValid = $llAccount -and $llModel -and $llSettingsFile -and [System.IO.File]::Exists($llSettingsFile) -and $llProjectPath -and [System.IO.Directory]::Exists($llProjectPath)
            if ($llValid) {
                $menuItems += "继续上次会话"
                $continueIndex = 1
            } else {
                # 失效清除：提示并移除该字段
                $config.PSObject.Properties.Remove('lastLaunch')
                Save-WorkingConfig $config
                $invalidLastLaunch = $true
            }
        }
        $menuItems += @(
            "添加账号",
            "添加模型",
            "修改配置",
            "移除模型",
            "移除账号",
            "添加项目目录",
            "环境体检",
            "移除项目目录",
            "退出"
        )

        $selectedIndex = 0
        $maxIndex = $menuItems.Count - 1

        while ($true) {
            $menuFooter = ""
            if ($invalidLastLaunch) {
                $menuFooter = "上次会话启动参数已失效，已清除续接记录"
            } elseif ($script:StartupNotice) {
                $menuFooter = $script:StartupNotice
                $script:StartupNotice = $null
            }
            Show-MenuWithSelection -title "主菜单" -items $menuItems -selectedIndex $selectedIndex -footer $menuFooter

            $newIndex, $selected = Read-KeyInput -selectedIndex $selectedIndex -maxIndex $maxIndex
            if (-not $selected) { $selectedIndex = $newIndex; continue }
            if ($newIndex -eq -1) { # ESC - 保持当前选中项
                continue
            }
            if ($newIndex -eq -2) { # H
                Show-Help
                continue
            }
            $selectedIndex = $newIndex

            if ($selected) {
                if ($selectedIndex -eq 0) {
                    # 使用 Claude
                    $config = Get-WorkingConfig

                    if ($config.projects.Count -eq 0) {
                        Clear-Host
                        Write-Host "=== 使用 Claude ===" -ForegroundColor Green
                        Write-Host ""
                        Write-Host "没有配置项目目录!" -ForegroundColor Yellow
                        Write-Host ""
                        Write-Host "请先添加项目目录。" -ForegroundColor White
                        Write-Host ""
                        Write-Host "按任意键继续..." -ForegroundColor Yellow
                        $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                        continue
                    }

                    # 第一步：选择账号（按使用次数排序）
                    $sortedAccounts = Get-SortedAccounts
                    $accountIndex = 0
                    $accountMax = $sortedAccounts.Count - 1
                    $currentAccountName = $null

                    :accountLoop while ($true) {
                        Show-AccountSelection -selectedIndex $accountIndex -sortedAccounts $sortedAccounts
                        if ($sortedAccounts.Count -eq 0) {
                            $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                            break accountLoop
                        }

                        $newAccountIndex, $accountSelected = Read-KeyInput -selectedIndex $accountIndex -maxIndex $accountMax
                        if (-not $accountSelected) { $accountIndex = $newAccountIndex; continue accountLoop }
                        if ($newAccountIndex -eq -2) { # H - 显示帮助后回到本页
                            Show-Help
                            continue accountLoop
                        }
                        if ($newAccountIndex -eq -1) { # ESC - 返回主菜单
                            break accountLoop
                        }
                        $accountIndex = $newAccountIndex

                        if ($accountSelected) {
                            $selectedAccount = $sortedAccounts[$accountIndex]
                            $accountName = [string](Get-ObjectProperty -Object $selectedAccount -Name 'name')

                            # 增加账号使用次数（延后到启动时与 lastLaunch 合并单次写盘）
                            Update-AccountUsage -AccountName $accountName -delta 1 -NoSave
                            $currentAccountName = $accountName

                            # 重新获取排序后的账号与模型列表
                            $sortedAccounts = Get-SortedAccounts
                            $sortedModels = Get-SortedModels -AccountName $accountName
                            $modelIndex = 0
                            $modelMax = $sortedModels.Count - 1
                            $currentModelId = $null

                            # 第二步：选择模型（账号内按使用次数排序）
                            :modelLoop while ($true) {
                                Show-ModelSelection -selectedIndex $modelIndex -sortedModels $sortedModels -accountName $accountName
                                if ($sortedModels.Count -eq 0) {
                                    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                                    if ($currentAccountName) { Update-AccountUsage -AccountName $currentAccountName -delta -1 }
                                    break accountLoop
                                }

                                $newModelIndex, $modelSelected = Read-KeyInput -selectedIndex $modelIndex -maxIndex $modelMax
                                if (-not $modelSelected) { $modelIndex = $newModelIndex; continue modelLoop }
                                if ($newModelIndex -eq -2) { # H - 显示帮助后回到本页
                                    Show-Help
                                    continue modelLoop
                                }
                                if ($newModelIndex -eq -1) { # ESC - 返回账号选择
                                    # 减少账号使用次数
                                    if ($currentAccountName) { Update-AccountUsage -AccountName $currentAccountName -delta -1 }
                                    # 重新获取排序后的账号列表并查找当前账号的索引
                                    $sortedAccounts = Get-SortedAccounts
                                    $accountIndex = 0
                                    for ($i = 0; $i -lt $sortedAccounts.Count; $i++) {
                                        if ([string](Get-ObjectProperty -Object $sortedAccounts[$i] -Name 'name') -ieq $currentAccountName) {
                                            $accountIndex = $i
                                            break
                                        }
                                    }
                                    $modelIndex = 0
                                    break modelLoop
                                }

                                if ($modelSelected) {
                                    $modelIndex = $newModelIndex
                                    # 获取选中的模型信息
                                    $selectedModel = $sortedModels[$modelIndex]
                                    $modelId = [string](Get-ObjectProperty -Object $selectedModel -Name 'id')
                                    $modelName = [string](Get-ObjectProperty -Object $selectedModel -Name 'name')
                                    if ([string]::IsNullOrWhiteSpace($modelName)) { $modelName = $modelId }

                                    # 增加模型使用次数
                                    Update-ModelUsage -AccountName $accountName -ModelId $modelId -delta 1 -NoSave
                                    $currentModelId = $modelId
                                    $sortedModels = Get-SortedModels -AccountName $accountName

                                    # 第三步：选择项目目录（按使用次数排序）
                                    $sortedProjects = Get-SortedProjects
                                    $dirIndex = 0
                                    $dirMax = $sortedProjects.Count - 1
                                    $currentProjectPath = $null

                                    :dirLoop while ($true) {
                                        Show-DirectorySelection -selectedIndex $dirIndex -accountName $accountName -modelName $modelName -sortedProjects $sortedProjects
                                        if ($sortedProjects.Count -eq 0) {
                                            # 全部目录失效被清理：等待按键后回滚计数，返回主菜单（防空数组击穿）
                                            $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                                            if ($currentModelId) { Update-ModelUsage -AccountName $accountName -ModelId $currentModelId -delta -1 }
                                            if ($currentAccountName) { Update-AccountUsage -AccountName $currentAccountName -delta -1 }
                                            break accountLoop
                                        }

                                        $newDirIndex, $dirSelected = Read-KeyInput -selectedIndex $dirIndex -maxIndex $dirMax
                                        if (-not $dirSelected) { $dirIndex = $newDirIndex; continue dirLoop }
                                        if ($newDirIndex -eq -2) { # H - 显示帮助后回到本页
                                            Show-Help
                                            continue dirLoop
                                        }
                                        if ($newDirIndex -eq -1) { # ESC - 返回模型选择
                                            # 减少模型使用次数
                                            if ($currentModelId) { Update-ModelUsage -AccountName $accountName -ModelId $currentModelId -delta -1 }
                                            # 重新获取排序后的模型列表并查找当前模型的索引
                                            $sortedModels = Get-SortedModels -AccountName $accountName
                                            $modelIndex = 0
                                            for ($i = 0; $i -lt $sortedModels.Count; $i++) {
                                                if ([string](Get-ObjectProperty -Object $sortedModels[$i] -Name 'id') -ieq $currentModelId) {
                                                    $modelIndex = $i
                                                    break
                                                }
                                            }
                                            $dirIndex = 0
                                            break dirLoop
                                        }

                                        if ($dirSelected) {
                                            $dirIndex = $newDirIndex
                                            # 获取选中的项目信息
                                            $selectedProjectInfo = $sortedProjects[$dirIndex]
                                            $selectedProjectPath = $selectedProjectInfo.path

                                            # 增加项目使用次数
                                            Update-ProjectUsage -projectPath $selectedProjectPath -delta 1 -NoSave
                                            $currentProjectPath = $selectedProjectPath
                                            $sortedProjects = Get-SortedProjects

                                            # 第四步：选择权限模式
                                            $config = Get-WorkingConfig
                                            $permIndex = ConvertTo-PermissionModeIndex -DefaultPermission $config.defaultPermission
                                            $permMax = $script:PermissionModes.Count - 1

                                            :permLoop while ($true) {
                                                Show-PermissionSelection -selectedIndex $permIndex -accountName $accountName -modelName $modelName -projectPath $selectedProjectPath

                                                $newPermIndex, $permSelected = Read-KeyInput -selectedIndex $permIndex -maxIndex $permMax
                                                if (-not $permSelected) { $permIndex = $newPermIndex; continue permLoop }
                                                if ($newPermIndex -eq -2) { # H - 显示帮助后回到本页
                                                    Show-Help
                                                    continue permLoop
                                                }
                                                if ($newPermIndex -eq -1) { # ESC - 返回项目选择
                                                    # 减少项目使用次数，并刷新排序列表/重新定位当前项目（否则高亮会指向另一项）
                                                    if ($currentProjectPath) {
                                                        Update-ProjectUsage -projectPath $currentProjectPath -delta -1
                                                        $sortedProjects = Get-SortedProjects
                                                        $dirIndex = 0
                                                        for ($i = 0; $i -lt $sortedProjects.Count; $i++) {
                                                            if ([string]$sortedProjects[$i].path -eq $currentProjectPath) {
                                                                $dirIndex = $i
                                                                break
                                                            }
                                                        }
                                                        $dirMax = $sortedProjects.Count - 1
                                                        $currentProjectPath = $null
                                                    }
                                                    $permIndex = ConvertTo-PermissionModeIndex -DefaultPermission $config.defaultPermission
                                                    break permLoop
                                                }

                                                if ($permSelected) {
                                                    $permIndex = $newPermIndex
                                                    $selectedMode = $script:PermissionModes[$permIndex].mode

                                                    # 复用工作缓存（含待落盘 usage 计数）读取最新账号/模型后启动
                                                    $launchConfig = Get-WorkingConfig
                                                    $launchAccount = Find-Account -Config $launchConfig -AccountName $accountName
                                                    $launchModel = if ($launchAccount) { Find-ModelInAccount -Account $launchAccount -ModelId $modelId } else { $null }
                                                    if (-not $launchAccount -or -not $launchModel) {
                                                        # 与历史行为一致：已选中的使用计数仍然落盘
                                                        Save-WorkingConfig $launchConfig
                                                        Clear-Host
                                                        Write-Host "账号或模型已不存在，无法启动。" -ForegroundColor Red
                                                        Write-Host ""
                                                        Write-Host "按任意键返回主菜单..." -ForegroundColor Yellow
                                                        $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                                                        break accountLoop
                                                    }

                                                    Start-Claude -Account $launchAccount -Model $launchModel -ProjectPath $selectedProjectPath -PermissionMode $selectedMode
                                                    # 预检提前失败/首次写盘失败时用同一内存对象补写 usage 与 lastLaunch，避免重载旧盘丢计数
                                                    if (-not $script:LastLaunchSaved) { Save-WorkingConfig $launchConfig }

                                                    # Claude 退出后返回主菜单
                                                    Clear-Host
                                                    Write-Host "Claude 已退出。" -ForegroundColor Yellow
                                                    Write-Host ""
                                                    Write-Host "按任意键返回主菜单..." -ForegroundColor Yellow
                                                    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                                                    break accountLoop
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                elseif ($continueIndex -ge 0 -and $selectedIndex -eq $continueIndex) {
                    # 继续上次会话：按 lastLaunch.accountName + modelId 解析目标，以 -c 续接，usage 计数同步 +1
                    $config = Get-WorkingConfig
                    $ll = $config.lastLaunch
                    if ($ll) {
                        $llAccountName = [string](Get-ObjectProperty -Object $ll -Name 'accountName')
                        $llModelId = [string](Get-ObjectProperty -Object $ll -Name 'modelId')
                        $llProjectPath = [string](Get-ObjectProperty -Object $ll -Name 'projectPath')
                        $llAccount = Find-Account -Config $config -AccountName $llAccountName
                        $llModel = if ($llAccount) { Find-ModelInAccount -Account $llAccount -ModelId $llModelId } else { $null }

                        # 权限模式校验：失效回退到 defaultPermission 映射
                        $llMode = [string](Get-ObjectProperty -Object $ll -Name 'permissionMode')
                        $modeValid = $false
                        foreach ($pm in $script:PermissionModes) {
                            if ($pm.mode -eq $llMode) { $modeValid = $true; break }
                        }
                        if (-not $modeValid) {
                            $llMode = $script:PermissionModes[(ConvertTo-PermissionModeIndex -DefaultPermission $config.defaultPermission)].mode
                        }

                        if ($llAccount -and $llModel) {
                            Update-AccountUsage -AccountName $llAccountName -delta 1 -NoSave
                            Update-ModelUsage -AccountName $llAccountName -ModelId $llModelId -delta 1 -NoSave
                            Update-ProjectUsage -projectPath $llProjectPath -delta 1 -NoSave

                            Start-Claude -Account $llAccount -Model $llModel -ProjectPath $llProjectPath -PermissionMode $llMode -Continue
                            if (-not $script:LastLaunchSaved) { Save-WorkingConfig $config }

                            Clear-Host
                            Write-Host "Claude 已退出。" -ForegroundColor Yellow
                            Write-Host ""
                            Write-Host "按任意键返回主菜单..." -ForegroundColor Yellow
                            $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                        } else {
                            Remove-ObjectProperty -Object $config -Name 'lastLaunch'
                            Save-WorkingConfig $config
                            Clear-Host
                            Write-Host "上次会话引用的账号或模型已不存在，已清除续接记录。" -ForegroundColor Yellow
                            Write-Host ""
                            Write-Host "按任意键返回主菜单..." -ForegroundColor Yellow
                            $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
                        }
                    }
                }
                else {
                    switch ($menuItems[$selectedIndex]) {
                        "添加账号" { Add-Account }
                        "添加模型" { Add-Model }
                        "修改配置" { Edit-ModelConfig }
                        "移除模型" { Remove-Model }
                        "移除账号" { Remove-Account }
                        "添加项目目录" { Add-ProjectDirectory }
                        "环境体检" { Invoke-EnvironmentCheck }
                        "移除项目目录" { Remove-ProjectDirectory }
                        "退出" {
                            Restore-ScreenEncoding
                            Clear-Host
                            Write-Host "再见!" -ForegroundColor Green
                            exit
                        }
                    }
                }
                break
            }
        }
    }
} catch {
    Clear-ScreenState
    Restore-ScreenEncoding
    Clear-Host
    Write-Host "发生错误: $_" -ForegroundColor Red
    Write-Host ""
    Write-Host "按任意键退出..." -ForegroundColor Yellow
    $null = $host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    }
}

# dot-source 守卫：仅当脚本被直接运行时执行 Bootstrap + Main；
# dot-source（. .\cboot.ps1）只加载函数与当前作用域常量，零输出零交互，可重复加载
if ($MyInvocation.InvocationName -ne '.') {
    try {
        Bootstrap | Out-Null
        if ($script:DirectLaunchArgs) {
            # 必须语句级调用（结果经 $script:DirectLaunchLaunched 上报）：赋值/if 条件捕获会把
            # Start-Claude 内 & claude 的 stdout 重定向进管道，claude 检测到 stdout 非 TTY 后
            # 切入 --print 模式，无 prompt 时报错瞬间退出
            Invoke-DirectLaunch
            if (-not $script:DirectLaunchLaunched) { Main }
        }
        else { Main }
    } finally {
        Clear-ScreenState
        Restore-ScreenEncoding
    }
}
