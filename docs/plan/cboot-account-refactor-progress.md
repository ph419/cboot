# cboot 账号化改造（账号 → 模型 → 项目 → 权限）进度记录

- 记录日期：2026-12-16（同日完成集成）
- 状态：**已完成集成**（`cboot.ps1`/`tests`/config 模板/README/CHANGELOG/CLAUDE.md 均已更新，改动未提交；见文末「7. 集成结果」）
- 目标仓库：`D:\cboot`（当前分支 `master`，工作区未提交）
- 历史备注：本文第 1-7 节为设计期记录；`.tmp-edit/` 草稿已全部合并进 `cboot.ps1` 并叠加多轮评审修复

---

## 1. 需求（用户原话摘要）

现在的启动器是先选模型、后选项目；Claude Code 实际支持 `modelPicker` 配置多个模型。希望按**账号**改造：

1. 进入后先选**账号**（用户自定义名称，如「智谱pro」）
2. 该账号支持多个模型（如 `glm-5.3`、`glm-5.4`、`glm-5.3-flash`、`glm-5.3-flashx` 等）
3. 第二步选**模型**
4. 然后走现有流程：选项目目录 → 选权限模式 → 启动 Claude

参考配置：`~/.claude/claude-config.json`（即桌面 `Desktop\cboot.ps1` 对应的配置，桌面脚本与仓库版基本一致，桌面版额外有 `ANTHROPIC_DEFAULT_FABLE_MODEL` 镜像）。

---

## 2. 已实测确认的环境事实

本机 Claude Code CLI：`2.1.346`（`C:\Users\MECHREVO\.local\bin\claude.exe`）。

- settings 支持：
  ```json
  "modelPicker": {
    "replaceBuiltInOptions": true,
    "options": [
      { "model": "<model id>", "label": "...", "description": "...", "behavesAs": "<builtin model id>" }
    ]
  }
  ```
  - 作用：策展 `/model` 选择器；`--settings` 传入时生效；最高优先级来源整体胜出，不合并。
  - 行字段：`model`、可选 `label` / `description` / `behavesAs`。
- `--model <id>` 可覆盖 settings 的 `model`；`[1m]` 后缀发给 API 时会被剥离（实测 `glm-5.4[1m]` → 请求 `glm-5.4`）。
- settings 的 `env` 覆盖 shell/进程环境变量；**若 settings 未定义该 key，则进程环境变量会被继承并生效**（实测 `ANTHROPIC_DEFAULT_OPUS_MODEL`、`CLAUDE_PROFILE`）。
- `behavesAs` 会改变 thinking 行为（旧内置模型 → `thinking: enabled/budget_tokens`；最新内置模型 → `adaptive` 且默认 effort 变化），**默认不要写**。
- 多个 `--settings` 参数不是合并用法（实测异常/超时），不要依赖。
- 用本地 mock Anthropic 服务实测通过：账号 settings + 逐模型生成的 effective settings（含 `modelPicker`、`env` 映射、`fallbackModel`）配合 `claude --print --settings <eff> --model <id>`，请求模型、鉴权、`CLAUDE_PROFILE`/OPUS/SONNET/FABLE/HAIKU/SUBAGENT/FORCE/AUTO_COMPACT 等 env 均按预期生效。

---

## 3. 现有真实配置分析（只读，未改动）

`~/.claude/claude-config.json` 当前有 13 个扁平 `models[]` 条目，按 settings 中 `(ANTHROPIC_BASE_URL, ANTHROPIC_AUTH_TOKEN)` 归组为 4 个账号（无 `max` 的智谱组、带 `max` 的智谱组、本地 ninfer 8095、OpenCode/DeepSeek）：

- 两个智谱账号实际模型集合几乎相同（`glm-5.3[1m]`、`glm-5.4[1m]`、`glm-5.3-flash[1m]`、`glm-5.3-flashx[1m]`、`glm-5.3-highspeed[1m]`，max 账号另有 `fable[1m]`）。
- `glm-5.3[1m]max` 这类旧 `id/name` 只是同账号下区分套餐的后缀，settings 里真实 `model` 仍是 `glm-5.3[1m]` → 迁移时归一为 `glm-5.3[1m]`，旧 id 记入 `aliases` 保持 CLI 兼容。
- ninfer 两条目 settings 的 `model` 都是 `qwen3.8-27b`，仅在 `contextWindow`（30K/50K）与 `CLAUDE_CODE_MAX_CONTEXT_TOKENS`（30000/50000）不同 → 保留旧 id，新增 `model` 字段 + `envOverrides` 保存差异。
- DeepSeek 条目旧 id `DeepSeek-V4.1-Flash-1214[1m]`，settings `model` 为 `deepseek-v4.1-flash` → 保留旧 id，写 `model` 字段。
- 各模型 settings 的差异字段：env 模型槽位、`CLAUDE_PROFILE`、`CLAUDE_CODE_SUBAGENT_MODEL(_FORCE)`、`CLAUDE_CODE_AUTO_COMPACT_WINDOW`/`DISABLE_1M_CONTEXT`、顶层 `fallbackModel`、少量额外 env（`CLAUDE_CODE_MAX_CONTEXT_TOKENS` 等）。
- 现有 `lastLaunch` 指向 DeepSeek 条目与 `D:\cboot`，迁移已能重映射。

---

## 4. 已确定的设计方案（待集成）

### 4.1 配置结构（`claude-config.json` v2）

账号以**唯一名称**作为键（不再额外要求账号 ID）；每个账号一个 settings 文件；模型不再各自持有 settings 文件。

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
          "haikuModel": "…（可选覆盖）",
          "model": "…（可选：实际模型名，缺省同 id）",
          "aliases": ["旧 id（可选）"],
          "envOverrides": { "KEY": "VAL 或 null 表示移除" },
          "behavesAs": "（可选，不默认写）",
          "usageCount": 0
        }
      ]
    }
  ],
  "defaultAccount": "智谱pro",
  "defaultModel": "glm-5.3[1m]",
  "defaultPermission": "yes",
  "projects": [ { "path": "D:\\cboot", "usageCount": 0 } ],
  "lastLaunch": {
    "accountName": "智谱pro",
    "modelId": "glm-5.3[1m]",
    "modelName": "glm-5.3[1m]",
    "configFile": "settings-account-zhipu-pro.json",
    "projectPath": "D:\\cboot",
    "permissionMode": "bypassPermissions",
    "timestamp": "2026-12-16 12:00:00"
  }
}
```

### 4.2 账号 settings 与启动机制

- **账号 settings 文件** = 公共配置模板 + 凭据 + 账号级 env + `modelPicker`：
  - 保留：`ANTHROPIC_AUTH_TOKEN`、`ANTHROPIC_BASE_URL`、`ANTHROPIC_DEFAULT_HAIKU_MODEL`、其他公共 env/hooks/permissions/statusLine 等。
  - 剥离按模型动态注入的键：`ANTHROPIC_DEFAULT_OPUS_MODEL`、`ANTHROPIC_DEFAULT_SONNET_MODEL`、`ANTHROPIC_DEFAULT_FABLE_MODEL`、`CLAUDE_PROFILE`、`CLAUDE_CODE_SUBAGENT_MODEL`、`CLAUDE_CODE_SUBAGENT_MODEL_FORCE`、`CLAUDE_CODE_AUTO_COMPACT_WINDOW`、`CLAUDE_CODE_DISABLE_1M_CONTEXT`。
  - 顶层写入 `model`（首个/默认模型实际名）与 `modelPicker`（`replaceBuiltInOptions: true` + 账号全部模型的 `options`，按实际模型 id 去重；带 label 和「上下文窗口 / effort」description）。
- **启动时**（`Build-EffectiveSettings` / `Write-EffectiveSettingsFile`）：
  - 读取账号 settings → 克隆 → 应用模型级 `envOverrides` → 写入按模型决定的 env（OPUS/SONNET/FABLE=实际模型、HAIKU 可选覆盖、SUBAGENT/FORCE、`Set-ContextWindowEnv`、`CLAUDE_PROFILE = "账号名/模型名"`）→ 顶层 `model` = 实际模型、按模型写 `fallbackModel` 数组、重建 `modelPicker` → 写临时文件（`%TEMP%\cboot\settings-<guid>.json`）→ `claude --settings <临时文件> --model <实际模型> --permission-mode <mode> [--effort] [--fallback-model] [-c]`，claude 退出后 `finally` 删除临时文件。
  - 凭据始终只在账号 settings 文件，不写入 `claude-config.json` 或日志。
- **迁移**（`Convert-LegacyConfig`）：
  - 触发：配置无 `accounts` 且有 `models`。
  - 按 `(baseUrl trim 去尾斜杠, token)` 分组；缺凭据/不可读 settings 的条目单独成组（不误合并）。
  - 默认模型所在组排最前，命名 智谱 / 智谱 max / 本地 8095 / OpenCode；重名时若组内超过一半模型为 max 后缀归一，则加 `max`，否则 ` 2`、` 3`。
  - max 后缀归一：旧 id 匹配 `^(.+)max$` 且前缀等于真实 `settings.model` → 新 id=真实模型，旧 id 进 `aliases`，同组冲突时保留旧 id。
  - 账号 settings 文件：从 base 模型 settings 克隆、剥离受管 env、写凭据/Haiku/`modelPicker`，文件命名 `settings-account-<slug>.json`（自动避让已有文件）。
  - 每模型差异写入 `subagentModel` / `haikuModel` / `envOverrides` / `fallbackModel`（配置字段优先，其次模型 settings 顶层）。
  - `lastLaunch` 按旧 `modelId` / `configFile` 重映射；备份旧配置为 `claude-config.json.bak-legacy-<时间戳>` 后保存新配置。
  - **在真实配置副本上验证通过**：生成 4 个账号（智谱 5 模型、智谱 max 5 模型、本地 8095 2 模型、OpenCode 1 模型），lastLaunch 重映射到 OpenCode/DeepSeek，settings 中受管 env 已剥离、modelPicker 5 项、token 保留在账号 settings、全部模型 usage 保留、ninfer 的 `MAX_CONTEXT_TOKENS` 差异进 `envOverrides`。
- **启动流程**：账号（按账号 usageCount 排序）→ 模型（账号内按 usageCount 排序）→ 项目 → 权限 → 启动；ESC 逐级回退并回滚对应层级使用计数（账号计数、模型计数、项目计数）。
- **CLI 直启**：计划新增 `-Account`，兼容旧 `-Model/-Project/-Permission`；`Resolve-LaunchTarget` 处理账号按名/模型按 id/aliases/name/actual 查找、跨账号重名优先 `defaultAccount`、歧义报错提示 `-Account`。
- **主菜单（计划）**：使用 Claude / 继续上次会话 / 添加账号 / 添加模型 / 修改配置 / 移除模型 / 移除账号 / 添加项目目录 / 环境体检 / 移除项目目录 / 退出；「修改配置」为账号选择 → 账号设置或模型设置两级。

---

## 5. 已完成草稿（未集成，位于未跟踪目录 `.tmp-edit/`）

> **已全部合并进 `cboot.ps1`（本会话），且集成版在草稿之上叠加了多轮评审修复（保留名校验、备份顺序、去重等），集成版为准，禁止再按草稿覆盖。**本节内容仅作历史记录。

| 文件 | 内容 | 验证状态 |
|---|---|---|
| `.tmp-edit/core-helpers.ps1` | 对象/字典属性读写、`Get-ModelActualId`、`Get-ModelFallbackList`、`Get-ModelPickerConfig`、`Sync-AccountSettings`、`New-AccountSettingsTemplate`、`Build-EffectiveSettings`、`Write-EffectiveSettingsFile` | pwsh 7.6.2 与 PS 5.1 实跑通过 |
| `.tmp-edit/migration.ps1` | slug/文件名避让、`Get-UrlIdentity`、`Get-LegacyModelSettingsInfo`、`ConvertTo-FallbackString`、`Convert-LegacyConfig` | 用真实配置副本迁移通过 |
| `.tmp-edit/input-and-menus.ps1` | `Read-RequiredValue`、`Read-NewModelEntry`、`Read-NewAccountDefinition`、`Select-IndexFromMenu`/`Select-AccountMenu`/`Select-ModelMenu`、排序、Show-* 菜单、`Show-Help` | 语法已草拟，尚未全量实跑（依赖交互） |
| `.tmp-edit/management.ps1` | `Wait-KeyPress`、`Confirm-YesNoMenu`、`Set-AccountSettingsEnv`、`Set-ModelField`、`Add-Account`、`Add-Model`、`Remove-Account`、`Remove-Model`、`Edit-AccountFields`、`Edit-ModelFields`、`Edit-ModelConfig` | 语法已草拟，尚未全量实跑（依赖交互） |
| `.tmp-edit/bootstrap-init.ps1` | 新版 `Initialize-Config`（5 步）、新版 `Bootstrap`（旧配置迁移触发 + accounts 校验 + 修复流程 + projects 归一化） | 语法已草拟，尚未集成/实跑 |
| `.tmp-edit/test-helpers.ps1`、`test-migration.ps1` | 临时验证脚本（依赖 fixture/真实配置副本） | 曾通过；fixture 已删除或待清理 |

另需清理（因权限拒绝未能执行删除）：
- `.tmp-edit/real-target/.claude/` 里是**真实 `~/.claude` 配置与 settings 文件的副本，含真实 API 密钥**，请手动删除或允许清理。
- `.tmp-test/`（本地 mock 服务脚本/临时 settings，已停止进程，含测试 token）也可删除。
- `.tmp-edit/fixture/` 为旧测试 fixture。

后台进程/任务已停止：
- 设计评审 Workflow `wao750oj1` 已 `TaskStop`（只完成了 compat-first 一个提案，未采用）。
- 本地 mock Anthropic 服务（端口 18999）已 `taskkill`。

---

## 6. 恢复后的待办清单

1. **集成到 `cboot.ps1`**（必须保持 UTF-8 with BOM；建议按函数区间做行号手术 + 每步 `Parser::ParseFile` 验证）：
   - 顶部 `$args` 增加 `-Account`（`DirectLaunchArgs` 增加 account 字段；未知参数提示更新）。
   - `Remove-ConfigAndSettings` 改为收集 `accounts[].configFile`（兼容旧 `models[].configFile`）。
   - 用新版 `Initialize-Config`、`Bootstrap` 替换旧实现；在 Bootstrap 中调用 `Convert-LegacyConfig`；可选显示 `$script:StartupNotice`。
   - 替换 `Update-ModelUsage` / `Get-SortedModels` 等为账号作用域版本，加入 `Update-AccountUsage`、`Get-SortedAccounts`；保留 `Update-ProjectUsage` / `Get-SortedProjects` 原逻辑。
   - 替换菜单/帮助/管理函数（`Add-*`、`Remove-*`、`Edit-ModelConfig`、`Show-*`）。
   - 新增 `Resolve-LaunchTarget`、`Find-ModelsBySelectorInAccount`；重写 `Invoke-DirectLaunch`（增加 `-Account`、usage 计数含账号、Start-Claude 传 account/model 对象）。
   - 重写 `Start-Claude`：校验项目/账号 settings、生成 effective settings 临时文件、写 `lastLaunch`（accountName 等）、拼 `--settings <临时> --model <actual> --permission-mode ...`、`finally` 清理；保持 `& claude @claudeArgs` 语句级直调、严禁管道/赋值捕获（保留 TTY 回归测试）。
   - 重写 `Main` 主循环为账号→模型→项目→权限四级嵌套，修正旧版模型层 H 键处理缺陷，确保 ESC 逐级回滚计数；主菜单接入新管理入口；「继续上次会话」按 `lastLaunch.accountName + modelId` 校验并续接。
   - `Invoke-EnvironmentCheck` 基本不变（仍扫描 settings-*.json）；可考虑补充账号 settings/modelPicker 检查。
2. **更新 `tests/cboot.Tests.ps1`**：
   - 现有测试适配 accounts 结构；更新 `New-SettingsTemplate` 用例为 `New-AccountSettingsTemplate`。
   - 新增：`Build-EffectiveSettings`（env 映射/上下文窗口/子代理/haiku override/envOverrides/modelPicker/fallback/profiles、200K 语义、model 与 id 不同）、`Sync-AccountSettings`、`Convert-LegacyConfig`（分组、max 归一+aliases、envOverrides、lastLaunch、备份、缺 settings 回退）、`Resolve-LaunchTarget`（账号名、跨账号重名、默认账号优先、歧义报错）、排序单元素不解包、Bootstrap 迁移触发/校验、BOM/PS5.1 AST/TTY 守卫保留。
   - 运行：`pwsh -NoProfile -Command 'Invoke-Pester -Configuration @{ Run = @{ Path = "tests"; Throw = $true } }'`（本地有 Pester 6.2.0 与 5.7.1）。
3. **文档与模板**：
   - `config/claude-config.example.json` 改为 accounts 结构；新增账号级 settings 示例（含 `modelPicker`）。
   - README：功能特性、使用流程、配置字段表、modelPicker 说明、自动迁移与备份说明、CLI `-Account`/`-Model`、lastLaunch 新结构、明确旧 per-model settings 文件可手动清理、版本号徽章。
   - CHANGELOG 新增版本条目（建议 v1.1.0）；同步 `CLAUDE.md` 架构/版本描述；视需要更新 `task.md`/`.wolf/STATUS.md`。
4. **收尾**：清理 `.tmp-edit`、`.tmp-test`（尤其真实密钥副本）；确认 `cboot.ps1` BOM、PS5.1/PS7 AST 0 错误、CI 守卫逻辑、Pester 全绿；可选同步到 `Desktop\cboot.ps1`（桌面版原有 FABLE 镜像逻辑已纳入新方案）。

---

## 7. 集成结果（2026-12-16 第二会话）

- `cboot.ps1` 重写为账号结构（~4200 行，UTF-8 with BOM，PS5.1/PS7 AST 0 错误）：本文 §4/§6 全部落地，并叠加对抗评审修复
- `tests/cboot.Tests.ps1` 28 → 84 用例全绿（effective settings、迁移、Resolve-LaunchTarget、排序、文件名守卫、`@(Get-AccountModelsList)` 嵌套防回归、BOM 守卫等；pwsh 与 PS5.1 双运行时本机验证）
- 评审修复要点（Workflow 多维审查 + 逐条对抗验证后落地）：
  - `Get-AccountModelsList` 返回值不可再套 `@()`（会嵌套损坏配置）——`Add-Model`/`Remove-Model` 已修 + 源码断言
  - `Get-ObjectProperty` 返回数组会被输出枚举解包——`Bootstrap` 校验改用 `$config.accounts`/`$a.models` 直接属性访问
  - `Build-EffectiveSettings` 生成前剥离账号基础残留受管键；`CLAUDE_CODE_MAX_CONTEXT_TOKENS` 与所选窗口同步
  - `Get-ModelPickerConfig` 按实际模型 id 去重；`Get-ModelProfileLabel` 恒为 `账号名/模型名`
  - 迁移：凭据分组大小写敏感、max 归一取真实模型名大小写、Haiku 不借用、默认模型重排到账号首位、备份失败/写入失败即中止且不覆盖原配置
  - Bootstrap：账号名称/模型 ID 唯一性校验与逐项修复；错误菜单 ESC 改为安全退出；初始化取消干净退出
  - 管理菜单 H 键索引残留修复；`Get-MaskedToken` 固定 `****`+末4位；`Test-ValidAccountConfigFileName` 保留名校验（防 token 写入 claude-config.json/settings.json）
  - `Remove-Model` 联动清除 `lastLaunch`；`Remove-Account` 共享引用检查后才删 settings 文件
- 新增 `config/claude-config.example.json`（accounts v2）与 `config/settings/settings-account-zhipu-pro.example.json`（隔离环境由真实函数生成）
- 密钥清理（2026-12-16 用户确认后执行）：已删除 `.tmp-edit/real-target/`（真实密钥副本）与 `.tmp-test/`；`.tmp-edit/` 余下为已合并的草稿与 fixture（无密钥，可随手删）；`.gitignore` 已兜底排除三个临时/状态目录
- 未做（遗留）：`Desktop\cboot.ps1` 桌面旧版可选同步；git 提交待用户确认

## 8. 关键注意事项 / 已知风险

- **编码**：`cboot.ps1` 必须 UTF-8 with BOM；草稿拼接后立即检查首 3 字节 `EF BB BF` 与 PS5.1 AST。
- **TTY 回归**：`Start-Claude` 中 `& claude @claudeArgs` 不得加管道/赋值捕获；`Invoke-DirectLaunch` 不得被赋值调用（`tests` 有 AST 断言）。
- **密钥安全**：`claude-config.json`、备份、账号名、日志中不得写 token；迁移仅内存中做分组键；effective 临时 settings 含 token，用后 `finally` 删除；`.tmp-edit/real-target` 的副本需删除。
- **跨账号同模型 id**：`glm-5.3[1m]` 会在两个智谱账号同时存在；所有 usage 更新/查找必须带账号作用域；CLI 无 `-Account` 时优先 `defaultAccount`，否则报歧义。
- **modelPicker 覆盖**：账号 settings 中模型会覆盖用户手工写的 `modelPicker`；`behavesAs` 默认不写（避免改变 thinking 模式）。
- **迁移幂等性**：已有 `accounts` 字段时不触发迁移；迁移前备份旧配置；账号 settings 文件名冲突自动加后缀；不删除旧 per-model settings 文件（仅新建账号级 settings）。
- **设计评审 Workflow**：`wao750oj1` 已停止；仅 compat-first 方案完成（建议保留 per-model settings 文件），未采用；其关于账号命名（智谱 max）、aliases、迁移风险等部分思路已吸收到本方案。
