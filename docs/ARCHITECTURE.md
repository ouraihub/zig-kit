# zig-kit 架构规范

## 1. 定位

`zig-kit` 是 Zig 生态中的共享能力库，不是应用。它服务于 `zig-ink`、`zig-desk` 以及未来的小应用，提供可独立测试的领域模型、算法、设计系统、AI/网络能力和窄平台适配。

硬约束：

- 依赖方向只能是 `应用 → zig-kit`；zig-kit 禁止导入、回调或路径依赖任何应用。
- 共享的是稳定模型、纯逻辑和能力接口，不是某个应用的页面、导航或持久化策略。
- 每个公共模块必须有真实消费者、清晰所有权和独立测试；不为“以后可能复用”预建空框架。

## 2. 分层

```text
zig-kit/src/design/       Yoru、语义角色、代码主题、NanoUI 设计原语
zig-kit/src/note/         共享笔记核心（按计划从 zig-ink 提取）
zig-kit/src/diagram/      被动 Mermaid 流程图解析与正交流程布局
zig-kit/src/ai/            Provider、模型、请求、响应、传输
zig-kit/src/ai_ui/         可复用 AI 控件和面板
zig-kit/src/support/       SQLite、诊断、密钥、锁等受限基础服务
zig-kit/src/platform/      操作系统实现；仅通过窄接口暴露
```

### 允许依赖

| 模块 | 可以依赖 | 禁止依赖 |
|---|---|---|
| `design` | NanoUI 类型、locale、值类型 | 应用状态、文件 IO、应用仓库 |
| `note`（规划） | std、文本与领域值类型 | 应用、文件 IO、design、NanoUI、AI 与传输 |
| `diagram` | std | 应用、UI、字体测量、绘制、文件 IO、网络 |
| `ai` | std、传输接口、support | NanoUI、产品页面、应用路由 |
| `ai_ui` | design、ai、NanoUI | 应用 store、应用导航 |
| `support` | std、已批准第三方库 | 产品策略、UI |
| `platform` | OS API、平台契约 | Core 领域状态、产品页面 |

`root.zig` 或 build module 是公共出口；应用不得依赖 zig-kit 的内部实现路径。

`zig_kit_diagram` 通过 `src/diagram/root.zig` 导出 `mermaid` 和 `layout`。宿主提取 Markdown 围栏正文、测量文字、绘制和处理原文回退；模块仅解析文本并计算几何，不创建界面或执行图中内容。见[流程图契约](INTERFACE_CONTRACTS.md#10-被动-mermaid-流程图)。

## 3. 组合根

`build.zig` 和应用入口是组合根，负责选择 target、optimize、transport、平台库和具体实现。zig-kit 模块不自动读取应用配置、不寻找兄弟仓库、不创建全局单例。

本地开发可使用 `../zig-kit` 相对路径。打包脚本只能准备或更新 checkout，不得覆盖 dirty 工作树。CI 必须明确 checkout 来源和实际 commit；未来切换发布包时，必须同步更新 `build.zig.zon` 与 hash。

## 4. 共享笔记边界

`src/note/` 是规划中的职责目录，`zig_kit_note` 是将来供应用导入的公共构建 module。首轮只覆盖两款应用共同的「打开 → 编辑 → 撤销 → 保存」用例中的文档操作，不预建全部解析、搜索或工作区文件。文档内部可以按职责拆成多个实现文件；构建对外仍只导出最小入口。

核心不绘制页面、不保存应用偏好、不做文件 IO，也不持有 `zig-ink`/`zig-desk` 状态。文件树交互、保存冲突、会话、恢复、监听与系统回收站默认由应用及平台适配负责；两端验证有共同语义之后，才提取对应纯规则或窄平台能力。

## 5. 所有权和生命周期

每个公共函数必须明确 allocator、借用/拥有 slice、释放函数、失败输出、线程和阻塞语义。共享可变状态有唯一 owner；后台 worker 只能返回事实，不能直接改变 UI 或应用状态。销毁顺序必须先停止生产者，再关闭订阅/IO，最后释放被借用对象。

## 6. 版本与第三方

- Zig 版本按仓库规范固定为 0.17.1；所有仓库的 NanoUI 版本必须一致。
- C 依赖（curl/c-ares 等）是构建产物，不是 Zig 包内容，禁止引用下载包内部的 `.zig-cache`。
- 新第三方依赖必须说明许可证、版本、平台、缓存和移除方案。
- 不修改 `third_party` 或 NanoUI 上游源码解决应用问题；在 zig-kit/platform 或应用适配层解决。
