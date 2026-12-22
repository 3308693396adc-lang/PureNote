"""Create real DOCX fixtures for the Recording codec. Does not touch the requirements document."""

import base64
import io
import zipfile
from pathlib import Path

from docx import Document
from docx.shared import Inches, Pt

root = Path(__file__).resolve().parent
png = base64.b64decode(
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
)

doc = Document()
style = doc.styles["Normal"]
style.font.name = "微软雅黑"
style.font.size = Pt(12)
doc.add_heading("护理记录", level=1)
paragraph = doc.add_paragraph()
run = paragraph.add_run("血压 ")
run.bold = True
run = paragraph.add_run("120/80")
run.italic = True
run = paragraph.add_run(" mmHg")
run.underline = True
doc.add_paragraph("复查血常规", style="List Number")
doc.add_paragraph("记录出入量", style="List Number")
doc.add_paragraph("晨间护理", style="List Bullet")
table = doc.add_table(rows=3, cols=2)
table.style = "Table Grid"
values = [("项目", "结果"), ("血红蛋白", "110"), ("白细胞", "6.2")]
for row, pair in zip(table.rows, values):
    row.cells[0].text = pair[0]
    row.cells[1].text = pair[1]
doc.add_picture(io.BytesIO(png), width=Inches(0.3))
doc.add_paragraph("以上为可编辑范围内的示例。")
simple = root / "simple.docx"
doc.save(simple)

complex_doc = Document()
complex_doc.add_paragraph("这份文档带有文本框，应只读打开。")
complex_doc.save(root / "complex-base.docx")
with zipfile.ZipFile(root / "complex-base.docx") as source, zipfile.ZipFile(root / "complex.docx", "w") as target:
    for item in source.infolist():
        data = source.read(item.filename)
        if item.filename == "word/document.xml":
            text = data.decode("utf-8")
            extra = "<w:p><w:r><w:t>框内文字</w:t></w:r><w:r><mc:AlternateContent><mc:Choice><w:drawing><wp:anchor/></w:drawing></mc:Choice></mc:AlternateContent><w:txbxContent><w:p><w:r><w:t>文本框</w:t></w:r></w:p></w:txbxContent></w:r></w:p>"
            text = text.replace("</w:body>", extra + "</w:body>")
            data = text.encode("utf-8")
        target.writestr(item, data)
(root / "complex-base.docx").unlink()
(root / "corrupt.docx").write_bytes(b"this is not a zip")
(root / "note.md").write_text(
    "---\nid: sample\ntitle: 示例记录\ncreated: 2026-11-02T00:00:00\nupdated: 2026-11-02T00:00:00\nstarred: false\n---\n\n# 示例\n\n1. 第一项\n2. 第二项\n\n- [ ] 待办\n\n| 列 | 值 |\n| --- | --- |\n| 甲 | 乙 |\n",
    encoding="utf-8",
)
print("wrote", simple)
