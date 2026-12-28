## QuickKeyJump v4.8.1

### 变更：移除「清理内存」功能

- 移除了菜单栏中的 **清理内存 / Clean Memory** 入口及其实现（`purge` 与用户缓存目录清理）。
- 在 macOS 上手动执行 `purge` 仅清空文件缓存，无法释放活跃应用内存，且可能造成短暂冷加载卡顿；同时直接删除 `~/Library/Caches` 存在影响运行中应用缓存的风险，因此予以移除以保持工具轻量与安全。
- 同步更新中英文 README 中的菜单说明。

### 安装

- 下载 `QuickKeyJump.dmg`，退出旧版后将 `QuickKeyJump.app` 拖入 `Applications` 替换，再启动新版。
- 使用 ad-hoc 本地签名，未做 Apple 公证。
- 文件选择框跳转与鼠标滚轮反转需要「辅助功能」权限；Finder 原有跳转可能需要「自动化」权限。

[完整变更：v4.8.0…v4.8.1](https://github.com/kawabonka/QuickKeyJump/compare/v4.8.0...v4.8.1)
