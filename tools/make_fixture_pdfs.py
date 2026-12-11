"""按 app/test/fixtures/library.json 生成测试用的合成 PDF（虚构内容，不是真实论文）。

用法：python tools/make_fixture_pdfs.py   （需要 pip install pymupdf）
"""
import json
from pathlib import Path

import pymupdf

ROOT = Path(__file__).resolve().parent.parent / "app" / "test" / "fixtures"
lib = json.loads((ROOT / "library.json").read_text(encoding="utf-8"))
out = ROOT / "pdf"
out.mkdir(parents=True, exist_ok=True)
for n, r in enumerate(lib["records"], 1):
    if not r.get("pdf"):
        continue
    doc = pymupdf.open()
    body = [
        r["title"], "", r["author"].replace("\r", ", "), r["secondary_title"] + " (" + r["year"] + ")", "",
        "Abstract", r["abstract"], "",
        "1. Introduction",
        "Mountain hydrology depends strongly on precipitation, snow and glacier processes. " * 6, "",
        "2. Data and methods",
        "We use station observations and gridded products described in the abstract. " * 5, "",
        "3. Results",
        r["abstract"] + " " + "The results are robust across seasons and elevation zones. " * 4, "",
        "4. Conclusions",
        "These findings highlight the need for careful evaluation of hydrological inputs in cold regions. " * 3,
    ]
    text = "\n".join(body)
    page = doc.new_page()
    rest = page.insert_textbox(pymupdf.Rect(60, 60, 540, 780), text, fontsize=10)
    page2 = doc.new_page()
    page2.insert_textbox(pymupdf.Rect(60, 60, 540, 780),
                         "Discussion continues. Glacier meltwater contributes substantially to streamflow in high mountain basins. " * 8
                         + "\n\nReferences\n\nSmith, J. (2010). A reference that should not be indexed. J. Hydrol.", fontsize=10)
    doc.save(out / f"paper{n}.pdf")
    doc.close()
    print("wrote", out / f"paper{n}.pdf")
