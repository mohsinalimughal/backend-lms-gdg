"""Turn an uploaded PDF or PPTX into text chunks that keep their page/slide number
(so every answer can cite "Lecture 6, page 4")."""
import io
import re

from ..errors import ApiError

PDF_MIME = "application/pdf"
PPTX_MIME = "application/vnd.openxmlformats-officedocument.presentationml.presentation"
ALLOWED = {"pdf": PDF_MIME, "pptx": PPTX_MIME}

CHUNK_CHARS = 1200
OVERLAP_CHARS = 150


def detect_type(filename: str, data: bytes) -> str:
    """Check the extension AND the file's first bytes, so a renamed file is rejected."""
    ext = filename.rsplit(".", 1)[-1].lower() if "." in filename else ""
    if ext not in ALLOWED:
        raise ApiError(415, "unsupported_file_type", "Only PDF and PPTX files are supported")
    if ext == "pdf" and not data.startswith(b"%PDF"):
        raise ApiError(415, "invalid_file", "This file is not a valid PDF")
    if ext == "pptx" and not data.startswith(b"PK"):
        raise ApiError(415, "invalid_file", "This file is not a valid PPTX")
    return ext


def _clean(text: str) -> str:
    text = text.replace("\x00", " ")
    text = re.sub(r"[ \t]+", " ", text)
    text = re.sub(r"\n{3,}", "\n\n", text)
    return text.strip()


def extract_pages(file_type: str, data: bytes) -> list[dict]:
    """Returns [{"page_number" | "slide_number": n, "heading": str|None, "text": str}]"""
    pages: list[dict] = []
    if file_type == "pdf":
        from pypdf import PdfReader

        reader = PdfReader(io.BytesIO(data))
        for i, page in enumerate(reader.pages, start=1):
            text = _clean(page.extract_text() or "")
            if text:
                pages.append({"page_number": i, "slide_number": None, "heading": None, "text": text})
    else:
        from pptx import Presentation

        prs = Presentation(io.BytesIO(data))
        for i, slide in enumerate(prs.slides, start=1):
            title = None
            parts = []
            for shape in slide.shapes:
                if not getattr(shape, "has_text_frame", False):
                    continue
                t = _clean(shape.text_frame.text)
                if not t:
                    continue
                if title is None and shape == getattr(slide.shapes, "title", None):
                    title = t
                parts.append(t)
            if slide.has_notes_slide:
                notes = _clean(slide.notes_slide.notes_text_frame.text or "")
                if notes:
                    parts.append("Speaker notes: " + notes)
            text = "\n".join(parts)
            if text:
                pages.append({"page_number": None, "slide_number": i, "heading": title, "text": text})
    return pages


def chunk_pages(pages: list[dict]) -> list[dict]:
    """Split long pages into ~1200-character pieces with a small overlap."""
    chunks = []
    for page in pages:
        text = page["text"]
        start = 0
        while start < len(text):
            end = min(len(text), start + CHUNK_CHARS)
            if end < len(text):  # try to cut at a sentence or line end
                cut = max(text.rfind(". ", start, end), text.rfind("\n", start, end))
                if cut > start + CHUNK_CHARS // 2:
                    end = cut + 1
            piece = text[start:end].strip()
            if piece:
                chunks.append({**{k: page[k] for k in ("page_number", "slide_number", "heading")}, "content": piece})
            if end >= len(text):
                break
            start = max(end - OVERLAP_CHARS, start + 1)
    for i, c in enumerate(chunks):
        c["chunk_index"] = i
    return chunks
