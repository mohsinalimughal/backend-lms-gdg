"""NotebookLM adapter. Everything NotebookLM-specific lives here, so the rest of the
app keeps working when NotebookLM is off.

Uses ONLY methods documented for the NotebookLM Enterprise API (v1alpha, Preview):
  create notebook:  POST https://{EP}-discoveryengine.googleapis.com/v1alpha/projects/{P}/locations/{L}/notebooks
  upload a file:    POST https://{EP}-discoveryengine.googleapis.com/upload/v1alpha/projects/{P}/locations/{L}/notebooks/{N}/sources:uploadFile
  audio overview:   POST https://{EP}-discoveryengine.googleapis.com/v1alpha/projects/{P}/locations/{L}/notebooks/{N}/audioOverviews
Docs: https://docs.cloud.google.com/agentspace/notebooklm-enterprise/docs/api-notebooks
NotebookLM has NO documented question/answer method, so it is not used for answers.

STATUS: written from the docs but NOT yet tested against a real NotebookLM Enterprise
account. status() says "configured_unverified" until a call succeeds.
"""
import httpx

from ..config import settings
from ..errors import ApiError

NOT_CONFIGURED_REASON = ("NotebookLM Enterprise is not set up. It needs a Google Cloud project with a "
                         "NotebookLM Enterprise subscription (14-day free trial available) and a licensed "
                         "user's OAuth refresh token. See README > NotebookLM.")


class DisabledNotebookLM:
    enabled = False

    def status(self) -> dict:
        return {"status": "not_configured", "reason": NOT_CONFIGURED_REASON}

    def _off(self):
        raise ApiError(503, "notebooklm_not_configured", NOT_CONFIGURED_REASON)

    def create_notebook(self, title: str) -> dict:
        self._off()

    def upload_source(self, notebook_id: str, filename: str, content_type: str, data: bytes) -> dict:
        self._off()

    def create_audio_overview(self, notebook_id: str, focus: str | None) -> dict:
        self._off()

    def notebook_url(self, notebook_id: str) -> str | None:
        return None


class EnterpriseNotebookLM:
    enabled = True

    def __init__(self):
        ep = settings.nlm_endpoint_location
        self.base = f"https://{ep}-discoveryengine.googleapis.com"
        self.parent = f"projects/{settings.nlm_project_number}/locations/{settings.nlm_location}"
        self._creds = None

    def status(self) -> dict:
        return {"status": "configured_unverified",
                "reason": "Credentials are set. NotebookLM counts as connected only after a sync succeeds."}

    def _token(self) -> str:
        from google.auth.transport.requests import Request
        from google.oauth2.credentials import Credentials

        if self._creds is None:
            self._creds = Credentials(
                token=None,
                refresh_token=settings.nlm_refresh_token,
                client_id=settings.nlm_client_id,
                client_secret=settings.nlm_client_secret,
                token_uri="https://oauth2.googleapis.com/token",
            )
        if not self._creds.valid:
            self._creds.refresh(Request())
        return self._creds.token

    def _call(self, method: str, url: str, **kw) -> dict:
        headers = kw.pop("headers", {})
        headers["Authorization"] = f"Bearer {self._token()}"
        try:
            r = httpx.request(method, url, headers=headers, timeout=60, **kw)
        except httpx.HTTPError as exc:
            raise ApiError(502, "notebooklm_unreachable", f"NotebookLM did not respond: {exc}") from exc
        if r.status_code >= 400:
            raise ApiError(502, "notebooklm_error", f"NotebookLM returned {r.status_code}: {r.text[:300]}")
        return r.json() if r.content else {}

    def create_notebook(self, title: str) -> dict:
        return self._call("POST", f"{self.base}/v1alpha/{self.parent}/notebooks", json={"title": title})

    def upload_source(self, notebook_id: str, filename: str, content_type: str, data: bytes) -> dict:
        url = f"{self.base}/upload/v1alpha/{self.parent}/notebooks/{notebook_id}/sources:uploadFile"
        return self._call("POST", url, content=data, headers={
            "X-Goog-Upload-File-Name": filename, "X-Goog-Upload-Protocol": "raw", "Content-Type": content_type})

    def create_audio_overview(self, notebook_id: str, focus: str | None) -> dict:
        body = {"episodeFocus": focus} if focus else {}
        return self._call("POST", f"{self.base}/v1alpha/{self.parent}/notebooks/{notebook_id}/audioOverviews", json=body)

    def notebook_url(self, notebook_id: str) -> str:
        return (f"https://notebook.cloud.google.com/{settings.nlm_location}/notebook/{notebook_id}"
                f"?project={settings.nlm_project_number}")


def get_notebooklm():
    s = settings
    if all([s.nlm_project_number, s.nlm_client_id, s.nlm_client_secret, s.nlm_refresh_token]):
        return EnterpriseNotebookLM()
    return DisabledNotebookLM()
