# Changelog

All notable changes to this project will be documented in this file.

## [1.1.1] - 2026-12-21

### Changed

- **性能：配置读写工作缓存 + 合并落盘** — 新增按 `configPath + 文件戳(LastWriteTimeUtc/Length)` 失效的工作缓存 `Get-WorkingConfig`/`Save-WorkingConfig`；`Main` 与 `Invoke-DirectLaunch` 的账号/模型/项目 usage 更新改为先内存累加（`Update-*Usage -NoSave`），与 `lastLaunch` 在启动时一次写盘；`Bootstrap` 仅在确有字段补全/归一化时写盘，已规范配置启动不再重写整份 JSON；ESC 回滚与直启失败回滚保持原有持久化语义
- **性能：`Format-Json` 线性化** — 用 `StringBuilder` + 缩进表 + 单次行分割替代 `$result +=` 的 O(n²) 拼接与逐行正则；6KB 配置约 2.3ms → 0.6ms，577KB 大配置约 1089ms → 44ms（输出逐字节一致）
- **性能：交互菜单渲染引擎** — 新增 ANSI/VT 单次整屏绘制（支持时）与方向键增量重绘（仅重写旧/新选中两行，稳态约 0.18–0.25ms/次，约 60×）；`Read-KeyInput` 在快速控制台模式下用 `[Console]::ReadKey` 并在内部处理方向键；提供无 VT 控制台 API 路径与重定向/超宽/超高时旧 `Write-Host` 完整回退；输出期间临时切 UTF-8 防 emoji/生僻字变问号，启动子进程/退出前恢复；ANSI 颜色映射与 `Write-Host` 对齐（92/97/93/37/90/96 与 40）
- **性能：其它热路径** — 目录/文件存在性检查由 `Test-Path` 改为 `[System.IO.Directory]::Exists`/`[System.IO.File]::Exists`（PS7 下 `Get-SortedProjects` 约 28ms → 0.3ms）；`Get-Config`/`Save-Config`/effective settings 读写改用 `[System.IO.File]`；`Write-EffectiveSettingsFile` 压缩输出并改用 `Directory.EnumerateFiles` 清扫 >24h 临时文件
- **测试** — Pester 84 → 95 用例：工作缓存命中/文件戳失效/路径隔离、`-NoSave` 批量落盘、`Bootstrap` 无变更不写盘与缺失字段写盘、临时 settings 清理、屏幕行归一化/ANSI 前缀/摘要截断

### Fixed

- **主菜单与四级选择循环 H 键索引污染** — 原 `$index, $selected = Read-KeyInput` 直接把 `-2`（H）写回选中索引，导致高亮丢失、后续方向键/回车错位；现统一用 `$new*Index` 临时变量，H 后保持当前选中项并显示帮助（同样修复「移除项目目录」列表）
- **`Confirm-Cancel` H 键** — 不再把 `-2` 当取消静默返回，改为显示帮助后回到确认页
- **初始化确认页 H 键** — 不再退出确认循环并重开五步向导丢失已输入数据
- **「移除项目目录」确认框** — 改复用统一 `Confirm-YesNoMenu`，修复原手写循环不重绘选中高亮的问题
- **顶层主菜单 ESC** — 保持当前选中项，不再把 `-1` 写入选中索引导致高亮丢失
- **hashtable 项目条目 usageCount 写回** — `Update-ProjectUsage` 改用 `Set-ObjectProperty` 兼容 hashtable 与 PSCustomObject，避免对 hashtable 使用 `Add-Member -Force` 只创建影子属性、落盘丢失使用计数增量
- **空 `projects` 配置重复写盘** — `Bootstrap` 改为直接检查属性存在性，避免 `Get-ObjectProperty` 经管道把 `projects: []` 展开为 `$null` 而误判缺失、每次启动重写整份 JSON
- **写盘失败后的重试路径** — `Save-WorkingConfig` 失败时保留内存工作对象，启动失败补写/回滚直接保存该对象而非重新读取旧盘配置，避免丢失批量 usage 与 `lastLaunch`
- **终端窗口缩放** — 方向键增量更新前校验窗口宽高，尺寸变化时退回整屏重绘
- **权限菜单 ESC 返回项目列表** — 回滚项目使用计数后刷新 `$sortedProjects` 并重新定位当前项目索引，避免高亮/回车落到另一项目
- **宽字符/路径显示边界** — 宽字符宽度守卫保守覆盖 >= U+1100（含 BMP emoji）并遇制表符回退；摘要长路径截断避免劈开 UTF-16 代理对

## [1.1.0] - 2026-12-16

### Added

- **账号化改造（`accounts[]` 结构 v2）** — 启动流程由「模型→项目→权限」升级为「账号→模型→项目→权限」四级；`claude-config.json` 新增 `configVersion`/`accounts[]`/`defaultAccount`，每个账号持有唯一 `name`、账号级 `configFile` 与账号内 `models[]`（id/name/model/aliases/contextWindow/effort/fallbackModel/subagentModel/haikuModel/envOverrides/behavesAs/usageCount）；主菜单新增「添加账号」「移除账号」，ESC 逐级回退并回滚账号/模型/项目使用计数
- **旧版配置自动迁移（`Convert-LegacyConfig`）** — 检测无 `accounts` 且有 `models` 的旧配置时按 `(ANTHROPIC_BASE_URL 去尾斜杠, ANTHROPIC_AUTH_TOKEN)` 凭据归组成账号（缺凭据/不可读条目单独成组）；默认模型所在组排最前并命名 智谱 / 智谱 max / 本地 8095 / OpenCode（重名自动加后缀）；`xxx[1m]max` 类旧 ID 归一为真实模型名并把旧 ID 记入 `aliases`；同组模型 settings 差异保留为 `envOverrides`（null 表示移除）/`haikuModel`/`subagentModel`（含 `!` 严格标记）/`fallbackModel`；`lastLaunch` 按 modelId/configFile 重映射；迁移前备份 `claude-config.json.bak-legacy-<时间戳>`（重名冲突自动避让），备份或写入失败即中止迁移且不覆盖原配置
- **账号级 settings + effective settings 启动机制** — 账号 settings 文件保留凭据、账号级 env（Haiku 槽）与公共配置，剥离按模型受管 env 并托管 `modelPicker`（`replaceBuiltInOptions: true`，按实际模型 id 去重，label + 「上下文窗口 · effort」description）；启动时 `Build-EffectiveSettings` 按所选模型注入 `ANTHROPIC_DEFAULT_OPUS/SONNET/FABLE_MODEL`、`CLAUDE_PROFILE = 账号名/模型名`、子代理模型（`!` → `_FORCE=1`）、窗口 env（200K → `DISABLE_1M_CONTEXT=1`，其余写 `AUTO_COMPACT_WINDOW`；`CLAUDE_CODE_MAX_CONTEXT_TOKENS` 存在时与窗口同步）、模型级 `envOverrides` 与顶层 `model`/`fallbackModel`/`modelPicker`，写入 `%TEMP%\cboot\settings-<guid>.json` 后以 `claude --settings <临时文件> --model <实际模型> --permission-mode <mode> [--effort] [--fallback-model <逗号链>] [-c]` 启动，`finally` 删除临时文件
- **CLI 直启 `-Account`** — 新增 `-Account <账号名>`（去空白、不区分大小写）；`Resolve-LaunchTarget` 统一解析：`-Model` 在账号内按 `id > aliases > 实际模型名 > 显示名称` 匹配；未提供 `-Account` 时跨账号搜索，唯一命中直接使用、跨账号重名优先 `defaultAccount`、歧义报错提示 `-Account`；未提供 `-Model` 时默认账号取 `defaultModel`、其他账号取首个模型；旧用法 `-Model/-Project/-Permission` 完全兼容（迁移后旧 max 后缀 ID 经 `aliases` 继续可用）
- **「继续上次会话」账号化** — `lastLaunch` 新增 `accountName`；续接前按 `accountName + modelId` 解析账号与模型，失效自动清除并提示；usage 计数含账号层
- **配置校验增强（`Bootstrap`）** — 校验账号名称唯一性、模型 ID 账号内唯一性并支持逐项修复（重复名称/重复 ID 引导重命名，保留名与非法文件名拒绝）；「重新初始化」等错误菜单的 ESC 改为安全退出，不再误触销毁性选项；初始化向导取消时干净退出，不再落入「配置读取失败」错误页
- **账号 settings 文件名保留名校验（`Test-ValidAccountConfigFileName`）** — 拒绝 `claude-config.json`、`settings.json`、`settings.local.json`、自定义配置路径同名、路径分隔符、`.`/`..` 与非 `.json` 名，防止明文 token 写入配置/全局文件
- **账号级 settings 示例模板** — `config/settings/settings-account-zhipu-pro.example.json`（由 `New-AccountSettingsTemplate` 在隔离环境生成，与运行产物逐字段一致）；`config/claude-config.example.json` 改为账号结构

### Changed

- **直启失败回滚** — `Start-Claude` 晚期预检失败（账号 settings 缺失 / claude 不可用 / 切目录失败等）经 `$script:LaunchSucceeded` 上报，`Invoke-DirectLaunch` 回滚账号/模型/项目使用计数并保持未启动状态，由入口回退主菜单（不再「窗口闪退 + 虚增使用统计」）
- **迁移备份顺序前移** — 旧配置备份（含冲突避让与失败中止）移至任何账号 settings 文件落盘之前，迁移中止不再留下含凭据的孤儿 `settings-account-*.json`
- **凭据类 env 不入配置** — 迁移 envOverrides 差异过滤 `TOKEN|SECRET|PASSWORD|API_KEY|CUSTOM_HEADERS|BEARER|AUTHORIZATION` 键（如 `ANTHROPIC_API_KEY`），`claude-config.json` 及备份保证无任何密钥值；迁移回退路径的账号 configFile 增加保留名/占用校验
- **临时文件自愈** — `%TEMP%\cboot` 下超过 24h 的残留临时 settings（进程被强杀时 `finally` 不执行）在下次生成前自动清扫
- **`.gitignore` 兜底** — 排除 `.tmp-edit/`、`.tmp-test/`、`.wolf/`，防止 `git add .` 把真实密钥副本带入仓库历史
- **Remove-ProjectDirectory H 键修复** — 旧代码遗留的裸键盘循环按 H（-2）会穿透为倒数第二项，现与其他菜单一致显示帮助后回到本页
- **CI 双运行时测试** — 新增 Windows PowerShell 5.1 Pester job（钉版 5.7.1），运行时级行为分歧不再只有 pwsh 半边被验证
- **使用统计与排序账号作用域化** — `Update-ModelUsage` 改为 `-AccountName -ModelId`（跨账号同名模型互不影响），新增 `Update-AccountUsage`；`Get-SortedModels -AccountName` 账号内排序，新增 `Get-SortedAccounts`
- **「修改配置」两级化（`Edit-ModelConfig`）** — 账号 → 账号设置（名称/密钥/Base URL/Haiku 槽，改名联动 `defaultAccount`/`lastLaunch`）或模型设置（显示名称/实际模型名/上下文窗口/effort/fallback/子代理/Haiku 覆盖）；名称/实际模型/窗口/effort 变更后自动同步账号 settings 的 `modelPicker`
- **移除账号/模型的安全化** — 移除账号时检查 settings 文件无其他账号引用才删除；移除模型同步清除指向它的 `lastLaunch` 并同步 `modelPicker`；删除配置（`Remove-ConfigAndSettings`）同时收集 `accounts[].configFile`（兼容旧 `models[].configFile`）
- **`Build-EffectiveSettings` 自愈** — 生成前剥离账号基础中残留的按模型受管键（兼容迁移回退沿用旧 per-model settings 的场景），模型未配置子代理时不再泄漏基础文件中的旧 `CLAUDE_CODE_SUBAGENT_MODEL(_FORCE)`
- **密钥遮蔽（`Get-MaskedToken`）** — 固定显示 `****` + 末 4 位，不再按前 8 位截取暴露大部分密钥
- **文档与模板** — README/CLAUDE.md 全面更新为账号化流程与字段表；`config/claude-config.example.json` 升级为 accounts 结构；旧版按模型 settings 模板保留为公共配置模板来源（可手动清理）
- **测试** — `tests/cboot.Tests.ps1` 28 → 84 用例：effective settings 各 env 组合、迁移（分组/归一/envOverrides/lastLaunch/备份/命名冲突/大小写敏感凭据/Haiku 不借用）、`Resolve-LaunchTarget`（跨账号/歧义/默认优先）、排序单元素、窗口 env、文件名守卫、`@(Get-AccountModelsList)` 嵌套防回归源码断言、BOM 守卫

### Fixed

- **`Get-ObjectProperty` 数组解包陷阱的调用侧修复** — 该辅助函数返回数组属性时会被 PowerShell 输出枚举解包（单元素数组变标量），`Bootstrap` 校验改用 `$config.accounts` / `$a.models` 直接属性访问（`ConvertFrom-Json` 嵌套数组原样保留），修复单账号/单模型配置被误判为「accounts 为空或不存在」进入不可恢复错误
- **`Add-Model`/`Remove-Model` 嵌套数组损坏** — `Get-AccountModelsList` 已用 `,@()` 保护返回数组，调用侧再套 `@()` 会把整个模型数组嵌套成单元素，导致添加模型后 `claude-config.json` 的 models 变成 `[[...],{...}]`、账号 settings `model` 被置空；移除模型静默无效并可能改错 `defaultModel`。已去除多余包裹并新增源码断言防回归
- **迁移健壮性** — 凭据分组键改为大小写敏感比较（token 仅大小写不同不再误合并）；max 归一的新 id 取真实模型名原大小写；`model` 字段判定与 env/HAIKU 差异比较改大小写敏感；账号级 Haiku 槽仅取基础模型值、不再借用其他模型的 HAIKU，基础无 Haiku 时账号 settings 不残留空键；默认模型条目重排到账号首位，使账号 settings 顶层 `model` 与 `defaultModel` 一致
- **`Get-ModelProfileLabel`** — 账号名与模型名相同时也输出 `账号名/模型名`（与 `CLAUDE_PROFILE` 约定一致）
- **交互菜单 H 键索引残留** — `Select-IndexFromMenu`/`Confirm-YesNoMenu` 按 H 后不再把 `-2` 留在选中索引（此前会导致高亮丢失、回车重开帮助或误取消）

## [1.0.12] - 2026-10-28

### Added

- **权限六模式** — 权限选择由二态升级为 `--permission-mode` 六取值（default/acceptEdits/plan/auto/bypassPermissions/dontAsk，附中文说明），`Start-Claude` 移除 `--dangerously-skip-permissions` 硬编码分支统一走 `--permission-mode`；`defaultPermission` 字段保持 yes/no 存储不变，向后兼容映射为菜单默认选中项（yes→bypassPermissions、no→default）
- **会话续接组合启动** — `claude-config.json` 新增可选 `lastLaunch` 字段，启动成功后记录参数；主菜单显示「继续上次会话」（`claude --settings <file> --permission-mode <mode> -c`），usage 计数同步 +1；`lastLaunch` 失效时提示并自动清除。官方文档确认 `--resume/--continue` 不还原 `--settings` 等启动参数，组合启动是启动器必要封装
- **CLI 参数直启** — 支持 `cboot.ps1 -Model <id> -Project <path> -Permission <mode>` 跳过菜单直启（任一参数缺省回退默认值，校验失败回退主菜单）；`Start-Claude` 新增 `-ExtraArgs` 数组参数以 `& claude @extraArgs` 展开，`cboot.cmd` 的 `%*` 端到端透传
- **effort 与 fallbackModel 透传** — `models[]` 新增可选 `effort`/`fallbackModel` 字段，启动时透传 `--effort`/`--fallback-model`；添加与编辑向导支持设置（留空跳过，编辑输入 null 清除）
- **环境体检** — 主菜单新增入口：claude 版本与 npm 最新版比较、settings-*.json 废弃键扫描（废弃键清单首项 teammateDefaultModel）、`claude auth status` 登录状态检测（旧版无该子命令时降级提示）
- **子代理模型手动定制通道** — 替代被 Claude Code v2.1.234 移除的 teammateDefaultModel：Add-Model/Edit-ModelConfig 新增「子代理模型」可选输入，写入 `env.CLAUDE_CODE_SUBAGENT_MODEL`（值尾加 `!` 同时写入 `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1` 严格生效，要求 Claude Code ≥2.1.257）
- **新增 glm-5.3[1m] 模板** — `config/settings/settings-glm-5.3[1m].example.json`（OPUS/SONNET=glm-5.3[1m]、HAIKU=glm-5.3-flash[1m]、AUTO_COMPACT_WINDOW=1000000、CLAUDE_PROFILE=glm-5.3[1m]）
- **CI 双守卫** — 新增 `.github/workflows/ci.yml`（windows-latest）：全部 .ps1 UTF-8 with BOM 扫描、PS 5.1 AST 解析 0 错误（pwsh 复跑双保险）、Pester 测试任务——将 v1.0.9 编码事故转化为不可复发
- **Pester 单元测试** — `tests/cboot.Tests.ps1`（Pester 5.x，20 用例）：Format-Json、Parse-ContextWindow 边界、Set-ContextWindowEnv 各档位 env 组合、Get-Config/Save-Config roundtrip 与旧配置兼容、defaultPermission 六模式映射

### Changed

- **模板全面刷新（隔离环境重生成）** — 全部 example 与 `New-SettingsTemplate` 硬编码母版逐字段一致：env 补齐 `CLAUDE_PROFILE`、`CLAUDE_CODE_AUTO_COMPACT_WINDOW`、`CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK=1`（防 ≥2.1.312 静默换模型）；全部模板 HAIKU 槽统一 `glm-5.3-flash[1m]`（该槽跑后台任务，不跟随主模型世代），运行时 Haiku 槽默认值同步修复；`claude-config.example.json` 补齐 `models[].contextWindow`
- **封装 Main 入口 + dot-source 守卫** — 顶层交互代码封装为 `Bootstrap`/`Main` 函数，脚本末尾守卫仅直跑时执行；dot-source 零输出零交互可重复加载，为 Pester 铺路；`Start-Claude` 配置路径改用 `$CONFIG_DIR`（尊重自定义配置目录）
- **README 补全** — 新章节：权限模式、会话续接、CLI 参数直启、settings env 与 shell 环境变量优先级（含 Desktop/launch environment、managed settings、禁设清单例外）、明确不做清单（fast-mode 预设/中途切换代理/用量面板）、维护性（每季度复查 issue #30031/#18435）、运行测试；移除已废弃的 teammateDefaultModel 功能描述

### Fixed

- **claude 启动瞬退（--print 模式误入）** — `Start-Claude` 中 `& claude @claudeArgs | Out-Host` 把 stdout 变成管道，claude 检测 stdout 非 TTY 后自动切入 `--print` 非交互模式，无 prompt 时报 `Error: Input must be provided either through stdin or as a prompt argument when using --print` 瞬间退出（录屏 + 管道阴性对照复现实证），表现为选完权限模式回车后「Claude 已退出」。修复：移除管道恢复语句级直调 `& claude @claudeArgs`（继承控制台 TTY，与 v1.0.11 行为一致）；同根问题 `cboot.cmd -Model/-Project/-Permission` 直启路径的 `$launched = Invoke-DirectLaunch` 赋值捕获一并消除（改语句级调用，结果经 `$script:DirectLaunchLaunched` 上报）；`tests/cboot.Tests.ps1` 新增 3 个源码断言回归用例（AST 0 错误 / claude 直调行无管道 / 直启无赋值捕获）防止复发
- **上下文窗口 env 语义修复（验证驱动）** — 实测确认 `CLAUDE_CODE_DISABLE_1M_CONTEXT=1` 会把 1M 原生模型压回 200K，且官方对压缩阈值有 min(阈值, 有效窗口) 钳制、无溢出风险；`Set-ContextWindowEnv` 改为仅显式选 200K 时写 `DISABLE_1M_CONTEXT` 并清除 `AUTO_COMPACT_WINDOW`，其余窗口只写 `AUTO_COMPACT_WINDOW`，消除「窗口 200K + 压缩阈值 500K」的矛盾组合
- **ENABLE_TOOL_SEARCH 取值规范** — `"0"` 非官方取值（二进制解析 falsy 集合为 0/false/no/off，与意图一致但非文档化），统一改为 `"false"`

### Removed

- **teammateDefaultModel / teammateMode 死键清理** — cboot.ps1 全部 11 处 teammate 代码删除（向导步骤 7 步重排为 6 步），5 个 settings 模板中的 teammate 字段删除；Initialize-Config/Add-Model Haiku 槽默认值由旗舰模型改为 `glm-5.3-flash[1m]`

## [1.0.11] - 2026-08-29

### Added

- **套餐标记 `CLAUDE_PROFILE` 自动写入** — `New-SettingsTemplate`（新建配置模板）与 `Add-Model`（配置文件已存在的更新分支）现在自动将条目 id 写入 settings 的 `env.CLAUDE_PROFILE`。配合 ccstatusline 的 `custom-command` widget（`node -e "process.stdout.write(process.env.CLAUDE_PROFILE||'')"`）可在 statusline 常驻显示当前窗口启动时所选的套餐，解决多套餐共用同一主模型名（如 `glm-5.3[1m]` 与其 max 套餐）时无法区分的问题；未写入该变量的配置（如裸启动的默认 settings.json）标签段自动隐藏。注意：模板从现有 settings 文件读入时为 PSCustomObject，对不存在属性直接赋值会抛错，故按 `Set-ContextWindowEnv` 同款双分支写法（hashtable 索引 / `Add-Member -Force`）

## [1.0.10] - 2026-06-15

### Fixed

- **cboot.ps1 编码恢复为 UTF-8 with BOM** — v1.0.9 误将 `cboot.ps1` 改为 UTF-8 无 BOM，导致 Windows PowerShell 5.1（双击 `cboot.cmd` / `powershell.exe` 默认环境）对无 BOM 的 `.ps1` 按系统 ANSI 代码页（中文系统为 GBK/CP936）解码，中文 UTF-8 字节中的 `0x22`/`0x7D`/`0x29` 等被 GBK 解码后打乱字符串终止符与大括号配对，触发 37 条 AST 解析错误（Line 356/357/370/372 等），脚本根本未能解析、PowerShell 立即退出，表现为窗口一闪而过。现已恢复为 UTF-8 with BOM（首字节 `EF BB BF`），PS 5.1 AST 解析 0 错误、PS 7 无回归。内容除新增 3 字节 BOM 外逐字节不变（与 v1.0.9 文本完全一致）

## [1.0.9] - 2026-06-13

### Added

- **glm-5.2 模型配置模板** — 新增 `config/settings/settings-glm-5.2[1m].example.json`，`ANTHROPIC_DEFAULT_SONNET_MODEL` / `OPUS_MODEL` 设为 `glm-5.2[1m]`、`HAIKU_MODEL` 设为 `glm-4.5-air`、`CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000`，开启 GLM 1M 上下文窗口，供初始化与添加模型时直接选用

### Changed

- **README 配置示例升级为 glm-5.2[1m]** — `claude-config.json` 与 `settings-*.json` 示例由 glm-5.1 更新为 glm-5.2[1m]；新增 GLM 1M 上下文窗口（`[1m]` 后缀 + `CLAUDE_CODE_AUTO_COMPACT_WINDOW`）与 `/effort` 思考强度切换说明；项目结构与模板列表补列 glm-5.2 模板

### Fixed

- **路径参数统一改用 `-LiteralPath`** — `cboot.ps1` 中全部 `Test-Path` / `Get-Content` / `Set-Content` / `Remove-Item` 路径参数改用 `-LiteralPath`（约 18 处），防止配置/项目路径含特殊字符（方括号 `[]`、空格）被 PowerShell 当通配符解析导致命令失败
- **移除 cboot.ps1 文件开头 UTF-8 BOM**

## [1.0.8] - 2026-06-11

### Fixed

- **1M 上下文窗口误删 CLAUDE_CODE_AUTO_COMPACT_WINDOW 字段（WP-010 回归修复）** — 修复 `Set-ContextWindowEnv` 的 `>=1M` 分支（WP-010 引入）将 `CLAUDE_CODE_AUTO_COMPACT_WINDOW` 一并移除的问题。该字段应始终等于上下文窗口大小，故 1M 场景现正确设为 `1000000`，仅在 `<1M` 时额外设置 `CLAUDE_CODE_DISABLE_1M_CONTEXT=1`。修正 hashtable 与 PSCustomObject 两类型路径的 `>=1M` 分支，`<1M` 分支与 `DISABLE_1M_CONTEXT` 移除逻辑保持不变

## [1.0.7] - 2026-06-11

### Fixed

- **1M 上下文窗口新建模型残留 DISABLE_1M_CONTEXT / AUTO_COMPACT_WINDOW** — 修复 `New-SettingsTemplate` 在用户填写 1M 上下文窗口、复用含 200K 残留字段的旧模板时，未清除模板遗留的 `CLAUDE_CODE_DISABLE_1M_CONTEXT` 与 `CLAUDE_CODE_AUTO_COMPACT_WINDOW`（导致出现 `200000` 残留值）的问题。`>=1M` 分支现正确移除两字段，且兼容 hashtable 与 PSCustomObject 两种模板类型

### Changed

- **抽取 `Set-ContextWindowEnv` 辅助函数** — 将 `New-SettingsTemplate` / `Add-Model` / `Edit-ModelConfig` 三处重复的上下文窗口 env 设置/移除逻辑统一抽取为 `Set-ContextWindowEnv`，既修复 `New-SettingsTemplate` 的遗漏，又消除三处重复逻辑，防止后续新增调用点时再次遗漏

## [1.0.6] - 2026-06-04

### Added

- **Teammate 默认模型配置** — 支持在 settings 中设置 `teammateDefaultModel` 和 `teammateMode`，控制 Claude Code 的 teammate 子代理使用指定模型。涉及 `cboot.ps1` 6 处修改 + 4 个 settings 模板文件：
  - `New-SettingsTemplate` 新增 `-teammateModel` 参数，模板生成时写入 `teammateDefaultModel` / `teammateMode`
  - `Initialize-Config` 新增步骤 3/7 交互输入 Teammate 模型（步骤从 6 步扩展为 7 步）
  - `Add-Model` 新增 Teammate 模型输入，已有配置文件更新时写入 teammate 字段
  - `Edit-ModelConfig` 编辑菜单新增「Teammate 模型」选项，支持修改或输入 `null` 清除为系统默认

## [1.0.5] - 2026-05-20

### Changed

- **statusLine 配置模板迁移** — 将所有 statusLine 从 `ccsp --preset MBTC --theme powerline` 迁移到 `ccstatusline`，新增 `refreshInterval: 10` 属性。涉及 4 个 settings 模板文件和 `cboot.ps1` 共 10 处更新

## [1.0.4] - 2026-05-17

### Fixed

- **CLAUDE_CODE_DISABLE_1M_CONTEXT 属性设置异常** — 修复 `Add-Model` 和 `Edit-ModelConfig` 中直接赋值 `CLAUDE_CODE_DISABLE_1M_CONTEXT` / `CLAUDE_CODE_AUTO_COMPACT_WINDOW` 在旧版 settings 文件（无对应属性）时抛出异常的问题，改用 `Add-Member -Force` 设置属性、先检查存在性再 `Remove`

## [1.0.3] - 2026-05-11

### Changed

- **移除上下文窗口 90% 比例设定** — 上下文窗口值不再乘以 0.9，直接使用用户填写的原始值（如填 200K 则设为 200000）

## [1.0.2] - 2026-05-07

### Added

- **上下文窗口设置** — 初始化和添加模型时支持设置上下文窗口大小（如 200K、500K、1M），自动配置 `CLAUDE_CODE_DISABLE_1M_CONTEXT` 和 `CLAUDE_CODE_AUTO_COMPACT_WINDOW` 环境变量
- **配置文件编辑功能** — 主菜单新增「修改配置」选项，支持交互式编辑 API 密钥、Base URL、模型映射、上下文窗口等字段，ESC 可安全返回

### Fixed

- **contextWindow 属性设置异常** — 修复旧配置（无 contextWindow 字段）时编辑上下文窗口报错的问题，改用 `Add-Member -Force` 安全设置属性

## [1.0.1] - 2026-04-26

### Added

- **批处理启动器 `cboot.cmd`** — 支持双击运行，自动绕过 PowerShell 执行策略，方便新用户零门槛启动

## [1.0.0] - 2025-04-25

### Added

- **首次运行引导初始化配置** — 首次启动 `cboot.ps1` 时自动检测配置缺失，引导用户完成 5 步初始化：
  - 步骤 1/5：配置模型基础信息（模型 ID、显示名称）
  - 步骤 2/5：配置 API 参数（密钥、Base URL、模型映射）
  - 步骤 3/5：选择默认权限（是否允许所有操作）
  - 步骤 4/5：设置项目目录路径（可跳过）
  - 步骤 5/5：确认并生成配置文件
- 配置文件自动生成到 `~/.claude/` 目录，包含 `claude-config.json` 和对应的 `settings-*.json`
- 支持从 `config/` 目录示例配置快速初始化
- 模型运行时添加/移除管理
- 项目目录添加/移除管理，自动清理无效路径
- 交互式菜单：方向键导航、回车选择、ESC 返回
- 多模型按使用频率智能排序
- 使用统计持久化记录
- 配置缺失时提供逐项修复选项
