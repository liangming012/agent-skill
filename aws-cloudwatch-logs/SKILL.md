---
name: aws-cloudwatch-logs
description: >-
  查询 AWS CloudWatch Logs：先列出可访问的日志组，再用 Logs Insights 按条件查日志。
  Use when the user mentions AWS 日志、CloudWatch、日志组、Logs Insights、查报错日志、
  最近一小时日志、CloudWatch Logs，或需要按关键词/时间窗检索云端日志。
---

# AWS CloudWatch Logs 查询

通用 skill：确保 AWS CLI → 解析 profile/region → 列出日志组 → 按条件查询。默认时间窗为最近 **1 小时**。

## Profile / Region 自动解析

脚本**不写死**某个账号 profile。解析顺序如下（前者优先）：

**Profile**
1. 命令行 `--profile`
2. 环境变量 `AWS_PROFILE` / `AWS_DEFAULT_PROFILE`
3. 本机仅配置了 **1 个** profile → 用它
4. 多个 profile 时：若只有一个名称含 `readonly` → 用它；否则若有 `default` → 用它
5. 仍无法唯一确定 → 报错并列出可用 profile，要求设置 `AWS_PROFILE` 或传 `--profile`
6. 没有任何 profile / 认证失败 → 打印「新机器上手」配置指引并停止

**Region**
1. 命令行 `--region`
2. 环境变量 `AWS_REGION` / `AWS_DEFAULT_REGION`
3. 所选 profile 在 `~/.aws/config` 中的 `region`
4. 最后回退 `us-east-1`

密钥只存在本机 `~/.aws/credentials`，**禁止**写入仓库或本 skill 文件。

## 前置条件

- 本机已配置至少一个可用 AWS profile
- AWS CLI：由工作流第 1 步自动检测；缺失时脚本会尝试安装（macOS 优先 `brew install awscli`）
- 另需本机已有：`bash`、`jq`、`python3`（macOS 一般自带或随 brew 可用）

`<skill_dir>` = 本 skill 目录（含 `SKILL.md` 与 `scripts/`）。项目内路径一般为仓库根下的 `aws-cloudwatch-logs/`；若已安装为个人全局 skill，则为 `~/.cursor/skills/aws-cloudwatch-logs/`。

## 新机器上手

其他人 / 新电脑首次使用，按顺序做：

1. **拿到 skill**
   - 项目内使用：clone 本仓库，确认存在 `aws-cloudwatch-logs/`
   - 全局使用（任意项目可用）：把该目录拷到 `~/.cursor/skills/aws-cloudwatch-logs/`  
     ```bash
     cp -R aws-cloudwatch-logs ~/.cursor/skills/aws-cloudwatch-logs
     chmod +x ~/.cursor/skills/aws-cloudwatch-logs/scripts/*.sh
     ```
2. **装依赖**（缺什么补什么）
   - macOS 推荐：`brew install awscli jq`（`python3` / `bash` 通常已有）
   - 或先跑：`bash "<skill_dir>/scripts/ensure-aws-cli.sh"`（只负责 AWS CLI；`jq` / `python3` 仍需自备）
3. **配置 AWS 凭据**（密钥勿写入仓库或 skill 文件；**profile 名可自定**）  
   ```ini
   # ~/.aws/credentials
   [my-readonly]
   aws_access_key_id = <YOUR_KEY>
   aws_secret_access_key = <YOUR_SECRET>

   # ~/.aws/config
   [profile my-readonly]
   region = us-east-1
   output = json
   ```
   - 若本机只有这一个 profile：脚本会自动选用，无需再设环境变量  
   - 若有多个 profile：`export AWS_PROFILE=my-readonly`，或查询时传 `--profile my-readonly`  
   - 名称含 `readonly` 且唯一时，多 profile 也会优先自动选中
4. **冒烟验证**
   ```bash
   bash "<skill_dir>/scripts/ensure-aws-cli.sh"
   bash "<skill_dir>/scripts/list-log-groups.sh" | head
   ```
   能打印 `Using AWS profile=...` 且列出日志组，即可按下方工作流查日志。

**注意**：不要共用他人贴在聊天里的密钥；各自向管理员申请只读账号，并确保 IAM 具备 CloudWatch Logs 只读（含 `DescribeLogGroups`、`StartQuery`、`GetQueryResults` 等）。当前脚本面向 macOS/Linux（bash），不支持 Windows 原生环境。

## 工作流（必须按序）

1. **检查 / 安装 AWS CLI**：每次启用本 skill 时先执行 `ensure-aws-cli.sh`。已安装则继续；未安装则自动安装（macOS 用 Homebrew）。安装失败则把错误原样告诉用户并停止，不要继续查日志。
2. **列日志组**：跑 `list-log-groups.sh`（内部会自动解析并校验 profile）。若用户已给出明确组名/前缀，可加 `--prefix`。
3. **对齐目标**：根据用户描述从列表中选出一个或多个日志组；不确定时先展示候选再确认。
4. **查日志**：用 `query-logs.sh`，默认最近 1 小时、limit 1000；按用户条件加 `--filter` / `--query` / 时间参数。
5. **呈现结果**：默认人类可读；需要结构化时加 `--json`；用户要求保存时用 `-o`。

## 脚本

### 检查 / 安装 AWS CLI

```bash
bash "<skill_dir>/scripts/ensure-aws-cli.sh"
```

- 已安装：打印路径与版本后退出 0
- 未安装：macOS 执行 `brew install awscli`；Linux 尝试 brew / apt / yum
- 无包管理器或安装后仍不在 PATH：退出非 0，由 agent 向用户说明如何手动安装

### 列出日志组

```bash
bash "<skill_dir>/scripts/list-log-groups.sh"
bash "<skill_dir>/scripts/list-log-groups.sh" --prefix /aws/lambda/
bash "<skill_dir>/scripts/list-log-groups.sh" --profile my-readonly --region us-east-1
bash "<skill_dir>/scripts/list-log-groups.sh" --json -o /tmp/log-groups.json
```

### 查询日志（Logs Insights）

```bash
# 单组，默认最近 1h，limit 1000（profile/region 自动解析）
bash "<skill_dir>/scripts/query-logs.sh" --group /aws/lambda/alb-http-monitor

# 多组 + 关键词
bash "<skill_dir>/scripts/query-logs.sh" \
  --group /aws/lambda/foo,/aws/lambda/bar \
  --filter error

# 相对时间
bash "<skill_dir>/scripts/query-logs.sh" --group /aws/lambda/foo --since 24h

# 绝对时间（可覆盖相对窗）
bash "<skill_dir>/scripts/query-logs.sh" --group /aws/lambda/foo \
  --start 2026-03-17T01:00:00Z --end 2026-03-17T02:00:00Z

# 自定义 Insights 语句
bash "<skill_dir>/scripts/query-logs.sh" --group /aws/lambda/foo \
  --query 'fields @timestamp, @message | filter @message like /ERROR/ | sort @timestamp desc | limit 100'

# JSON / 落盘
bash "<skill_dir>/scripts/query-logs.sh" --group /aws/lambda/foo --json -o /tmp/logs.json
```

### 常用参数

| 参数 | 说明 |
|------|------|
| `--group` | 日志组；可重复或逗号分隔，支持一次多组 |
| `--profile` / `--region` | 可选；不传则按上文自动解析 |
| `--since` | 相对时间，默认 `1h`（`30m` / `1h` / `24h` / `7d`） |
| `--start` / `--end` | ISO 绝对时间；有 `--start` 时覆盖 `--since` 的起点 |
| `--filter` | 关键词，自动包进 `filter @message like /.../` |
| `--query` | 完整 Insights 查询（覆盖默认与 `--filter`） |
| `--limit` | 默认 `1000` |
| `--json` | 原始 JSON |
| `-o` | 写入文件 |

默认 Insights 查询：

```
fields @timestamp, @message, @logStream
| sort @timestamp desc
| limit 1000
```

## Agent 注意

- **必须先跑 `ensure-aws-cli.sh`**，确认 `aws` 可用后再列组/查日志。
- 不要写死某个 profile 名；让脚本自动解析，或使用用户指定的 `--profile` / `AWS_PROFILE`。
- 若脚本因多 profile / 无 profile 退出，把报错与可用列表原样给用户，引导配置或选择。
- 先列组再查，不要凭猜测编造日志组名。
- 不要在对话或文件中回显 Access Key / Secret。
- 大结果优先 `--limit` 或收窄时间/过滤；需落盘再用 `-o`。
- 查询失败时把 AWS CLI 错误原文给用户（权限、区域、组名不存在等）。
- 若刚通过 brew 安装，后续命令确保 PATH 含 `/opt/homebrew/bin` 或 `/usr/local/bin`。
