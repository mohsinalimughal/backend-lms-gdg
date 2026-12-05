"""Gemini embeddings (768 numbers per text) for semantic search.

Optional: without GEMINI_API_KEY the app still works and uses keyword search.
Embeddings are made ONCE per document at upload time, not on every question
(that keeps the $5 credit safe)."""
import logging

from ..config import settings

log = logging.getLogger(__name__)
_client = None


def available() -> bool:
    return bool(settings.gemini_api_key)


def _get_client():
    global _client
    if _client is None:
        from google import genai

        _client = genai.Client(api_key=settings.gemini_api_key)
    return _client


def _embed(texts: list[str], task_type: str) -> list[list[float]] | None:
    if not available() or not texts:
        return None
    from google.genai import types

    out: list[list[float]] = []
    try:
        for i in range(0, len(texts), 50):
            res = _get_client().models.embed_content(
                model=settings.gemini_embed_model,
                contents=texts[i : i + 50],
                config=types.EmbedContentConfig(task_type=task_type, output_dimensionality=settings.embed_dim),
            )
            out.extend(e.values for e in res.embeddings)
        return out
    except Exception as exc:  # never break an upload because embeddings failed
        log.warning("Embedding failed, falling back to keyword search: %s", exc)
        return None


def embed_documents(texts: list[str]) -> list[list[float]] | None:
    return _embed(texts, "RETRIEVAL_DOCUMENT")


def embed_query(text: str) -> list[float] | None:
    res = _embed([text], "RETRIEVAL_QUERY")
    return res[0] if res else None
