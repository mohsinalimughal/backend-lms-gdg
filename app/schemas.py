"""Pydantic models: the request bodies the frontend sends (validated before any code runs)
and the main response shapes. Field names here ARE the API contract."""
from datetime import date, datetime, time
from typing import Literal
from uuid import UUID

from pydantic import BaseModel, Field, model_validator

AssessmentType = Literal["assignment", "quiz", "midterm", "final", "project", "other"]
ChatKind = Literal["general", "assignment_help", "notes", "study_plan", "enrollment"]


# ---------- Citations / chat ----------
class Citation(BaseModel):
    chunk_id: UUID
    document_id: UUID
    document_title: str
    page_number: int | None = None
    slide_number: int | None = None


class ChatRequest(BaseModel):
    message: str = Field(min_length=1, max_length=4000)
    kind: ChatKind = "general"
    course_id: UUID | None = None
    assessment_id: UUID | None = None
    conversation_id: UUID | None = None


class NoteRequest(BaseModel):
    course_id: UUID
    topic: str = Field(min_length=2, max_length=200)


class FaqAsk(BaseModel):
    question: str = Field(min_length=3, max_length=500)


# ---------- Deadlines and availability ----------
class DeadlineCreate(BaseModel):
    title: str = Field(min_length=1, max_length=200)
    type: AssessmentType = "assignment"
    due_at: datetime
    course_id: UUID | None = None
    instructions: str | None = Field(default=None, max_length=5000)
    weight_percent: float | None = Field(default=None, ge=0, le=100)
    topics: list[str] = []


class DeadlineUpdate(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=200)
    type: AssessmentType | None = None
    due_at: datetime | None = None
    instructions: str | None = Field(default=None, max_length=5000)
    weight_percent: float | None = Field(default=None, ge=0, le=100)
    topics: list[str] | None = None


class AvailabilitySlot(BaseModel):
    day_of_week: int = Field(ge=0, le=6, description="0 = Sunday ... 6 = Saturday")
    start_time: time
    end_time: time

    @model_validator(mode="after")
    def _end_after_start(self):
        if self.end_time <= self.start_time:
            raise ValueError("end_time must be after start_time")
        return self


class AvailabilityPut(BaseModel):
    slots: list[AvailabilitySlot] = Field(max_length=50)


# ---------- Study plans ----------
class StudyPlanRequest(BaseModel):
    starts_on: date | None = None
    ends_on: date | None = None
    block_minutes: int = Field(default=60, ge=30, le=180)
    notes: str | None = Field(default=None, max_length=1000)

    @model_validator(mode="after")
    def _range(self):
        if self.starts_on and self.ends_on and self.ends_on < self.starts_on:
            raise ValueError("ends_on must be on or after starts_on")
        return self


class PlanItemUpdate(BaseModel):
    is_done: bool | None = None
    starts_at: datetime | None = None
    ends_at: datetime | None = None


# ---------- Enrollment ----------
class RecommendationRequest(BaseModel):
    semester_id: UUID | None = None
    interests: list[str] = Field(default=[], max_length=10)
    max_credits: int | None = Field(default=None, ge=1, le=30)


class ProposalItem(BaseModel):
    offering_id: UUID
    reason: str | None = Field(default=None, max_length=500)


class ProposalCreate(BaseModel):
    semester_id: UUID
    items: list[ProposalItem] = Field(min_length=1, max_length=10)
    created_by: Literal["student", "agent"] = "student"


class ProposalItemsPut(BaseModel):
    items: list[ProposalItem] = Field(min_length=1, max_length=10)
