# zig-kit Agent Rules

开始编码前阅读：

- `../docs/ZIG-REPOSITORY-GOVERNANCE.md`
- `docs/ARCHITECTURE.md`
- `docs/CODING_STANDARDS.md`
- `docs/INTERFACE_CONTRACTS.md`
- `../docs/05-Zig工程规范.md`

## 本仓库定位

zig-kit 是共享能力层，不是应用。禁止导入 zig-ink、zig-desk 或未来 app；共享笔记核心放 `src/note`，应用页面留在消费者仓库。

## 工具与验证

- Zig 0.17.1；源码编辑使用项目编辑工具，构建和测试按当前 shell 语法执行。
- 运行 `zig fmt --check`、定向 `zig build test` 和目标构建；涉及 NanoUI、UIA、IME、DPI 或窗口生命周期时记录实窗验证。
- 不修改 `zig-pkg` 或 NanoUI 上游源码解决应用问题。
- C 依赖缓存属于构建产物，不提交、不放进包依赖；脚本必须保留许可证和缓存边界。
