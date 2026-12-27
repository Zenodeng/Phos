# 用自己的 Agent 在 Phos 接着聊

在 Mac 上进入「AI → 我的 Agent…」。选择 **Codex** 可在两端继续同一条对话。选择 **WorkBuddy / MCP** 可把当前问题交给本机其他 Agent，再由它把答案发回 Phos。两种模式有各自的上下文，切换时会结束当前连接并清空面板。原有的 Qwen 入口仍可使用。各客户端使用各自的账户和额度。

## Codex 共享对话

**只想接着聊时，无需先打开照片。** 在空工作区点「新建共享对话」或「接续上次」。点「在 Codex 打开」可切到同一条对话。从桌面端回到 Phos，会自动同步用户消息和最终答复。需要修图时，打开照片，再回到面板点「重新授权」并勾选需要的权限。

## 用一条对话完成一组照片

1. 在 Phos 打开一组照片，点「新建共享对话」。有照片时会开启当前照片的本机连接。如果已用临时对话讨论过风格，Phos 会带入最近的问答摘录。直接发送消息而没有新建共享对话时，使用临时对话。
2. 在 Phos 说「这组想要清淡暖色，保留肤色，先别动照片」。回复后点「在 Codex 打开」。核对窗口标题中的六位编号和 Phos 面板一致。
3. 在 Phos 展开「批量选片、修图与导出」。选择「仅多选」或「可见原片」，核对张数，点授权。初始范围内的照片都可参与处理。希望写入精选标记或调整参数时，勾选「允许调整」。
4. 在同一条 Codex 对话里说「从这批中挑出最多 12 张，剔除模糊、闭眼和重复候选，标记为精选，先别修图」。等待完成后，Phos 会显示选中数量和选中状态。可以只选中而不写精选标记。
5. 回到 Phos 说「按前面定的风格，只修刚选出的照片。逐张自动优化，然后略微提暖。保留其他照片和已有星级」。需要 Codex 看图时单独打开「共享预览」。本机的选片分析和逐张自动优化可在关闭共享预览时运行。
6. 勾选「允许导出」，核对目录。对任一端说「只把刚修好的照片导成 JPEG，长边 2400，质量 0.92。核对成功和失败数」。在 Phos 点「查看导出文件」查看成品。

默认在「图片/Phos 导出」下为每次导出创建新子目录。支持 JPEG、PNG、TIFF。不会覆盖其他批次的文件，也不会替换手动导出的默认目录和设置。此入口使用 sRGB，关闭元数据保留并去除 GPS。

## 继续、切换和撤销

- **接续上次**只恢复上次的 Phos 专用对话，默认不连接照片。有多条时，用旁边的菜单选择最近 10 条中的一条。列表只来自 Phos 自己保存的对话编号。不会搜索、读取或合并其他 Codex 私聊。
- **断开照片**后仍可接着聊天。主动断开、切图或 15 分钟到期会清掉共享预览、调整权限、批量范围和导出权限。即使重新连接同一张照片，也要重新授权。结束共享或关闭工作窗口后，仍可在 Codex 保留的对话里接续。
- 共享对话正文由 Codex 保存。面板从最近 16 轮加载用户文字和最终回答，最多显示 60 条消息和操作记录，每条最多 4000 字。临时对话转为新共享对话时，最多带入最近 16 条问答、合计 6000 字。恢复旧对话时不会把另一段临时聊天混入其中。
- **撤销批调**恢复最近一次批量修改前的参数。精选标记和导出的文件会保留。单张调整另有「撤销调整」。照片断开、收回批量授权或结束共享后，面板里的临时批调撤销记录会清空。批调写入时同时保存 Phos 的编辑快照。
- **停止**会取消后续工作。已保存的旁档和已完成的导出会保留。排队期间可取消自己的消息，桌面端已接手的对话请在 Codex 里停止。批量任务也可以在 Phos 批量区单独停止。
- 选择、原片或旁档在处理前发生变化时，Phos 会拦下旧请求。核对最新内容并重新授权批次后再操作。如果没有合格照片，先查看选片结果，避免用全批代替空选区。

## 授权和隐私

在 Codex 模式，有照片时新建共享对话或点击「重新授权」会开启本机 MCP。纯聊天时无需开启。关闭照片连接、切换照片或经过 15 分钟，外部照片访问结束。连接期间，同一台 Mac 上以同一系统账户运行的其他 MCP 客户端也可能使用已授予的照片权限。仅在需要时开放。工具不会自动交出原始文件、路径、文件名或 EXIF。发送的文字、参数、分析结果和获准的 JPEG 预览可能发往云端。预览仍会显示画面中的人脸、文字等可见内容。

批量范围固定为授权时的可见原片或可见多选，排除虚拟副本、已淘汰、相机保护和重复路径。未选中的照片仍属于原授权范围，可在开启共享预览时按编号查看。批调和导出只允许操作当前入选集合或其子集。再次选片会在原授权范围内重新评估。自动选片依据本机清晰度、曝光、闭眼和连拍等检测，结果可能少于指定上限。它不删除、淘汰、降星，也不清除已有精选标记。请复核重要交付的选片和色彩。

## WorkBuddy 和其他本机 Agent

这里用一段临时共享的文字记录衔接两个客户端。无需安装 Codex，也不用把 WorkBuddy 密钥交给 Phos。Phos 不会自动读取 WorkBuddy、Codex 的其他聊天，也不会替你修改全局连接器或安装钩子。

1. 选择「WorkBuddy / MCP」。直接写下第一个问题并提交，或点「新建临时共享」。初始只开放这次聊天。要操作照片，点「连接当前照片」，再分别打开需要的预览、调整、批量范围和导出权限。
2. **在 Phos 里直接处理**。提交问题后，打开「WorkBuddy」菜单，在「直接处理」下选已安装的版本。命令行要能独立登录，消耗相应账户的额度。每次只处理这一个待答问题，下一问再次点击。Phos 会在新进程中连接本机 MCP，完成后把答案记进共享问答。不会在 WorkBuddy 桌面端创建同名任务。只有检测到客户端附带的命令行和对应运行环境时才有这个选项。
3. **在桌面端接着聊**。仅登录了桌面应用、想用某个已有任务，或在用其他 Agent 时，点「复制接续指令」。也可通过「WorkBuddy」菜单的「复制接续指令并打开」选择客户端。自己选择一个任务，把指令粘贴进去并发送。剪贴板上的指令包含当前临时编号，仅交给可信的本机 Agent。指令本身不含问题和照片，Agent 读取后能看到共享问答。文字及授权的预览可能会发送到云端。
4. 已配置 MCP 的客户端可以直接读取问题并回传。客户端没有注册 MCP 时，若支持本机命令，也可按指令确认单次调用。执行前核对程序路径和工具名。拒绝或过期后请停止。Phos 不会绕过客户端自己的确认框。
5. 在 Phos 提下一个问题后，在同一条桌面对话里说「再读一次 Phos，回答新问题并回传」。想把桌面端的新问答也带回时，明确告诉它「请把这轮问答同步到 Phos」。外部客户端按需读取。Phos 直连处理时会暂时拒绝其他客户端的调用，防止两边重复操作。任一客户端已读的待答问题，都不能直接再次派给命令行。
6. 「撤回」会使旧回复失效，无法收回对方已经看到的内容。要停止正在执行的操作，请在批量区点「停止」或断开授权。切图和「断开照片」只撤销照片权限。「结束共享」清空面板、问答和授权。关闭面板时共享仍会持续，可从主窗口的连接按钮返回或断开。

**到期和恢复**。面板显示倒计时。15 分钟到期时编号和照片权限都会失效。在同一工作窗口可以点「重新共享问答」，用新编号分享保留在内存里的最近几轮完整问答。也可点「新建临时共享」从空白对话开始。接续后，桌面端需要新的接续指令，照片需要重新授权。待答问题不会自动重发。输入框空闲时会恢复为草稿，已有其他草稿时先保留当前输入。请先核对实际结果，尤其是已经完成的调整和导出。

**命令行没有答复时**。若未读取问题，可以直接用桌面端接续。若已读取并中断，请先检查旁档和导出目录。每次直连最多运行 4 分钟，命令行只得到本轮临时编号，进程结束后该编号失效。Phos 不会替你从桌面应用提取登录凭证。客户端版本或附带运行环境变化时仍可使用下方的标准 MCP 配置。

**配置一次后复用**。展开「接入 WorkBuddy 或其他 Agent」并复制 MCP 配置，或使用 [Phos-MCP.json](Phos-MCP.json)。把其中的 `phos` 条目合并进客户端的 `mcpServers`，保留其他条目。按客户端提示重新加载，并检查能否列出 12 个工具。若已配置同名的纯照片连接，可在这个客户端替换该条目或使用另一个服务名。保留 Codex 自己的注册方式。

### 对接约定

- 每次请求都传接续指令中的 `shareID`。该编号只对当前本机临时对话有效。Phos 只在内存中保留这次共享的最近 8 组问答，合计最多 16000 字，另有一个待答问题。客户端本身可能保留已接收的消息。
- `phos_chat_read` 返回 `history`、`pending`、`chatRevision` 和 `photoAccess`。客户端可以传整数 `waitSeconds`，从 0 到 20 秒，等待一次新问题。没有新问题就结束本轮，避免重复请求。历史只用于理解上下文。
- `phos_chat_reply` 在有待答问题时只需 `shareID`、最新 `chatRevision` 和 `answer`。没有待答问题时，用户明确要求同步一轮外部问答才加 `userText`。每段最多 4000 字。重复提交和过期回复会被拒绝。聊天版本与照片、批量版本各自独立。
- 其余十个照片工具遵循下表，额外传同一个 `shareID`。工具操作和授权在 Phos 内执行。先查状态，再按最新版本调用。长任务返回 `running` 时，用 `phos_batch_state` 查询直至结束，不要再次提交相同操作。
- 未配置 MCP 时可调用 `/Applications/Phos.app/Contents/MacOS/Phos --agent-call tools/list` 获取描述，用 `--agent-call 工具名` 接受标准输入中的一行 JSON。结果与 MCP 的 `content` 和 `isError` 一致。请把编号和消息放在标准输入，避免它们出现在进程参数中。该入口只能作用于已开启的临时共享。

## 从其他 Codex 对话使用工具

共享上下文请始终使用「在 Codex 打开」对应的专用对话。其他 Codex 对话可操作已经授权的照片，对话历史各自独立。

首次设置外部客户端时，先运行 `codex mcp get phos`。没有注册时，可在 Phos 展开「从外部 Codex 控制 Phos」复制接入命令，或运行以下命令。

```sh
codex mcp add phos -- /Applications/Phos.app/Contents/MacOS/Phos --agent-mcp
```

注册或升级后，旧客户端可能仍只列出旧的工具。打开新的 Codex 对话并按客户端提示批准调用。一个系统账户同时只能开放一个 Phos 工作窗口。如果桌面端正在回答，等该轮结束。遇到「已排队」时不要反复发送。连接不正常时，检查登录状态、专用对话是否仍存在以及 Codex 的 MCP 配置。

## 工具和实现

| 工具 | 作用 |
| --- | --- |
| `phos_state` | 当前图版本、设置、蒙版数量和权限 |
| `phos_preview` | 按当前设置渲染小图和诊断 |
| `phos_adjust` | 按最新 `revision` 写入单图的绝对参数，支持滑杆、HSL、分级、曲线和新增蒙版 |
| `phos_undo` | 按最新 `revision` 恢复同一入口仍有效的上一次单图调整 |
| `phos_batch_state` | 授权数、入选编号、权限、最新 `batchRevision`、进度或上次操作回执 |
| `phos_cull` | 本地评分、排除模糊和闭眼、连拍择优及缩略图去重。可设 `limit`、`strict` 和 `markPicked` |
| `phos_batch_preview` | 使用授权范围内从 1 开始的 `index` 渲染单张预览 |
| `phos_batch_adjust` | 按入选范围或 `indices` 调整。可设 `autoTone` 逐图优化，`relative` 对滑杆使用增量 |
| `phos_batch_export` | 导出入选范围或 `indices` 子集。格式为 `jpg`、`png`、`tiff`。`longEdge` 为 0 代表原尺寸，`quality` 为 0.1 至 1 |
| `phos_batch_undo` | 恢复同一入口最近一批调整，检查写入后参数是否仍匹配 |

除查询批量状态外，所有批量调用均需附带最新的 `batchRevision`。入选编号最多列出 200 个，评分最多展示前 30 个。批调和导出只在希望处理完整入选集合时省略 `indices`。限定范围时，必须传入非空且不重复的入选编号数组。批量参数不接受 `null`。遇到范围错误，请先核对编号，勿移除范围后重试。

长任务超过约 8 秒后返回运行状态。等待 `phos_batch_state` 中的 `running` 变为 false，再检查 `status`、实际数量和失败数。失败或取消时先核对已落盘结果。

沿用了 Nexus Code 的专用线程、工作目录核验和最终回复同步方式。Phos 用 Swift 调用 Codex App Server，临时对话通过动态工具回调，专用对话通过同一个 Codex 线程和 MCP。Phos 在自己的一轮完成后释放写入权。桌面端持有该对话时，Phos 通过原生队列提交并观察完成状态。只保存本地专用线程的编号和对应目录标识，启动时不扫描对话库。不同版本的 Codex 可能调整这些接口。

## 开发验收

在仓库根目录运行。测试使用合成图或随附参考作品的本地副本，先断开其他工作窗口的 MCP 连接。WorkBuddy 两组测试分别启动已安装的国内版和国际版命令行客户端，使用单独的临时目录和回环地址上的预设模型响应，无需登录。它们覆盖客户端调用、选片、修图、导出和回传，不能代替云端模型验收。最后两种真实对话测试会耗用 Codex 额度。共享对话测试会创建专用测试线程，不改全局 MCP 配置。

```sh
Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=1 PHOS_AGENT_SNAPSHOTS=1 Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=scale Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=large Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=references Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=raw Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=panel Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=relay PHOS_AGENT_SNAPSHOTS=1 Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=buddy Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=buddy PHOS_WORKBUDDY_EDITION="WorkBuddy AI" Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=direct Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=direct PHOS_WORKBUDDY_EDITION="WorkBuddy AI" Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_WORKFLOW_TEST=live PHOS_AGENT_SNAPSHOTS=1 Scripts/test_agent_connect.sh ../outputs/AgentQA
PHOS_AGENT_LIVE=1 PHOS_MCP_EXECUTABLE=/Applications/Phos.app/Contents/MacOS/Phos Scripts/test_agent_connect.sh ../outputs/AgentQA
```

各次运行使用不同目录。普通批量测试解码导出像素并比对撤销前后，规模测试通过独立的标准输入输出客户端操作 42 张没有旁档的合成图，参考作品测试会复制随附图录中标为 CC0 的作品并关闭共享预览，共享对话测试用两个独立的 Codex 进程交接同一专用线程。合成图只能验证流程、边界和落盘结果，不能评估真实人像、闭眼检测准确率或不同 RAW 机型的成片质量。

大批量测试用 205 张合成图验证准备期间取消、切换选区、断开后重新授权和两个同时提交的调整。只修改并导出第 1、201、205 张，再撤销调整。即使工具只展示前 200 个编号，也会核对全部 205 份原片和授权选区的实际结果。

RAW 测试在临时目录生成 5 份没有内嵌预览的 RGGB 马赛克 DNG，含一对重复原片。经本机命令入口完成选片、调整、导出和撤销。会解码缩小后的 PNG 和不缩放的 TIFF，逐张核对原片摘要、入选旁档及撤销前后的渲染像素。无需授权个人图库。

面板测试在同一窗口载入长短混排的问答，先结束对话，再切换 Agent 并提交第一条问题。对比当前窗口与重新打开面板的渲染结果，检查空白对话提示和首条消息是否正确显示。覆盖紧凑暗色和展开浅色两种布局。

临时共享测试覆盖到期、明确接续、旧编号失效、聊天记录上限和草稿恢复。WorkBuddy 外部发起和 Phos 内发起分别使用 buddy 与 direct 两种模式。后者还检查停止、重复提交、未读取问题时保留待答状态、最终文字答复回退及 MCP 回传去重。设置 PHOS_MCP_EXECUTABLE=/Applications/Phos.app/Contents/MacOS/Phos 可使用已安装的正式程序作为 MCP 入口，图像工作区仍由测试宿主创建。

### 可选的跨客户端复测

使用 Python 和 JavaScript 的 MCP 客户端轮流接手同一个临时共享。Python 完成首轮问答并等待下一问，JavaScript 写入外部问答。另一个全新的 JavaScript 进程读取同一段上文，处理 42 张合成图中的 5 张并把结果发回 Phos。Python 复核答案及断开状态。两端都只连接本机 Phos。此项检查不调用模型，测试依赖仅供开发者使用。

下面使用临时目录安装本次验证的 SDK 版本。需要 Python 3.12、Node.js 和 npm。在仓库根目录运行，先断开其他 Phos 工作窗口的连接。

```sh
deps="$(mktemp -d)"
python3.12 -m venv "$deps/python"
"$deps/python/bin/python" -m pip install mcp==1.30.0 jsonschema
npm install --prefix "$deps" --no-audit --no-fund --ignore-scripts @modelcontextprotocol/sdk@1.32.3
NODE_PATH="$deps/node_modules" PHOS_MCP_SDK_PYTHON="$deps/python/bin/python" \
  PHOS_WORKFLOW_TEST=clients Scripts/test_agent_connect.sh ../outputs/AgentQA
```

每次运行的独立目录里有 `sdk.json` 和 `app.log`。检查时请区分 SDK 交互、客户端调用和真实模型回答。SDK 测试还会拒绝缺少临时编号、已过期的回复、无权访问的预览以及空值范围。
