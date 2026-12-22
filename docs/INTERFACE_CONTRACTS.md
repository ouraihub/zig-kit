# zig-kit 接口契约

## 1. 公共契约规则

公共接口必须记录：输入范围、输出所有权、错误集、线程/阻塞、取消、生命周期和版本兼容。未知字段和未来能力不能被静默当作成功；错误联合失败不产生成功值。有输出参数时，契约须声明失败后保留旧值还是进入安全空状态，以及谁释放此前持有的资源。

应用只使用 zig-kit 的公开 module 和契约，不访问内部字段、NanoUI Context 私有状态、curl handle、SQLite handle 或 Windows handle。

## 2. 设计契约

`zig-kit/src/design/yoru.zig` 是 Yoru 主题的唯一数据源；主题 ID 是稳定存储值，不使用数组下标作为持久化合同。

- `Palette` 返回只读借用，生命周期覆盖 zig-kit 主题常量。
- `Palette.roles()` 返回独立值；应用可覆盖自己的外观 token，但不能修改全局 palette。
- `code_themes.resolve()` 必须为未知/跟随主题提供明确 fallback，不能返回未初始化颜色。
- 新主题必须同时更新 ID、中文/英文名、浅深属性、语义色、代码色和测试。

## 3. 笔记核心契约

`@import("zig_kit_note")` 提供 `Document`、`Identity`、`Target`、`Selection`、`Range`、`position`、`delta` 和行内公式编辑规则。应用分配文档 ID 和打开代次。`Document.init(allocator, identity, source)` 复制输入；调用方必须在释放 allocator 前 `deinit`。`text()` 借用到下次内容变更或销毁；`target()` 返回身份、版本和有方向的选区值。`select` 仅移动选区。`replace(target, range, text, after)` 检查捕获目标并提交，返回新选区，字节不变时返回 `null`；`undo()` 和 `redo()` 无可回放记录时返回 `null`。

- 文本使用 UTF-8；位置使用字节偏移，必须落在 code-point 边界。
- `Document` 是正文、光标、选区、历史和内容 revision 的唯一所有者。消费者通过只读查询和文档操作访问，不直接改内部字段；借用不得跨修改或销毁，异步保存使用有所有权的快照和 revision。
- 成功的 `replace`、`undo`、`redo` 原子更新编辑状态和内容 revision；失败保持正文、光标、选区、历史和 revision 不变。仅移动光标或选择文本不算正文变更。磁盘写入及已保存标记由宿主协调。
- composition 是临时输入状态，不进入正式 source，直到 IME commit。
- 正文上限 16 MiB，范围不能跨半个码点或 CRLF 的中间。无效输入返回 `InvalidUtf8`、`InvalidRange` 或 `DocumentTooLarge`；过期命令返回 `StaleTarget`；分配失败返回 `OutOfMemory`。
- `delta(old, now, selection)` 不分配，结果借用 `now`，用于把已提交的输入快照转换成一次替换。`inline_formula.plan` 返回的文本由调用方使用传入的 allocator 释放。
- 文档操作在调用线程同步执行，不做 IO、不持有 UI、不启动后台任务；由调用方串行访问同一文档。提交前可直接丢弃未执行的意图，无取消句柄。

### NanoUI 笔记编辑组件

`@import("zig_kit_note_editor").Editor` 持有编辑用缓冲区和弹层状态；宿主持有 `Document`，在切换、移动或重新打开文档后按新地址调用 `bind`，再调用组件。`bind(null)` 解除借用，组件不释放正文；宿主应先解除借用或释放组件，再销毁正文。每个打开代次使用不同 `Identity`，切换时由宿主分别保存或重置模式及视图选区。

`before`、`toolbarView`、`draw`、`overlays`、`drawDiagram` 和 `statusInfo` 在拥有文档和 NanoUI 的线程调用。控件由宿主提供画布、主题和弹层顺序；文字变更通过 `Document` 同步提交，失败保留正文。`on_change` 仅在已提交内容变动后同步通知，不保留参数或开启任务；宿主不得在回调中重入编辑器、更换或移动正在借用的文档。显示用搜索区间只借用到一次绘制结束，由宿主在失效前更新。用完调用 `deinit`，不复制处于编辑中的组件。

本地图片选择属于宿主。`takeImageRequest` 取走一次意图，无请求返回 `null`；取消不回填；`acceptImage` 仅接受仍匹配打开代次和内容版本的结果，路径同步复制到输入框，不在编辑器内打开文件或调用文件对话框。

## 4. 文件和工作区契约（规划）

文件服务默认由应用实现。读取、保存、外部冲突、草稿恢复和监听分别定义结果；保存校验 expected digest/revision，外部内容变化不得静默覆盖 dirty draft。文件树路径必须经过边界校验；Windows 回收站和 watcher 属于平台适配，不进入 `note`。只有实际确认两端行为一致后，才提取公共规则，不预建统一工作区接口。

## 5. AI/传输契约

AI request 的受理、执行、完成、失败、取消和超时是不同状态。网络/HTTP 模块不得把“收到响应头”报告为业务成功，不得自动重试产生副作用请求。响应和事件由调用方拥有或通过明确的 dispose 释放；UI 不持有传输句柄。

## 6. UI 组件契约

`design`/`ai_ui` 的控件只接收 roles、快照和意图回调，不持有产品 App 指针。控件回调不得同步执行阻塞 IO；关闭时必须先取消/退订，再释放 Context 借用数据。应用负责把意图映射为自己的 action 和持久化。

## 7. 离屏 UI 测试会话

`zig_kit_testing.Session` 是独立测试 module `zig_kit_testing` 导出的 NanoUI 离屏测试 facade，不属于生产 `zig_kit_design` API。调用方须在自己的 `build.zig` 中显式导入该 module；不需要真实窗口、Python 或系统桌面。

- 调用方拥有应用状态和 `ui.View` 捕获的状态；Session 只拥有一个 NanoUI `ui.Tester`。`init` 原地初始化，调用方必须恰好调用一次 `deinit`；Session 含 Tester 内部 Context 借用，不得复制或按值返回。
- View 在 Session 存活期间必须有效。传入 allocator 负责 Tester 资源；`deinit` 释放 Tester。文本、控件矩形和剪贴板结果只在对应帧/测试生命周期内有效。
- `frame`、`settle`、`resize`、文本查询、无障碍控件查询、鼠标/键盘/文本输入方法只模拟 NanoUI 帧内交互，不创建原生窗口，也不驱动系统输入、真实 IME、Win32 对话框或 OS 剪贴板。
- `ctx` 和 `tester()` 是测试专用逃生口；通过它们使用的字段、数组和 NanoUI 能力遵循底层 Tester 的生命周期，不得在释放后保留借用。
- 产品测试自己持有 App、fixture 和业务断言；Session 不了解宿主模型、不创建业务文档、不决定测试成功。真实窗口行为继续由消费者的 GUI 测试框架负责。

## 7. 版本和兼容

NanoUI 版本升级必须同时检查 zig-kit、zig-ink、zig-desk 的 build.zig.zon 和 API 行为；需要适配时优先在 zig-kit 公开边界完成。公共 module 导出、枚举持久化 ID、错误语义或所有权变化都视为契约变化，必须更新文档、测试和迁移说明。

## 8. 函数表与回调

- 声明每个入口是否必需、接受的状态、错误/结果、副作用，以及缺失可选能力时的行为。Zig 非可选函数指针由类型系统保证非空；可选入口调用前解包。导入 C 函数表时在接入时按 ABI 版本、范围、调用约定与空指针约定校验，不把未经验证的表传给领域层。
- 明确谁创建、拥有、借用和释放函数表、`context` 及回调数据。表和 context 必须活到最后一次访问结束；同步借用不得存入后台任务，异步任务需取得独立所有权或明确延长生命周期。类型擦除只能在明确的适配器边界恢复原类型并满足对齐、可变性和有效期。
- 声明在哪个线程调用、是否阻塞、可否重入、允许调用次数、是否留存参数、取消方式、何时停止投递及何时可释放。注销、请求取消或丢弃过期结果都不证明在途回调已停止访问 `context`。关闭时先停止接收新操作，再按契约等待在途访问结束，或将资源所有权交给仍需访问它的任务；最后由实际所有者释放资源。
- 替换实现复用适用的契约测试，至少覆盖输入、错误/结果、能力缺失、取消及关闭；不能只测转发是否发生。仅在确认对外发布 C ABI 时另行规定布局、调用约定、版本协商和跨库释放方。
- 现有例子：`src/ai/http.zig` 的 `Sink` 是传输回调组，调用者保持数据有效到 `execute` 返回，回调在执行 worker 上运行，返回 `false` 要求中止传输；它不是把网络和 UI 绑在一起的通用 vtable。

## 9. 结构化诊断

现有 `src/support/diagnostics.zig` 提供宿主持有、owner 线程使用的有界轮转本地 JSONL。`Logger` 借用宿主目录和 IO，持有日志文件；调用者在数据目录锁下使用，关闭日志后再释放依赖资源。当前是同步写入，不是供各线程直接调用的异步 sink；启用 panic 记录的宿主须在关闭前解除挂接。不得据此承诺任意崩溃均可落盘。

当前记录字段：`utc`、`level`、`event`、`trace_id`、`span_id`、`parent_span_id`、`status`、`code`、`http_status`、`elapsed_ms`。`utc` 是墙钟毫秒，`elapsed_ms` 是单调耗时；同一 `Operation` 的开始和终态共用关联 ID，`parent_span_id` 当前为 `null`。`Level` 为 `.debug`、`.info`、`.warn`、`.err`，对外 `.err` 编码为 `error`；默认 `.info`。不得把当前字段描述为完整的分层或跨进程追踪，不为缺失的上下文伪造关联。

扩展跨层诊断前，定义 ID、字段类型及容量、父子关联、唯一终态、owner、线程、关闭与丢弃策略；验收须读取真实输出核对并发不串线、失败/取消/超时不互相冒充、日志故障不递归以及合成秘密不落盘。运行时级别调整若引入，只影响未来记录；需注明有效值、来源与持久化结果，被过滤或已轮转的历史不得伪造补回。这些是变更要求，不是当前 API 承诺。

## 10. 被动 Mermaid 流程图

`@import("zig_kit_diagram")` 公开 `mermaid`（图模型与解析）及 `layout`（纯几何）。来源为 zigui 的 `app/autocode/shell/editor/markdown_mermaid.zig`、`markdown_mermaid_parse_text.zig` 和 `markdown_flow_layout.zig`。无需 zigui、NanoUI 或传输模块。独立验证：`zig build -Ddesign=false test-diagram`。

```zig
mermaid.parse(arena: std.mem.Allocator, bytes: []const u8) ?mermaid.Graph
layout.arrange(arena: std.mem.Allocator, graph: mermaid.Graph,
    nodes: []layout.Node, routes: []layout.Route) layout.Error!layout.Size
```

- `bytes` 是不含围栏的完整 UTF-8 正文，最多 32 KiB。支持 `graph` / `flowchart`、`TB`（含 `TD`）、`BT`、`LR`、`RL`、单层分组、分支、回边和自环。上限为 64 个节点、64 个分组、展开后 128 条边；标识符最多 256 字节，原始标签最多 2048 字节。非法输入、超限、不支持的语法（如指令、点击动作、样式）或分配失败均返回 `null`，宿主保留原文，不接收部分图。标签只作纯文本，不解释为 HTML。
- `Graph` 的 `nodes`、`edges`、`groups` 只读，边端点和节点的可选分组按下标引用；前向引用与重复声明保持节点下标。返回值同时借用原文和调用方的 arena，两者在使用期间须保持有效且不变。解析分配统一由调用方在使用结束或失败后重置或释放 arena，无逐项释放接口。
- 宿主按图中顺序提供等长的节点和边缓冲区。输入只读 `Node.box`、`Route.label` 的 `w/h`（单位为点，均在 `(0, 65536]`，无标签用 `.{}`）。成功原地重建节点框、层号、标签框及正交折线，返回画布 `Size`。仅使用 `route.points[0..route.len]`，可复用缓冲区；布局不持有输入，返回前释放临时分配。缓冲区始终归调用方。
- 空图、图规模越界或无效下标返回 `InvalidGraph`，缓冲区长度不符或尺寸非法返回 `InvalidMeasurements`，分配失败返回 `OutOfMemory`。失败不改写两个缓冲区。迁移时用模块的 `Point`、`Rect`（含 `center()`）、`Size` 替代 UI 类型，在宿主转换坐标并显式处理布局错误，不能将失败当作空画布。
- 两个入口均同步、无 IO、无全局状态、无取消或关闭操作。可在任意线程调用；并发使用时由宿主管理 allocator 和可写缓冲区的独占访问。
