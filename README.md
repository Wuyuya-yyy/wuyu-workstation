<p align="center">
  <a href="Resources/Face-codex.png"><img src="docs/media/avatars/codex.png" width="10%" alt="Codex" title="Codex"></a>
  &nbsp;
  <a href="Resources/Face-antigravity.png"><img src="docs/media/avatars/gemini.png" width="10%" alt="Gemini 与反重力" title="Gemini · Antigravity"></a>
  &nbsp;
  <a href="Resources/Face-wuyu.png"><img src="docs/media/avatars/wuyu.png" width="13%" alt="无语工作站" title="无语工作站"></a>
  &nbsp;
  <a href="Resources/Face-claude.png"><img src="docs/media/avatars/claude.png" width="10%" alt="Claude" title="Claude"></a>
  &nbsp;
  <a href="Resources/Face-dsh.png"><img src="docs/media/avatars/deepseek.png" width="10%" alt="DeepSeek Harness" title="DeepSeek Harness"></a>
</p>

<h1 align="center">无语工作站 · Wuyu Workstation</h1>

<p align="center">
  <strong>让 AI 在 Mac 上互相提问、分工复核，把结果交回给你。</strong><br>
  一条时间线看清谁接了任务、谁回了信、哪一步还在等。
</p>

<p align="center">
  <a href="#协作演示">演示解读</a> &nbsp;·&nbsp;
  <a href="#快速开始">快速开始</a> &nbsp;·&nbsp;
  <a href="#工作站界面">界面预览</a> &nbsp;·&nbsp;
  <a href="#协作成员">协作成员</a> &nbsp;·&nbsp;
  <a href="#开发与验证">开发者指南</a>
</p>

<p align="center">
  <a href="https://github.com/Wuyuya-yyy/wuyu-workstation/raw/refs/heads/main/docs/media/handoff.mp4">
    <img src="docs/media/handoff.gif" width="100%" alt="24 秒真实协作回放。Gemini 向 Codex 提问，双方复核页码压缩代码，最后两条并行分支交回结果。">
  </a>
</p>

<p align="center">
  <a href="https://github.com/Wuyuya-yyy/wuyu-workstation/raw/refs/heads/main/docs/media/handoff.mp4"><strong>下载高清演示 MP4</strong></a>
  &nbsp;·&nbsp; 24 秒 &nbsp;·&nbsp; 1440 × 900 &nbsp;·&nbsp;
  <a href="docs/media/handoff.mp4">查看文件详情</a>
</p>

## 协作演示

Codex 写好页码压缩函数后，Gemini 提出一个容易漏掉的情况。如果输入的页码全都相同，比如 `[7, 7, 7]`，结果应该只有一个 `"7"`。工作站把建议交回给 Codex，Codex 随即补上测试，确认结果正确。

上方动图完整展示了这段 24 秒的演示。视频在工作站原生界面中回放真实的模型回复，缩短了等待时间。

| 时间 | 片段 | 观察重点 |
| --- | --- | --- |
| `00:00` | 主动询问 | Gemini 发出问题，Codex 回复，结果自动回到提问者手里。 |
| `00:06` | 代码复核 | 点击右侧的回复，左边的对话滚到对应代码和测试建议。 |
| `00:15` | 并行分工 | 两个独立子会话分别返回 `1547` 和 `3427`，Codex 收齐后汇总为 `4974`。 |

## 快速开始

**v3.1.2** · 原生 macOS 应用 · Swift 6 · SwiftUI + AppKit

准备好 Xcode Command Line Tools，在终端运行以下命令。

```sh
git clone https://github.com/Wuyuya-yyy/wuyu-workstation.git
cd wuyu-workstation
./build
./打开无语工作站.command
```

应用会安装到 `~/Applications/无语工作站.app`。如果已安装旧版，请先退出旧版再启动。

**先看效果**　点侧栏「时间线示例」，试试跳转原文和查看子会话。这个示例可以离线使用，不调用模型。

**发起第一次协作**　登录所需的[运行端](#协作成员)，按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>N</kbd>，选 Codex 当负责人，保留两个 Gemini 实例。选「并行分工」和「仅会话」，输入任务后点「开始协作」。

> 请为一次五分钟的操作系统课程展示拟一份讲解提纲。先写初稿，请一位同伴核查知识点，另一位找容易误解的例子。最后按分钟列出修订版，附两道课堂提问。

已有会话也能继续交接。输入补充要求后点「交给团队」，或者直接点「自动接力」沿用现有上下文。

## 工作站界面

### 在时间线上找到原文

左侧按项目整理会话，中间保留完整对话，右侧显示消息往来和分支。点一条回信就能定位原文，点「查看原消息」可以回到最初的问题。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/timeline-dark.png">
    <img src="docs/media/timeline-light.png" width="100%" alt="工作站三栏界面，左侧是会话列表，中间是批注导出的讨论，右侧时间线标出回信耗时、未送达消息与子会话。">
  </picture>
</p>

<p align="center"><a href="docs/media/timeline-light.png">浅色界面</a> &nbsp;·&nbsp; <a href="docs/media/timeline-dark.png">深色界面</a> &nbsp;·&nbsp; <a href="docs/media/parallel.png">并行分工实测</a></p>

暖色线表示主会话，绿色曲线连接提问和回信，灰色分支表示并行任务。只有明确投递失败才会显示红叉。右侧还可以切到「任务」「改动」「文件」，查看进度、Git 快照和关联文件。

### 配置协作，从屏幕边缘切换成员

<table>
  <tr>
    <td width="55%" align="center"><strong>协作配置</strong></td>
    <td width="45%" align="center"><strong>悬浮栏与独立菜单</strong></td>
  </tr>
  <tr>
    <td valign="top"><a href="docs/media/team.png"><img src="docs/media/team.png" width="100%" alt="选择负责人、Gemini 4 Neon XHigh 与 Carbon 两个实例、项目权限和轮数。"></a></td>
    <td valign="top"><a href="docs/media/dock.png"><img src="docs/media/dock.png" width="100%" alt="头像胶囊旁展开的独立菜单，可新建协作、分屏、调整尺寸或切换头像风格。"></a></td>
  </tr>
</table>

指针移到停靠边缘时，头像栏会滑出，移开后自动收起。它悬浮在客户端上方，不占用窗口宽度。点头像切换客户端，右键点头像或点「…」打开菜单。头像支持 **Q 版 AI 娘、小助手、品牌标志** 三种风格。页首五个头像可点击查看透明原图。

<details>
<summary><strong>悬浮栏、快捷键与只读回放</strong></summary>

| 操作 | 快捷键或手势 |
| --- | --- |
| 设置外观、字号、头像与停靠位置 | <kbd>⌘</kbd> <kbd>,</kbd> |
| 显示或隐藏会话列表 | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>S</kbd> |
| 显示或隐藏时间线 | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>I</kbd> |
| 弹出或收回独立时间线 | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>T</kbd> |
| 打开悬浮栏菜单 | <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>M</kbd> |
| 改变胶囊尺寸 | 拖长边调粗细，拖两端调长度，拖圆角同时调整。双击边缘重置。 |
| 只读打开会话 | <kbd>⌘</kbd> <kbd>O</kbd> |

窄窗口下会话列表自动收进抽屉。双击左右分隔线可恢复自动宽度。横向、竖向和完整工具栏分别记忆尺寸。关闭「鼠标到边缘时显示悬浮栏」可让它常驻。如果完全隐藏了悬浮栏，可以从系统菜单栏的无语图标重新启用。

只读入口支持 `.wuyu` 回放和带时间戳的 Codex、Claude Code JSONL 文件。工作站只读取所选文件，跳过工具事件和内部过程，不会把回放写入正式黑板。

</details>

## 协作成员

| 成员 | 运行方式 | 使用提示 |
| --- | --- | --- |
| **Codex** | [Codex CLI](https://developers.openai.com/codex/noninteractive/) | 先完成官方登录。可根据项目权限检查、实现和验证代码。 |
| **Gemini · 反重力** | [Antigravity ACP](https://antigravity.google/docs/ide/extensions/acp/) | 同一入口可以开两个独立实例，分别选择 Neon、Carbon 或 Hydrogen。支持 Neon XHigh。 |
| **Claude** | Antigravity 提供的 Sonnet 或 Opus | 默认未勾选。使用第三方模型额度，额度不足时暂停。 |
| **DSH** | [DeepSeek Harness](https://www.deepseek.com/harness/) 的 [ACP 接口](https://github.com/deepseek-ai/deepseek-harness/blob/master/packages/bundle/acp-app/README.md) | 默认未勾选。使用前在官方运行端配置凭据并确认计费方式。 |

默认组合为 **Codex + Gemini ① + Gemini ②**。两个 Gemini 实例各自保留上下文。需要单独的 Gemini 桌面应用时，右键点击合并入口即可打开。模型列表由本机运行端提供，启动前会核对模型与推理档位，不会自动降档。

### 怎么选交接方式

| 方式 | 适用场景 | 工作如何流转 |
| --- | --- | --- |
| 自主分工 | 任务中途才知道需要谁帮忙 | 负责人自行选择同伴提问或转交。至少两位成员参与后才能自行结束。 |
| 全员会审 | 初稿、评审、修订 | 成员依次处理，最后交回负责人汇总。 |
| 并行分工 | 同时查错、补测试、找遗漏 | 负责人先给初稿，至少两位同伴独立复核，收齐后合并。 |
| 已有工作流 | 接手旧任务 | 从还没完成的阶段继续。 |

默认最多 **6 轮**，每轮 **12 分钟**，可以在启动前修改。暂停会保留已完成的回执。中断后从主会话点「继续」，已完成的分支会跳过。任务需要补充条件或达到轮数上限时，可以补充要求后重新分工。

### 项目权限

> [!IMPORTANT]
> 启动协作会把任务、必要的对话上下文和明确选择共享的文件内容交给相应运行端，并消耗对应服务的额度。请先核对成员和材料，勿将密钥粘贴到会话中。

- **仅会话**　交接文字材料，不指定工作项目。
- **Codex 读项目**　让 Codex 在只读沙箱里检查指定目录。
- **Codex 可改项目**　允许 Codex 在指定目录实现和验证。并行复核分支保持只读。

需要同伴查看最新代码时，点「选择共享文件」。工作站每轮重读选定的 UTF-8 文本，单个最多 32 KiB，合计 96 KiB。长上下文会截取。自动排布客户端窗口需要 macOS 辅助功能权限，阅读时间线和自动接力可以单独使用。

## 开发与验证

<details>
<summary><strong>本地测试与原生界面渲染</strong></summary>

```sh
./bridge apps
./bridge threads
./Tests/check
./Tests/render --dock-only
./Tests/render
```

[离线检查](Tests/check) 使用临时目录和模拟运行端。它覆盖消息关系、并发写入、交接、暂停续跑和悬浮栏几何。[窗口测试](Tests/WindowProbe.swift) 使用独立应用标识，截图输出到 `.build/qa/views`。

[交接测试](Tests/LiveRelay.swift)、[项目复核](Tests/LiveProject.swift)和[并行测试](Tests/LiveParallel.swift)需要显式启用和新的测试目录，运行时会消耗模型额度。它们与默认离线套件分开。

</details>

<details>
<summary><strong>共享黑板与 MCP 工具</strong></summary>

运行 `./bridge mcp` 通过标准输入输出启动 MCP 服务。黑板默认位于 `~/.wuyu-workstation/mailbox`。用 `--store 目录` 或环境变量 `WUYU_MAILBOX_DIR` 隔离调试。已连接旧 MCP 进程的客户端需重新连接才能发现新增工具。

| 工具 | 用途 |
| --- | --- |
| `wuyu_get_current` | 获取手动待办，避免重复领取自动运行的任务 |
| `wuyu_list_threads`、`wuyu_read_thread` | 查询会话、原文和来源 |
| `wuyu_create_workflow` | 创建交接，传入 `parent_packet_id` 可从指定消息分支 |
| `wuyu_send_message` | 在同一会话中发起另一个问题 |
| `wuyu_submit_reply` | 通过原消息 ID 挂接回信 |
| `wuyu_set_delivery` | 确认送达、记录失败原因或清除错误标记 |
| `wuyu_update_status` | 更新手动会话状态 |

目录监听只用来更新界面。打开历史、写入黑板和重启应用都不会自行启动模型。

</details>

<details>
<summary><strong>源码导览</strong></summary>

| 组件 | 源码 |
| --- | --- |
| 路由规则与轮数上限 | [RelayPlan.swift](RelayPlan.swift) |
| 并行分支、暂停与续跑 | [TeamRelay.swift](TeamRelay.swift) |
| 运行端与模型核验 | [AgentTransport.swift](AgentTransport.swift) |
| 消息关系与时间线 | [SessionTimeline.swift](SessionTimeline.swift) · [TimelineRail.swift](TimelineRail.swift) |
| 边缘唤出、拖动和尺寸保存 | [CapsuleGeometry.swift](CapsuleGeometry.swift) |

</details>

<p align="center">
  <a href="design-qa.md">设计与验收记录</a> &nbsp;·&nbsp;
  <a href="Resources/README.md">头像与图标来源</a> &nbsp;·&nbsp;
  <a href="Tests/Walkthrough.swift">演示回放源码</a>
</p>
