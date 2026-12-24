from __future__ import annotations

from typing import Optional
from pydantic import BaseModel, Field


class TaskStartRequest(BaseModel):
    query: str = Field(..., min_length=1)
    task_id: Optional[str] = None
    approve_tools: bool = False


class TaskRespondRequest(BaseModel):
    request_id: str = Field(..., min_length=1)
    answer: str = Field(..., min_length=1)


class VisionAskRequest(BaseModel):
    prompt: str = Field(..., min_length=1)
    image_base64: str = Field(..., min_length=1)
    model: str = "noca/vision"
    logical_width: Optional[float] = None
    logical_height: Optional[float] = None
    pixel_width: Optional[int] = None
    pixel_height: Optional[int] = None


class VisionStepRequest(BaseModel):
    goal: str = Field(..., min_length=1)
    image_base64: str = Field(..., min_length=1)
    history: list[str] = Field(default_factory=list)
    model: str = "noca/vision"
    logical_width: Optional[float] = 1710.0
    logical_height: Optional[float] = 1112.0
