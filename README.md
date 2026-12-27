# LitDesk 2.1

以 EndNote 文献库为基础的文献工作台（Flutter 重写版）。重点是把几篇文献放在一起横向对比，同时管阅读计划、作者和阅读统计、从论文里挑生词，并和 ResearchNote、HydroSpeak、ReviewMe 联动。

LitDesk 只读打开 EndNote 的 `.enl`，不修改 EndNote 里的任何内容；和 LitDesk 1.0 互不影响，可以同时装着用。2.x 不导入 1.0 的数据，所有内容都从 EndNote 文献库重新整理。

## 下载

到 [Releases](../../releases) 下载最新构建：

- `LitDesk-Setup-2.1.1.exe`：安装版，装在当前用户目录，不需要管理员权限。
- `LitDesk-2.1.1-portable.zip`：免安装版，解压后双击 `LitDesk.exe`，数据保存在同一文件夹的 `data` 里。

## 第一次使用

1. 打开后选择 EndNote 文献库（默认会找 `D:\desktop\PaperRead\DailyRead.enl`）。
2. 第一次同步读题录、md 要点、Notes 和 PDF 正文，建立检索索引，并识别每篇的通讯作者。之后每次启动只处理有变化的文献。
3. 设置里可以改 ReadNum 所在字段（默认 Custom 3）、附件文件夹、PDF 正文提取方式。
4. Windows 上第一次启动会在后台下载本地模型（见下文“大模型和本地模型”），可以在设置里暂停或关掉。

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

大模型补全对比表时同样要求每格给出原文摘录并核对。每次批量改动前自动保存一份快照，可以在“修改记录”里恢复。对比可以导出 Excel 和 Markdown，发到 ResearchNote，生成生词表，或者整组加入阅读计划。

## 阅读计划

“计划”页是一块看板：待读、在读、已读、搁置四列，拖动卡片改状态和顺序。

- 可以建多个清单（比如“开题要读”“组会前读”），每项有优先级、截止日期和备注；过了截止日期的在导航栏上显示数字。
- 从文献详情、对比、文献组或对比篮加入，也可以在计划页里按标题、作者、期刊挑。
- EndNote 里给了 ReadNum 的文献，同步后自动移到“已读”。
- 一项或几项可以发给 ReviewMe 成为今天、本周或本月的待办，并归到 ReviewMe 的某个目标下；左边同时显示 ReviewMe 的本周计划、目标进度和习惯打卡。

## 统计

“统计”页有三块：

- **阅读看板**：文献总数、已读和未读、今年读完多少、近 6 个月的阅读节奏；每月读完和每月加入的柱状图（点柱子看那个月读了哪些），发表年份分布，读得最多的期刊和标签，研究主题随时间的变化。
- **作者**：第一作者、通讯作者、全部作者的排行，可只看已读文献，导出 Excel（第一作者、通讯作者、全部作者、每篇的通讯作者四张表）。同一个人的不同写法（缩写、拼音连写、大小写）按姓名归并；拿不准的放进“同名待确认”，你选合并或“都不是同一人”，决定可以撤销。
- **数据与方法**：数据集、模型、方法、指标这几类术语各被多少篇用到，两类之间的搭配（比如哪些数据配哪些模型），点一行直接检索。

通讯作者依次从 EndNote 作者地址、md 要点、PDF 首尾页识别，结果标明依据；识别错了在文献详情里点“指定”改，人工指定的不会被下次同步覆盖。

## 生词表

在文献详情点“生词表”，或者在对比、文献组、对比篮里生成。LitDesk 从 PDF 正文（没有 PDF 时用摘要和 md 要点）里挑出：

- 水文气象等领域的专业术语，包括多词术语（如 eddy covariance、Tibetan Plateau）；
- 按词频和考试词表判断的难词，难度分三档；
- 跳过 HydroSpeak 里已经标为认识的词，标出正在学的词。

每个词带中文释义、美式音标、出现次数和原文例句（尽量挑完整的句子，不用混进标题、作者列表的那句）。勾掉不要的词后点“发给 HydroSpeak”：电脑版 HydroSpeak 或 HydroSpeak Hub 导入成一本单词本，再随 HydroSpeak 的同步到手机上学。同一张表重发会更新同一本单词本，不会重复。也可以导出 Excel 或 CSV（Anki 等可导入）。

## 大模型和本地模型

设置里按顺序启用服务商（DeepSeek、通义、智谱、Kimi、豆包、OpenAI、Claude、Gemini、本机 Ollama 等），前一家出错自动换下一家。API Key 存在系统的凭据保护里，不写进设置文件。也可以粘贴 ResearchNote 连接码，一次导入大模型设置。

联网的大模型都没填、连不上或出错时，用本机的本地模型兜底，对比归纳、补全对比表、翻译都能用，文献内容不出本机：

- 默认 Qwen3.5-4B（Q4_K_M，约 2.7 GB，运行时占 4 GB 左右内存）；内存小于 8 GB 的电脑可以换成 Qwen3.5-2B（约 1.3 GB）。
- Windows 上第一次启动自动在后台下载，先走国内镜像 hf-mirror.com，不通再换 Hugging Face；断了下次接着下，下载完会检查文件。设置里可以暂停、换模型、删除，或者关掉自动下载。
- 由 llama.cpp 运行，有显卡时自动用显卡（Vulkan），出问题退回 CPU；闲置 10 分钟自动释放内存。

文献详情里勾选“不发送给 API”的文献，不会出现在任何发给大模型的内容里（本地模型也一样跳过）。

## 和 ResearchNote、HydroSpeak、ReviewMe 联动

几个软件通过同一个本机文件夹（默认 `文档\LinkHub`）交换数据，并用 `litdesk://`、`researchnote://`、`hydrospeak://`、`reviewme://` 链接互相打开：

- LitDesk 写出文献目录、对比结论和每天的阅读活动（ReviewMe 复盘时汇总）。
- ResearchNote：组会讨论记录自动出现在文献详情和对比表的“组会讨论”一栏；对比结论可以发过去；读文献时想到的问题可以记成“要问的问题”，进 ResearchNote 的待问，下次和那个人开会时带出来。
- HydroSpeak：原句发到句子本，生词表发到单词本（电脑和手机都能学）；挑生词时参考 HydroSpeak 里认识和在学的词。
- ReviewMe：读到的东西记入当天复盘，阅读计划发成待办，计划页显示 ReviewMe 的本周计划和目标。

LitDesk 自己的链接：`litdesk://paper?doi=…&enl=…`（文献）、`litdesk://compare?id=…`（对比）、`litdesk://search?q=…`（检索）、`litdesk://plan`（阅读计划）、`litdesk://stats?tab=reading|authors|terms`（统计）、`litdesk://words?list=…`（生词表）、`litdesk://settings`（设置）。

接口见 [docs/LINKAGE.md](docs/LINKAGE.md)。

## 数据保存在哪里

- 安装版：`%APPDATA%\longjs\LitDesk`（本地模型在其中的 `models` 文件夹）
- 免安装版：`LitDesk.exe` 旁边的 `data` 文件夹（有 `portable.txt` 时）
- 开发和测试：环境变量 `LITDESK2_HOME` 指定的文件夹

## 开发

```bash
cd app
flutter pub get
flutter analyze
flutter test

# 生成演示文献库（含对比、阅读计划、生词表、ReviewMe 本周计划），然后用它启动
LITDESK_DEMO=/tmp/litdesk_demo flutter test tool/demo/make_demo_test.dart
LITDESK2_HOME=/tmp/litdesk_demo/home flutter run -d linux

# 打包后的自检（CI 在 Windows 上跑）
LitDesk.exe --smoke-test=smoke.txt
# 本地模型实测：下载模型（已有就跳过），用 llama.cpp 跑一次 JSON 输出和一次普通输出
LitDesk.exe --model-test=model.txt --model=qwen3.5-2b-q4km --model-dir=D:\models --mirror=https://huggingface.co
```

Flutter 3.50.1。推送到 main 后 GitHub Actions 测试、编译 Windows 安装版和免安装版（含冒烟测试和本地模型实测），并发布到 Releases 的 latest。

## 第三方资源

- 生词表的英汉词典来自 [ECDICT](https://github.com/skywind3000/ECDICT)（MIT 许可），音标来自 [CMUdict](https://github.com/cmusphinx/cmudict)（BSD 许可），词典文件、术语表和挑词规则沿用 [HydroSpeak](https://github.com/longjs404/hydrospeak) 的整理。
- 本地模型用 [llama.cpp](https://github.com/ggml-org/llama.cpp)（MIT 许可，经 [llamadart](https://pub.dev/packages/llamadart)）运行；Qwen3.5 模型（Apache-2.0 许可）在使用时从 Hugging Face 下载，不随安装包分发。
- PDF 文字提取用 [pdfium](https://pdfium.googlesource.com/pdfium/)（经 [pdfrx](https://pub.dev/packages/pdfrx)）。
