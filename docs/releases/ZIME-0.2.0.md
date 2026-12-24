# 1 ZIME 0.2.0

2026-12-24，构建号 39。适用于 Apple Silicon 和 macOS 13 及以上版本的开发预览。

## 1.1 更新

- 输入引擎升级至 [librime 1.19.0](https://github.com/rime/librime/releases/tag/1.19.0)。首次启用时自动重建旧版拼音索引，可能比平时稍慢。原有个人词库和学习记录继续可用。
- 分段选词后轻按 Shift 切换中英文，保留已选文字、未完成的输入和光标位置。中英混输按实际输入学习整条候选，避免把英文片段当作拼音处理。
- 完整包更新 OpenCC 简繁转换表。万象 Base 仍为 v18.4.1，沿用 0.1.29 的简体 LTS 模型。

## 1.2 下载与升级

| 安装包 | 适用情况 |
| --- | --- |
| [完整 ZIP](https://github.com/zgat/ZIME/releases/download/v0.2.0/ZIME-0.2.0-arm64.zip) | 推荐首次安装或升级全部数据。解压后运行 `./install-zime` |
| [完整 PKG](https://github.com/zgat/ZIME/releases/download/v0.2.0/ZIME-0.2.0-arm64.pkg) | 使用 macOS 安装器安装相同的完整内容 |
| [Core ZIP](https://github.com/zgat/ZIME/releases/download/v0.2.0/ZIME-0.2.0-arm64-core.zip) | 已安装 0.1.17 或更新版本的完整数据，只更新程序和随附释义，保留原有词库、模型和转换表 |

无需先卸载。请先完成当前输入，关闭 ZIME 设置，再按[安装说明](https://github.com/zgat/ZIME/blob/v0.2.0/docs/ZIME-INSTALL.md)升级。安装器会保留设置、自定义词和学习记录，创建回滚备份。完整包已包含模型，无需单独下载 `.gram` 文件。

## 1.3 验证与限制

在 macOS 27.3 上通过完整自动化回归，覆盖 1,776 条候选用例、4,255 个大小写变体和 4,096 轮会话压力测试。使用同一模型和空白学习库对比 259 组输入，首选均与 0.1.29 一致，20 组的后续候选有变化。已在本机验证 Core 更新、完整包安装和 12 种 OpenCC 转换。

App 使用 Ad-hoc 签名，PKG 未签名，均未经 Apple 公证。其他 macOS 版本、跨应用输入、双屏截图、完整设置点击流程及真实在线翻译仍需人工验收。

源码采用 GPL-3.0-or-later，CC-CEDICT 及其索引采用 CC-BY-SA-4.0，万象词库与模型采用 CC-BY-4.0。完整归属见安装包内许可证。
