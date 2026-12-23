# 1 ZIME 0.1.29

2026-12-23，构建号 38。适用于 Apple Silicon、macOS 13 及以上版本的开发预览。

## 1.1 更新

- [万象 Base](https://github.com/amzxyz/rime-wanxiang/releases/tag/v18.4.1) 升至 v18.4.1，更新扩展词表、[简体 LTS 模型](https://github.com/amzxyz/rime-wanxiang-data/releases/tag/LTS)和 [CC-CEDICT 本地释义](https://www.mdbg.net/chinese/dictionary?page=cedict)。模型和释义采用 12 月 22 日快照，部分候选顺序会变化。
- 开启增强学习后，分段选出“雲杉”和“碼”，切回简体也能找到“云杉码”。输入英文 `i` 时仍可选择代词 `I`，`if` 和 `in` 等补全会参考上文排序。
- 修复设置或数据重载后首键可能丢失的问题。导入短语时保留已有触发码的大小写，以 `#` 开头的短语也能保存和读回。
- 从 0.1.26 升级还可获得原生 Option 重音组合输入、迁移后的诗词等七类扩展词表和低频姓名补充。中文输入方案仍为全拼。

## 1.2 下载与升级

| 安装包 | 适用情况 |
| --- | --- |
| [完整 ZIP](https://github.com/zgat/ZIME/releases/download/v0.1.29/ZIME-0.1.29-arm64.zip) | 首次安装或更新全部程序、词库和模型 |
| [完整 PKG](https://github.com/zgat/ZIME/releases/download/v0.1.29/ZIME-0.1.29-arm64.pkg) | 通过 macOS 安装器安装相同的完整内容 |
| [Core ZIP](https://github.com/zgat/ZIME/releases/download/v0.1.29/ZIME-0.1.29-arm64-core.zip) | 已有 0.1.17 或更新的兼容完整数据，只更新程序和随附释义，沿用现有语言词库及模型 |

无需先卸载。保存正在输入的内容，关闭 ZIME 设置后按[安装说明](https://github.com/zgat/ZIME/blob/v0.1.29/docs/ZIME-INSTALL.md)升级。安装会保留个人设置、自定义词与学习数据，并创建回滚备份。完整包已包含模型，无需单独下载 `.gram` 文件。

## 1.3 验证与限制

在 macOS 27.3 和 Xcode 27.2 下通过完整 Release 自动回归，覆盖八套布局的 1,776 项候选测试、4,096 次会话循环、简繁学习、英文排序、短语导入与回滚、安装事务和指定 Swift 模块的覆盖率检查。

使用同一引擎和独立空白用户目录，对照 0.1.28 与本版的词库及模型。15 组姓名、读音和诗词样例的前五项一致，其他输入的排序仍可能变化。

引擎沿用 librime 1.17.0，移植了[多层候选解析修复](https://github.com/rime/librime/pull/1276)，用于正确识别学词时的原始词条。仅适配 [Linnet 0.1.35](https://github.com/Ares-X/Linnet/releases/tag/v0.1.35) 中与 ZIME 相关的输入和设置改进。

App 使用 Ad-hoc 签名，PKG 未签名，两者均未经过 Apple 公证。自动更新未开启。真实在线翻译、双屏截图、不同应用下的输入体验及通用与翻译设置同时应用的组合流程仍需人工验收。

源码采用 GPL-3.0-or-later，CC-CEDICT 及其索引采用 CC-BY-SA-4.0，万象词库与模型采用 CC-BY-4.0。完整归属见安装包内许可证。
