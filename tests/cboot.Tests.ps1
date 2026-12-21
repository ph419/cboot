# cboot Pester 5.x/6.x 单元测试（账号 → 模型 → 项目 → 权限）
# 运行: Invoke-Pester -Configuration @{ Run = @{ Path = 'tests' } }
# CI 守卫要求 UTF-8 with BOM（构建后已注入 BOM）

BeforeAll {
    $script:RepoRoot = Split-Path $PSScriptRoot -Parent
    # 隔离：USERPROFILE 重定向到临时目录后再 dot-source（dot-source 守卫保证零副作用）
    # 顺序约束：重定向必须严格先于 dot-source —— cboot.ps1 顶部在加载时把 $env:USERPROFILE 烤进 $configPath
    $script:OrigUserProfile = $env:USERPROFILE
    $script:TestHome = Join-Path $TestDrive 'home'
    New-Item -ItemType Directory -Path (Join-Path $script:TestHome '.claude') -Force | Out-Null
    $env:USERPROFILE = $script:TestHome
    . (Join-Path $script:RepoRoot 'cboot.ps1')

    # ---------- 测试辅助 ----------
    function New-TestDir {
        param([string]$Name)
        $dir = Join-Path $TestDrive $Name
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        return $dir
    }

    function Write-TestJsonFile {
        param([string]$Path, $Object)
        $Object | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Path -Encoding UTF8
    }

    function New-BaseAccountSettings {
        param(
            [string]$Dir,
            [string]$FileName = 'settings-account-test.json'
        )
        $path = Join-Path $Dir $FileName
        $settings = @{
            model = 'old-model'
            fallbackModel = @('old-fb')
            modelPicker = @{ replaceBuiltInOptions = $false; options = @(@{ model = 'old'; label = 'old' }) }
            customTop = 'keep-top'
            hooks = @{ PostToolUse = @() }
            env = @{
                ANTHROPIC_AUTH_TOKEN = 'tok-test'
                ANTHROPIC_BASE_URL = 'https://api.example.test/anthropic'
                ANTHROPIC_DEFAULT_HAIKU_MODEL = 'haiku-account'
                ANTHROPIC_DEFAULT_OPUS_MODEL = 'old-opus'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'old-sonnet'
                ANTHROPIC_DEFAULT_FABLE_MODEL = 'old-fable'
                CLAUDE_PROFILE = 'old-profile'
                CLAUDE_CODE_SUBAGENT_MODEL = 'old-sub'
                CLAUDE_CODE_SUBAGENT_MODEL_FORCE = '1'
                CLAUDE_CODE_AUTO_COMPACT_WINDOW = '111111'
                CLAUDE_CODE_DISABLE_1M_CONTEXT = '1'
                FOO = 'base-foo'
                EXTRA = 'base-extra'
            }
        }
        Write-TestJsonFile -Path $path -Object $settings
        return $path
    }

    function Write-LegacyModelSettings {
        param(
            [string]$Path,
            [string]$Token,
            [string]$BaseUrl,
            [string]$Model,
            [string]$Haiku = 'haiku-a',
            [hashtable]$EnvExtra = @{},
            [hashtable]$TopExtra = @{}
        )
        $envMap = @{
            ANTHROPIC_AUTH_TOKEN = $Token
            ANTHROPIC_BASE_URL = $BaseUrl
            ANTHROPIC_DEFAULT_HAIKU_MODEL = $Haiku
            ANTHROPIC_DEFAULT_OPUS_MODEL = $Model
            ANTHROPIC_DEFAULT_SONNET_MODEL = $Model
            CLAUDE_PROFILE = $Model
        }
        foreach ($k in $EnvExtra.Keys) { $envMap[$k] = $EnvExtra[$k] }
        $top = @{ env = $envMap; model = $Model }
        foreach ($k in $TopExtra.Keys) { $top[$k] = $TopExtra[$k] }
        Write-TestJsonFile -Path $Path -Object $top
    }
}

AfterAll {
    # 恢复进程级 USERPROFILE，避免交互式会话跑完测试后子进程继承指向已删除临时目录的污染
    $env:USERPROFILE = $script:OrigUserProfile
}

Describe 'Format-Json' {
    It '输出 2 空格缩进且冒号后单空格' {
        $json = @{ a = @{ b = 1 } } | ConvertTo-Json -Depth 5
        $out = $json | Format-Json
        ($out -split "`r`n")[1] | Should -Match '^  "a": \{$'
        ($out -split "`r`n")[2] | Should -Match '^    "b": 1$'
    }
    It '空行被移除并保留 CRLF 结尾' {
        $out = "{`r`n`"a`":  1`r`n}" | Format-Json
        $out.EndsWith("`r`n") | Should -Be $true
        $out | Should -Match '"a": 1'
    }
}

Describe 'Parse-ContextWindow' {
    It '200K 解析为 200000' {
        $r = Parse-ContextWindow -ContextInput '200K'
        $r.size | Should -Be 200000
        $r.original | Should -Be '200K'
    }
    It '500K 解析为 500000' {
        $r = Parse-ContextWindow -ContextInput '500K'
        $r.size | Should -Be 500000
        [string]::IsNullOrEmpty($r.original) | Should -Be $false
    }
    It '1M 解析为 1000000（默认值）' {
        $r = Parse-ContextWindow -ContextInput '1M'
        $r.size | Should -Be 1000000
        $r.original | Should -Be '1M'
    }
    It '0.5M 解析为 500000' {
        $r = Parse-ContextWindow -ContextInput '0.5M'
        $r.size | Should -Be 500000
    }
    It '非法输入返回 $null' {
        Parse-ContextWindow -ContextInput 'abc' | Should -BeNullOrEmpty
        Parse-ContextWindow -ContextInput '12x' | Should -BeNullOrEmpty
    }
    It '空输入返回默认 1M' {
        $r = Parse-ContextWindow -ContextInput ''
        $r.size | Should -Be 1000000
        $r.original | Should -Be '1M'
    }
}

Describe 'Set-ContextWindowEnv' {
    It '200K: 写 DISABLE_1M_CONTEXT，清除 AUTO_COMPACT（hashtable）' {
        $env_ = @{}
        Set-ContextWindowEnv -EnvObject $env_ -ContextWindowSize 200000
        $env_['CLAUDE_CODE_DISABLE_1M_CONTEXT'] | Should -Be '1'
        $env_.ContainsKey('CLAUDE_CODE_AUTO_COMPACT_WINDOW') | Should -Be $false
    }
    It '200K: 同上（PSCustomObject）' {
        $env_ = '{"x":"1"}' | ConvertFrom-Json
        Set-ContextWindowEnv -EnvObject $env_ -ContextWindowSize 200000
        $env_.CLAUDE_CODE_DISABLE_1M_CONTEXT | Should -Be '1'
        $env_.PSObject.Properties['CLAUDE_CODE_AUTO_COMPACT_WINDOW'] | Should -BeNullOrEmpty
    }
    It '500K: 只写 AUTO_COMPACT=500000，无 DISABLE（hashtable）' {
        $env_ = @{}
        Set-ContextWindowEnv -EnvObject $env_ -ContextWindowSize 500000
        $env_['CLAUDE_CODE_AUTO_COMPACT_WINDOW'] | Should -Be '500000'
        $env_.ContainsKey('CLAUDE_CODE_DISABLE_1M_CONTEXT') | Should -Be $false
    }
    It '500K: 同上（PSCustomObject）' {
        $env_ = '{"CLAUDE_CODE_DISABLE_1M_CONTEXT":"1","CLAUDE_CODE_AUTO_COMPACT_WINDOW":"1000000"}' | ConvertFrom-Json
        Set-ContextWindowEnv -EnvObject $env_ -ContextWindowSize 500000
        $env_.CLAUDE_CODE_AUTO_COMPACT_WINDOW | Should -Be '500000'
        $env_.PSObject.Properties['CLAUDE_CODE_DISABLE_1M_CONTEXT'] | Should -BeNullOrEmpty
    }
    It '1M: AUTO_COMPACT=1000000，无 DISABLE' {
        $env_ = @{}
        Set-ContextWindowEnv -EnvObject $env_ -ContextWindowSize 1000000
        $env_['CLAUDE_CODE_AUTO_COMPACT_WINDOW'] | Should -Be '1000000'
        $env_.ContainsKey('CLAUDE_CODE_DISABLE_1M_CONTEXT') | Should -Be $false
    }
    It '1M: 清除模板遗留 DISABLE（PSCustomObject）' {
        $env_ = '{"CLAUDE_CODE_DISABLE_1M_CONTEXT":"1"}' | ConvertFrom-Json
        Set-ContextWindowEnv -EnvObject $env_ -ContextWindowSize 1000000
        $env_.CLAUDE_CODE_AUTO_COMPACT_WINDOW | Should -Be '1000000'
        $env_.PSObject.Properties['CLAUDE_CODE_DISABLE_1M_CONTEXT'] | Should -BeNullOrEmpty
    }
}

Describe 'Get-Config / Save-Config' {
    It 'roundtrip 保留账号结构字段' {
        $dir = New-TestDir 'cfg-roundtrip'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $projPath = Join-Path $dir 'roundtrip-proj'
        $cfg = @{
            configVersion = 2
            accounts = @(
                @{
                    name = 'acc1'; configFile = 'settings-account-acc1.json'; usageCount = 2
                    models = @(@{ id = 'm1'; name = 'Model 1'; contextWindow = '1M'; usageCount = 3 })
                }
            )
            defaultAccount = 'acc1'
            defaultModel = 'm1'
            defaultPermission = 'yes'
            projects = @(@{ path = $projPath; usageCount = 1 })
        }
        Save-Config $cfg
        $r = Get-Config
        $r | Should -Not -BeNullOrEmpty
        $r.configVersion | Should -Be 2
        $r.accounts[0].name | Should -Be 'acc1'
        $r.accounts[0].models[0].id | Should -Be 'm1'
        $r.accounts[0].models[0].usageCount | Should -Be 3
        $r.defaultAccount | Should -Be 'acc1'
        $r.defaultModel | Should -Be 'm1'
        $r.defaultPermission | Should -Be 'yes'
        $r.projects[0].path | Should -Be $projPath
    }
    It '旧配置缺字段时 Get-Config 可读且缺字段为 null' {
        $dir = New-TestDir 'cfg-legacy-read'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Set-Content -LiteralPath $configPath -Value '{"models":[{"id":"old1","name":"Old","configFile":"s.json"}],"defaultModel":"old1"}' -Encoding UTF8
        $r = Get-Config
        $r | Should -Not -BeNullOrEmpty
        $r.models[0].id | Should -Be 'old1'
        $r.models[0].usageCount | Should -BeNullOrEmpty
        $r.defaultPermission | Should -BeNullOrEmpty
    }
}

Describe 'ConvertTo-PermissionModeIndex' {
    It 'yes 映射到 bypassPermissions（索引 4）' {
        ConvertTo-PermissionModeIndex -DefaultPermission 'yes' | Should -Be 4
    }
    It 'no 映射到 default（索引 0）' {
        ConvertTo-PermissionModeIndex -DefaultPermission 'no' | Should -Be 0
    }
    It '无效值回退 default（索引 0）' {
        ConvertTo-PermissionModeIndex -DefaultPermission 'bogus' | Should -Be 0
        ConvertTo-PermissionModeIndex -DefaultPermission '' | Should -Be 0
    }
    It '索引回读模式名与 $script:PermissionModes 一致' {
        $script:PermissionModes[4].mode | Should -Be 'bypassPermissions'
        $script:PermissionModes.Count | Should -Be 6
    }
}

Describe '对象属性与模型辅助函数' {
    It 'PSCustomObject 读写移除属性' {
        $o = [pscustomobject]@{ a = 1 }
        Get-ObjectProperty -Object $o -Name 'a' | Should -Be 1
        Get-ObjectProperty -Object $o -Name 'missing' -Default 'd' | Should -Be 'd'
        Set-ObjectProperty -Object $o -Name 'b' -Value 2
        $o.b | Should -Be 2
        Set-ObjectProperty -Object $o -Name 'a' -Value 10
        $o.a | Should -Be 10
        Remove-ObjectProperty -Object $o -Name 'a'
        $o.PSObject.Properties['a'] | Should -BeNullOrEmpty
        Get-ObjectProperty -Object $null -Name 'x' -Default 'n' | Should -Be 'n'
    }
    It 'hashtable / OrderedDictionary 读写移除属性' {
        $h = @{ a = 1 }
        Get-ObjectProperty -Object $h -Name 'a' | Should -Be 1
        Set-ObjectProperty -Object $h -Name 'b' -Value 2
        $h['b'] | Should -Be 2
        Remove-ObjectProperty -Object $h -Name 'a'
        $h.ContainsKey('a') | Should -Be $false
        $od = [ordered]@{ x = 1 }
        Set-ObjectProperty -Object $od -Name 'y' -Value 2
        $od['y'] | Should -Be 2
        Remove-ObjectProperty -Object $od -Name 'x'
        $od.Contains('x') | Should -Be $false
        Remove-ObjectProperty -Object $null -Name 'z'
    }
    It 'Get-ModelActualId 优先 model 字段，缺省回退 id' {
        Get-ModelActualId -Model @{ id = 'id-1'; model = 'actual-1' } | Should -Be 'actual-1'
        Get-ModelActualId -Model @{ id = 'id-2' } | Should -Be 'id-2'
        Get-ModelActualId -Model ([pscustomobject]@{ id = 'id-3'; model = '' }) | Should -Be 'id-3'
    }
    It 'Get-ModelFallbackList 支持逗号字符串与数组' {
        $l1 = Get-ModelFallbackList -Model @{ fallbackModel = ' a , b ,, c ' }
        ($l1 -is [System.Array]) | Should -Be $true
        $l1.Count | Should -Be 3
        $l1[1] | Should -Be 'b'
        $l2 = Get-ModelFallbackList -Model @{ fallbackModel = @('x', ' y ') }
        $l2.Count | Should -Be 2
        $l2[1] | Should -Be 'y'
        (Get-ModelFallbackList -Model @{ id = 'm' }).Count | Should -Be 0
    }
    It 'Get-ModelLabel 与 Get-ModelProfileLabel' {
        $acc = @{ name = '智谱pro' }
        $m1 = @{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]' }
        $m2 = @{ id = 'glm-5.4[1m]'; name = 'glm-5.4[1m]'; model = 'glm-5.4-raw' }
        (Get-ModelLabel -Model $m1) | Should -Be 'glm-5.3[1m]'
        (Get-ModelLabel -Model $m2) | Should -Be 'glm-5.4[1m] → glm-5.4-raw'
        (Get-ModelProfileLabel -Account $acc -Model $m1) | Should -Be '智谱pro/glm-5.3[1m]'
        $m3 = @{ id = 'x'; name = '自定义名' }
        (Get-ModelProfileLabel -Account $acc -Model $m3) | Should -Be '智谱pro/自定义名'
        $mSame = @{ id = 'same'; name = '智谱pro' }
        (Get-ModelProfileLabel -Account $acc -Model $mSame) | Should -Be '智谱pro/智谱pro'
    }
    It 'Find-Account / Find-ModelInAccount 不区分大小写且空输入安全' {
        $cfg = [pscustomobject]@{
            accounts = @(
                [pscustomobject]@{
                    name = '智谱pro'
                    models = @([pscustomobject]@{ id = 'Glm-5.3[1m]'; name = 'glm' })
                }
            )
        }
        (Find-Account -Config $cfg -AccountName ' 智谱PRO ').name | Should -Be '智谱pro'
        (Find-Account -Config $cfg -AccountName 'nope') | Should -BeNullOrEmpty
        (Find-Account -Config $null -AccountName 'x') | Should -BeNullOrEmpty
        (Find-Account -Config $cfg -AccountName '') | Should -BeNullOrEmpty
        $acc = Find-Account -Config $cfg -AccountName '智谱pro'
        (Find-ModelInAccount -Account $acc -ModelId 'glm-5.3[1m]').id | Should -Be 'Glm-5.3[1m]'
        (Find-ModelInAccount -Account $acc -ModelId '') | Should -BeNullOrEmpty
        (Find-ModelInAccount -Account $null -ModelId 'x') | Should -BeNullOrEmpty
    }
}

Describe 'Get-ModelPickerConfig / Sync-AccountSettings' {
    It '按模型生成 options，含 label 与 description，并保留 behavesAs' {
        $acc = @{
            models = @(
                @{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; contextWindow = '1M' },
                @{ id = 'glm-5.4[1m]'; name = 'glm-5.4[1m]'; contextWindow = '500K'; effort = 'max'; behavesAs = 'opus' }
            )
        }
        $picker = Get-ModelPickerConfig -Account $acc
        $picker.replaceBuiltInOptions | Should -Be $true
        $picker.options.Count | Should -Be 2
        $picker.options[0].model | Should -Be 'glm-5.3[1m]'
        $picker.options[0].label | Should -Be 'glm-5.3[1m]'
        $picker.options[0].description | Should -Be '1M 上下文'
        $picker.options[1].model | Should -Be 'glm-5.4[1m]'
        $picker.options[1].description | Should -Be '500K 上下文 · effort max'
        $picker.options[1].behavesAs | Should -Be 'opus'
        $picker.options[0].Contains('behavesAs') | Should -Be $false
    }
    It '按实际模型 id 去重（同一实际模型的多个条目仅保留首个）' {
        $acc = @{
            models = @(
                @{ id = 'qwen-30k'; name = 'Qwen 30K'; model = 'qwen3.8-27b'; contextWindow = '30K' },
                @{ id = 'qwen-50k'; name = 'Qwen 50K'; model = 'qwen3.8-27b'; contextWindow = '50K' },
                @{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; contextWindow = '1M' }
            )
        }
        $picker = Get-ModelPickerConfig -Account $acc
        $picker.options.Count | Should -Be 2
        $picker.options[0].model | Should -Be 'qwen3.8-27b'
        $picker.options[0].label | Should -Be 'Qwen 30K'
        $picker.options[1].model | Should -Be 'glm-5.3[1m]'
    }
    It 'Sync-AccountSettings 更新 model 与 modelPicker，保留其余字段与 token' {
        $dir = New-TestDir 'sync-1'
        $CONFIG_DIR = $dir
        $path = New-BaseAccountSettings -Dir $dir -FileName 'settings-account-sync.json'
        $acc = [pscustomobject]@{
            name = '智谱pro'; configFile = 'settings-account-sync.json'; usageCount = 0
            models = @(
                [pscustomobject]@{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; contextWindow = '1M'; usageCount = 0 },
                [pscustomobject]@{ id = 'glm-5.4[1m]'; name = 'glm-5.4[1m]'; contextWindow = '500K'; effort = 'max'; usageCount = 0 }
            )
        }
        (Sync-AccountSettings -Account $acc) | Should -Be $true
        $s = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $s.model | Should -Be 'glm-5.3[1m]'
        $s.modelPicker.replaceBuiltInOptions | Should -Be $true
        $s.modelPicker.options.Count | Should -Be 2
        $s.env.ANTHROPIC_AUTH_TOKEN | Should -Be 'tok-test'
        $s.env.ANTHROPIC_BASE_URL | Should -Be 'https://api.example.test/anthropic'
        $s.env.FOO | Should -Be 'base-foo'
    }
    It 'Sync-AccountSettings 文件不存在或账号为空时返回 false' {
        $CONFIG_DIR = New-TestDir 'sync-missing'
        $acc = @{ name = 'x'; configFile = 'no-such.json'; models = @() }
        (Sync-AccountSettings -Account $acc) | Should -Be $false
        (Sync-AccountSettings -Account $null) | Should -Be $false
    }
}

Describe 'New-AccountSettingsTemplate' {
    It '无模板时使用硬编码母版并写入 modelPicker 与凭据' {
        $dir = New-TestDir 'tpl-new-1'
        $CONFIG_DIR = $dir
        $models = @(
            [ordered]@{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; contextWindow = '1M'; usageCount = 0 },
            [ordered]@{ id = 'glm-5.4[1m]'; name = 'glm-5.4[1m]'; contextWindow = '500K'; effort = 'max'; usageCount = 0 }
        )
        $ok = New-AccountSettingsTemplate -AccountName '智谱pro' -configFile 'settings-account-pro.json' `
            -authToken 'tok-new' -baseUrl 'https://open.bigmodel.cn/api/anthropic' `
            -haikuModel 'glm-5.3-flash[1m]' -Models $models
        $ok | Should -Be $true
        $s = Get-Content -LiteralPath (Join-Path $dir 'settings-account-pro.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $s.model | Should -Be 'glm-5.3[1m]'
        $s.env.ANTHROPIC_AUTH_TOKEN | Should -Be 'tok-new'
        $s.env.ANTHROPIC_BASE_URL | Should -Be 'https://open.bigmodel.cn/api/anthropic'
        $s.env.ANTHROPIC_DEFAULT_HAIKU_MODEL | Should -Be 'glm-5.3-flash[1m]'
        $s.env.ANTHROPIC_DEFAULT_OPUS_MODEL | Should -BeNullOrEmpty
        $s.env.ANTHROPIC_DEFAULT_SONNET_MODEL | Should -BeNullOrEmpty
        $s.env.CLAUDE_PROFILE | Should -BeNullOrEmpty
        $s.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW | Should -BeNullOrEmpty
        $s.env.ENABLE_TOOL_SEARCH | Should -Be 'false'
        $s.PSObject.Properties['fallbackModel'] | Should -BeNullOrEmpty
        $s.modelPicker.replaceBuiltInOptions | Should -Be $true
        $s.modelPicker.options.Count | Should -Be 2
        $s.modelPicker.options[1].model | Should -Be 'glm-5.4[1m]'
        $s.language | Should -Be '中文'
    }
    It '复用已有 settings 模板：剥离按模型 env / fallbackModel / modelPicker，保留公共配置' {
        $dir = New-TestDir 'tpl-reuse-1'
        $CONFIG_DIR = $dir
        $existing = Join-Path $dir 'settings-old.json'
        Write-TestJsonFile -Path $existing -Object @{
            model = 'old'
            fallbackModel = @('old-fb')
            modelPicker = @{ replaceBuiltInOptions = $false; options = @() }
            customTop = 'keep-me'
            env = @{
                ANTHROPIC_AUTH_TOKEN = 'old-token'
                ANTHROPIC_BASE_URL = 'https://old.example'
                ANTHROPIC_DEFAULT_HAIKU_MODEL = 'old-haiku'
                ANTHROPIC_DEFAULT_OPUS_MODEL = 'old-opus'
                ANTHROPIC_DEFAULT_SONNET_MODEL = 'old-sonnet'
                ANTHROPIC_DEFAULT_FABLE_MODEL = 'old-fable'
                CLAUDE_PROFILE = 'old-profile'
                CLAUDE_CODE_SUBAGENT_MODEL = 'old-sub'
                CLAUDE_CODE_SUBAGENT_MODEL_FORCE = '1'
                CLAUDE_CODE_AUTO_COMPACT_WINDOW = '1000000'
                CLAUDE_CODE_DISABLE_1M_CONTEXT = '1'
                CUSTOM_KEEP = 'yes'
            }
        }
        $models = @([ordered]@{ id = 'glm-5.4[1m]'; name = 'glm-5.4[1m]'; contextWindow = '500K'; effort = 'max'; usageCount = 0 })
        $ok = New-AccountSettingsTemplate -AccountName '新账号' -configFile 'settings-account-new.json' `
            -authToken 'tok2' -baseUrl 'https://new.example' -haikuModel 'haiku-new' -Models $models
        $ok | Should -Be $true
        $s = Get-Content -LiteralPath (Join-Path $dir 'settings-account-new.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $s.env.ANTHROPIC_AUTH_TOKEN | Should -Be 'tok2'
        $s.env.ANTHROPIC_BASE_URL | Should -Be 'https://new.example'
        $s.env.ANTHROPIC_DEFAULT_HAIKU_MODEL | Should -Be 'haiku-new'
        $s.env.CUSTOM_KEEP | Should -Be 'yes'
        $s.customTop | Should -Be 'keep-me'
        foreach ($k in @('ANTHROPIC_DEFAULT_OPUS_MODEL', 'ANTHROPIC_DEFAULT_SONNET_MODEL', 'ANTHROPIC_DEFAULT_FABLE_MODEL', 'CLAUDE_PROFILE', 'CLAUDE_CODE_SUBAGENT_MODEL', 'CLAUDE_CODE_SUBAGENT_MODEL_FORCE', 'CLAUDE_CODE_AUTO_COMPACT_WINDOW', 'CLAUDE_CODE_DISABLE_1M_CONTEXT')) {
            $s.env.PSObject.Properties[$k] | Should -BeNullOrEmpty
        }
        $s.PSObject.Properties['fallbackModel'] | Should -BeNullOrEmpty
        $s.model | Should -Be 'glm-5.4[1m]'
        $s.modelPicker.replaceBuiltInOptions | Should -Be $true
        $s.modelPicker.options.Count | Should -Be 1
        $s.modelPicker.options[0].model | Should -Be 'glm-5.4[1m]'
    }
}

Describe 'Build-EffectiveSettings' {
    BeforeEach {
        $script:BeDir = New-TestDir ("be-" + [guid]::NewGuid().ToString('N'))
        $script:BeSettingsPath = New-BaseAccountSettings -Dir $script:BeDir -FileName 'settings-account-be.json'
    }

    It '按模型注入模型槽/上下文/子代理/haiku/envOverrides/modelPicker/fallback（model 与 id 不同）' {
        $CONFIG_DIR = $script:BeDir
        $acc = [pscustomobject]@{
            name = '智谱pro'; configFile = 'settings-account-be.json'; usageCount = 0
            models = @(
                [pscustomobject]@{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; contextWindow = '1M'; usageCount = 0 },
                [pscustomobject]@{
                    id = 'glm-5.4[1m]'; name = 'glm-5.4[1m]'; model = 'glm-5.4-raw'; contextWindow = '500K'; effort = 'max'
                    fallbackModel = 'glm-5.3-flash[1m], glm-5.3[1m]'; subagentModel = 'glm-5.3-flash[1m]!'; haikuModel = 'haiku-override'
                    envOverrides = [ordered]@{ FOO = 'model-foo'; EXTRA = $null; NEWKEY = 'new-val' }; usageCount = 1
                }
            )
        }
        $eff = Build-EffectiveSettings -Account $acc -Model $acc.models[1]
        $eff.model | Should -Be 'glm-5.4-raw'
        $eff.env.ANTHROPIC_DEFAULT_OPUS_MODEL | Should -Be 'glm-5.4-raw'
        $eff.env.ANTHROPIC_DEFAULT_SONNET_MODEL | Should -Be 'glm-5.4-raw'
        $eff.env.ANTHROPIC_DEFAULT_FABLE_MODEL | Should -Be 'glm-5.4-raw'
        $eff.env.ANTHROPIC_DEFAULT_HAIKU_MODEL | Should -Be 'haiku-override'
        $eff.env.CLAUDE_CODE_SUBAGENT_MODEL | Should -Be 'glm-5.3-flash[1m]'
        $eff.env.CLAUDE_CODE_SUBAGENT_MODEL_FORCE | Should -Be '1'
        $eff.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW | Should -Be '500000'
        $eff.env.PSObject.Properties['CLAUDE_CODE_DISABLE_1M_CONTEXT'] | Should -BeNullOrEmpty
        $eff.env.CLAUDE_PROFILE | Should -Be '智谱pro/glm-5.4[1m]'
        $eff.env.FOO | Should -Be 'model-foo'
        $eff.env.PSObject.Properties['EXTRA'] | Should -BeNullOrEmpty
        $eff.env.NEWKEY | Should -Be 'new-val'
        $eff.env.ANTHROPIC_AUTH_TOKEN | Should -Be 'tok-test'
        $eff.env.ANTHROPIC_BASE_URL | Should -Be 'https://api.example.test/anthropic'
        $eff.fallbackModel.Count | Should -Be 2
        $eff.fallbackModel[0] | Should -Be 'glm-5.3-flash[1m]'
        $eff.fallbackModel[1] | Should -Be 'glm-5.3[1m]'
        $eff.modelPicker.replaceBuiltInOptions | Should -Be $true
        $eff.modelPicker.options.Count | Should -Be 2
        $eff.modelPicker.options[1].model | Should -Be 'glm-5.4-raw'
        $eff.modelPicker.options[1].description | Should -Be '500K 上下文 · effort max'
        $eff.customTop | Should -Be 'keep-top'
    }

    It '200K：写 DISABLE_1M_CONTEXT 并移除 AUTO_COMPACT_WINDOW' {
        $CONFIG_DIR = $script:BeDir
        $m = [pscustomobject]@{ id = 'm200'; name = 'm200'; contextWindow = '200K'; usageCount = 0 }
        $acc = [pscustomobject]@{ name = 'acc'; configFile = 'settings-account-be.json'; models = @($m) }
        $eff = Build-EffectiveSettings -Account $acc -Model $m
        $eff.env.CLAUDE_CODE_DISABLE_1M_CONTEXT | Should -Be '1'
        $eff.env.PSObject.Properties['CLAUDE_CODE_AUTO_COMPACT_WINDOW'] | Should -BeNullOrEmpty
        $eff.env.CLAUDE_PROFILE | Should -Be 'acc/m200'
    }

    It '1M：写 AUTO_COMPACT_WINDOW=1000000 并移除 DISABLE_1M_CONTEXT' {
        $CONFIG_DIR = $script:BeDir
        $m = [pscustomobject]@{ id = 'm1m'; name = 'm1m'; contextWindow = '1M'; usageCount = 0 }
        $acc = [pscustomobject]@{ name = 'acc'; configFile = 'settings-account-be.json'; models = @($m) }
        $eff = Build-EffectiveSettings -Account $acc -Model $m
        $eff.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW | Should -Be '1000000'
        $eff.env.PSObject.Properties['CLAUDE_CODE_DISABLE_1M_CONTEXT'] | Should -BeNullOrEmpty
    }

    It 'subagentModel 不带 ! 时保留 SUBAGENT_MODEL 并移除 FORCE（账号基础残留也不泄漏）' {
        $CONFIG_DIR = $script:BeDir
        $m = [pscustomobject]@{ id = 'msub'; name = 'msub'; contextWindow = '1M'; subagentModel = 'sub-nonstrict'; usageCount = 0 }
        $acc = [pscustomobject]@{ name = 'acc'; configFile = 'settings-account-be.json'; models = @($m) }
        $eff = Build-EffectiveSettings -Account $acc -Model $m
        $eff.env.CLAUDE_CODE_SUBAGENT_MODEL | Should -Be 'sub-nonstrict'
        $eff.env.PSObject.Properties['CLAUDE_CODE_SUBAGENT_MODEL_FORCE'] | Should -BeNullOrEmpty
    }

    It '未设置 fallbackModel / subagentModel 时清除顶层 fallback 与账号基础残留受管键，haiku 沿用账号值' {
        $CONFIG_DIR = $script:BeDir
        $m = [pscustomobject]@{ id = 'mplain'; name = 'mplain'; contextWindow = '1M'; usageCount = 0 }
        $acc = [pscustomobject]@{ name = 'acc'; configFile = 'settings-account-be.json'; models = @($m) }
        $eff = Build-EffectiveSettings -Account $acc -Model $m
        $eff.PSObject.Properties['fallbackModel'] | Should -BeNullOrEmpty
        $eff.env.PSObject.Properties['CLAUDE_CODE_SUBAGENT_MODEL'] | Should -BeNullOrEmpty
        $eff.env.PSObject.Properties['CLAUDE_CODE_SUBAGENT_MODEL_FORCE'] | Should -BeNullOrEmpty
        $eff.env.ANTHROPIC_DEFAULT_HAIKU_MODEL | Should -Be 'haiku-account'
        $eff.env.CLAUDE_PROFILE | Should -Be 'acc/mplain'
    }

    It 'envOverrides 中后续动态值优先于覆盖值（受管键以模型为准）' {
        $CONFIG_DIR = $script:BeDir
        $m = [pscustomobject]@{
            id = 'mov'; name = 'mov'; contextWindow = '1M'; usageCount = 0
            envOverrides = [ordered]@{ ANTHROPIC_DEFAULT_OPUS_MODEL = 'should-be-overwritten'; CLAUDE_PROFILE = 'bad'; CUSTOM = 'ok' }
        }
        $acc = [pscustomobject]@{ name = 'acc'; configFile = 'settings-account-be.json'; models = @($m) }
        $eff = Build-EffectiveSettings -Account $acc -Model $m
        $eff.env.ANTHROPIC_DEFAULT_OPUS_MODEL | Should -Be 'mov'
        $eff.env.CLAUDE_PROFILE | Should -Be 'acc/mov'
        $eff.env.CUSTOM | Should -Be 'ok'
    }

    It 'CLAUDE_CODE_MAX_CONTEXT_TOKENS 与所选窗口同步（账号基础与 envOverrides 两条路径）' {
        $CONFIG_DIR = $script:BeDir
        $path = Join-Path $script:BeDir 'settings-account-be.json'
        $raw = Get-Content -LiteralPath $path -Raw -Encoding UTF8 | ConvertFrom-Json
        $raw.env | Add-Member -MemberType NoteProperty -Name 'CLAUDE_CODE_MAX_CONTEXT_TOKENS' -Value '30000' -Force
        $raw | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $path -Encoding UTF8
        $mBase = [pscustomobject]@{ id = 'mb'; name = 'mb'; contextWindow = '200K'; usageCount = 0 }
        $mOver = [pscustomobject]@{ id = 'mo'; name = 'mo'; contextWindow = '500K'; usageCount = 0; envOverrides = [ordered]@{ CLAUDE_CODE_MAX_CONTEXT_TOKENS = '40000' } }
        $acc = [pscustomobject]@{ name = 'acc'; configFile = 'settings-account-be.json'; models = @($mBase, $mOver) }
        $effBase = Build-EffectiveSettings -Account $acc -Model $mBase
        $effBase.env.CLAUDE_CODE_MAX_CONTEXT_TOKENS | Should -Be '200000'
        $effBase.env.CLAUDE_CODE_DISABLE_1M_CONTEXT | Should -Be '1'
        $effOver = Build-EffectiveSettings -Account $acc -Model $mOver
        $effOver.env.CLAUDE_CODE_MAX_CONTEXT_TOKENS | Should -Be '500000'
        $effOver.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW | Should -Be '500000'
    }

    It '账号 settings 文件不存在时抛错' {
        $CONFIG_DIR = New-TestDir 'be-missing'
        $m = [pscustomobject]@{ id = 'm'; name = 'm'; usageCount = 0 }
        $acc = [pscustomobject]@{ name = 'acc'; configFile = 'no-such.json'; models = @($m) }
        { Build-EffectiveSettings -Account $acc -Model $m } | Should -Throw
    }
}

Describe 'Write-EffectiveSettingsFile' {
    It '生成可解析的临时 settings 文件并返回路径' {
        $dir = New-TestDir 'write-eff-1'
        $CONFIG_DIR = $dir
        $null = New-BaseAccountSettings -Dir $dir -FileName 'settings-account-we.json'
        $m = [pscustomobject]@{ id = 'we-model'; name = 'we-model'; contextWindow = '500K'; usageCount = 0 }
        $acc = [pscustomobject]@{ name = 'we-acc'; configFile = 'settings-account-we.json'; models = @($m) }
        $tmp = Write-EffectiveSettingsFile -Account $acc -Model $m
        try {
            (Test-Path -LiteralPath $tmp -PathType Leaf) | Should -Be $true
            # 含凭据的临时文件必须落在 %TEMP%\cboot（位置契约，防重构改目录静默破坏）
            (Split-Path $tmp -Parent) | Should -Be (Join-Path ([System.IO.Path]::GetTempPath()) 'cboot')
            $s = Get-Content -LiteralPath $tmp -Raw -Encoding UTF8 | ConvertFrom-Json
            $s.model | Should -Be 'we-model'
            $s.env.CLAUDE_PROFILE | Should -Be 'we-acc/we-model'
            $s.env.CLAUDE_CODE_AUTO_COMPACT_WINDOW | Should -Be '500000'
            $s.env.ANTHROPIC_DEFAULT_OPUS_MODEL | Should -Be 'we-model'
            $s.modelPicker.options.Count | Should -Be 1
        } finally {
            Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
        }
    }
}

Describe 'Convert-LegacyConfig 旧版配置迁移' {
    It '按凭据分组、max 归一记 aliases、保留差异 envOverrides 并重映射 lastLaunch' {
        $dir = New-TestDir 'mig-1'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $proj = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $proj -Force | Out-Null

        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-a1.json') -Token 'tokZ' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]' -Haiku 'haiku-a' -EnvExtra @{ FOO = 'base'; EXTRA = 'base' } -TopExtra @{ fallbackModel = @('glm-5.3-flash[1m]') }
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-a2.json') -Token 'tokZ' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3-flash[1m]' -Haiku 'haiku-a' -EnvExtra @{ FOO = 'base'; BIG = 'model-only' }
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-b1.json') -Token 'tokMax' -BaseUrl 'https://open.bigmodel.cn/api/anthropic/' -Model 'glm-5.3[1m]' -Haiku 'haiku-b' -EnvExtra @{ MAX_CTX = '50000'; CLAUDE_CODE_SUBAGENT_MODEL = 'sub-x'; CLAUDE_CODE_SUBAGENT_MODEL_FORCE = '1' } -TopExtra @{ fallbackModel = @('fb1', 'fb2') }
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-b2.json') -Token 'tokMax' -BaseUrl 'https://open.bigmodel.cn/api/anthropic/' -Model 'glm-5.3-flash[1m]' -Haiku 'haiku-b2'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-c.json') -Token 'tokL' -BaseUrl 'http://localhost:8095' -Model 'qwen3.8-27b' -Haiku 'qwen-haiku'

        $legacy = @{
            models = @(
                @{ id = 'glm-5.3-flash[1m]'; name = 'glm-5.3-flash[1m]'; configFile = 'settings-a2.json'; contextWindow = '1M'; usageCount = 1 },
                @{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; configFile = 'settings-a1.json'; contextWindow = '1M'; usageCount = 2 },
                @{ id = 'glm-5.3[1m]max'; name = 'glm-5.3[1m]max'; configFile = 'settings-b1.json'; contextWindow = '1M'; usageCount = 3 },
                @{ id = 'glm-5.3-flash[1m]max'; name = 'glm-5.3-flash[1m]max'; configFile = 'settings-b2.json'; contextWindow = '1M'; usageCount = 4 },
                @{ id = 'local-qwen'; name = 'local-qwen'; configFile = 'settings-c.json'; contextWindow = '30K'; usageCount = 1 }
            )
            defaultModel = 'glm-5.3[1m]'
            defaultPermission = 'yes'
            projects = @(@{ path = $proj; usageCount = 1 })
            lastLaunch = @{
                configFile = 'settings-b1.json'; modelId = 'glm-5.3[1m]max'; modelName = 'glm-5.3[1m]max'
                projectPath = $proj; permissionMode = 'plan'; timestamp = '2026-12-16 10:00:00'
            }
        }
        Write-TestJsonFile -Path $configPath -Object $legacy
        $origRaw = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8
        $ok = Convert-LegacyConfig -Config (Get-Config)
        $ok | Should -Be $true

        $newRaw = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8
        $newRaw | Should -Not -Match 'tokZ'
        $newRaw | Should -Not -Match 'tokMax'
        $newRaw | Should -Not -Match 'tokL'
        $new = Get-Config
        $new.configVersion | Should -Be 2
        $new.accounts.Count | Should -Be 3
        $new.accounts[0].name | Should -Be '智谱'
        $new.accounts[1].name | Should -Be '智谱 max'
        $new.accounts[2].name | Should -Be '本地 8095'
        $new.defaultAccount | Should -Be '智谱'
        $new.defaultModel | Should -Be 'glm-5.3[1m]'

        # Group A：基础模型取 defaultModel 所在记录；usageCount 为组内和；envOverrides 记录差异
        $accA = $new.accounts[0]
        $accA.configFile | Should -Be 'settings-account-zhipu.json'
        $accA.usageCount | Should -Be 3
        $accA.models.Count | Should -Be 2
        $accA.models[0].id | Should -Be 'glm-5.3[1m]'
        $accA.models[0].fallbackModel | Should -Be 'glm-5.3-flash[1m]'
        $accA.models[1].id | Should -Be 'glm-5.3-flash[1m]'
        $accA.models[1].envOverrides.BIG | Should -Be 'model-only'
        $accA.models[1].envOverrides.PSObject.Properties['EXTRA'] | Should -Not -BeNullOrEmpty
        $accA.models[1].envOverrides.EXTRA | Should -BeNullOrEmpty
        $accA.models[1].envOverrides.PSObject.Properties['FOO'] | Should -BeNullOrEmpty
        $accA.models[1].usageCount | Should -Be 1

        $sa = Get-Content -LiteralPath (Join-Path $dir $accA.configFile) -Raw -Encoding UTF8 | ConvertFrom-Json
        $sa.model | Should -Be 'glm-5.3[1m]'
        $sa.env.ANTHROPIC_AUTH_TOKEN | Should -Be 'tokZ'
        $sa.env.ANTHROPIC_BASE_URL | Should -Be 'https://open.bigmodel.cn/api/anthropic'
        $sa.env.ANTHROPIC_DEFAULT_HAIKU_MODEL | Should -Be 'haiku-a'
        $sa.env.FOO | Should -Be 'base'
        $sa.env.ANTHROPIC_DEFAULT_OPUS_MODEL | Should -BeNullOrEmpty
        $sa.env.CLAUDE_PROFILE | Should -BeNullOrEmpty
        $sa.PSObject.Properties['fallbackModel'] | Should -BeNullOrEmpty
        $sa.modelPicker.replaceBuiltInOptions | Should -Be $true
        $sa.modelPicker.options.Count | Should -Be 2
        $sa.modelPicker.options[0].model | Should -Be 'glm-5.3[1m]'

        # Group B：max 后缀归一 + aliases、子代理严格标记、haiku 覆盖、envOverrides 差异（null 表示移除）
        $accB = $new.accounts[1]
        $accB.configFile | Should -Be 'settings-account-zhipu-max.json'
        $accB.usageCount | Should -Be 7
        $accB.models.Count | Should -Be 2
        $accB.models[0].id | Should -Be 'glm-5.3[1m]'
        $accB.models[0].name | Should -Be 'glm-5.3[1m]'
        $accB.models[0].aliases.Count | Should -Be 1
        $accB.models[0].aliases[0] | Should -Be 'glm-5.3[1m]max'
        $accB.models[0].fallbackModel | Should -Be 'fb1,fb2'
        $accB.models[0].subagentModel | Should -Be 'sub-x!'
        $accB.models[0].PSObject.Properties['envOverrides'] | Should -BeNullOrEmpty
        $accB.models[1].id | Should -Be 'glm-5.3-flash[1m]'
        $accB.models[1].aliases[0] | Should -Be 'glm-5.3-flash[1m]max'
        $accB.models[1].haikuModel | Should -Be 'haiku-b2'
        $accB.models[1].envOverrides.PSObject.Properties['MAX_CTX'] | Should -Not -BeNullOrEmpty
        $accB.models[1].envOverrides.MAX_CTX | Should -BeNullOrEmpty
        $accB.models[1].envOverrides.PSObject.Properties['CLAUDE_CODE_SUBAGENT_MODEL'] | Should -BeNullOrEmpty

        $sb = Get-Content -LiteralPath (Join-Path $dir $accB.configFile) -Raw -Encoding UTF8 | ConvertFrom-Json
        $sb.model | Should -Be 'glm-5.3[1m]'
        $sb.env.ANTHROPIC_AUTH_TOKEN | Should -Be 'tokMax'
        $sb.env.ANTHROPIC_BASE_URL | Should -Be 'https://open.bigmodel.cn/api/anthropic/'
        $sb.env.ANTHROPIC_DEFAULT_HAIKU_MODEL | Should -Be 'haiku-b'
        $sb.env.MAX_CTX | Should -Be '50000'
        $sb.modelPicker.options.Count | Should -Be 2
        $sb.env.ANTHROPIC_DEFAULT_OPUS_MODEL | Should -BeNullOrEmpty

        # Group C：模型实际名与旧 id 不同 → model 字段保存；本地账号名/文件名
        $accC = $new.accounts[2]
        $accC.configFile | Should -Be 'settings-account-local-8095.json'
        $accC.models[0].id | Should -Be 'local-qwen'
        $accC.models[0].model | Should -Be 'qwen3.8-27b'
        $accC.models[0].contextWindow | Should -Be '30K'
        $sc = Get-Content -LiteralPath (Join-Path $dir $accC.configFile) -Raw -Encoding UTF8 | ConvertFrom-Json
        $sc.model | Should -Be 'qwen3.8-27b'
        $sc.env.ANTHROPIC_DEFAULT_HAIKU_MODEL | Should -Be 'qwen-haiku'

        # lastLaunch 重映射到 智谱 max / glm-5.3[1m]
        $new.lastLaunch.accountName | Should -Be '智谱 max'
        $new.lastLaunch.modelId | Should -Be 'glm-5.3[1m]'
        $new.lastLaunch.modelName | Should -Be 'glm-5.3[1m]'
        $new.lastLaunch.configFile | Should -Be 'settings-account-zhipu-max.json'
        $new.lastLaunch.projectPath | Should -Be $proj
        $new.lastLaunch.permissionMode | Should -Be 'plan'
        $new.lastLaunch.timestamp | Should -Be '2026-12-16 10:00:00'

        # 备份旧配置且旧 per-model settings 保留
        $backups = @(Get-ChildItem -LiteralPath $dir -Filter 'claude-config.json.bak-legacy-*')
        $backups.Count | Should -Be 1
        (Get-Content -LiteralPath $backups[0].FullName -Raw -Encoding UTF8) | Should -Be $origRaw
        (Get-Content -LiteralPath $backups[0].FullName -Raw -Encoding UTF8) | Should -Not -Match 'tokZ'
        (Test-Path -LiteralPath (Join-Path $dir 'settings-a1.json') -PathType Leaf) | Should -Be $true
    }

    It '缺 settings 文件的条目单独成组并沿用旧 configFile；默认模型所在组排最前' {
        $dir = New-TestDir 'mig-2'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-ok.json') -Token 'tokA' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]' -Haiku 'haiku-a'
        $legacy = @{
            models = @(
                @{ id = 'm-ok'; name = 'm-ok'; configFile = 'settings-ok.json'; usageCount = 2 },
                @{ id = 'm-miss'; name = 'm-miss'; configFile = 'settings-missing.json'; usageCount = 0 }
            )
            defaultModel = 'm-miss'
            defaultPermission = 'no'
            projects = @()
        }
        Write-TestJsonFile -Path $configPath -Object $legacy
        $ok = Convert-LegacyConfig -Config (Get-Config)
        $ok | Should -Be $true
        $new = Get-Config
        $new.accounts.Count | Should -Be 2
        $new.accounts[0].name | Should -Be '账号 1'
        $new.accounts[0].configFile | Should -Be 'settings-missing.json'
        $new.accounts[0].models[0].id | Should -Be 'm-miss'
        $new.accounts[1].name | Should -Be '智谱'
        $new.accounts[1].configFile | Should -Be 'settings-account-zhipu.json'
        $new.defaultAccount | Should -Be '账号 1'
        $new.defaultModel | Should -Be 'm-miss'
        (Test-Path -LiteralPath (Join-Path $dir 'settings-account-zhipu.json') -PathType Leaf) | Should -Be $true
        (Test-Path -LiteralPath (Join-Path $dir 'settings-missing.json')) | Should -Be $false
    }

    It '目标账号 settings 文件名冲突时自动避让且不覆盖已有文件' {
        $dir = New-TestDir 'mig-3'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $existing = Join-Path $dir 'settings-account-zhipu.json'
        Set-Content -LiteralPath $existing -Value '{"keep":"me"}' -Encoding UTF8
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-a.json') -Token 'tok1' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]'
        Write-TestJsonFile -Path $configPath -Object @{
            models = @(@{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; configFile = 'settings-a.json'; usageCount = 0 })
            defaultModel = 'glm-5.3[1m]'
            defaultPermission = 'yes'
            projects = @()
        }
        $ok = Convert-LegacyConfig -Config (Get-Config)
        $ok | Should -Be $true
        $new = Get-Config
        $new.accounts[0].name | Should -Be '智谱'
        $new.accounts[0].configFile | Should -Be 'settings-account-zhipu-2.json'
        (Get-Content -LiteralPath $existing -Raw -Encoding UTF8) | Should -Match '"keep"'
        (Test-Path -LiteralPath (Join-Path $dir 'settings-account-zhipu-2.json') -PathType Leaf) | Should -Be $true
    }

    It '同域名不同凭据的账号按顺序编号命名（智谱 / 智谱 2）' {
        $dir = New-TestDir 'mig-4'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-t1.json') -Token 'tok1' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-t2.json') -Token 'tok2' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]'
        Write-TestJsonFile -Path $configPath -Object @{
            models = @(
                @{ id = 'm-first'; name = 'm-first'; configFile = 'settings-t1.json'; usageCount = 0 },
                @{ id = 'm-second'; name = 'm-second'; configFile = 'settings-t2.json'; usageCount = 0 }
            )
            defaultModel = 'm-first'
            defaultPermission = 'yes'
            projects = @()
        }
        $ok = Convert-LegacyConfig -Config (Get-Config)
        $ok | Should -Be $true
        $new = Get-Config
        $new.accounts.Count | Should -Be 2
        $new.accounts[0].name | Should -Be '智谱'
        $new.accounts[1].name | Should -Be '智谱 2'
        $new.accounts[1].configFile | Should -Be 'settings-account-zhipu-2.json'
    }

    It '基础模型无 Haiku 时不向其他模型借用；HAIKU 差异写入 haikuModel 覆盖' {
        $dir = New-TestDir 'mig-haiku'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-m1.json') -Token 'tokH' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]' -Haiku ''
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-m2.json') -Token 'tokH' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.4[1m]' -Haiku 'glm-5.3-flash[1m]'
        Write-TestJsonFile -Path $configPath -Object @{
            models = @(
                @{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; configFile = 'settings-m1.json'; usageCount = 0 },
                @{ id = 'glm-5.4[1m]'; name = 'glm-5.4[1m]'; configFile = 'settings-m2.json'; usageCount = 0 }
            )
            defaultModel = 'glm-5.3[1m]'
            defaultPermission = 'yes'
            projects = @()
        }
        Convert-LegacyConfig -Config (Get-Config) | Should -Be $true
        $new = Get-Config
        $new.accounts.Count | Should -Be 1
        $new.accounts[0].models[0].id | Should -Be 'glm-5.3[1m]'
        $new.accounts[0].models[0].PSObject.Properties['haikuModel'] | Should -BeNullOrEmpty
        $new.accounts[0].models[1].haikuModel | Should -Be 'glm-5.3-flash[1m]'
        $s = Get-Content -LiteralPath (Join-Path $dir 'settings-account-zhipu.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $s.env.PSObject.Properties['ANTHROPIC_DEFAULT_HAIKU_MODEL'] | Should -BeNullOrEmpty
    }

    It '凭据分组区分大小写（token 仅大小写不同时不合并）' {
        $dir = New-TestDir 'mig-case-group'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-g1.json') -Token 'AbC123' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-g2.json') -Token 'abc123' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.4[1m]'
        Write-TestJsonFile -Path $configPath -Object @{
            models = @(
                @{ id = 'm-g1'; name = 'm-g1'; configFile = 'settings-g1.json'; usageCount = 0 },
                @{ id = 'm-g2'; name = 'm-g2'; configFile = 'settings-g2.json'; usageCount = 0 }
            )
            defaultModel = 'm-g1'
            defaultPermission = 'yes'
            projects = @()
        }
        Convert-LegacyConfig -Config (Get-Config) | Should -Be $true
        $new = Get-Config
        $new.accounts.Count | Should -Be 2
        $new.accounts[0].name | Should -Be '智谱'
        $new.accounts[1].name | Should -Be '智谱 2'
    }

    It 'max 归一后的新 id 使用真实模型名（保留其大小写），旧 id 进 aliases' {
        $dir = New-TestDir 'mig-maxcase'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-mx.json') -Token 'tokX' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.4[1m]'
        Write-TestJsonFile -Path $configPath -Object @{
            models = @(@{ id = 'GLM-5.4[1M]max'; name = 'GLM-5.4[1M]max'; configFile = 'settings-mx.json'; usageCount = 0 })
            defaultModel = 'GLM-5.4[1M]max'
            defaultPermission = 'yes'
            projects = @()
        }
        Convert-LegacyConfig -Config (Get-Config) | Should -Be $true
        $new = Get-Config
        $m = $new.accounts[0].models[0]
        $m.id | Should -Be 'glm-5.4[1m]'
        $m.name | Should -Be 'glm-5.4[1m]'
        $m.aliases[0] | Should -Be 'GLM-5.4[1M]max'
        $m.PSObject.Properties['model'] | Should -BeNullOrEmpty
        $new.defaultModel | Should -Be 'glm-5.4[1m]'
    }

    It '凭据类 env（如 ANTHROPIC_API_KEY）不写入 envOverrides（config 不含密钥）' {
        $dir = New-TestDir 'mig-credenv'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-c1.json') -Token 'tokC' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]' -EnvExtra @{ ANTHROPIC_API_KEY = 'sk-base-key' }
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-c2.json') -Token 'tokC' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.4[1m]' -EnvExtra @{ ANTHROPIC_API_KEY = 'sk-model-key'; MY_SECRET_HEADER = 'bearer x' }
        Write-TestJsonFile -Path $configPath -Object @{
            models = @(
                @{ id = 'm-c1'; name = 'm-c1'; configFile = 'settings-c1.json'; usageCount = 0 },
                @{ id = 'm-c2'; name = 'm-c2'; configFile = 'settings-c2.json'; usageCount = 0 }
            )
            defaultModel = 'm-c1'
            defaultPermission = 'yes'
            projects = @()
        }
        Convert-LegacyConfig -Config (Get-Config) | Should -Be $true
        $new = Get-Config
        $m2 = $new.accounts[0].models | Where-Object { $_.id -eq 'm-c2' }
        $m2.PSObject.Properties['envOverrides'] | Should -BeNullOrEmpty
        $newRaw = Get-Content -LiteralPath $configPath -Raw -Encoding UTF8
        $newRaw | Should -Not -Match 'sk-model-key'
        $newRaw | Should -Not -Match 'sk-base-key'
        $newRaw | Should -Not -Match 'bearer'
    }

    It '已有 accounts 结构时不触发迁移（返回 false）' {
        $cfg = [pscustomobject]@{ accounts = @([pscustomobject]@{ name = 'a'; models = @() }) }
        (Convert-LegacyConfig -Config $cfg) | Should -Be $false
    }
}

Describe 'Bootstrap' {
    It '检测旧版扁平配置并自动迁移为账号结构，设置 StartupNotice' {
        $dir = New-TestDir 'boot-mig-1'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $proj = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $proj -Force | Out-Null
        Write-LegacyModelSettings -Path (Join-Path $dir 'settings-one.json') -Token 'tok-boot' -BaseUrl 'https://open.bigmodel.cn/api/anthropic' -Model 'glm-5.3[1m]' -Haiku 'glm-5.3-flash[1m]'
        Write-TestJsonFile -Path $configPath -Object @{
            models = @(@{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; configFile = 'settings-one.json'; contextWindow = '1M'; usageCount = 0 })
            defaultModel = 'glm-5.3[1m]'
            defaultPermission = 'yes'
            projects = @(@{ path = $proj; usageCount = 2 })
        }
        $script:StartupNotice = $null
        $result = Bootstrap
        $result | Should -Not -BeNullOrEmpty
        $result.configVersion | Should -Be 2
        $result.accounts.Count | Should -Be 1
        $result.accounts[0].name | Should -Be '智谱'
        $result.defaultAccount | Should -Be '智谱'
        $result.defaultModel | Should -Be 'glm-5.3[1m]'
        $script:StartupNotice | Should -Match '迁移'
        @(Get-ChildItem -LiteralPath $dir -Filter 'claude-config.json.bak-legacy-*').Count | Should -Be 1
        $disk = Get-Config
        $disk.accounts.Count | Should -Be 1
        $disk.accounts[0].name | Should -Be '智谱'
    }

    It '合法账号配置补全 usageCount 并归一化 projects 后返回' {
        $dir = New-TestDir 'boot-ok-1'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $projDir = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $projDir -Force | Out-Null
        Write-TestJsonFile -Path $configPath -Object @{
            configVersion = 2
            accounts = @(@{ name = 'acc1'; configFile = 'settings-account-acc1.json'; models = @(@{ id = 'm1'; name = 'M1' }) })
            defaultAccount = 'acc1'
            defaultModel = 'm1'
            defaultPermission = 'no'
            projects = @($projDir)
        }
        $script:StartupNotice = $null
        $result = Bootstrap
        $result.accounts[0].usageCount | Should -Be 0
        $result.accounts[0].models[0].usageCount | Should -Be 0
        $result.projects[0].path | Should -Be $projDir
        $result.projects[0].usageCount | Should -Be 0
        $result.configVersion | Should -Be 2
        $disk = Get-Config
        $disk.accounts[0].usageCount | Should -Be 0
        $disk.projects[0].path | Should -Be $projDir
    }
}

Describe 'Remove-ConfigAndSettings' {
    It '删除账号级 settings 文件与配置文件' {
        $dir = New-TestDir 'rm-config-1'
        $CONFIG_DIR = $dir
        $cfgPath = Join-Path $dir 'claude-config.json'
        $s1 = Join-Path $dir 'settings-account-a.json'
        $s2 = Join-Path $dir 'settings-account-b.json'
        Set-Content -LiteralPath $s1 -Value '{}' -Encoding UTF8
        Set-Content -LiteralPath $s2 -Value '{}' -Encoding UTF8
        Write-TestJsonFile -Path $cfgPath -Object @{
            accounts = @(
                @{ name = 'a'; configFile = 'settings-account-a.json' },
                @{ name = 'b'; configFile = 'settings-account-b.json' }
            )
        }
        Remove-ConfigAndSettings -configFilePath $cfgPath
        (Test-Path -LiteralPath $s1) | Should -Be $false
        (Test-Path -LiteralPath $s2) | Should -Be $false
        (Test-Path -LiteralPath $cfgPath) | Should -Be $false
    }
    It '兼容旧版 models[].configFile' {
        $dir = New-TestDir 'rm-config-2'
        $CONFIG_DIR = $dir
        $cfgPath = Join-Path $dir 'claude-config.json'
        $s1 = Join-Path $dir 'settings-old.json'
        Set-Content -LiteralPath $s1 -Value '{}' -Encoding UTF8
        Write-TestJsonFile -Path $cfgPath -Object @{
            models = @(@{ id = 'm'; name = 'M'; configFile = 'settings-old.json' })
        }
        Remove-ConfigAndSettings -configFilePath $cfgPath
        (Test-Path -LiteralPath $s1) | Should -Be $false
        (Test-Path -LiteralPath $cfgPath) | Should -Be $false
    }
}

Describe '使用统计与排序' {
    It 'Get-SortedAccounts / Get-SortedModels 单元素仍返回数组且按 usageCount 降序' {
        $dir = New-TestDir 'sort-1'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $projDir = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $projDir -Force | Out-Null
        Save-Config @{
            accounts = @(
                @{ name = 'only'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'only-m'; name = 'Only'; usageCount = 0 }) }
            )
            defaultAccount = 'only'
            defaultModel = 'only-m'
            defaultPermission = 'no'
            projects = @(@{ path = $projDir; usageCount = 0 })
        }
        $a = Get-SortedAccounts
        ($a -is [System.Array]) | Should -Be $true
        $a.Count | Should -Be 1
        $a[0].name | Should -Be 'only'
        $m = Get-SortedModels -AccountName 'only'
        ($m -is [System.Array]) | Should -Be $true
        $m.Count | Should -Be 1
        $m[0].id | Should -Be 'only-m'
        $none = Get-SortedModels -AccountName 'nope'
        ($none -is [System.Array]) | Should -Be $true
        $none.Count | Should -Be 0
        $empty = Get-SortedModels -AccountName ''
        ($empty -is [System.Array]) | Should -Be $true
        $empty.Count | Should -Be 0
    }

    It 'Get-SortedAccounts / Get-SortedModels 按 usageCount 降序排序' {
        $dir = New-TestDir 'sort-2'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Save-Config @{
            accounts = @(
                @{ name = 'low'; configFile = 'l.json'; usageCount = 1; models = @(
                        @{ id = 'm-low'; name = 'low'; usageCount = 1 },
                        @{ id = 'm-high'; name = 'high'; usageCount = 5 }
                    ) },
                @{ name = 'high'; configFile = 'h.json'; usageCount = 9; models = @(@{ id = 'm'; name = 'm'; usageCount = 0 }) }
            )
            defaultAccount = 'high'
            defaultModel = 'm'
            defaultPermission = 'no'
            projects = @()
        }
        $a = Get-SortedAccounts
        $a[0].name | Should -Be 'high'
        $a[1].name | Should -Be 'low'
        $m = Get-SortedModels -AccountName 'low'
        $m[0].id | Should -Be 'm-high'
        $m[1].id | Should -Be 'm-low'
    }

    It 'Update-AccountUsage / Update-ModelUsage 按账号作用域更新且下限钳制为 0' {
        $dir = New-TestDir 'usage-1'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Save-Config @{
            accounts = @(
                @{ name = 'A'; configFile = 'a.json'; usageCount = 0; models = @(@{ id = 'glm-5.3[1m]'; name = 'g'; usageCount = 0 }) },
                @{ name = 'B'; configFile = 'b.json'; usageCount = 0; models = @(@{ id = 'glm-5.3[1m]'; name = 'g'; usageCount = 0 }) }
            )
            defaultAccount = 'A'
            defaultModel = 'glm-5.3[1m]'
            defaultPermission = 'no'
            projects = @()
        }
        Update-AccountUsage -AccountName 'B' -delta 1
        Update-ModelUsage -AccountName 'B' -ModelId 'glm-5.3[1m]' -delta 2
        Update-ModelUsage -AccountName 'A' -ModelId 'glm-5.3[1m]' -delta 1
        Update-AccountUsage -AccountName 'missing' -delta 1
        Update-ModelUsage -AccountName 'B' -ModelId 'missing' -delta 1
        $r = Get-Config
        $r.accounts[0].usageCount | Should -Be 0
        $r.accounts[0].models[0].usageCount | Should -Be 1
        $r.accounts[1].usageCount | Should -Be 1
        $r.accounts[1].models[0].usageCount | Should -Be 2
        Update-ModelUsage -AccountName 'B' -ModelId 'glm-5.3[1m]' -delta -9
        Update-AccountUsage -AccountName 'B' -delta -9
        $r2 = Get-Config
        $r2.accounts[1].usageCount | Should -Be 0
        $r2.accounts[1].models[0].usageCount | Should -Be 0
    }

    It 'Update-ProjectUsage 计数钳制为 0 且缺 usageCount 条目按 0 起算' {
        $dir = New-TestDir 'proj-usage-1'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $p1 = Join-Path $dir 'p1'
        $p2 = Join-Path $dir 'p2'
        New-Item -ItemType Directory -Path $p1 -Force | Out-Null
        New-Item -ItemType Directory -Path $p2 -Force | Out-Null
        Save-Config @{
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'
            defaultModel = 'm'
            defaultPermission = 'no'
            projects = @(@{ path = $p1 }, @{ path = $p2; usageCount = 2 })
        }
        Update-ProjectUsage -projectPath $p2 -delta 1
        Update-ProjectUsage -projectPath $p1 -delta 1
        Update-ProjectUsage -projectPath $p2 -delta -9
        $r = Get-Config
        $r.projects[0].usageCount | Should -Be 1
        $r.projects[1].usageCount | Should -Be 0
    }
}

Describe 'Get-SortedProjects 单元素不解包与无效目录清理' {
    It '单项目时仍返回数组（Count=1 而非键数）' {
        $dir = New-TestDir 'proj-single'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $projDir = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $projDir -Force | Out-Null
        Save-Config @{
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'
            defaultModel = 'm'
            defaultPermission = 'no'
            projects = @(@{ path = $projDir; usageCount = 0 })
        }
        $p2 = Get-SortedProjects
        ($p2 -is [System.Array]) | Should -Be $true
        $p2.Count | Should -Be 1
        $p2[0].path | Should -Be $projDir
    }
    It '无效目录被清理并写回配置（removedCount>0 分支）' {
        $dir = New-TestDir 'proj-clean'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $keepDir = Join-Path $dir 'proj-keep'
        New-Item -ItemType Directory -Path $keepDir -Force | Out-Null
        Save-Config @{
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'
            defaultModel = 'm'
            defaultPermission = 'no'
            projects = @(
                @{ path = $keepDir; usageCount = 2 }
                @{ path = (Join-Path $dir 'proj-gone'); usageCount = 5 }
            )
        }
        $p = Get-SortedProjects
        ($p -is [System.Array]) | Should -Be $true
        $p.Count | Should -Be 1
        $p[0].path | Should -Be $keepDir
        $r = Get-Config
        $r.projects.Count | Should -Be 1
        $r.projects[0].path | Should -Be $keepDir
        $script:removedProjectsCount | Should -Be 1
    }
    It '缺 path 的畸形条目按无效目录清理（PS5.1/PS7 行为统一）' {
        $dir = New-TestDir 'proj-malformed'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $validDir = Join-Path $dir 'proj-valid'
        New-Item -ItemType Directory -Path $validDir -Force | Out-Null
        Save-Config @{
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'
            defaultModel = 'm'
            defaultPermission = 'no'
            projects = @(
                @{ path = $validDir; usageCount = 1 }
                @{ usageCount = 9 }
            )
        }
        $p = Get-SortedProjects
        ($p -is [System.Array]) | Should -Be $true
        $p.Count | Should -Be 1
        $p[0].path | Should -Be $validDir
        $r = Get-Config
        $r.projects.Count | Should -Be 1
        $script:removedProjectsCount | Should -Be 1
    }
}

Describe 'Resolve-LaunchTarget 与 Find-ModelsBySelectorInAccount' {
    BeforeEach {
        $script:RtConfig = [pscustomobject]@{
            defaultAccount = '智谱'
            defaultModel = 'glm-5.3[1m]'
            accounts = @(
                [pscustomobject]@{
                    name = '智谱'; configFile = 's-zp.json'; usageCount = 0
                    models = @(
                        [pscustomobject]@{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; contextWindow = '1M'; usageCount = 0 },
                        [pscustomobject]@{ id = 'glm-5.4[1m]'; name = 'glm-5.4[1m]'; model = 'glm-5.4-raw'; contextWindow = '500K'; usageCount = 0 }
                    )
                },
                [pscustomobject]@{
                    name = '智谱 max'; configFile = 's-zpm.json'; usageCount = 0
                    models = @(
                        [pscustomobject]@{ id = 'glm-5.3[1m]'; name = 'glm-5.3[1m]'; aliases = @('glm-5.3[1m]max'); contextWindow = '1M'; usageCount = 0 },
                        [pscustomobject]@{ id = 'dup-only'; name = 'DupMax'; usageCount = 0 }
                    )
                },
                [pscustomobject]@{
                    name = '本地 8095'; configFile = 's-local.json'; usageCount = 0
                    models = @(
                        [pscustomobject]@{ id = 'qwen-30k'; name = 'Qwen 30K'; model = 'qwen3.8-27b'; usageCount = 0 },
                        [pscustomobject]@{ id = 'qwen-50k'; name = 'Qwen 50K'; model = 'qwen3.8-27b'; usageCount = 0 },
                        [pscustomobject]@{ id = 'alias-hit'; name = 'AliasHit'; aliases = @('old-id'); usageCount = 0 },
                        [pscustomobject]@{ id = 'dup-only'; name = 'DupLocal'; usageCount = 0 }
                    )
                }
            )
        }
    }

    It '未指定参数：取默认账号的 defaultModel' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig
        $t.Success | Should -Be $true
        $t.Account.name | Should -Be '智谱'
        $t.Model.id | Should -Be 'glm-5.3[1m]'
    }

    It '按 -Account 名称（去空白、不区分大小写）+ -Model id 解析' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector ' 智谱 MAX ' -ModelSelector 'GLM-5.3[1M]'
        $t.Success | Should -Be $true
        $t.Account.name | Should -Be '智谱 max'
        $t.Model.id | Should -Be 'glm-5.3[1m]'
    }

    It '模型选择器支持 aliases / 实际模型名 / 显示名称' {
        $tAlias = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '智谱 max' -ModelSelector 'glm-5.3[1m]max'
        $tAlias.Success | Should -Be $true
        $tAlias.Model.id | Should -Be 'glm-5.3[1m]'
        $tActual = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '智谱' -ModelSelector 'glm-5.4-raw'
        $tActual.Success | Should -Be $true
        $tActual.Model.id | Should -Be 'glm-5.4[1m]'
        $tName = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '本地 8095' -ModelSelector 'Qwen 50K'
        $tName.Success | Should -Be $true
        $tName.Model.id | Should -Be 'qwen-50k'
        $tOld = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '本地 8095' -ModelSelector 'old-id'
        $tOld.Success | Should -Be $true
        $tOld.Model.id | Should -Be 'alias-hit'
    }

    It 'Find-ModelsBySelectorInAccount 按 id > aliases > 实际模型名 > 显示名称 优先级匹配' {
        $acc = [pscustomobject]@{
            name = 'x'
            models = @(
                [pscustomobject]@{ id = 'dup'; name = 'other'; usageCount = 0 },
                [pscustomobject]@{ id = 'other-id'; name = 'dup'; usageCount = 0 }
            )
        }
        $r = Find-ModelsBySelectorInAccount -Account $acc -Selector 'dup'
        ($r -is [System.Array]) | Should -Be $true
        $r.Count | Should -Be 1
        $r[0].id | Should -Be 'dup'
        $r2 = Find-ModelsBySelectorInAccount -Account $acc -Selector 'other-id'
        $r2[0].id | Should -Be 'other-id'
        (Find-ModelsBySelectorInAccount -Account $acc -Selector '').Count | Should -Be 0
    }

    It '未指定 -Account 跨账号重名时优先 defaultAccount' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig -ModelSelector 'glm-5.3[1m]'
        $t.Success | Should -Be $true
        $t.Account.name | Should -Be '智谱'
        $t.Model.id | Should -Be 'glm-5.3[1m]'
    }

    It '未指定 -Account 但模型全局唯一时自动定位到对应账号' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig -ModelSelector 'glm-5.4-raw'
        $t.Success | Should -Be $true
        $t.Account.name | Should -Be '智谱'
        $t.Model.id | Should -Be 'glm-5.4[1m]'
        $tAlias = Resolve-LaunchTarget -Config $script:RtConfig -ModelSelector 'glm-5.3[1m]max'
        $tAlias.Success | Should -Be $true
        $tAlias.Account.name | Should -Be '智谱 max'
    }

    It '跨账号歧义（默认账号无匹配）报错并提示 -Account' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig -ModelSelector 'dup-only'
        $t.Success | Should -Be $false
        $t.Error | Should -Match '多个账号'
        $t.Error | Should -Match '-Account'
        $t.Available | Should -Match '智谱 max/dup-only'
        $t.Available | Should -Match '本地 8095/dup-only'
    }

    It '同账号多模型匹配时报歧义并提示改用模型 ID' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig -ModelSelector 'qwen3.8-27b'
        $t.Success | Should -Be $false
        $t.Error | Should -Match "账号 '本地 8095' 中匹配到多个模型"
        $t.Error | Should -Match '模型 ID'
        $t.Available | Should -Match 'qwen-30k'
        $t.Available | Should -Match 'qwen-50k'
    }

    It '不存在的账号：报错并列可用账号' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '不存在'
        $t.Success | Should -Be $false
        $t.Error | Should -Match '账号不存在'
        $t.Available | Should -Match '智谱'
        $t.Available | Should -Match '智谱 max'
        $t.Available | Should -Match '本地 8095'
    }

    It '显式账号中不存在的模型：报错并列该账号可用模型' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '智谱' -ModelSelector 'nope'
        $t.Success | Should -Be $false
        $t.Error | Should -Match "账号 '智谱' 中不存在模型"
        $t.Available | Should -Match 'glm-5\.3\[1m\]'
        $t.Available | Should -Match 'glm-5\.4\[1m\]'
        $t2 = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '智谱' -ModelSelector 'qwen-30k'
        $t2.Success | Should -Be $false
    }

    It '仅指定非默认账号：默认取该账号首个模型；默认账号取 defaultModel' {
        $t = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '本地 8095'
        $t.Success | Should -Be $true
        $t.Account.name | Should -Be '本地 8095'
        $t.Model.id | Should -Be 'qwen-30k'
        $t2 = Resolve-LaunchTarget -Config $script:RtConfig -AccountSelector '智谱'
        $t2.Success | Should -Be $true
        $t2.Model.id | Should -Be 'glm-5.3[1m]'
    }

    It '账号没有模型或配置没有账号时报错' {
        $cfgEmptyModels = [pscustomobject]@{
            defaultAccount = 'e'; defaultModel = ''
            accounts = @([pscustomobject]@{ name = 'e'; configFile = 'e.json'; models = @() })
        }
        $t = Resolve-LaunchTarget -Config $cfgEmptyModels
        $t.Success | Should -Be $false
        $t.Error | Should -Match '没有配置模型'
        $cfgNoAccounts = [pscustomobject]@{ accounts = @(); defaultAccount = ''; defaultModel = '' }
        $t2 = Resolve-LaunchTarget -Config $cfgNoAccounts
        $t2.Success | Should -Be $false
        $t2.Error | Should -Match '没有账号'
    }
}

Describe '配置文件名校验与密钥遮蔽' {
    It 'Test-ValidAccountConfigFileName 拒绝保留名、路径分隔符与非 json' {
        $CONFIG_DIR = New-TestDir 'namecheck-1'
        $configPath = Join-Path $CONFIG_DIR 'claude-config.json'
        Test-ValidAccountConfigFileName -FileName 'settings-account-zhipu.json' | Should -Be $true
        Test-ValidAccountConfigFileName -FileName 'settings-custom.JSON' | Should -Be $true
        Test-ValidAccountConfigFileName -FileName 'claude-config.json' | Should -Be $false
        Test-ValidAccountConfigFileName -FileName 'settings.json' | Should -Be $false
        Test-ValidAccountConfigFileName -FileName 'settings.local.json' | Should -Be $false
        Test-ValidAccountConfigFileName -FileName 'sub/settings-account.json' | Should -Be $false
        Test-ValidAccountConfigFileName -FileName '..' | Should -Be $false
        Test-ValidAccountConfigFileName -FileName 'notes.txt' | Should -Be $false
        Test-ValidAccountConfigFileName -FileName '' | Should -Be $false
        $configPath = Join-Path $CONFIG_DIR 'my-config.json'
        Test-ValidAccountConfigFileName -FileName 'my-config.json' | Should -Be $false
    }
    It 'Get-MaskedToken 不暴露短 token 或大部分字符' {
        (Get-MaskedToken -Token '') | Should -Be ''
        (Get-MaskedToken -Token 'abcd') | Should -Be '****'
        (Get-MaskedToken -Token 'abcdefghij') | Should -Be '****ghij'
        (Get-MaskedToken -Token 'abcdefghij').Length | Should -Be 8
    }
    It 'New-AccountSettingsTemplate 拒绝保留文件名' {
        $CONFIG_DIR = New-TestDir 'namecheck-2'
        $models = @([ordered]@{ id = 'm1'; name = 'm1'; contextWindow = '1M'; usageCount = 0 })
        (New-AccountSettingsTemplate -AccountName 'a' -configFile 'claude-config.json' -authToken 't' -baseUrl 'https://x' -haikuModel 'h' -Models $models) | Should -Be $false
        (New-AccountSettingsTemplate -AccountName 'a' -configFile 'settings.json' -authToken 't' -baseUrl 'https://x' -haikuModel 'h' -Models $models) | Should -Be $false
    }
}

Describe 'Start-Claude TTY 继承回归（claude --print 瞬退）' {
    # 2026-10-28 事故：& claude @claudeArgs | Out-Host 把 stdout 变成管道，claude 检测
    # stdout 非 TTY 后切入 --print 模式，无 prompt 报 "Input must be provided either
    # through stdin or as a prompt argument when using --print" 瞬间退出（录屏实证）。
    # TTY 继承无法在 CI 中真实模拟，故用源码断言锁定必要条件。
    BeforeAll {
        $script:Src = Get-Content -LiteralPath (Join-Path $script:RepoRoot 'cboot.ps1') -Raw -Encoding UTF8
        $script:AstErrors = $null
        $script:CbootAst = [System.Management.Automation.Language.Parser]::ParseInput(
            $script:Src, [ref]$null, [ref]$script:AstErrors)
        $script:StartClaudeFn = $script:CbootAst.FindAll(
            { param($a) $a -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $a.Name -eq 'Start-Claude' },
            $true) | Select-Object -First 1
    }

    It 'cboot.ps1 可解析（无 AST 错误）' {
        $script:AstErrors | Should -BeNullOrEmpty
    }

    It 'Start-Claude 内 & claude 直调行不含管道' {
        $script:StartClaudeFn | Should -Not -BeNullOrEmpty
        $pipeLines = $script:StartClaudeFn.Body.Extent.Text -split "`r?`n" |
            Where-Object { $_ -match '&\s+claude\b' -and $_ -match '\|' }
        $pipeLines | Should -BeNullOrEmpty -Because '管道会让 claude 判定 stdout 非 TTY，切入 --print 模式瞬间退出'
    }

    It 'Invoke-DirectLaunch 为语句级调用（无赋值捕获）' {
        $captured = $script:Src -split "`r?`n" | Where-Object { $_ -match '=\s*Invoke-DirectLaunch\b' }
        $captured | Should -BeNullOrEmpty -Because '赋值捕获会把 Start-Claude 内 & claude 的 stdout 重定向进管道，同样触发 --print 瞬退'
    }

    It 'Start-Claude 生成有效 settings 临时文件并在 finally 清理，参数含 --settings/--model/--permission-mode' {
        $body = $script:StartClaudeFn.Body.Extent.Text
        $body | Should -Match 'Write-EffectiveSettingsFile'
        $body | Should -Match '--settings'
        $body | Should -Match '--model'
        $body | Should -Match '--permission-mode'
        $body | Should -Match 'finally'
        $body | Should -Match 'Remove-Item'
    }

    It '未用 @(...) 包裹返回受保护数组的助手（防嵌套数组损坏配置）' {
        ($script:Src -match '@\(Get-AccountModelsList\b') | Should -Be $false
        ($script:Src -match '@\(Get-SortedModels\b') | Should -Be $false
        ($script:Src -match '@\(Get-SortedAccounts\b') | Should -Be $false
    }

    It 'Invoke-DirectLaunch 全部调用点均为裸语句（AST 级守卫，跨行赋值/条件捕获也无法绕过）' {
        $callSites = $script:CbootAst.FindAll(
            { param($a) $a -is [System.Management.Automation.Language.CommandAst] -and $a.GetCommandName() -eq 'Invoke-DirectLaunch' },
            $true)
        ($callSites.Count -ge 1) | Should -Be $true
        $bad = @($callSites | Where-Object { $_.Extent.Text.Trim() -ne 'Invoke-DirectLaunch' })
        $bad | Should -BeNullOrEmpty -Because '任何赋值/管道/条件包裹都会破坏 claude 的 TTY 继承（--print 瞬退）'
    }

    It 'cboot.ps1 保留 UTF-8 with BOM' {
        $bytes = [System.IO.File]::ReadAllBytes((Join-Path $script:RepoRoot 'cboot.ps1'))
        ($bytes.Length -ge 3) | Should -Be $true
        $bytes[0] | Should -Be 0xEF
        $bytes[1] | Should -Be 0xBB
        $bytes[2] | Should -Be 0xBF
    }
}

Describe '性能优化：配置工作缓存与延后落盘' {
    It 'Get-WorkingConfig 命中缓存，外部改写后按文件戳失效重载' {
        $dir = New-TestDir 'perf-cache-1'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Write-TestJsonFile -Path $configPath -Object @{
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 1; models = @(@{ id = 'm'; name = 'M'; usageCount = 1 }) })
            defaultAccount = 'a'; defaultModel = 'm'; defaultPermission = 'no'; projects = @()
        }
        $c1 = Get-WorkingConfig
        $c2 = Get-WorkingConfig
        [object]::ReferenceEquals($c1, $c2) | Should -Be $true
        Start-Sleep -Milliseconds 20
        Write-TestJsonFile -Path $configPath -Object @{
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 42; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'; defaultModel = 'm'; defaultPermission = 'no'; projects = @()
        }
        $c3 = Get-WorkingConfig
        [object]::ReferenceEquals($c1, $c3) | Should -Be $false
        $c3.accounts[0].usageCount | Should -Be 42
    }

    It '工作缓存按动态 configPath 隔离（切换测试目录不串数据）' {
        $dir1 = New-TestDir 'perf-cache-path1'
        $dir2 = New-TestDir 'perf-cache-path2'
        $CONFIG_DIR = $dir1
        $configPath = Join-Path $dir1 'claude-config.json'
        Write-TestJsonFile -Path $configPath -Object @{
            accounts = @(@{ name = 'one'; configFile = 's1.json'; usageCount = 0; models = @(@{ id = 'm1'; name = 'M1'; usageCount = 0 }) })
            defaultAccount = 'one'; defaultModel = 'm1'; defaultPermission = 'no'; projects = @()
        }
        (Get-WorkingConfig).accounts[0].name | Should -Be 'one'
        $CONFIG_DIR = $dir2
        $configPath = Join-Path $dir2 'claude-config.json'
        Write-TestJsonFile -Path $configPath -Object @{
            accounts = @(@{ name = 'two'; configFile = 's2.json'; usageCount = 0; models = @(@{ id = 'm2'; name = 'M2'; usageCount = 0 }) })
            defaultAccount = 'two'; defaultModel = 'm2'; defaultPermission = 'no'; projects = @()
        }
        (Get-WorkingConfig).accounts[0].name | Should -Be 'two'
    }

    It 'Update-*Usage -NoSave 只改内存，Save-WorkingConfig 一次落盘三处计数' {
        $dir = New-TestDir 'perf-batch-1'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $projDir = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $projDir -Force | Out-Null
        Save-Config @{
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'; defaultModel = 'm'; defaultPermission = 'no'
            projects = @(@{ path = $projDir; usageCount = 0 })
        }
        $before = [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8)
        Update-AccountUsage -AccountName 'a' -delta 1 -NoSave
        Update-ModelUsage -AccountName 'a' -ModelId 'm' -delta 1 -NoSave
        Update-ProjectUsage -projectPath $projDir -delta 1 -NoSave
        [System.IO.File]::ReadAllText($configPath, [System.Text.Encoding]::UTF8) | Should -Be $before
        $disk = Get-Config
        $disk.accounts[0].usageCount | Should -Be 0
        $work = Get-WorkingConfig
        $work.accounts[0].usageCount | Should -Be 1
        $work.accounts[0].models[0].usageCount | Should -Be 1
        $work.projects[0].usageCount | Should -Be 1
        Save-WorkingConfig $work
        $r = Get-Config
        $r.accounts[0].usageCount | Should -Be 1
        $r.accounts[0].models[0].usageCount | Should -Be 1
        $r.projects[0].usageCount | Should -Be 1
    }

    It 'Update-ProjectUsage 对内存 hashtable 项目条目正确更新 usageCount（不产生影子属性）' {
        $dir = New-TestDir 'perf-ht-proj'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $projDir = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $projDir -Force | Out-Null
        Write-TestJsonFile -Path $configPath -Object @{ projects = @() }
        $memCfg = @{ projects = @(@{ path = $projDir; usageCount = 0 }) }
        Set-WorkingConfigCache -Config $memCfg
        Update-ProjectUsage -projectPath $projDir -delta 1 -NoSave
        $memCfg.projects[0]['usageCount'] | Should -Be 1
        $memCfg.projects[0].usageCount | Should -Be 1

        $legacyMemCfg = @{ projects = @($projDir) }
        Set-WorkingConfigCache -Config $legacyMemCfg
        Update-ProjectUsage -projectPath $projDir -delta 2 -NoSave
        ($legacyMemCfg.projects[0] -is [System.Collections.IDictionary]) | Should -Be $true
        $legacyMemCfg.projects[0]['path'] | Should -Be $projDir
        $legacyMemCfg.projects[0]['usageCount'] | Should -Be 2
    }

    It 'Bootstrap 对已规范配置不重复写盘（启动免一次整份 JSON 序列化）' {
        $dir = New-TestDir 'perf-boot-noop'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $projDir = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $projDir -Force | Out-Null
        Write-TestJsonFile -Path $configPath -Object @{
            configVersion = 2
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'; defaultModel = 'm'; defaultPermission = 'no'
            projects = @(@{ path = $projDir; usageCount = 0 })
        }
        $script:LastSaveSucceeded = $false
        $result = Bootstrap
        $script:LastSaveSucceeded | Should -Be $false
        $result.accounts[0].usageCount | Should -Be 0

        # projects 为空数组也是合法规范配置，不应因 Get-ObjectProperty 空数组展开被误判为缺失而重写
        $dir2 = New-TestDir 'perf-boot-noop-empty-projects'
        $CONFIG_DIR = $dir2
        $configPath = Join-Path $dir2 'claude-config.json'
        Write-TestJsonFile -Path $configPath -Object @{
            configVersion = 2
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'; defaultModel = 'm'; defaultPermission = 'no'
            projects = @()
        }
        $script:LastSaveSucceeded = $false
        $emptyResult = Bootstrap
        $script:LastSaveSucceeded | Should -Be $false
        @($emptyResult.projects).Count | Should -Be 0
        @($emptyResult.PSObject.Properties['projects'].Value).Count | Should -Be 0
    }

    It 'Save-WorkingConfig 写盘失败时保留工作缓存对象，恢复可写后重试可落盘' {
        $dir = New-TestDir 'perf-save-fail-retry'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        Write-TestJsonFile -Path $configPath -Object @{
            configVersion = 2
            accounts = @(@{ name = 'a'; configFile = 's.json'; usageCount = 0; models = @(@{ id = 'm'; name = 'M'; usageCount = 0 }) })
            defaultAccount = 'a'; defaultModel = 'm'; defaultPermission = 'no'; projects = @()
        }
        $cfg = Get-WorkingConfig -ForceReload
        $cfg.accounts[0].usageCount = 9
        Set-ItemProperty -LiteralPath $configPath -Name IsReadOnly -Value $true
        try {
            Save-WorkingConfig $cfg
            $script:LastSaveSucceeded | Should -Be $false
            (Get-WorkingConfig).accounts[0].usageCount | Should -Be 9
            Set-ItemProperty -LiteralPath $configPath -Name IsReadOnly -Value $false
            Save-WorkingConfig $cfg
            $script:LastSaveSucceeded | Should -Be $true
            (Get-Config).accounts[0].usageCount | Should -Be 9
        } finally {
            Set-ItemProperty -LiteralPath $configPath -Name IsReadOnly -Value $false -ErrorAction SilentlyContinue
        }
    }

    It 'Bootstrap 对缺失 usageCount 的旧账号配置补全并写盘' {
        $dir = New-TestDir 'perf-boot-fix'
        $CONFIG_DIR = $dir
        $configPath = Join-Path $dir 'claude-config.json'
        $projDir = Join-Path $dir 'proj'
        New-Item -ItemType Directory -Path $projDir -Force | Out-Null
        Write-TestJsonFile -Path $configPath -Object @{
            configVersion = 2
            accounts = @(@{ name = 'a'; configFile = 's.json'; models = @(@{ id = 'm'; name = 'M' }) })
            defaultAccount = 'a'; defaultModel = 'm'; defaultPermission = 'no'
            projects = @($projDir)
        }
        $script:LastSaveSucceeded = $false
        $result = Bootstrap
        $script:LastSaveSucceeded | Should -Be $true
        $result.accounts[0].usageCount | Should -Be 0
        (Get-Config).projects[0].usageCount | Should -Be 0
    }

    It 'Write-EffectiveSettingsFile 仍会清理超过 24 小时的同目录残留 settings' {
        $dir = New-TestDir 'perf-eff-clean'
        $CONFIG_DIR = $dir
        $null = New-BaseAccountSettings -Dir $dir -FileName 'settings-account-clean.json'
        $m = [pscustomobject]@{ id = 'clean-m'; name = 'clean-m'; contextWindow = '1M'; usageCount = 0 }
        $acc = [pscustomobject]@{ name = 'clean-a'; configFile = 'settings-account-clean.json'; models = @($m) }
        $tempDir = Join-Path ([System.IO.Path]::GetTempPath()) 'cboot'
        New-Item -ItemType Directory -Path $tempDir -Force | Out-Null
        $oldFile = Join-Path $tempDir ("settings-stale-" + [guid]::NewGuid().ToString('N') + '.json')
        Set-Content -LiteralPath $oldFile -Value '{}' -Encoding UTF8
        [System.IO.File]::SetLastWriteTimeUtc($oldFile, [DateTime]::UtcNow.AddHours(-25))
        $newFile = $null
        try {
            $newFile = Write-EffectiveSettingsFile -Account $acc -Model $m
            (Test-Path -LiteralPath $newFile -PathType Leaf) | Should -Be $true
            (Test-Path -LiteralPath $oldFile) | Should -Be $false
            $parsed = [System.IO.File]::ReadAllText($newFile, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
            $parsed.env.CLAUDE_PROFILE | Should -Be 'clean-a/clean-m'
        } finally {
            if ($oldFile -and (Test-Path -LiteralPath $oldFile)) { Remove-Item -LiteralPath $oldFile -Force -ErrorAction SilentlyContinue }
            if ($newFile -and (Test-Path -LiteralPath $newFile)) { Remove-Item -LiteralPath $newFile -Force -ErrorAction SilentlyContinue }
        }
    }
}

Describe '性能优化：屏幕行模型与增量状态' {
    It 'ConvertTo-ScreenLine 归一化字符串/单行颜色/多段摘要并生成 ANSI 前缀' {
        $plain = ConvertTo-ScreenLine -Line 'hello'
        $plain.Parts.Count | Should -Be 1
        $plain.Text | Should -Be 'hello'
        $plain.Parts[0].Fg | Should -Be 'White'
        $colored = ConvertTo-ScreenLine -Line @{ Text = 'x'; Fg = 'Green'; Bg = 'Black' }
        $colored.Parts[0].FgColor | Should -Be ([ConsoleColor]::Green)
        $colored.Parts[0].BgColor | Should -Be ([ConsoleColor]::Black)
        $colored.Parts[0].Ansi.Contains([char]27) | Should -Be $true
        $colored.Parts[0].Ansi | Should -Match ';92'
        $colored.Parts[0].Ansi | Should -Match ';40'
        $multi = ConvertTo-ScreenLine -Line @{ Parts = @(
            @{ Text = '  账号: '; Fg = 'Gray' },
            @{ Text = 'acc'; Fg = 'Cyan' }
        ) }
        $multi.Parts.Count | Should -Be 2
        $multi.Text | Should -Be '  账号: acc'
    }

    It '无活动屏幕状态时 Update-ScreenSelection 安全返回 false（回退旧渲染路径）' {
        $saved = $script:ScreenState
        try {
            $script:ScreenState = $null
            (Update-ScreenSelection -OldIndex 0 -NewIndex 1) | Should -Be $false
        } finally {
            $script:ScreenState = $saved
        }
    }

    It 'Get-SelectionSummaryLines 生成摘要行并截断超长项目路径' {
        $longPath = Join-Path $TestDrive ('p' * 60)
        $lines = Get-SelectionSummaryLines -accountName 'acc' -modelName 'm1' -projectPath $longPath
        ($lines -is [System.Array]) | Should -Be $true
        ($lines.Count -ge 5) | Should -Be $true
        $projLine = $lines | Where-Object { $_ -is [System.Collections.IDictionary] -and $_.Contains('Parts') -and $_.Parts[0].Text -eq '  项目: ' } | Select-Object -First 1
        $projLine | Should -Not -BeNullOrEmpty
        $projLine.Parts[1].Text.Length | Should -Be 50
        $projLine.Parts[1].Text.StartsWith('...') | Should -Be $true
        $lines[$lines.Count - 1] | Should -Be ''

        # 长路径含代理对（emoji）时截断不得劈开 UTF-16 代理对
        $emoji = [char]::ConvertFromUtf32(0x1F600)
        $emojiPath = ('x' * 3) + $emoji + ('y' * 46)
        $emojiLines = Get-SelectionSummaryLines -projectPath $emojiPath
        $emojiLine = $emojiLines | Where-Object { $_ -is [System.Collections.IDictionary] -and $_.Contains('Parts') -and $_.Parts[0].Text -eq '  项目: ' } | Select-Object -First 1
        $emojiText = $emojiLine.Parts[1].Text
        $emojiText.StartsWith('...yyy') | Should -Be $true
        $emojiText.Length | Should -Be 49
    }
}

Describe '测试卫生守卫' {
    # 2026-10-28 事故：测试硬编码盘符路径在本机恰好存在、CI runner 上不存在，
    # 被 Get-SortedProjects 的无效目录清理逻辑清除后返回空数组，本地绿 CI 红。
    # 本守卫用 AST 扫描 tests/*.Tests.ps1 的字符串字面量（注释与变量自动豁免），
    # 测试所需路径一律通过 $TestDrive / Join-Path 构造。
    It '测试代码不含硬编码盘符路径（防本地绿 CI 红）' {
        $violations = foreach ($file in (Get-ChildItem -Path $PSScriptRoot -Filter '*.Tests.ps1' -File)) {
            $t = $null; $e = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$t, [ref]$e)
            $ast.FindAll(
                { param($a)
                    # 同时覆盖单引号字面量与双引号可展开字符串（后者用 Extent.Text 判定）
                    ($a -is [System.Management.Automation.Language.StringConstantExpressionAst] -and $a.Value -match '^[A-Za-z]:\\') -or
                    ($a -is [System.Management.Automation.Language.ExpandableStringExpressionAst] -and $a.Extent.Text -match '"[A-Za-z]:\\')
                },
                $true
            ) | ForEach-Object {
                $value = if ($_ -is [System.Management.Automation.Language.ExpandableStringExpressionAst]) { $_.Extent.Text } else { $_.Value }
                [pscustomobject]@{ File = $file.Name; Line = $_.Extent.StartLineNumber; Value = $value }
            }
        }
        $violations | Should -BeNullOrEmpty -Because '硬编码盘符路径是环境依赖地雷：本机存在而 CI runner 上不存在时必挂；测试路径一律用 $TestDrive 构造'
    }
}
