# TECNO Buddy · P0 核对记录

按《TECNO Buddy功能清单.xlsx》工作表“功能清单”G 列严格等于 P0 的 55 项核对。行号对应原表。记录日期为 2026-12-15。

## 验证范围

- 后端 309 项通过，包含真实 Qwen3 8B GGUF 加载、中文流式生成、取消与再次调用。Flutter 110 项通过。Windows Release 构建通过。
- Windows 桌面集成测试在独立目录运行，使用项目 Node 运行时及回环模拟模型。验证 CSV、PNG 待 OCR 状态与发送、单次 OCR、两次调用计量、历史恢复、Excel 双工作表、Word 与 PDF 预览入口、云端断开后本地接管和恢复不重发。
- 以下列出代码核对结果和每组相关测试。自动化断言只覆盖其中的关键路径，未逐个对接客户网络、真实邮件或数据库服务，也未进行 Word 像素比对。
- Dart 静态检查没有错误和警告，剩余 123 条信息级提示，主要涉及旧版 Flutter 接口和代码风格。

## 路由与隔离

实现位于 lib/workspace_controls.dart、lib/agent_controller.dart、agent-service/src/inference-routing.mjs、engine.mjs。

相关测试包括 inference-routing、semantic-routing、desktop-requirements、desktop_requirements_test、desktop_acceptance_test。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 2 | 自动算力调度开关 | 按步骤决定位置，可查看原因。运行中切换智能模式下一轮生效。 |
| 3 | 单次算力来源徽章 | 用调用记录归属模型和位置，历史不随全局切换。缺失位置保留未知。 |
| 4 | 一键锁定纯本地 | 停止云端任务，保留旧版本，本机可用则重走未完成部分。涉及工具写入时等待确认。 |
| 5 | 隐私零外发锁标识 | 仅本地限制到原生模型或回环服务，禁用外部 MCP 与网页远程资源。锁定不改变系统网络。 |
| 6 | 一键锁定纯云端 | 默认云端连接受项目、隐私与角色约束。仅云端切换下一轮生效。 |
| 7 | 离线置灰禁用态 | 离线禁用仅云端选择，任务保留接管原因。 |
| 8 | 三色网络连通指示灯 | 可达、弱网和离线用绿、黄、灰区分。TCP 连接超过 650 ms 视作弱网，灰色也可能是隔离模式下未探测。连接灯不表示模型鉴权通过。 |
| 9 | 任何模式断网本地接管 | 模拟云端连接中断，校验旧轮待处理、新轮本地完成与父子关系。未实拔网线。 |
| 10 | 网络恢复一键切回 | 恢复仅提示，用户决定是否回到智能路由。关闭提示不会关闭接管。 |
| 11 | 当前启用模型标签 | 顶部显示内存、本机模型及状态，云端模式下未检测本地就绪时明确标注。 |

## 会话和组队

实现位于 lib/main.dart、team_builder.dart、team_presets.dart、workspace_options.dart。

相关测试包括 team_chat_test、agent_center_test、conversation。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 18 | 创建独立问答会话 | 新建对话聚焦输入区，可选择项目。追问保留上下文。 |
| 19 | 选择角色建群（2-6人） | 专家团成员 2–6 人，主持人另计。预设和自选均校验人数。 |
| 20 | 预设团队组合一键勾选 | 提供财务审核组、OPC 经营组、内容创作组。 |
| 21 | 群聊名称与初始文件 | 按角色生成默认群名，可改名，建群时可选文件，项目资料默认禁止外发。 |

## 历史管理

实现位于 lib/main.dart、agent-service/service.mjs、src/history-store.mjs。

相关测试包括 history_menu_test、history_startup_test、history-store。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 24 | 运行中/完成/待确认徽标 | 列表用文字和标记表示状态，待确认展示补充问题或审批操作。 |
| 26 | 会话重命名与置顶 | 菜单修改标题或置顶。 |
| 27 | 单条删除 | 确认后删除单条记录。 |

## 费用与迭代

实现位于 lib/usage_summary.dart、cost_center.dart、agent-service/service.mjs、src/conversation.mjs。

相关测试包括 desktop_requirements_test、usage_summary_test、conversation、desktop_acceptance_test。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 28 | 累计节省 Tokens 计数器 | 按轮次 ID 和调用 ID 去重，重试独立计量。 |
| 29 | 累计节省美元（USD）显示 | 按调用时输入输出参考单价折算，保留两位小数。缺用量或费率显示不可计算。 |
| 30 | 同一会话持续追问与迭代 | 保留会话链、专家讨论、关联输入和产物。模型上下文仍受窗口与预算约束。 |
| 32 | 展开历史与切换结果版本 | 历史可定位对应步骤和交付物，重新生成引用原记录，旧结果保留。 |

## 附件和问答

实现位于 lib/main.dart、agent_controller.dart、agent-service/src/attachments.mjs、document-worker.mjs、engine.mjs。

相关测试包括 attachment_composer_test、attachments、image-ocr、desktop-requirements、delegation、desktop_acceptance_test。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 35 | 拖拽上传与进度展示 | 本机检查文档、PPTX、文本、代码和图片，错误可重试。图片先检查文件头和大小，标记待 OCR，发送后执行识别。 |
| 36 | 附件标签预览与移除 | 最多 10 个文件，显示名称、大小、状态并可移除。发送后清空附件标签。 |
| 37 | 输出中停止生成 | 停止后标为已停止，保留已有结果。已执行的文件操作不会撤销。 |
| 38 | 停止后继续任务或重新生成 | 继续提问或重新生成会创建记录，保留此前的回答或草稿。 |
| 39 | 回答复制与导出 | 复制回答 Markdown 原文或导出 .md。 |
| 40 | 用户提示词复制与重编 | 用户消息可复制并回填修改，重发产生新版本。 |
| 41 | 单轮节省 Tokens/美元徽标 | 单轮展示模型、用量与参考费用，悬停可查看来源、单价和调用记录。 |

## 专家协作和交付

实现位于 lib/main.dart、team_chat.dart、trace_view.dart、agent-service/src/engine.mjs、team.mjs。

相关测试包括 team_cards_test、team_chat_test、team_progress_test、role_scroll_test、team、desktop-requirements。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 43 | 步骤进度与工具调用详情 | 可展开任务步骤、工具和可观察进度。 |
| 44 | 最终交付摘要和下一步 | 轮末列出交付、错误和继续操作，未完成的交付单独标记。 |
| 45 | 群成员增减（2-6人校验） | 群顶栏头像及成员编辑，限制 2–6 位专家。 |
| 46 | 并行/串行步骤树展示 | 计划显示人员、任务、依赖与状态，模型提出澄清时进入待确认。 |
| 47 | 多专家并行卡片矩阵 | 并行卡片按空间排列，展示模型、状态、工具进度与耗时。 |
| 48 | 单卡展开执行记录与阶段产出 | 展开卡片查看执行记录与阶段输出，可复制结果。 |
| 49 | 单卡局部重试（隔离报错） | 仅重试指定失败角色和依赖步骤。其他失败角色未恢复时不会提前汇总。 |
| 50 | 多专家节省汇总展示 | 按每次实际执行位置分开汇总本地和云端用量。 |
| 51 | 子任务依赖与主控整合 | 按依赖顺序调度，主持人汇总保留来源索引。存在仅本地角色时整组留在设备内。 |
| 52 | 指定专家修改与重新汇总 | 在原专家团使用 @姓名 加空格提出修改，复用独立成果，重新生成相关步骤及汇总。 |

## 产物与预览

实现位于 lib/delivery_panel.dart、agent-service/src/artifact-preview.mjs、deliverables.mjs。

相关测试包括 desktop_acceptance_test、desktop-requirements、deliverables、html_preview_pane_test。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 53 | 产物卡片列表与导出 | 文件按轮次归集，可预览、另存、打包，未完成文件单列。外部工具或用户生成的图片可通过添加成图归入本轮。 |
| 54 | Word/Excel/PDF 内嵌预览 | Windows 内嵌预览。Excel 切换工作表，公式显示缓存值。Word 从生成文档重排为分页 PDF，复杂排版不能保证与 Office 逐页一致。 |
| 55 | 社媒双图滑块对比器 | 选择产品原图和成图后拖动滑块对比。这里提供对比能力，未部署生图模型。 |
| 56 | 保存到工作区与另存为 | 右侧面板可保存到工作区或另存，同名可保留两份或确认覆盖，显示保存路径。 |

## 数字员工

实现位于 lib/agent_center.dart、workspace_options.dart、team_builder.dart、agent-service/src/engine.mjs。

相关测试包括 agent_center_test、team_chat_test、desktop-requirements。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 57 | 职能分类筛选与详情 | 七类职能筛选，查看简介、职责与技能。 |
| 58 | 名称、头像与职能设定 | 支持名称、头像、主题色、职能与简介，名称最多 20 字。 |
| 59 | 提示词编写与模板辅助 | 可套用或编辑模板，项目说明与角色参与任务。冲突识别依赖所选模型。 |
| 61 | 角色级算力策略选择 | 全局、仅本地、优先云端三种角色策略，敏感资料与设备约束优先。 |

## 外部工具

实现位于 lib/external_tools.dart、agent-service/src/mcp-client.mjs、external-tools.mjs。

相关测试包括 agent_center_test、external-tools、connection-tools。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 63 | 工具安装与 MCP 参数配置 | 支持添加和编辑多个命名的 Streamable HTTP MCP 服务，按会话启用一个并发现工具。Bearer 令牌仅驻留内存。需要可用的 MCP 服务端。 |

## 成本中心

实现位于 lib/cost_center.dart、usage_summary.dart。

相关测试包括 desktop_requirements_test、usage_summary_test。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 64 | 全平台累计节省美元（USD）与 Tokens 看板 | 历史与当前任务按调用去重统计，未记录的用量不补零。 |
| 66 | 日/周/月节省金额与 Tokens 趋势 | 今日、近 7 天、近 30 天、全部时间四档，按日展示用量和金额。 |
| 67 | 数字员工节省贡献排行 | 按员工展示本地用量、贡献和参考金额。 |
| 68 | 任务维度节省明细检索与筛选 | 按会话汇集调用，支持关键词、时间范围与算力筛选。 |

## 设置

实现位于 lib/connection_settings.dart、inference_routing_panel.dart、workspace_options.dart、workspace_language.dart、agent-service/src/provider.mjs。

相关测试包括 desktop_requirements_test、model_connection_status_test、usage_summary_test、provider。

| Excel 行 | 功能 | 实现和边界 |
|---:|---|---|
| 70 | 密钥配置与连通性测试 | 连接配置管理、密钥掩码、安全存储、延迟和默认连接。未使用真实付费云端做结算验证。 |
| 71 | 输入/输出百万 Token 美元单价 | 按默认云端连接独立保存两档单价。恢复默认使用项目内置 DeepSeek Flash 参考快照，其他供应商需按其价格调整。 |
| 72 | 隐私目录、敏感词与横幅开关 | 目录、敏感词、难度、横幅与项目授权分开配置，隐私规则优先。 |
| 73 | 多语言切换与输出偏好 | 支持中英文切换，自动输出语言跟随界面，可另选模型语言。历史内容、角色原文与部分服务提示保留原语言。 |
