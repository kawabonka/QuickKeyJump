## QuickKeyJump v4.8.0

### 新增：反转鼠标滚轮方向

- 在「偏好设置」中新增 **反转鼠标滚轮方向** 开关（默认关闭）。
- 仅反转外接鼠标的离散滚轮事件（`scrollWheelEventIsContinuous == 0`），触控板、妙控鼠标及平滑滚动的连续事件不受影响，无需更改系统「自然滚动」设置。
- 使用独立后台线程的 `CGEventTap` 改写六个滚轮 delta 字段（`axis1/axis2`、`pointAxis1/pointAxis2`、`fixedAxis1/fixedAxis2`），包含 `Int64.min` 溢出保护。
- 开关关闭或应用退出时立即销毁监听线程，零额外开销；内置 60 秒内最多自动恢复 3 次的熔断保护。
- 未授予「辅助功能」权限或触发熔断时，在偏好设置中给出提示。
- 本功能决策逻辑与事件监听架构参考自 [moonbai-studio/tungsten-edge](https://github.com/moonbai-studio/tungsten-edge)。

### 自动化构建与测试

- 新增 `tests/ScrollReverserDecisionTests.swift`，覆盖离散/连续事件过滤、六字段取反、零值保持、`Int64.min` 防溢出及熔断恢复策略。
- 新增 GitHub Actions `macos-latest` 发布工作流（`.github/workflows/release.yml`），在推送 `v*` 标签时自动编译、签名、运行测试、打包并校验 `QuickKeyJump.dmg` 与 `.sha256`，自动发布 GitHub Release。

### 安装

- 下载 `QuickKeyJump.dmg`，退出旧版后将 `QuickKeyJump.app` 拖入 `Applications` 替换，再启动新版。
- 使用 ad-hoc 本地签名，未做 Apple 公证。
- 文件选择框跳转与鼠标滚轮反转需要「辅助功能」权限；Finder 原有跳转可能需要「自动化」权限。

[完整变更：v4.7.1…v4.8.0](https://github.com/kawabonka/QuickKeyJump/compare/v4.7.1...v4.8.0)
