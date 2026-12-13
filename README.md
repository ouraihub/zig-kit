# Zig Kit

## Windows 桌面示例打包

安装 Zig 0.17.1 后运行 `scripts\build-app.bat [none|light|full]`。脚本运行库测试、离屏聊天 UI 测试和桌面示例冒烟，发布 `dist\zig-kit-desktop-example.exe` 与 NanoUI 许可证。

| 清理模式 | 打包成功后的操作 |
| --- | --- |
| `light`（默认） | 回收 `.zig-cache\` 中的 Zig 编译缓存目录 |
| `none` | 保留缓存和中间产物 |
| `full` | 额外清理已知的桌面示例中间 EXE 和 PDB |

两档清理均保留 `.zig-cache\curl\` 中供 zig-desk 使用的 libcurl、c-ares 依赖，以及 `dist\` 和验收截图。桌面示例构建使用默认的设计模块，传输测试使用独立入口 `zig build -Dtransport test-transport`。

清理可单独运行 `scripts\clean.bat [none|light|full]`，默认 `full`。CI 可设置 `CI=true` 关闭暂停，或通过 `ZIG_EXE` 指定 Zig 的绝对路径。
