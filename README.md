# LitDesk 2.0

以 EndNote 文献库为基础的文献工作台。2.0 是技术重写版（Flutter），第一轮的重点是把几篇文献放在一起横向对比。

LitDesk 只读打开 EndNote 的 `.enl`，不修改 EndNote 里的任何内容；和 LitDesk 1.0 互不影响，可以同时装着用。

## 下载

到 [Releases](../../releases) 下载最新构建：

- `LitDesk-Setup-2.0.0.exe`：安装版，装在当前用户目录，不需要管理员权限。
- `LitDesk-2.0.0-portable.zip`：免安装版，解压后双击 `LitDesk.exe`，数据保存在同一文件夹的 `data` 里。

## 第一次使用

1. 打开后选择 EndNote 文献库（默认会找 `D:\desktop\PaperRead\DailyRead.enl`）。
2. 第一次同步读题录、md 要点、Notes 和 PDF 正文，建立检索索引。之后每次启动只处理有变化的文献。
3. 设置里可以改 ReadNum 所在字段（默认 Custom 3）、附件文件夹、PDF 正文提取方式。

## 横向对比

在文献库或检索结果里勾选文献放进对比篮，到“对比”页选一个栏目模板新建。一个对比有六个视图：

| 视图 | 做什么 |
|---|---|
| 对比表 | 文献为行、栏目为列（可转置）。每格自动从 md 要点、摘要、Notes、PDF 正文里摘录，点格子看依据并跳回原文；可以手改，改过的格子不会被覆盖。 |
| 并排阅读 | 同一节（研究问题、数据和方法、结论、不足……）几篇并排读，可加高亮词。 |
| 术语异同 | 按术语表找出几篇共有、部分共有和独有的概念，同义词和缩写算同一个。 |
| 指标与数值 | 研究时段、分辨率、NSE/KGE/CC/RMSE/Bias、趋势等数字并排，时段甘特图和各指标小图。 |
| 原话对照 | 输入一个词，按文献列出含这个词的原句，可发到 HydroSpeak 句子本。 |
| 异同归纳 | 大模型归纳一致、分歧、各自独有和共同不足。每条都必须引用原文片段，回来后逐条核对，引用不存在、漏引某篇、摘录在原文里找不到的都会标出来。 |

大模型补全对比表时同样要求每格给出原文摘录并核对。每次批量改动前自动保存一份快照，可以在“修改记录”里恢复。对比可以导出 Excel 和 Markdown，或发到 ResearchNote。

## 大模型

设置里按顺序启用服务商（DeepSeek、通义、智谱、Kimi、豆包、OpenAI、Claude、Gemini、本机 Ollama 等），前一家出错自动换下一家。API Key 存在系统的凭据保护里，不写进设置文件。也可以粘贴 ResearchNote 连接码，一次导入大模型设置。

文献详情里勾选“不发送给 API”的文献，不会出现在任何发给大模型的内容里。

## 和 ResearchNote、HydroSpeak、ReviewMe 联动

几个软件通过同一个本机文件夹（默认 `文档\LinkHub`）交换数据，并用 `litdesk://`、`researchnote://`、`hydrospeak://`、`reviewme://` 链接互相打开：

- LitDesk 写出文献目录、对比结论和每天的阅读活动（ReviewMe 复盘时汇总）。
- ResearchNote 的组会讨论记录自动出现在文献详情和对比表的“组会讨论”一栏。
- 对比结论可以发到 ResearchNote，原句可以发到 HydroSpeak 句子本，读到的东西可以记入 ReviewMe 当天的复盘。

接口见 [docs/LINKAGE.md](docs/LINKAGE.md)。

## 从 1.0 迁移

先同步一次文献库，再到 设置 → 导入 LitDesk 1.0 的数据。会导入文献组、文献矩阵（变成对比）、摘要译文和“不发送给 API”标记。1.0 的数据只读不改，可以重复导入。

## 数据保存在哪里

- 安装版：`%APPDATA%\longjs\LitDesk`
- 免安装版：`LitDesk.exe` 旁边的 `data` 文件夹（有 `portable.txt` 时）
- 开发和测试：环境变量 `LITDESK2_HOME` 指定的文件夹

## 开发

```bash
cd app
flutter pub get
flutter analyze
flutter test

# 生成演示文献库和两个对比，然后用它启动
LITDESK_DEMO=/tmp/litdesk_demo flutter test tool/demo/make_demo_test.dart
LITDESK2_HOME=/tmp/litdesk_demo/home flutter run -d linux

# 打包后的自检（CI 在 Windows 上跑）
LitDesk.exe --smoke-test=smoke.txt
```

Flutter 3.50.1。推送到 main 后 GitHub Actions 测试、编译 Windows 安装版和免安装版并发布到 Releases 的 latest。
