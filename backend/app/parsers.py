"""文档解析：把 ima 给回来的「原始文件」转成纯文本。

背景：ima OpenAPI 的 `get_media_info` 只返回**原始文件**的下载链接，
它内部虽然解析了（搜索和问答就靠这个），但 API 层面不暴露解析结果。
所以这一层必须由我们来做 —— 纯 CPU，不需要 GPU。
"""
from __future__ import annotations

import io
import json
import logging
import re
import zipfile

log = logging.getLogger("parsers")

MAX_CHARS = 200_000


def _clean(text: str) -> str:
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()[:MAX_CHARS]


def _extract_pdf(data: bytes) -> str:
    from pypdf import PdfReader

    reader = PdfReader(io.BytesIO(data))
    parts: list[str] = []
    for i, page in enumerate(reader.pages):
        try:
            t = page.extract_text() or ""
        except Exception as e:  # noqa: BLE001
            log.warning("PDF 第 %d 页解析失败：%s", i + 1, e)
            continue
        if t.strip():
            parts.append(t)
    if not parts:
        raise ValueError("这份 PDF 里没有可提取的文字（可能是扫描件 / 纯图片）")
    return _clean("\n\n".join(parts))


def _extract_docx(data: bytes) -> str:
    import docx  # python-docx

    d = docx.Document(io.BytesIO(data))
    parts = [p.text for p in d.paragraphs if p.text.strip()]
    for table in d.tables:
        for row in table.rows:
            cells = [c.text.strip() for c in row.cells if c.text.strip()]
            if cells:
                parts.append(" | ".join(cells))
    if not parts:
        raise ValueError("这份 Word 里没有可提取的文字")
    return _clean("\n".join(parts))


def _extract_pptx(data: bytes) -> str:
    from pptx import Presentation

    prs = Presentation(io.BytesIO(data))
    parts: list[str] = []
    for i, slide in enumerate(prs.slides, 1):
        texts: list[str] = []
        for shape in slide.shapes:
            if shape.has_text_frame:
                for para in shape.text_frame.paragraphs:
                    line = "".join(run.text for run in para.runs).strip()
                    if line:
                        texts.append(line)
            if getattr(shape, "has_table", False):
                for row in shape.table.rows:
                    cells = [c.text.strip() for c in row.cells if c.text.strip()]
                    if cells:
                        texts.append(" | ".join(cells))
        if texts:
            parts.append(f"【第 {i} 页】\n" + "\n".join(texts))
    if not parts:
        raise ValueError("这份 PPT 里没有可提取的文字")
    return _clean("\n\n".join(parts))


def _extract_xlsx(data: bytes) -> str:
    import openpyxl

    wb = openpyxl.load_workbook(io.BytesIO(data), data_only=True, read_only=True)
    parts: list[str] = []
    for ws in wb.worksheets:
        rows: list[str] = []
        for row in ws.iter_rows(values_only=True):
            cells = [str(c).strip() for c in row if c is not None and str(c).strip()]
            if cells:
                rows.append(" | ".join(cells))
            if len(rows) > 400:          # 表太长就截断，反正简历用不上
                rows.append("…（表格过长已截断）")
                break
        if rows:
            parts.append(f"【工作表：{ws.title}】\n" + "\n".join(rows))
    if not parts:
        raise ValueError("这份 Excel 里没有可提取的内容")
    return _clean("\n\n".join(parts))


def _extract_html(data: bytes) -> str:
    from bs4 import BeautifulSoup

    soup = BeautifulSoup(data, "html.parser")
    for tag in soup(["script", "style", "nav", "footer", "header", "noscript"]):
        tag.decompose()
    text = soup.get_text("\n")
    if not text.strip():
        raise ValueError("这个网页里没有可提取的文字")
    return _clean(text)


def _extract_text_file(data: bytes) -> str:
    for enc in ("utf-8", "gb18030", "utf-16", "latin-1"):
        try:
            return _clean(data.decode(enc))
        except UnicodeDecodeError:
            continue
    raise ValueError("这个文件的文字编码识别不出来")


def extract_text(filename: str, data: bytes, content_type: str = "") -> str:
    """按扩展名 / MIME 分派解析。解析不出来就抛 ValueError，由上层给用户可读的提示。"""
    if not data:
        raise ValueError("文件是空的")

    name = (filename or "").lower()
    ctype = (content_type or "").lower()

    # 有些 ima 链接没有扩展名，靠 Content-Type 兜底
    if not name:
        if "pdf" in ctype:
            name = "x.pdf"
        elif "word" in ctype or "officedocument.word" in ctype:
            name = "x.docx"
        elif "presentation" in ctype or "powerpoint" in ctype:
            name = "x.pptx"
        elif "spreadsheet" in ctype or "excel" in ctype:
            name = "x.xlsx"
        elif "html" in ctype:
            name = "x.html"
        elif "json" in ctype:
            name = "x.json"
        else:
            name = "x.txt"

    ext = name.rsplit(".", 1)[-1] if "." in name else "txt"

    if ext == "pdf":
        return _extract_pdf(data)
    if ext in ("docx", "doc"):
        if ext == "doc":
            raise ValueError("这是旧版 .doc 格式，手机上读不了。请在 Word / WPS 里「另存为」.docx 再上传")
        return _extract_docx(data)
    if ext in ("pptx", "ppt"):
        if ext == "ppt":
            raise ValueError("这是旧版 .ppt 格式，手机上读不了。请在 Word / WPS 里「另存为」.pptx 再上传")
        return _extract_pptx(data)
    if ext in ("xlsx", "xls", "csv"):
        if ext in ("xls",):
            raise ValueError("这是旧版 .xls 格式，手机上读不了。请在 Word / WPS 里「另存为」.xlsx 再上传")
        if ext == "csv":
            return _extract_text_file(data)
        return _extract_xlsx(data)
    if ext in ("html", "htm"):
        return _extract_html(data)
    if ext == "json":
        try:
            return _clean(json.dumps(json.loads(data.decode("utf-8")), ensure_ascii=False, indent=1))
        except Exception:  # noqa: BLE001
            return _extract_text_file(data)
    if ext in ("txt", "md", "markdown", "text", "log"):
        return _extract_text_file(data)

    # 兜底：看看是不是 zip（Office 新格式其实都是 zip）
    if data[:4] == b"PK\x03\x04":
        try:
            with zipfile.ZipFile(io.BytesIO(data)) as z:
                names = z.namelist()
            if any(n.startswith("word/") for n in names):
                return _extract_docx(data)
            if any(n.startswith("ppt/") for n in names):
                return _extract_pptx(data)
            if any(n.startswith("xl/") for n in names):
                return _extract_xlsx(data)
        except Exception:  # noqa: BLE001
            pass

    if data[:5] == b"%PDF-":
        return _extract_pdf(data)

    raise ValueError(f"暂时读不了 .{ext} 这种格式（请在 ima 里转成 PDF / Word / 文本）")
