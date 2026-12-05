"""Bridge between the backend and the AGENT TEAM's code.

The agent team writes a Python module (for example agents/campuspilot_agents.py) with
these functions, and the backend finds it through the AGENT_MODULE env variable:

    respond(request: dict) -> {"answer": str, "citations": [chunk_id, ...]}
    make_notes(request: dict) -> {"content_md": str, "citations": [chunk_id, ...]}

`request` always has: kind, message/topic, student (name, program), course (code,
title, ai_use_policy), assessment (or None), history (last messages) and passages
(the ONLY course text the agent may use, each with chunk_id and a ref label).

Until AGENT_MODULE is set, StubAgent answers honestly: it says the AI is not
connected and shows the most relevant passages with their real page numbers.
Citations returned by any agent are filtered to passages the backend supplied,
so an agent cannot invent a source.
"""
import importlib
import logging

from ..config import settings
from ..services.retrieval import ref_label

log = logging.getLogger(__name__)


class StubAgent:
    name = "stub"
    connected = False

    def respond(self, req: dict) -> dict:
        passages = req["passages"]
        if not passages:
            return {"answer": "The AI tutor is not connected yet, and I found no uploaded course material "
                              "that matches your question. Try uploading the lecture file first.",
                    "citations": []}
        lines = [f"- {ref_label(p)}: \"{p['content'][:300].strip()}...\"" for p in passages[:3]]
        intro = ("The AI tutor is not connected yet. These are the most relevant parts of your course files:"
                 if req["kind"] != "assignment_help" else
                 "The AI tutor is not connected yet. Start with these parts of your course files; "
                 "re-read them and try the step yourself:")
        return {"answer": intro + "\n" + "\n".join(lines), "citations": [p["chunk_id"] for p in passages[:3]]}

    def make_notes(self, req: dict) -> dict:
        passages = req["passages"]
        body = "\n\n".join(f"**{ref_label(p)}**\n\n{p['content'].strip()}" for p in passages[:6])
        return {"content_md": f"# {req['topic']}\n\n_AI summary not connected yet: showing the source passages._\n\n{body}",
                "citations": [p["chunk_id"] for p in passages[:6]]}


class ModuleAgent:
    connected = True

    def __init__(self, module_path: str):
        self.module = importlib.import_module(module_path)
        self.name = module_path

    def respond(self, req: dict) -> dict:
        return self.module.respond(req)

    def make_notes(self, req: dict) -> dict:
        return self.module.make_notes(req)


_agent = None


def get_agent():
    global _agent
    if _agent is None:
        if settings.agent_module:
            try:
                _agent = ModuleAgent(settings.agent_module)
            except Exception as exc:
                log.error("Could not load AGENT_MODULE=%s: %s", settings.agent_module, exc)
                _agent = StubAgent()
        else:
            _agent = StubAgent()
    return _agent


def safe_citations(agent_citations: list, passages: list[dict]) -> list[dict]:
    """Keep only citations that point to passages we actually gave the agent."""
    by_id = {str(p["chunk_id"]): p for p in passages}
    out, seen = [], set()
    for c in agent_citations or []:
        cid = str(c.get("chunk_id") if isinstance(c, dict) else c)
        if cid in by_id and cid not in seen:
            seen.add(cid)
            p = by_id[cid]
            out.append({k: (str(p[k]) if k.endswith("_id") else p[k])
                        for k in ("chunk_id", "document_id", "document_title", "page_number", "slide_number")})
    return out
