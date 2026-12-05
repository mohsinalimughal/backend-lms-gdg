"""CampusPilot API. Vercel finds `app` in app/main.py automatically.
Local run:  uvicorn app.main:app --reload   then open http://127.0.0.1:8000/docs"""
import logging

from fastapi import FastAPI
from fastapi.middleware.cors import CORSMiddleware

from .config import settings
from .errors import install_error_handlers
from .routers import chat, dashboard, documents, enrollment, faqs, notebooklm, planner

logging.basicConfig(level=logging.INFO)

app = FastAPI(
    title="CampusPilot API",
    version="0.1.0",
    description="Backend for the CampusPilot MVP. No login: every call acts as the seeded demo student.",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins,
    allow_methods=["*"],
    allow_headers=["*"],
)
install_error_handlers(app)

for r in (dashboard, documents, chat, planner, enrollment, faqs, notebooklm):
    app.include_router(r.router)


@app.get("/", include_in_schema=False)
def root():
    return {"name": "CampusPilot API", "docs": "/docs", "health": "/api/health"}
