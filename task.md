# Task Overview

| ID | 名称 | 优先级 | 状态 | 预估 | 文档 |
|----|------|--------|------|------|------|
| WP-001 | 配置初始化与模型管理功能 | P1 | ✅ 完成 | 20min | [docs/wp/WP-001.md](docs/wp/WP-001.md) |
| WP-002 | 验证 WP-001 成果，修复测出的 Bug | P0 | ✅ 完成 | 15min | [docs/wp/WP-002.md](docs/wp/WP-002.md) |
| WP-003 | 添加模型流程增强 — ESC退出 + 核心参数 + 模板化 | P0 | ✅ 完成 | 25min | [docs/wp/WP-003.md](docs/wp/WP-003.md) |
| WP-004 | 上下文窗口设置 + 配置文件编辑功能 | P1 | ✅ 完成 | 25min | [docs/wp/WP-004.md](docs/wp/WP-004.md) |
| WP-005 | 修复 contextWindow 属性设置异常 | P0 | ✅ 完成 | 5min | [docs/wp/WP-005.md](docs/wp/WP-005.md) |
| WP-006 | 移除上下文窗口 90% 比例设定 | P1 | ✅ 完成 | 10min | [docs/wp/WP-006.md](docs/wp/WP-006.md) |
| WP-007 | 修复 CLAUDE_CODE_DISABLE_1M_CONTEXT 属性设置异常 | P0 | ✅ 完成 | 5min | [docs/wp/WP-007.md](docs/wp/WP-007.md) |
| WP-008 | 更新 statusLine 配置模板（ccsp → ccstatusline） | P2 | ✅ 完成 | 3min | [docs/wp/WP-008.md](docs/wp/WP-008.md) |
| WP-009 | 支持 Default Teammate Model 配置 | P1 | ✅ 完成 | 15min | [docs/wp/WP-009.md](docs/wp/WP-009.md) |
| WP-009-2-test | Teammate Model 配置测试用例 | - | ✅ 完成 | - | [docs/wp/WP-009-2-test.md](docs/wp/WP-009-2-test.md) |
| WP-009-3-verify | Teammate Model 配置测试验证 | - | ✅ 完成 | - | [docs/wp/WP-009-3-verify.md](docs/wp/WP-009-3-verify.md) |
| WP-009-4-review | Teammate Model 配置代码审查 | - | ✅ 完成 | - | [docs/wp/WP-009-4-review.md](docs/wp/WP-009-4-review.md) |
| WP-010 | 修复 1M 上下文窗口新建模型残留 DISABLE_1M_CONTEXT/AUTO_COMPACT_WINDOW | P0 | ✅ 完成 | 25min | [docs/wp/WP-010.md](docs/wp/WP-010.md) |
| WP-010-1-impl | 抽取 Set-ContextWindowEnv 辅助函数 | - | ✅ 完成 | - | [docs/wp/WP-010-1-impl.md](docs/wp/WP-010-1-impl.md) |
| WP-010-2-impl | 三处调用替换 + 修复 1M 遗漏 bug | - | ✅ 完成 | - | [docs/wp/WP-010-2-impl.md](docs/wp/WP-010-2-impl.md) |
| WP-010-3-test | 上下文窗口 env 逻辑独立测试脚本 | - | ✅ 完成 | - | [docs/wp/WP-010-3-test.md](docs/wp/WP-010-3-test.md) |
| WP-010-4-verify | 测试验证 + 手动复现 | - | ✅ 完成 | - | [docs/wp/WP-010-4-verify.md](docs/wp/WP-010-4-verify.md) |
| WP-010-5-review | 代码审查 + 版本号 v1.0.7 | - | ✅ 完成 | - | [docs/wp/WP-010-5-review.md](docs/wp/WP-010-5-review.md) |
| WP-011 | 修复 1M 上下文窗口误删 CLAUDE_CODE_AUTO_COMPACT_WINDOW（WP-010 回归） | P0 | ✅ 完成 | 15min | [docs/wp/WP-011.md](docs/wp/WP-011.md) |
| WP-011-1-impl | 修复 Set-ContextWindowEnv >=1M 分支 | - | ✅ 完成 | - | [docs/wp/WP-011-1-impl.md](docs/wp/WP-011-1-impl.md) |
| WP-011-2-test | 修正测试脚本 4 个用例预期 | - | ✅ 完成 | - | [docs/wp/WP-011-2-test.md](docs/wp/WP-011-2-test.md) |
| WP-011-3-verify | 测试 + 手动复现 1M/200K | - | ✅ 完成 | - | [docs/wp/WP-011-3-verify.md](docs/wp/WP-011-3-verify.md) |
| WP-011-4-review | 代码审查 + 版本号 v1.0.8 | - | ✅ 完成 | - | [docs/wp/WP-011-4-review.md](docs/wp/WP-011-4-review.md) |
| WP-012 | 修复 cboot.ps1 编码（UTF-8 无 BOM → with BOM），解决 PS5.1 一闪而过 | P0 | ✅ 完成 | 10min | [docs/wp/WP-012.md](docs/wp/WP-012.md) |
| WP-013 | 账号化改造（账号→模型→项目→权限）+ 旧配置自动迁移 | P0 | ✅ 完成 | 240min | [docs/plan/cboot-account-refactor-progress.md](docs/plan/cboot-account-refactor-progress.md) |
| WP-012-1-impl | 转换 cboot.ps1 为 UTF-8 with BOM | - | ✅ 完成 | - | [docs/wp/WP-012-1-impl.md](docs/wp/WP-012-1-impl.md) |
| WP-012-2-verify | 多环境编码验证（BOM/PS5.1/PS7/启动/全项目扫描） | - | ✅ 完成 | - | [docs/wp/WP-012-2-verify.md](docs/wp/WP-012-2-verify.md) |
| WP-012-3-review | 代码审查 + 版本号 v1.0.10 + CHANGELOG + 连带排查 | - | ✅ 完成 | - | [docs/wp/WP-012-3-review.md](docs/wp/WP-012-3-review.md) |

## ✅ 最近完成

| 完成日期 | 工作包ID | 模块名称 | 说明 |
|----------|----------|----------|------|
| 2026-12-16 | WP-013 | 账号化改造 v1.1.0 | accounts v2 配置 + 旧配置自动迁移（备份/凭据归组/max 归一 aliases/envOverrides/lastLaunch 重映射）+ effective settings 启动（--model/--settings 临时文件）+ CLI -Account + 四级菜单与 ESC 计数回滚 + 保留名校验/密钥遮蔽/唯一性修复等评审加固；Pester 28→84 用例全绿，PS5.1/PS7 AST 0 错误 |
| 2026-06-15 | WP-012 | 修复 cboot.ps1 编码（PS5.1 一闪而过） | 3 子包串行完成: impl → verify → review，cboot.ps1 由 UTF-8 无 BOM 恢复为 with BOM（EF BB BF），PS 5.1 AST 解析 37 错误→0、PS 7 无回归，双击 cboot.cmd 不再一闪而过（根因：v1.0.9 误移 BOM）；全项目 .ps1 均有 BOM 无隐患，版本号 v1.0.10，CLAUDE.md 新增「编码规范」 |
| 2026-06-11 | WP-011 | 修复 1M 上下文窗口误删 AUTO_COMPACT_WINDOW（WP-010 回归） | 4 子包串行完成: impl → test → verify → review，修正 `Set-ContextWindowEnv` `>=1M` 分支（hashtable + PSCustomObject 两路径）由移除改为赋值 `AUTO_COMPACT_WINDOW=size`，修正测试脚本 4 用例预期，7 用例全 PASS，版本号 v1.0.8 |
| 2026-06-11 | WP-010 | 修复 1M 上下文窗口新建模型残留字段 | 5 子包串行完成: impl → impl → test → verify → review，抽取 `Set-ContextWindowEnv` 统一三处逻辑，修复 New-SettingsTemplate 1M 场景未清除模板遗留字段，新增独立测试脚本 6 用例全 PASS，版本号 v1.0.7 |
| 2026-06-03 | WP-009 | 支持 Default Teammate Model 配置 | 4 子包串行完成: impl → test → verify → review，cboot.ps1 + 4 示例文件，新增 teammateDefaultModel 配置支持 |
| 2026-06-03 | WP-009-4-review | Teammate Model 配置代码审查 | 4 维度审查通过：代码风格一致性、功能正确性、兼容性、架构合规，无严重问题 |
| 2026-06-03 | WP-009-3-verify | Teammate Model 配置测试验证 | 6 个测试用例全部通过，代码审查 + 语法检查 + JSON 验证，无回归问题 |
| 2026-06-03 | WP-009-2-test | Teammate Model 配置测试用例 | 6 个测试用例编写：新建、编辑、兼容、首次引导场景覆盖 |
| 2026-06-03 | WP-009-1-impl | 实现 Default Teammate Model 配置 | cboot.ps1 6 处修改 + 4 示例文件，New-SettingsTemplate/Add-Model/Initialize-Config/Edit-ModelConfig 全流程支持 |
| 2026-05-20 | WP-008 | 更新 statusLine 配置模板 | ccsp → ccstatusline 迁移，4 模板文件 + cboot.ps1 共 10 处更新，新增 refreshInterval: 10 |

| 完成日期 | 工作包ID | 模块名称 | 说明 |
|----------|----------|----------|------|
| 2026-05-17 | WP-007 | 修复 CLAUDE_CODE_DISABLE_1M_CONTEXT 属性设置异常 | 3 处直接赋值改为 Add-Member -Force / 先检查再 Remove，修复旧版 settings 文件无属性导致的异常 |
| 2026-05-11 | WP-006 | 移除上下文窗口 90% 比例设定 | 移除 3 处 `[math]::Floor($xxx * 0.9)` 逻辑，改为直接使用用户填写的原始值 |
| 2026-05-07 | WP-005 | contextWindow 属性修复 | Add-Member -Force 替换直接赋值，修复 PSCustomObject 属性不存在异常 |
| 2026-05-07 | WP-004 | 上下文窗口设置 + 配置文件编辑 | 4 子包串行完成: Parse-ContextWindow + Initialize-Config 6步 + Add-Model 上下文窗口 + Edit-ModelConfig 两级菜单 + 主菜单更新，+393/-17 行 |
| 2026-04-24 | WP-002 补充修复 | 遗留 Bug 修复 | 校验 WP-001/002 成果，修复 3 个新发现 Bug: Remove-Model/Remove-ProjectDirectory 陈旧索引 + maxIndex 不刷新 |
| 2026-04-24 | WP-001 | 配置初始化与模型管理 | 新增 Initialize-Config/Add-Model/Remove-Model + 主菜单更新，+415 行 |
| 2026-04-24 | WP-002 | Bug 修复 | 修复 4 个 Bug: 死代码/过期索引×2/高亮跳转，cboot.ps1 |
