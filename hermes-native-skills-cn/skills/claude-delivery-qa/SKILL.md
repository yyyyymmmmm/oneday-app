---
name: 文件制作与交付
description: 创建、读取、编辑、转换与检查 Word、Markdown、PDF、PowerPoint、Excel 和 CSV/TSV 文件，按需交付 有天 附件。支持文档排版、PDF 合并拆分与填表、幻灯片制作、表格清洗和公式核对。
---

# 文件制作与交付

先区分读取、修改和交付。只问文件内容时直接回答，只要检查时报告问题和位置。用户要成品时再制作并交付，普通聊天无需生成文件。

## 按任务选择资料

先看本次会话能用的技能和工具。Office 文件可复用 Hermes 的 `microsoft-office`，PDF 可复用 `pdf`。仅在确有帮助且已提供时调用。缺少原生技能时使用已有文件工具或本地库，不自动安装依赖，不把材料上传到外部转换服务。按需读取下表中的相对路径，无需加载全套资料。

| 任务 | 参考 |
|---|---|
| Word、DOCX、DOTX | [新建与排版](references/word.md) · [修改、修订和批注](references/word-editing.md) |
| Markdown、README、纪要 | [写作和格式检查](references/markdown.md) |
| PDF | [制作与导出](references/pdf.md) · [阅读、重组和填表](references/pdf-existing.md) · [印刷版式](references/pdf-layout.md) |
| PPTX、课件、汇报 | [演示文稿](references/presentation.md) · [配图](references/images.md) |
| XLSX、XLSM、CSV、TSV | [清洗、公式与重算](references/spreadsheet.md) · [版式与财务模型](references/layout-finance.md) |
| 多格式共用 | [文案和来源](references/structure.md) · [图表](references/charts.md) |

## 制作和验收

1. 按用户指定的格式、模板、语言和内容处理。编辑已有文件先留原件，在副本上改动。把脚本、转换中间件和预览图与成品分开，避免重名覆盖。保留可供下次修订的源稿时遵守当前工作区的文件保留要求。
2. **重新打开最终文件**，查格式、章节、页数或记录数、关键数据和用户指定的改动。检查乱码、截断、断链和误留的占位内容。HTML 还要检查编码、资源和链接，条件允许时在目标视口预览。发现实际错误先修复再检查。
3. **检查用户将看到的效果**。分页文件有预览能力时逐页查看最终版本，检查裁切、空白页、重叠、缺字和缺图。可用时用 LibreOffice 在独立目录把 Office 副本转成 PDF，再用已有 PDF 渲染器看图。无预览时改查文本和结构，说明未做视觉检查。没有实际重算、预览或核对的内容不得宣称已验证。
4. 无法生成目标格式时，说明具体限制，可提供有用的文本、页纲、HTML 源稿或数据摘录并标明实际格式。不得改扩展名充当转换，损坏文件不作为成品交付。

## 在当前聊天交付

只发送用户要的成品。在 有天 中按实际开放的工具选择方式。

- 有 `oneday_deliver_file` 时，将已检查的成品路径传给 `path`。核实返回 `delivered=true`、`sha256` 和 `file_name`。成功代表已登记到文件库，避免重复登记触发多次通知。
- 若上一步成功且有 `oneday_post_card`，为每个成品传入独立的非空 `id`、`kind="file"`，用返回的 `sha256` 填 `data.delivery_id`，用 `file_name` 填 `data.name`。收到 `fence` 后在回复中另起一段原样放入一次。缺少真实返回值时不要自行拼卡片。
- 工具不可用或失败时，优先使用当前会话确实支持的附件或下载方式。已登记但无法生成卡片时只说明文件库中的文件名。没有可用交付通道时说明文件尚未发送，并提供可复制的内容或摘要。服务器路径、内部票据和自造链接不能代替附件。

回复简要说明结果和影响使用的限制。按需给出页数、记录数或公式核对情况，无需逐条复述操作过程。
