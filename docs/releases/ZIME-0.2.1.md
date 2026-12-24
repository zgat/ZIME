# 1 ZIME 0.2.1

2026-12-24，构建号 40。适用于 Apple Silicon 和 macOS 13 及以上版本的开发预览。

**要获得新词库，请安装完整 ZIP 或 PKG。** 只安装 Core 会沿用原来的词库。

## 1.1 词库更新

- [万象 Base 升至 v18.4.2](https://github.com/amzxyz/rime-wanxiang/compare/v18.4.1...v18.4.2)，更新基础词、地名、人名和多音词读音。新增地名「左则沟」和人名「程大位」，补充「炸出」的 `zhá chū` 读音。
- 「张一元」「柳宗理」等 17 个词现在由基础词库提供，沿用新版词频，避免与旧姓名表重复。
- 继续使用 librime 1.19.0 和 0.2.0 的简体 LTS 模型。快捷键与输入方式不变。

## 1.2 下载与升级

| 安装包 | 适用情况 |
| --- | --- |
| [完整 ZIP](https://github.com/zgat/ZIME/releases/download/v0.2.1/ZIME-0.2.1-arm64.zip) | 首次安装或更新词库。解压后运行 `./install-zime` |
| [完整 PKG](https://github.com/zgat/ZIME/releases/download/v0.2.1/ZIME-0.2.1-arm64.pkg) | 通过 macOS 安装器安装相同的完整内容 |
| [Core ZIP](https://github.com/zgat/ZIME/releases/download/v0.2.1/ZIME-0.2.1-arm64-core.zip) | 已有 0.1.17 或更新版本的完整数据，只更新程序和随附释义 |

升级前请完成当前输入并关闭 ZIME 设置。无需卸载旧版，安装器会保留设置、自定义词和学习记录，并创建回滚备份。完整包已包含模型，无需单独下载 `.gram` 文件。详见[安装说明](https://github.com/zgat/ZIME/blob/v0.2.1/docs/ZIME-INSTALL.md)。

## 1.3 验证与限制

在 macOS 27.3 上通过完整自动化回归和 7 项额外原生输入测试。在相同的引擎和 LTS 模型下，用空白学习库、全拼、每页 5 个候选对比 0.2.0 和 0.2.1。259 组常用输入的首选一致，5 组的后续候选有变化。另测 33 组词库相关输入，其中 4 组首选有变化，例如 `zuozegou` 的首选为「左则沟」。实际排序会受个人学习记录影响。

App 使用 Ad-hoc 签名，PKG 未签名，均未经 Apple 公证。其他 macOS 版本、跨应用输入、双屏截图、完整设置点击流程和真实在线翻译仍需人工验收。

源码采用 GPL-3.0-or-later，CC-CEDICT 及其索引采用 CC-BY-SA-4.0，万象词库与模型采用 CC-BY-4.0。完整归属见安装包内许可证。
