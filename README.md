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
  3.4 · Gemini 在后台交接，进度留在悬浮栏。
</p>

<p align="center">
  <a href="#gemini-桌面交接">后台交接</a> &nbsp;·&nbsp;
  <a href="#接力看板">接力看板</a> &nbsp;·&nbsp;
  <a href="#协作演示">真实回放</a> &nbsp;·&nbsp;
  <a href="#快速开始">快速开始</a> &nbsp;·&nbsp;
  <a href="#工作站界面">界面预览</a> &nbsp;·&nbsp;
  <a href="#协作成员">协作成员</a> &nbsp;·&nbsp;
  <a href="#开发与验证">开发者指南</a>
</p>

## Gemini 桌面交接

让 Codex 起草、Gemini 复核、Codex 汇总，或让 Gemini 先接手。工作站只使用你已经隐藏的 Gemini 主窗口。**不会为自动交接启动 Gemini、打开新窗口或切换前台应用。**

<p align="center">
  <img src="docs/media/3.4/progress.gif" width="300" alt="悬浮栏依次显示 Codex 起草、Gemini 回答、Codex 汇总和接力完成">
  <br><sub>3.4 悬浮进度示例 · 鼠标可穿透，完成后自动收起</sub>
</p>

### 开启自动交接

1. [安装工作站](#快速开始)，登录 Codex CLI 和独立 Gemini。在 Gemini **主窗口**选「对话」，留一个没有草稿、附件或历史的空白对话。按 <kbd>⌘</kbd> <kbd>H</kbd> 隐藏整个 Gemini 应用。最小化和切到其他应用都不等于隐藏。
2. 在工作站按 <kbd>⌘</kbd> <kbd>,</kbd>，进入[接力看板与提醒](docs/media/3.4/settings.png)，将运行端设为「Gemini 桌面端」，打开「新任务默认后台交接 Gemini」。首次使用需要在 macOS 辅助功能设置中允许无语工作站。点「检测后台」只核对隐藏对话和输入控件，不会提交消息。
3. 按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>N</kbd>，确认成员旁的「后台交接」已开启。选择「全员会审」并点「开始协作」。工作站把任务发到预留的空白对话，取回完整回信，再交还负责人。

保存回信后，工作站会尝试在同一隐藏窗口内切回空白对话。窗口保持隐藏、对话仍为空白时，下一轮可以直接复用。工作站不会删除 Gemini 自己保存的历史。

<table>
  <tr><td width="56%"><strong>任务配置</strong></td><td width="44%"><strong>悬停查看第二轮</strong></td></tr>
  <tr>
    <td valign="top"><a href="docs/media/3.4/team.png"><img src="docs/media/3.4/team.png" width="100%" alt="Codex 负责起草和汇总，Gemini 桌面端开启后台交接"></a></td>
    <td valign="top"><a href="docs/media/3.4/board.png"><img src="docs/media/3.4/board.png" width="100%" alt="展开接力看板，显示 Gemini 正在后台回答"></a></td>
  </tr>
</table>

### 未就绪时怎么办

<p align="center"><img src="docs/media/3.4/standby.png" width="260" alt="等待空白对话的悬浮栏状态"></p>

Gemini 没开、仍在前台、有草稿、对话不为空或无法确认窗口时，工作站只在悬浮栏提示，保留已完成的轮次。准备好空白对话并按 <kbd>⌘</kbd> <kbd>H</kbd> 隐藏后，悬停无语头像，点[后台重试](docs/media/3.4/waiting.png)。若本轮可能已提交，按钮会改为「只检查原窗口」，不重复发送。

- 进度条只显示成员、当前动作、轮次及耗时。它不接收键盘和鼠标事件，不显示标题、正文，不播放交接提示音。固定流程分段显示当前轮次，自主分工只标明当前轮次。
- 自动交接期间可以继续使用其他应用。若你切回 Gemini 或编辑了该对话，工作站会停止自动操作，等待你处理。
- 不希望工作站使用隐藏对话时，关闭成员旁的「后台交接」，保留[人工交接卡](docs/media/3.2/gemini-card.png)。

### 双向接力实测

3.4 在隐藏的 Gemini 主窗口内完成了数字题接力。Gemini 选取 37，Codex 读取回复后计算得到 50。窗口保持隐藏，未观测到 Gemini 激活或新增可见窗口。输入焦点观察及测试边界见[验收记录](design-qa.md)。

下方保留 3.3 版本的真实对话回放，用于查看消息之间的对应关系。3.4 已移除自动新建窗口的行为。

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/media/3.3/result-dark.png">
    <img src="docs/media/3.3/result.png" width="100%" alt="真实三轮接力的只读回放。Codex 选了 347，独立 Gemini 选了 58 并算出 405，最后 Codex 核验并得到 463。">
  </picture>
  <br><sub>3.3 实测回放 · 使用真实运行端，仅传递数字题</sub>
</p>

| 发起方 | 实际交接结果 | 本次用时 | 只读记录 |
| --- | --- | ---: | --- |
| Codex | 给出 347。Gemini 另选 58，算出 405。Codex 读取两数，核对后算出 405 + 58 = 463。 | 25 秒 | [三轮回放](https://github.com/Wuyuya-yyy/wuyu-workstation/raw/refs/heads/main/docs/media/3.3/desktop-roundtrip.wuyu) |
| Gemini | 先选 57。Codex 收到后算出 57 × 3 + 1 = 172。 | 30 秒 | [两轮回放](https://github.com/Wuyuya-yyy/wuyu-workstation/raw/refs/heads/main/docs/media/3.3/gemini-leads.wuyu) |

下载后在工作站按 <kbd>⌘</kbd> <kbd>O</kbd> 打开。回放不会重新执行任务。两次用时只代表这两道测试题。

<details>
<summary><strong>自动化边界、失败恢复和人工模式</strong></summary>

- 独立桌面模式通过 macOS 辅助功能操作 Google 签名的 Gemini 应用。只使用已隐藏的空白主对话，沿用已有登录，不调用 Antigravity、独立 Claude 或 Gemini API。自动收发不读写剪贴板。
- 自动交接适用于文字、代码和明确选中的文本材料。服务会收到原任务、所需历史与本轮材料，可能在 Gemini 里留下对话。只有在回复已保存、对话标记匹配、窗口仍隐藏且输入区无新草稿时，工作站才会尝试在原窗口切换至空白对话。
- 工作站核对本轮问题、回复首尾标记、回答结束状态和正文稳定性。未核对完整时进入接管卡，不将半段回复交给下游。只有确认未尝试提交时才可以重试发送。尝试提交后只能检查原窗口，重启后如果原窗口无法关联，需要补录。暂停不保证撤回已发给服务的请求。
- 关闭自动交接可沿用[人工确认卡](docs/media/3.2/gemini-card.png)。旧任务保留创建时的选择，新设置不会触发自动补发。读取历史、打开回放或仅启动应用都不会启动模型。
- 已在 Gemini for Mac 1.159.5.1849 的中文界面验证。应用更新、界面语言、登录状态或权限变化都可能让控件无法识别。遇到问题先用「检测后台」确认。

</details>

## 接力看板

<table>
  <tr>
    <td width="54%" align="center">
      <a href="docs/media/3.2/relay-tour.gif"><img src="docs/media/3.2/relay-tour.gif" width="100%" alt="四步离线演示。Codex 派出两份复核，两个 Gemini 实例分别交回意见，最后由 Codex 汇总。"></a>
      <br><sub>3.2 原生界面 · 四步离线示例</sub>
    </td>
    <td width="46%" valign="middle">
      <strong>现在还差谁的回复？</strong>
      <p>把指针移到屏幕边缘，悬停无语头像看全员，悬停某位成员只看相关会话。工作站内也可以按 <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>B</kbd>。</p>
      <p>两份复核归到同一项任务里。实线表示已交回，虚线表示还在等。点击头像或分支可查看原文。</p>
      <a href="docs/media/3.2/tracking.png"><img src="docs/media/3.2/tracking.png" width="100%" alt="单行接力条正在跟踪一项任务，显示两份复核已收到一份。"></a>
      <p>点收拢箭头，只保留这一项的接力条。点标题回到会话，点展开箭头看完整分工。</p>
    </td>
  </tr>
</table>

**不用登录就能试。** 在新会话首页点「试试接力看板」，依次看分派、首份回信、交回和汇总。示例只在内存里运行，不写入黑板，也不调用模型。

[运行中的看板](docs/media/3.2/board.png) · [等待你交接](docs/media/3.2/waiting.png) · [边缘提醒](docs/media/3.2/alert.png) · [看板设置](docs/media/3.2/preferences.png)

### 复核对照与摘录交接

例如，给论文阅读器做批注导出时，一位成员核查封面页码，另一位检查跨页跳转。点「复核对照」，可以在同一屏看到各自的任务、模型、用时和回复。点「原文」就能找到那一轮。

<p align="center">
  <a href="docs/media/3.2/review.png"><img src="docs/media/3.2/review.png" width="100%" alt="两份独立复核并排展示，左侧已摘录，右侧可以继续选择。"></a>
</p>

想把几份结论交给新团队时，先点回复旁的书签。可以跨会话、跨项目选取最多 8 条，在[整理摘录](docs/media/3.2/excerpts.png)中删改、补充目标，再展开「预览新任务正文」。目标、摘录和格式文字合计最多 18,000 字。

新任务默认使用「仅会话」。工作站不会自动附加原项目路径、标题、附件或其余历史。**摘录正文里已有的内容仍会传递**，请在点击「开始协作」前核对。已选列表只在本次运行中保留。

### 提醒与用量

- 独立 Gemini 后台任务只用悬浮进度条。其他会话收到手动回信、整组完成或需要处理时，在屏幕边缘提醒。并行分支回信只更新进度。提醒默认隐藏标题和正文，可在设置中单独关闭提醒或提示音。
- 近 24 小时的柱形图按小时统计工作站里未归档的回信。Token 仅累加运行端随回信上报的用量，部分回信有读数时会显示覆盖份数。工作站不扫描其他客户端的历史。
- 在「查额度」中点击查询，工作站才会向所选官方运行端读取额度。支持 [Codex 的额度窗口](https://developers.openai.com/codex/app-server/)和 [Antigravity 的模型组额度](https://antigravity.google/docs/cli/commands/usage/)。结果仅留在内存中，过了重置时间会提示刷新。独立 Gemini 和 DSH 的额度请在对应客户端查看。

## 协作演示

以下是 **3.1 真实协作回放**，展示 Codex 与 Antigravity 的自动交接。3.2 的看板动图、设置页及接管卡使用隔离示例。3.3 的数字接力见[独立桌面端实测](#gemini-桌面交接)。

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

Codex 写好页码压缩函数后，Gemini 提出一个容易漏掉的情况。如果输入的页码全都相同，比如 `[7, 7, 7]`，结果应该只有一个 `"7"`。工作站把建议交回给 Codex，Codex 随即补上测试，确认结果正确。

上方动图完整展示了这段 24 秒的演示。视频在工作站原生界面中回放真实的模型回复，缩短了等待时间。

| 时间 | 片段 | 观察重点 |
| --- | --- | --- |
| `00:00` | 主动询问 | Gemini 发出问题，Codex 回复，结果自动回到提问者手里。 |
| `00:06` | 代码复核 | 点击右侧的回复，左边的对话滚到对应代码和测试建议。 |
| `00:15` | 并行分工 | 两个独立子会话分别返回 `1547` 和 `3427`，Codex 收齐后汇总为 `4974`。 |

## 快速开始

**v3.4.0** · 原生 macOS 应用 · Swift 6 · SwiftUI + AppKit

准备好 Xcode Command Line Tools，在终端运行以下命令。

```sh
git clone https://github.com/Wuyuya-yyy/wuyu-workstation.git
cd wuyu-workstation
./build
./打开无语工作站.command
```

应用会安装到 `~/Applications/无语工作站.app`。如果已安装旧版，请先退出旧版再启动。

**先看效果**　新会话首页有「试试接力看板」和「查看时间线示例」。两种示例都能离线使用。

**通过独立 Gemini 发起协作**　按[开启自动交接](#开启自动交接)配置。需要先审阅每次发送的文字时，可以关闭当次的「后台交接」。

**通过 Antigravity 发起协作**　登录所需的[运行端](#协作成员)，按 <kbd>⇧</kbd> <kbd>⌘</kbd> <kbd>N</kbd>，选 Codex 当负责人，保留两个 Gemini 实例。选「并行分工」和「仅会话」，输入任务后点「开始协作」。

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
| 打开或收回接力看板 | <kbd>⌥</kbd> <kbd>⌘</kbd> <kbd>B</kbd> |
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
| **Gemini 桌面端** | [后台交接或人工确认](#gemini-桌面交接) | 模型由独立 Gemini 桌面端选择。可由 Codex 或 Gemini 先接手。 |
| **Gemini · 反重力** | [Antigravity ACP](https://antigravity.google/docs/ide/extensions/acp/) | 同一入口可以开两个独立实例，分别选择 Neon、Carbon 或 Hydrogen。支持 Neon XHigh。 |
| **Claude** | Antigravity 提供的 Sonnet 或 Opus | 默认未勾选。使用第三方模型额度，额度不足时暂停。 |
| **DSH** | [DeepSeek Harness](https://www.deepseek.com/harness/) 的 [ACP 接口](https://github.com/deepseek-ai/deepseek-harness/blob/master/packages/bundle/acp-app/README.md) | 默认未勾选。使用前在官方运行端配置凭据并确认计费方式。 |

首次安装默认使用 Antigravity 模式，组合为 **Codex + Gemini ① + Gemini ②**。两个实例各自保留上下文。自动运行时会核对所选 ACP 模型与推理档位，不自动降档。Gemini 头像左键打开当前选定的客户端，右键可选择另一个入口。

### 怎么选交接方式

| 方式 | 适用场景 | 工作如何流转 |
| --- | --- | --- |
| 自主分工 | 任务中途才知道需要谁帮忙 | 负责人自行选择同伴提问或转交。至少两位成员参与后才能自行结束。 |
| 全员会审 | 初稿、评审、修订 | 成员依次处理，最后交回负责人汇总。 |
| 并行分工 | 同时查错、补测试、找遗漏 | 负责人先给初稿，至少两位同伴独立复核，收齐后合并。 |
| 已有工作流 | 接手旧任务 | 从还没完成的阶段继续。 |

默认最多 **6 轮**，每个自动轮次限时 **12 分钟**，可以在启动前修改。桌面交接等待人工确认时没有倒计时。暂停会保留已完成的回执。中断后从主会话点「继续」，已完成的分支会跳过。任务需要补充条件或达到轮数上限时，可以补充要求后重新分工。

### 项目权限

> [!IMPORTANT]
> 启动协作会把任务、必要的对话上下文和明确选择共享的文件内容交给相应运行端，并消耗对应服务的额度。请先核对成员和材料，勿将密钥粘贴到会话中。

- **仅会话**　交接文字材料，不指定工作项目。
- **Codex 读项目**　让 Codex 在只读沙箱里检查指定目录。
- **Codex 可改项目**　允许 Codex 在指定目录实现和验证。并行复核分支保持只读。

需要同伴查看最新代码时，点「选择共享文件」。工作站每轮重读选定的 UTF-8 文本，单个最多 32 KiB，合计 96 KiB。长上下文会截取。窗口自动排布和 Gemini 桌面后台交接需要 macOS 辅助功能权限。离线回放、人工交接与 CLI/ACP 协作不需要这项权限。

## 开发与验证

<details>
<summary><strong>本地测试与原生界面渲染</strong></summary>

```sh
./bridge apps
./bridge threads
./Tests/check
./Tests/render --quiet-only
./Tests/render --desktop-only
./Tests/render --board-only
./Tests/render --dock-only
./Tests/render
```

[离线检查](Tests/check) 使用临时目录和模拟运行端。它覆盖消息关系、并发写入、分支会合、摘录隔离、桌面交接、暂停续跑、用量解析和悬浮栏几何。[窗口测试](Tests/WindowProbe.swift) 使用独立应用标识，截图输出到 `.build/qa/views`。

[后台焦点测试](Tests/LiveQuiet.swift)使用 `Tests/live-quiet`，需要明确设置 `WUYU_LIVE_QUIET=1`、准备隐藏空白对话并提供全新目录。它会实际调用 Gemini 和 Codex 各一次。若操作者切换应用或输入框，严格的焦点核验可能不通过。

[真实桌面接力测试](Tests/LiveDesktop.swift)通过 `Tests/live-desktop` 运行，需要显式设置 `WUYU_LIVE_DESKTOP=1` 并传入一个还不存在的目录。会向 Codex 和 Gemini 发送三个短回合，使用登录账号的额度。默认测试仅运行本地模拟和只读回放。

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
| 接力看板与边缘提醒 | [RelayBoard.swift](RelayBoard.swift) · [BoardPanel.swift](BoardPanel.swift) |
| 并行复核对照 | [ReviewComparison.swift](ReviewComparison.swift) |
| 隐藏状态、空白对话与进度条 | [GeminiBackground.swift](GeminiBackground.swift) · [QuietProgress.swift](QuietProgress.swift) |
| Gemini 回信识别 | [GeminiAccessibility.swift](GeminiAccessibility.swift) · [GeminiDesktop.swift](GeminiDesktop.swift) |
| 独立 Gemini 交接 | [GeminiTurn.swift](GeminiTurn.swift) · [GeminiTransferView.swift](GeminiTransferView.swift) |
| 额度读数解析 | [QuotaReading.swift](QuotaReading.swift) |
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

悬停查看和回信提醒的交互参考了 [Agent HUD](https://github.com/jazzenchen/agent-hud-open)。分支会合、复核对照与摘录交接使用工作站自己的消息关系。
