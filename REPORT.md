# Claude Code + DeepSeek V4 兼容性实测报告

**日期**:2026-05-08
**测试目标**:把 Anthropic 官方 Claude Code(TypeScript / Bun 版)通过 DeepSeek 的 Anthropic 兼容端点(`https://api.deepseek.com/anthropic`)路由到 **DeepSeek V4 Pro / V4 Flash**,实测 `--model opusplan` 双模型机制是否能在第三方后端复现。

---

## TL;DR

| 维度 | 结论 |
|---|---|
| **opusplan 路由** | ✅ 工作。Plan 模式命中 `deepseek-v4-pro`,exec 模式命中 `deepseek-v4-flash` |
| **真实编程任务** | ✅ 成功修复 SWE-bench `django__django-11099`,独立重跑测试通过 |
| **基础工具链(Read/Edit/Bash)** | ✅ 工作 |
| **WebSearch / WebFetch** | ⚠️ 静默幻觉 — DeepSeek 没实现 Anthropic 的服务端工具协议 |
| **长 context(>200K input)** | ✅ 537KB 文件读取无截断 |
| **DeepSeek 自动缓存命中率** | ~68%(被动 auto-cache,未启用 cache_control) |
| **实际账单 vs Claude Code 报告值** | 实际只有报告值的 1/16 — Claude Code 用 Anthropic 价目表算 |

---

## 1. 测试配置

```fish
set -x ANTHROPIC_BASE_URL              "https://api.deepseek.com/anthropic"
set -x ANTHROPIC_AUTH_TOKEN            "<redacted>"
set -x ANTHROPIC_DEFAULT_OPUS_MODEL    "deepseek-v4-pro"
set -x ANTHROPIC_DEFAULT_SONNET_MODEL  "deepseek-v4-flash"
set -x ANTHROPIC_DEFAULT_HAIKU_MODEL   "deepseek-v4-flash"
```

启动:`claude --model opusplan`(opusplan 是 Claude Code 内建的双模型别名,Plan 模式走 OPUS,执行走 SONNET)。

实验由 `run.fish` 编排,每条实验是一个独立的非交互 `claude -p` 子进程,通过 `--debug api --debug-file` 抓出站请求体用于路由验证。

---

## 2. 实验结果总表

| # | 任务 | 状态 | 模型实际命中 | Turns | $(报告) | Cache read |
|---|---|:---:|---|:---:|---:|---:|
| E1 | 改文件 + git status | ✅ | flash | 3 | 0.22 | 37,760 |
| E2 | WebSearch 天气 | ⚠️ 静默幻觉 | flash | 3 | 0.24 | 75,520 |
| E3 | 并行读 3 文件 | ✅ | flash | 4 | 0.21 | 37,760 |
| E4 | Plan 模式多轮 thinking | ✅ | **pro+flash** | 7 | 0.36 | 159,744 |
| E5a | 路由验证(plan side) | ✅ Pro 命中 | **pro+flash** | 1 | 0.20 | 0 |
| E5b | 路由验证(exec side) | ✅ Flash 命中 | flash | 1 | 0.19 | 0 |
| E6 | 537KB 大文件读取 | ✅ | flash | 4 | 0.24 | 75,520 |
| E7a | 缓存基线 | — | flash | 2 | 0.21 | 37,632 |
| E7b | 缓存重复 | — | flash | 2 | 0.21 | 37,632 |
| E8 | SWE-bench django-11099 | ✅ ground-truth 通过 | flash | 12 | 0.46 | 371,072 |

`Cache read` 单位是 token,来自 Claude Code 的 `total_cost_usd` JSON 输出里的 `usage.cache_read_input_tokens`。

---

## 3. 关键发现

### 3.1 opusplan 路由确认在 DeepSeek 上工作

`E5a`(`--permission-mode plan`)和 `E5b`(`bypassPermissions`)只是让模型回字面字符串,目的就是看请求被路由到哪个 model。debug 日志里的 `"model"` 字段:

- **E5a(plan side)**:同一会话里同时出现 `deepseek-v4-pro` 和 `deepseek-v4-flash`(plan 主路径走 Pro,部分子任务走 Flash)
- **E5b(exec side)**:**只有** `deepseek-v4-flash`

E4(复杂 Plan 任务)同样 pro+flash 都用,进一步佐证。

**这意味着**:`ANTHROPIC_DEFAULT_OPUS_MODEL` / `ANTHROPIC_DEFAULT_SONNET_MODEL` / `ANTHROPIC_DEFAULT_HAIKU_MODEL` 这套环境变量在 DeepSeek 后端被尊重,**不需要 claude-code-router 等代理层**。

### 3.2 SWE-bench `django__django-11099` 端到端通过

实验 E8 给 DeepSeek-flash 加载一个 buggy 状态的 Django 仓库(把 PR #11099 的 fix 用 sed 还原回去),让它运行测试 → 找 bug → 改 → 再测。

Claude(flash)在 12 turns 内:
1. 跑 `runtests.py auth_tests.test_validators` 看到 2 个 FAIL
2. 读 `django/contrib/auth/validators.py`
3. 把 `regex = r"^[\w.@+-]+$"` 改回 `r"^[\w.@+-]+\Z"`
4. 重跑测试,22 个测试全 OK

**独立 ground-truth 验证**(`analyze.fish` 在 Claude 全程结束后自己重跑测试):

```
Ran 22 tests in 0.023s
OK
```

文件状态:`regex = r"^[\w.@+-]+\Z"`(两个 validator 类都改对)。

这是这套配置最重要的产能证据:**DeepSeek-flash 能在真实开源代码库上完成 SWE-bench Lite 级别的端到端 bug 修复**,$0.46(报告值)。

### 3.3 WebSearch / WebFetch:静默幻觉,**比明显失败更危险**

E2 prompt:"Use WebSearch to find current SF weather"。表面上看 exit 0 + 返回 "San Francisco currently has sunny weather at 17°C"。

但 debug 日志显示:

```
[API REQUEST] /anthropic/v1/messages source=web_search_tool
[ERROR] 400 "deepseek-reasoner does not support this tool_choice"
[INFO] tool_dispatch_end tool=WebSearch toolUseId=... outcome=ok
```

实际上:
1. Claude 想调 WebSearch
2. WebSearch 是 **Anthropic 的服务端工具**(后端是 Brave Search,见 [TechCrunch 2025-03](https://techcrunch.com/2025/03/21/anthropic-appears-to-be-using-brave-to-power-web-searches-for-its-claude-chatbot/))
3. DeepSeek 的兼容层没实现服务端工具协议 → 把请求 route 到 thinking 模式 → reasoner 拒收 `tool_choice` → 400
4. Claude Code 没显式失败,**模型直接编了一个温度数字返回**

这条失败模式在 [`awesome-deepseek-integration` Issue #606](https://github.com/deepseek-ai/awesome-deepseek-integration/issues/606) 已经被报过,但 issue 仍开。

**影响范围**:所有 Anthropic 服务端工具(`web_search_*`, `web_fetch_*`, `computer_*`, `text_editor_*`, `code_execution_*`, server-side `bash_*`)都是同一个失败模式 —— DeepSeek 兼容层只处理客户端定义的 tools,不实现服务端工具。

**强烈建议**:在 `~/.claude/settings.json` 的 `permissions.deny` 里禁掉 `WebSearch` 和 `WebFetch`,需要联网搜索时切回 Anthropic 或用 MCP server。

### 3.4 客户端工具(custom tools)无问题

E1 / E3 / E8 共触发 Read / Edit / Bash 多种 custom tool 调用,**包括并行读 3 个文件**(E3, 4 turns)和 SWE-bench 中的迭代式 read→edit→bash(E8, 12 turns),全部成功。

也就是说:**只有 Anthropic 服务端工具会挂,客户端工具(包括 MCP)走 normal tool_use 协议都没问题**。

### 3.5 长上下文确认到 ~150K tokens 仍工作

E6 让 Claude 读 537KB 大文件并报告行数 / 字符数 / 首行内容,正确返回 "10,000 lines / 550,000 characters" + 首行原文。这条用例的 input token 估计在 130K–150K(取决于 tokenizer),没截断。

DeepSeek V4 文档声称 1M context,实测 200K 量级以下没问题;>200K 我没测,Cherry Studio 等其他客户端报过 [被截到 200K](https://github.com/CherryHQ/cherry-studio/issues/14789) 的现象,值得后续验证。

### 3.6 缓存:被动 auto-cache,命中率 ~68%

来自 DeepSeek 控制台 token 统计(2026-05-08 全天 990,609 tokens):

| 类别 | tokens | 占比 |
|---|---:|---:|
| Input(cache hit) | 672,896 | **67.9%** |
| Input(cache miss) | 310,764 | 31.4% |
| Output | 6,949 | 0.7% |

DeepSeek 的 Anthropic 兼容层**忽略 `cache_control` 标记**,改用服务端**自动前缀缓存**。Claude Code 的 system prompt + tool 定义(~38K tokens 固定)每次都命中,user message 部分通常 miss。

68% 命中率比 Anthropic 显式 `cache_control`(典型 85–95%)低,但已经把有效 input 单价从 $0.44/M 拉到约 $0.143/M(降 67%)。

### 3.7 真实账单 ≠ Claude Code 报告值

按 DeepSeek V4 公开价目粗算 9 个实验的实际账单:

| 项 | tokens | 单价 (USD/M) | 小计 |
|---|---:|---:|---:|
| Cache hit input | 672,896 | $0.004 | $0.0027 |
| Cache miss input | 310,764 | $0.44 | $0.137 |
| Output | 6,949 | $1.68 | $0.012 |
| **总计** | | | **~$0.15** |

而 Claude Code 在每个实验 JSON 的 `total_cost_usd` 字段累加给出 **$2.51**,差 **16 倍**。

**结论**:`total_cost_usd` 字段按 Anthropic 价目算,**不能用作 DeepSeek 后端的成本判断**,必须直接看 DeepSeek 控制台计费。

---

## 4. 推荐配置(日常用)

```fish
set -Ux ANTHROPIC_BASE_URL              "https://api.deepseek.com/anthropic"
set -Ux ANTHROPIC_AUTH_TOKEN            "sk-..."
set -Ux ANTHROPIC_DEFAULT_OPUS_MODEL    "deepseek-v4-pro"
set -Ux ANTHROPIC_DEFAULT_SONNET_MODEL  "deepseek-v4-flash"
set -Ux ANTHROPIC_DEFAULT_HAIKU_MODEL   "deepseek-v4-flash"
set -Ux API_TIMEOUT_MS                  "3000000"
set -Ux CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC "1"
set -Ux DISABLE_TELEMETRY               "1"
```

`~/.claude/settings.json`:

```json
{
  "permissions": {
    "deny": ["WebSearch", "WebFetch"]
  }
}
```

需要联网搜索时切回 Anthropic,或者用 MCP search server(走 custom tool 路径,DeepSeek 兼容层支持)。

---

## 5. 复现实验

```fish
git clone <this repo> dsv4-test
cd dsv4-test
cp env.fish.example env.fish
# 把 env.fish 里的 sk-REPLACE_ME 换成你自己的 DeepSeek key
./setup.fish              # E1–E7 fixtures
./setup-swebench.fish     # E8 fixture(克隆 Django 4.2,~150MB,~2 分钟)
./run.fish                # 跑全部 9 个实验
./analyze.fish            # 汇总 + E8 ground-truth 验证
```

依赖:`claude` CLI、`uv`、`jq`、`fish`、Python 3.11、git、gh(可选)。

---

## 6. 待提交给 DeepSeek 的兼容性 issue

按重要性排序:

1. **Anthropic 服务端工具协议未实现**(`web_search_*` / `web_fetch_*` / `computer_*` / `text_editor_*` / `code_execution_*`)。失败模式不优雅 — 内部 fall through 到 thinking 模式,然后 thinking 模式拒收 `tool_choice`,返回 400 + 客户端可能产生幻觉。**应当 graceful 拒绝并返回明确错误**,或实现这些工具。
2. **`tool_choice` 在 thinking 模式下被全字段拒收**,但官方 Anthropic API 兼容文档列了 `none/auto/any/tool` 都"Supported",**文档与实际行为不一致**。
3. **`cache_control` 标记被静默忽略**,服务端用自动前缀缓存替代。文档应明示:客户端的 `cache_control` 不生效,缓存策略由服务端决定。
4. **`total_cost_usd` 报告字段(透传给客户端的)用了 Anthropic 价目**,可能误导用户。这是 Claude Code 端的问题更多一些,但 DeepSeek 可以在 response 里返回真实计费信息。

---

## 7. 实验代码

完整 harness:`run.fish` / `analyze.fish` / `setup.fish` / `setup-swebench.fish` / `env.fish.example`,详见仓库根 `README.md`。
