<p align="center">
  <img src="Resources/Fangxia.png" width="112" height="112" alt="方匣应用图标">
</p>

# 方匣 · Mac 工具箱

方匣把系统监控、散热控制和日常工具放进一个 macOS 原生窗口。用 **⌘1** 回看刚才卡顿时的系统负载，用 **⌘3** 搜索应用，用 **⌘9** 在标签页之间整理文件。

使用 SwiftUI 和 AppKit 构建。运行目标为 macOS 14 及以上，推荐 Apple 芯片 Mac。**手动调速仅对机型标识 `Mac16,7` 开放**，其他机型的可用读数取决于硬件和系统支持。

[下载发布版](https://github.com/a110q/mac-tools/releases) · [从源码构建](#从源码构建) · [版本记录与详细操作](docs/版本与验证.md) · [设计说明](DESIGN.md) · [反馈问题](https://github.com/a110q/mac-tools/issues)

在 Releases 的 **Assets** 中选择应用 ZIP，而不是 `Source code`。请先对照该版本说明核对芯片架构、签名状态和 SHA-256 校验值。若 macOS 无法验证开发者，建议从源码构建，不要关闭系统安全保护。

## 可以做什么

| 入口 | 用法 |
| --- | --- |
| 系统概览 · ⌘1 | 查看 CPU、内存、磁盘和网络趋势。切换最近 60 秒或 5 分钟，点击曲线固定同一时刻的各项读数。 |
| 风扇控制 · ⌘2 | 查看温度和转速。支持的机型可选择限时散热档位或自定义转速，随时恢复系统自动。 |
| 启动台 · ⌘3 / 最近打开 · ⌘4 | 按名称、拼音或首字母搜索，横滑翻页，按分类浏览。右键可查看信息、定位应用或预览卸载清单。 |
| 日历 · ⌘5 / 专注计时 · ⌘6 | 查看日期、节日和节气，安排专注与休息时段。 |
| 锁定屏幕 · ⌘7 / 屏幕清洁 · ⌘8 | 进入确认页后再执行。清洁模式只是短时黑色遮罩，不会锁定键盘或保护登录会话。 |
| 文件管理 · ⌘9 | 用多标签、分栏和快速访问浏览文件，支持压缩与解压。 |
| 路由助手 · ⌘0 | 管理临时 IPv4 路由、检查网络并查看操作记录。保存路线不会自动启用。 |

**想排查偶发卡顿？** 让系统概览保持可见，卡顿后先看内存压力是否升高、是否持续换出，再对照 CPU 使用率、1 分钟负载和热状态。各列峰值不一定同时出现；悬停可查看峰值时间。采样记录仅在内存中保留最近 5 分钟，切页、隐藏或完全遮住窗口时暂停采样。

## 从源码构建

使用带 Swift 6 和 macOS 26 或更新 SDK 的 Xcode 或 Command Line Tools。构建需要新版 SDK 才能编译玻璃效果相关代码；旧版系统运行时使用兼容材质。内附的 7-Zip 引擎为 **arm64** 版本。

```sh
git clone https://github.com/a110q/mac-tools.git
cd mac-tools
chmod +x script/build_and_run.sh script/test.sh
./script/build_and_run.sh --build
```

`--build` 只构建和本机签名，不启动应用。脚本最后一行会打印 `dist/<版本号>/方匣.app` 的实际路径。在访达打开这份应用即可。若已有旧版运行，请先恢复风扇为「系统自动」，等待文件任务和计时结束后退出旧版。无需以管理员身份构建。

## 权限与安全边界

- **监控和调速**：系统概览只读，不需要管理员权限。首次手动调速由 macOS 请求授权。调速依赖非公开的 AppleSMC 接口，系统更新可能影响兼容性。手动模式下 CPU 最高温度达到 85 °C 时请求全速，降至 80 °C 或以下时恢复原档位。按 **⇧⌘0** 可提前交还系统控制。
- **应用卸载**：确认前可逐项检查关联文件。设置和本地数据默认保留，必要时由访达请求授权。方匣不会清空废纸篓；驱动、系统服务和共享组件请使用厂商提供的卸载器处理。
- **文件和网络**：文件管理操作的是实际文件。手动开启或关闭路由会改变系统网络路径，可能需要管理员授权。与独立版路由助手共用配置时，请勿同时编辑。

## 开发与验证

在仓库根目录运行以下测试，检查监控采样、翻页和手势行为：

```sh
./script/test.sh --no-parallel --filter 'SystemMonitorTests|scrollOverHostedGrid|glideFollowsReleaseAndRetouch'
```

窗口测试需要登录 macOS 图形会话。更多按需启用的实机采样、界面和权限测试见[验证说明](docs/版本与验证.md#构建和验证)。提交问题时请附上系统版本、方匣版本和复现步骤，并隐去用户名、本地路径和网络配置。

## 许可证与致谢

方匣自有代码采用 [MIT 许可证](LICENSE)。第三方组件保留各自的许可条款：

- [Liquid Glass](https://github.com/bilalgursen/liquid-glass)：移植了部分配色、弹簧参数和透镜比例。[来源说明](ThirdParty/liquid-glass/PROVENANCE.md) · [MIT 许可](ThirdParty/liquid-glass/LICENSE.txt)
- [7-Zip](https://www.7-zip.org/)：随附命令行引擎与对应源码包。[来源说明](ThirdParty/7zip/PROVENANCE.md) · [LGPL、BSD 与 unRAR 条款](ThirdParty/7zip/License.txt)
