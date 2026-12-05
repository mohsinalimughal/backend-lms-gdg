"""All settings come from environment variables (Vercel > Settings > Environment Variables,
or a local .env file). Nothing secret is hard-coded."""
import os
from pathlib import Path

try:  # local development: read backend/.env if it exists
    from dotenv import load_dotenv

    load_dotenv(Path(__file__).resolve().parent.parent / ".env")
except ImportError:  # pragma: no cover
    pass


def _env(name: str, default: str | None = None) -> str | None:
    value = os.getenv(name)
    return value if value not in (None, "") else default


class Settings:
    def __init__(self) -> None:
        # Database: Supabase > Connect > "Transaction pooler" connection string (port 6543)
        self.database_url = _env("DATABASE_URL")

        # Storage: Supabase project URL + service-role key (backend only, never in frontend)
        self.supabase_url = _env("SUPABASE_URL")
        self.supabase_service_role_key = _env("SUPABASE_SERVICE_ROLE_KEY")
        self.storage_bucket = _env("STORAGE_BUCKET", "course-documents")
        self.storage_mode = _env("STORAGE_MODE", "supabase")  # supabase | local
        self.local_storage_dir = _env("LOCAL_STORAGE_DIR", "/tmp/campuspilot-files")
        self.max_upload_mb = int(_env("MAX_UPLOAD_MB", "4"))

        # Gemini (only used for embeddings here; answers come from the agent module)
        self.gemini_api_key = _env("GEMINI_API_KEY")
        self.gemini_embed_model = _env("GEMINI_EMBED_MODEL", "gemini-embedding-001")
        self.embed_dim = 768  # must match vector(768) in the schema

        # Agent team's code: a Python module exposing respond(), make_notes(), ...
        self.agent_module = _env("AGENT_MODULE")

        # NotebookLM Enterprise (optional; see README)
        self.nlm_project_number = _env("NOTEBOOKLM_PROJECT_NUMBER")
        self.nlm_location = _env("NOTEBOOKLM_LOCATION", "global")
        self.nlm_endpoint_location = _env("NOTEBOOKLM_ENDPOINT_LOCATION", "global")
        self.nlm_client_id = _env("NOTEBOOKLM_OAUTH_CLIENT_ID")
        self.nlm_client_secret = _env("NOTEBOOKLM_OAUTH_CLIENT_SECRET")
        self.nlm_refresh_token = _env("NOTEBOOKLM_OAUTH_REFRESH_TOKEN")

        # MVP has no login: every request acts as this seeded demo student
        self.demo_student_id = _env("DEMO_STUDENT_ID", "00000000-0000-0000-0000-000000000001")

        self.cors_origins = [o.strip() for o in _env("CORS_ORIGINS", "*").split(",")]


settings = Settings()
