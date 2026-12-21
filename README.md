# cboot

[![Version](https://img.shields.io/badge/version-1.1.1-blue)](https://github.com/ph419/cboot) [![License: MIT](https://img.shields.io/badge/license-MIT-green)](LICENSE)

一个 PowerShell 版 Claude Code 交互式启动器，支持多账号管理、账号内多模型切换、项目管理、权限控制和智能排序。

## 功能特性

- **交互式菜单** — 方向键导航，回车选择，ESC 返回
- **多账号支持** — 账号（凭据 + 账号级 settings 文件）为一级管理单位，一个账号下配置多个模型
- **多模型支持** — 账号内多模型切换，账号/模型/项目三级按使用频率智能排序
- **账号/模型管理** — 运行时添加/移除账号与模型，自动生成账号级 settings（含 `modelPicker` 会话内 `/model` 选择器）
- **旧配置自动迁移** — 检测旧版扁平 `models[]` 配置时按凭据自动归组迁移为账号结构，迁移前自动备份
- **项目管理** — 添加/移除项目目录，自动清理无效路径
- **权限六模式** — `--permission-mode` 六种取值任选：default / acceptEdits / plan / auto / bypassPermissions / dontAsk
- **会话续接** — 主菜单「继续上次会话」一键以 `-c` 续接上次启动（账号 + 目录 + 套餐组合）
- **CLI 参数直启** — `-Account/-Model/-Project/-Permission` 跳过菜单直接启动
- **环境体检** — claude 版本比较、settings 废弃键扫描、登录状态检测
- **使用统计** — 记录账号、模型和项目的使用频率，常用项自动排到前面
- **配置修复** — 自动检测配置缺失并提供逐项修复或重新初始化
- **单元测试** — Pester 测试套件（95 用例，pwsh + Windows PowerShell 5.1 双运行时）+ GitHub Actions 守卫（BOM / 双运行时 AST 解析 / 双运行时测试）

## 快速开始

### 前置要求

- Windows PowerShell 5.1+
- [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code) 已安装并可用

### 安装

```powershell
# 克隆项目
git clone https://github.com/ph419/cboot.git
cd cboot
```

### 使用

```powershell
# PowerShell 中运行
.\cboot.ps1

# 或双击 cboot.cmd 直接启动（自动绕过执行策略）
```

首次运行时，cboot 会引导你完成初始化（账号信息与 API 参数 → 首个模型 → 默认权限 → 项目目录 → 确认保存）。

启动后进入交互式菜单：

```
=== Claude 启动器 ===

主菜单

  使用 Claude
  继续上次会话
  添加账号
  添加模型
  修改配置
  移除模型
  移除账号
  添加项目目录
  环境体检
  移除项目目录
  退出

使用方向键导航，回车选择，ESC取消，H获取帮助
```

操作流程：选择账号 → 选择模型 → 选择项目目录 → 选择权限 → 启动 Claude Code

### 使用示例

首次运行时，cboot 会引导你完成初始化配置：

**初始化配置流程（账号信息 → 首个模型 → 权限 → 项目目录）**

![初始化配置流程](docs/1.png)

**确认配置并生成文件**

![配置确认](docs/2.png)

> 注：截图为旧版向导界面，新版本步骤已精简（账号 + 首个模型，其余字段取默认值，可随后在「修改配置」中调整）。





## 配置说明

### claude-config.json

启动器主配置文件：

```json
{
    "configVersion": 2,
    "accounts": [
        {
            "name": "智谱pro",
            "configFile": "settings-account-zhipu-pro.json",
            "usageCount": 0,
            "models": [
                {
                    "id": "glm-5.3[1m]",
                    "name": "glm-5.3[1m]",
                    "contextWindow": "1M",
                    "usageCount": 0
                },
                {
                    "id": "glm-5.4[1m]",
                    "name": "glm-5.4[1m]",
                    "contextWindow": "500K",
                    "effort": "max",
                    "fallbackModel": "glm-5.3-flash[1m]",
                    "subagentModel": "glm-5.3-flash[1m]!",
                    "usageCount": 0
                }
            ]
        }
    ],
    "defaultAccount": "智谱pro",
    "defaultModel": "glm-5.3[1m]",
    "defaultPermission": "yes",
    "projects": [
        {
            "path": "C:\\Users\\YourName\\projects\\my-project",
            "usageCount": 0
        }
    ],
    "lastLaunch": {
        "accountName": "智谱pro",
        "modelId": "glm-5.3[1m]",
        "modelName": "glm-5.3[1m]",
        "configFile": "settings-account-zhipu-pro.json",
        "projectPath": "C:\\Users\\YourName\\projects\\my-project",
        "permissionMode": "bypassPermissions",
        "timestamp": "2026-12-16 12:00:00"
    }
}
```

| 字段 | 说明 |
|------|------|
| `configVersion` | 配置结构版本（账号结构为 `2`，自动迁移后写入） |
| `accounts` | 账号列表；每个账号需要唯一 `name`（大小写不敏感）、`configFile`、非空 `models` |
| `accounts[].configFile` | 账号级 settings 文件名（凭据与公共配置所在；token 不写入本配置文件） |
| `accounts[].models[].id` | 模型选择 ID（账号内唯一） |
| `accounts[].models[].model` | 可选。实际请求的模型名，缺省同 `id`（兼容旧 ID/同实际模型多档位） |
| `accounts[].models[].aliases` | 可选。旧 ID 别名列表（迁移 max 后缀归一时自动写入，CLI 直启兼容） |
| `accounts[].models[].contextWindow` | 上下文窗口（`200K`/`500K`/`1M`），启动时生成对应窗口 env |
| `accounts[].models[].effort` | 可选。启动时透传 `--effort`（如 `high`/`max`） |
| `accounts[].models[].fallbackModel` | 可选。逗号分隔多个；启动时透传 `--fallback-model` 并写入 effective settings |
| `accounts[].models[].subagentModel` | 可选。子代理模型（尾加 `!` 严格生效 → `CLAUDE_CODE_SUBAGENT_MODEL_FORCE=1`） |
| `accounts[].models[].haikuModel` | 可选。该模型的 Haiku 槽覆盖，缺省用账号 settings 的 `ANTHROPIC_DEFAULT_HAIKU_MODEL` |
| `accounts[].models[].envOverrides` | 可选。模型级 env 差异（迁移保留，如 `CLAUDE_CODE_MAX_CONTEXT_TOKENS`；值为 `null` 表示移除该键） |
| `accounts[].models[].behavesAs` | 可选。`modelPicker` 行为映射；默认不写（避免改变 thinking 模式） |
| `defaultAccount` / `defaultModel` | 默认账号与默认模型（`defaultModel` 必须属于 `defaultAccount`） |
| `defaultPermission` | 默认权限模式（`yes`/`no` 存储，向后兼容映射为菜单默认选中项：`yes`→`bypassPermissions`、`no`→`default`） |
| `projects` | 项目目录列表 |
| `lastLaunch` | 可选。上次启动参数快照（含 `accountName`），主菜单据此显示「继续上次会话」；账号/模型/配置文件/项目目录失效时自动清除 |

### settings-account-*.json（账号级 settings）

每个账号对应一个完整的 Claude Code settings 文件，包含凭据（`ANTHROPIC_AUTH_TOKEN` / `ANTHROPIC_BASE_URL`）、账号级 env（如 `ANTHROPIC_DEFAULT_HAIKU_MODEL`）、`modelPicker` 与公共配置（permissions / hooks / statusLine 等）。完整示例见 [`config/settings/settings-account-zhipu-pro.example.json`](config/settings/settings-account-zhipu-pro.example.json)。

关键约定：

- **凭据只存放在账号 settings 文件**——`claude-config.json`、其备份与日志中均不含 token
- **按模型动态注入的 env 不落入账号 settings**：`ANTHROPIC_DEFAULT_OPUS/SONNET/FABLE_MODEL`、`CLAUDE_PROFILE`、`CLAUDE_CODE_SUBAGENT_MODEL(_FORCE)`、`CLAUDE_CODE_AUTO_COMPACT_WINDOW`、`CLAUDE_CODE_DISABLE_1M_CONTEXT` 由 cboot 在启动时按所选模型生成 effective settings 临时文件（`%TEMP%\cboot\settings-*.json`，claude 退出后自动删除）
- **`modelPicker` 由 cboot 整份托管**：`replaceBuiltInOptions: true` + 账号全部模型（按实际模型 id 去重；label 为模型名，description 为「上下文窗口 · effort」）。会话内 `/model` 即可切换同账号下的模型；手工修改该字段会在下次启动/同步时被覆盖
- **顶层 `model`** 为账号默认模型（账号首个模型；默认账号与 `defaultModel` 保持一致）

#### 模型槽位与窗口 env 语义

| env | 说明 |
|------|------|
| `ANTHROPIC_AUTH_TOKEN` / `ANTHROPIC_BASE_URL` | 凭据（账号 settings 内） |
| `ANTHROPIC_DEFAULT_OPUS/SONNET/FABLE_MODEL` | 启动时统一置为所选模型的实际模型名 |
| `ANTHROPIC_DEFAULT_HAIKU_MODEL` | **Haiku 槽跑后台任务**（标题生成、状态摘要等），账号级配置，建议 flash 级模型；模型条目可用 `haikuModel` 覆盖 |
| `CLAUDE_PROFILE` | 套餐标记 `账号名/模型名`，statusline custom-command widget 读取用于区分多套餐 |
| `CLAUDE_CODE_SUBAGENT_MODEL(_FORCE)` | 子代理模型（来自模型条目 `subagentModel`，`!` 后缀 → `_FORCE=1` 严格生效，要求 Claude Code ≥2.1.257） |
| `CLAUDE_CODE_AUTO_COMPACT_WINDOW` / `CLAUDE_CODE_DISABLE_1M_CONTEXT` | 窗口语义：显式 `200K` → 写 `DISABLE_1M_CONTEXT=1` 并移除压缩阈值；其余窗口写 `AUTO_COMPACT_WINDOW=<size>`。若账号/模型差异中存在 `CLAUDE_CODE_MAX_CONTEXT_TOKENS`（本地网关迁移保留），启动时自动与所选窗口同步 |
| `CLAUDE_CODE_DISABLE_REFUSAL_FALLBACK` | 模板内置 `1`，防止 Claude Code ≥2.1.312 在 refusal 时静默切换到官方模型 |
| `ENABLE_TOOL_SEARCH` | 模板内置 `"false"`（官方文档化取值；`"0"` 非文档化取值） |

#### GLM 1M 上下文与 effort 切换

GLM-5.2 支持通过模型名后缀开启 1M 上下文窗口，并可在会话中切换思考强度：

- **1M 上下文**：模型名加 `[1m]` 后缀（即 `glm-5.2[1m]`）开启 GLM 1M 上下文，需同时设置 `CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000`。在 cboot 初始化或添加模型时，将上下文窗口填写为 `1M`，会自动配置这两项；填 `500K` 则只写压缩阈值（1M 能力保留），填 `200K` 则写 `CLAUDE_CODE_DISABLE_1M_CONTEXT=1` 把 1M 原生模型压回标准窗口。
- **effort 思考强度**：Claude Code 会话中输入 `/effort` 切换思考强度，映射关系如下：

| Claude Code 中的 effort | GLM-5.2 实际映射 |
|---|---|
| low / medium / high（默认） | high |
| xhigh / max / ultracode | max |

> 💡 Coding 任务推荐切换至 `max` effort，以获取更深度的推理与更稳定的复杂任务表现。

## 快捷键

| 按键 | 功能 |
|------|------|
| ↑/↓ | 导航选项 |
| Enter | 选择当前项（使用次数 +1） |
| ESC | 返回上一级（使用次数 -1） |
| H | 显示帮助信息 |

## 权限模式

权限选择菜单对应 `--permission-mode` 的六种取值（`manual` 为 `default` 的 CLI 别名，需 v2.1.200+，不单列）：

| 模式 | 行为 |
|------|------|
| `default` | 手动审查：每个权限逐一确认（Claude Code 默认） |
| `acceptEdits` | 自动接受文件编辑及常见文件命令（mkdir/mv/cp 等），其余仍需确认 |
| `plan` | 只读计划模式：研究与提案，不修改文件 |
| `auto` | 常规操作直接执行，由分类器模型后台审查拦截高危动作 |
| `bypassPermissions` | 跳过所有权限检查（高危，建议仅限容器/VM） |
| `dontAsk` | 未预授权的操作直接拒绝，会话永不等待（适合 CI） |

> 注意：`auto` 与 `bypassPermissions` 写入项目级 `.claude/settings(.local).json` 不生效，必须以命令行参数传递——cboot 正是统一走 `--permission-mode` 传参。`bypassPermissions` 等价于旧的 `--dangerously-skip-permissions`（已移除该硬编码分支）。

## 会话续接

官方文档明确 `--resume`/`--continue` 不还原原始启动的 `--settings` 等参数——「账号 + 目录 + 套餐 + 续接」组合启动是 cboot 的必要封装。每次启动成功后，cboot 会把本次参数（accountName/modelId/modelName/configFile/projectPath/permissionMode/timestamp）写入 `claude-config.json` 的 `lastLaunch` 字段，主菜单随之显示「继续上次会话」：

- 选择后按 `accountName + modelId` 重新解析账号与模型，以 `claude --settings <有效配置> --model <实际模型> --permission-mode <mode> -c` 续接，账号/模型/项目使用计数同步 +1
- 引用的账号/模型/settings 文件或项目目录失效时，自动清除该字段并在菜单底部提示

## CLI 参数直启

```powershell
# 指定账号 + 模型 + 项目直启（跳过菜单）
.\cboot.ps1 -Account "智谱pro" -Model "glm-5.4[1m]" -Project "D:\my-project"

# 只指定模型（项目取使用次数最高的有效目录；模型跨账号重名时优先 defaultAccount）
.\cboot.ps1 -Model "glm-5.3[1m]"

# 兼容旧版 max 后缀 ID（迁移后记入 aliases，仍可直接使用）
.\cboot.ps1 -Model "glm-5.3[1m]max"

# 指定权限模式（六取值之一；非法值报错并回退主菜单）
.\cboot.ps1 -Account "智谱pro" -Project "D:\my-project" -Permission plan
```

解析规则（`Resolve-LaunchTarget`）：

- `-Account` 按账号名称匹配（去空白、不区分大小写）；未提供时使用 `defaultAccount`
- `-Model` 在目标账号内按 `id > aliases > 实际模型名（model 字段）> 显示名称` 匹配；未提供 `-Account` 时跨账号搜索——唯一命中直接使用，跨账号重名优先 `defaultAccount`，仍歧义则报错提示加 `-Account`
- 未提供 `-Model`：默认账号取 `defaultModel`，其他账号取首个模型
- `-Project` 校验目录存在；未提供时取使用次数最高的有效项目目录

双击 `cboot.cmd` 的参数同样透传（`cboot.cmd` 内部 `%*` → `cboot.ps1 $args` → claude 参数逐级拼接），含空格的路径记得加引号。

## settings env 与 shell 环境变量的优先级

`settings-*.json` 的 `env` 块中同名变量会**覆盖** shell 继承的环境变量（Claude Code 将 env 条目写入进程环境、替换继承值）。例外：

- **Claude Desktop app / 自托管 environment runner 构建的 launch environment 优先**——launch env 已设置的同名变量会使 settings 文件的 env 被忽略
- **managed settings（企业共享配置）优先级最高**，且不需要工作区信任；信任门槛只作用于项目内共享的 `.claude/settings.json` 与 `settings.local.json` 的大部分 env 与 `permissions.allow`
- **部分变量禁止在 project/`.local` settings 中设置**（如 `CLAUDE_CONFIG_DIR`、`HOME`/`TMPDIR`/`XDG_*`、Windows 系统变量、遥测/OTEL 导出变量等）；cboot 生成的均为用户级 `--settings` 传参，不受此限制

## 明确不做

- **fast-mode 预设** — token + 自定义 BASE_URL 的组合会被组织检查拦截
- **中途切换代理** — 属 ccr 领域；会话中换模型用 `/model`，permissions/hooks 支持热重载免重启
- **用量面板** — 非启动器职责

## 维护性

每季度复查官方原生 profile/多配置切换进展（[issue #30031](https://github.com/anthropics/claude-code/issues/30031) / [#18435](https://github.com/anthropics/claude-code/issues/18435)），若官方落地则需重估本项目的价值。

## 运行测试

```powershell
# 本地可用 Pester 5.x / 6.x（CI 钉版 6.2.0）
Install-Module Pester -MinimumVersion 5.0 -Scope CurrentUser -Force -SkipPublisherCheck
$c = New-PesterConfiguration
$c.Run.Path = 'tests'
Invoke-Pester -Configuration $c
```

GitHub Actions（`.github/workflows/ci.yml`）在每次 push/PR 时运行三项守卫：全部 `.ps1` UTF-8 with BOM、Windows PowerShell 5.1 AST 解析 0 错误、pwsh 复跑双保险，外加 Pester 测试任务。

## 项目结构

```
cboot/
├── cboot.ps1                      # 主启动脚本
├── cboot.cmd                      # 批处理启动器（双击运行）
├── config/
│   ├── claude-config.example.json # 启动器配置示例（账号结构 v2）
│   └── settings/
│       ├── settings-account-zhipu-pro.example.json  # 账号级 settings 示例（含 modelPicker）
│       └── settings-glm-*.example.json              # 旧版按模型 settings 模板（可作公共配置模板来源，可手动清理）
├── tests/                         # Pester 5 单元测试
│   └── cboot.Tests.ps1
├── .github/workflows/ci.yml       # CI 双守卫 + Pester
├── docs/                          # 使用截图
│   ├── 1.png
│   └── 2.png
├── README.md
└── LICENSE
```

## Changelog

### v1.1.1 (2026-12-21)

- **性能优化**：配置读写改用工作缓存并在启动时合并单次落盘（`Bootstrap` 无变更不写盘）；`Format-Json` 由 O(n²) 改为线性（大配置约 25x）；新增 ANSI 整屏批量绘制 + 方向键两行增量重绘（稳态约 0.18–0.25ms/次，约 60×；原约 12.5ms/次）；目录/文件检查改用 .NET API；effective settings 压缩写出并精简清理
- **修复**：主菜单/四级选择循环与「移除项目目录」的 H 键索引污染（`-2` 写回选中索引）、`Confirm-Cancel` 与初始化确认页的 H 键行为、顶层菜单 ESC 保持选中项、「移除项目目录」确认框高亮不重绘
- **测试**：84 → 95 用例（工作缓存失效/隔离、批量落盘、Bootstrap 无变更不写盘、临时文件清理、屏幕行模型）。详见 CHANGELOG.md

### v1.1.0 (2026-12-16)

- **账号化改造**：启动流程升级为 账号 → 模型 → 项目目录 → 权限 四级；`claude-config.json` 升级为 `accounts[]` 结构（`configVersion: 2`），每个账号一个 settings 文件（凭据 + `modelPicker`），账号内多模型按使用次数排序
- **旧配置自动迁移**：按 `(BASE_URL, TOKEN)` 凭据归组成账号、max 后缀 ID 归一进 `aliases`、模型差异保留为 `envOverrides`/`haikuModel`/`subagentModel`/`fallbackModel`、`lastLaunch` 重映射；迁移前自动备份 `claude-config.json.bak-legacy-*`，备份/写入失败则放弃迁移且不覆盖原配置
- **启动机制**：按所选模型生成 effective settings 临时文件（模型槽 env/窗口/子代理/`CLAUDE_PROFILE`、按模型 fallback 与 `modelPicker`），以 `claude --settings <临时文件> --model <实际模型> --permission-mode <mode>` 启动，退出后临时文件自动删除
- **CLI 直启** 新增 `-Account`；`-Model` 按 id/aliases/实际模型名/显示名称解析，跨账号重名优先 `defaultAccount`，歧义报错提示 `-Account`
- 「继续上次会话」按 `accountName + modelId` 校验；主菜单新增「添加账号」「移除账号」；ESC 逐级回退并回滚账号/模型/项目使用计数
- **安全加固**：账号 settings 文件名保留名校验（禁止指向 `claude-config.json`/`settings.json` 等）、token 遮蔽展示、移除账号时确认无共享引用才删除 settings 文件、迁移备份失败即中止
- Pester 测试 28 → 84 用例；CI 新增 Windows PowerShell 5.1 运行时 Pester leg（钉版 5.7.1）。详见 CHANGELOG.md

### v1.0.12 (2026-10-28)

- 现代化改造（依据 docs/plan/cboot-modernization.md）：权限六模式、会话续接、CLI 参数直启、effort/fallbackModel 透传、环境体检、子代理模型通道（替代已废弃的 teammateDefaultModel）、模板刷新与 glm-5.3[1m] 新模板、CI 双守卫 + Pester 测试、Main 入口封装。详见 CHANGELOG.md

### v1.0.11 (2026-08-29)

- 新增：套餐标记 `CLAUDE_PROFILE` 自动写入 — `New-SettingsTemplate`（新建配置模板）与 `Add-Model`（配置文件已存在的更新分支）自动将条目 id 写入 settings 的 `env.CLAUDE_PROFILE`。配合 ccstatusline 的 `custom-command` widget 可在 statusline 常驻显示当前窗口启动时所选的套餐，解决多套餐共用同一主模型名（如 `glm-5.3[1m]` 与其 max 套餐）时无法区分的问题

### v1.0.10 (2026-06-15)

- 修复：`cboot.ps1` 编码恢复为 **UTF-8 with BOM**（v1.0.9 误将其改为 UTF-8 无 BOM），解决 Windows PowerShell 5.1 下中文按 GBK 解码导致引号/大括号配对错乱、脚本解析失败（37 条 AST 错误）、双击 `cboot.cmd` 一闪而过的问题。PowerShell 5.1 对无 BOM 的 `.ps1` 按 ANSI（GBK）解码，含中文的脚本必须存为 UTF-8 with BOM 才能兼容 PS 5.1 与 PS 7

### v1.0.9 (2026-06-13)

- 新增 glm-5.2 配置模板（`glm-5.2[1m]` + 1M 上下文窗口 `CLAUDE_CODE_AUTO_COMPACT_WINDOW=1000000`）
- README 配置示例升级为 glm-5.2[1m]，补充 GLM 1M 上下文与 `/effort` 思考强度说明
- 修复：`cboot.ps1` 路径参数统一改用 `-LiteralPath`，防止含特殊字符（方括号、空格）的路径解析失败
- 修复：移除 `cboot.ps1` 文件开头 UTF-8 BOM

### v1.0.8 (2026-06-11)

- 修复 `Set-ContextWindowEnv` 在 `>=1M` 上下文窗口场景下误删 `CLAUDE_CODE_AUTO_COMPACT_WINDOW` 字段的回归 bug（WP-010 矫枉过正），1M 场景该字段应设为 `1000000` 而非移除；`CLAUDE_CODE_DISABLE_1M_CONTEXT` 仍仅在 `<1M` 时设置

### v1.0.7 (2026-06-11)

- 修复 `New-SettingsTemplate` 在 1M 上下文窗口场景下未清除模板遗留的 `CLAUDE_CODE_DISABLE_1M_CONTEXT` / `CLAUDE_CODE_AUTO_COMPACT_WINDOW` 字段的问题；抽取 `Set-ContextWindowEnv` 辅助函数统一 `New-SettingsTemplate` / `Add-Model` / `Edit-ModelConfig` 三处上下文窗口 env 逻辑

### v1.0.5 (2026-05-20)

- statusLine 配置模板迁移 ccsp → ccstatusline

### v1.0.4 (2026-05-17)

- 修复 CLAUDE_CODE_DISABLE_1M_CONTEXT 属性设置异常

### v1.0.2 (2026-05-07)

- 新增上下文窗口设置（200K/500K/1M）
- 新增配置文件编辑功能（修改 API 密钥、Base URL、模型映射等）

### v1.0.1 (2026-04-26)

- 新增 `cboot.cmd` 批处理启动器，支持双击运行，自动绕过 PowerShell 执行策略

### v1.0.0 (2026-04-24)

- 初始发布

## License

[MIT](LICENSE)
