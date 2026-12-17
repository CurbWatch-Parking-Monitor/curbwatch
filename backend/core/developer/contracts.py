"""Shared, allowlisted wire types. Provider records never leave the service verbatim."""

from datetime import date, datetime
from typing import Literal
from uuid import UUID

from pydantic import AwareDatetime, BaseModel, ConfigDict, Field, model_validator


class Input(BaseModel):
    model_config = ConfigDict(extra="forbid", allow_inf_nan=False)


class Lookup(Input):
    latitude: float = Field(ge=-90, le=90)
    longitude: float = Field(ge=-180, le=180)
    start: AwareDatetime
    hours: int = Field(ge=1, le=24)


class Page(Input):
    page: int = Field(default=1, ge=1, le=10000)


class ByID(Input):
    id: UUID


class VehiclePage(Page, ByID):
    pass


class Search(Page):
    city: str | None = Field(default=None, max_length=50)
    vehicle: UUID | None = None
    status: str | None = Field(
        default=None, max_length=100, description="outstanding, paid or an exact provider status"
    )
    issued_from: date | None = None
    issued_to: date | None = None
    updated_since: AwareDatetime | None = None

    @model_validator(mode="after")
    def dates(self):
        if self.issued_from and self.issued_to and self.issued_from > self.issued_to:
            raise ValueError("Reversed dates")
        return self


class Refresh(ByID):
    idempotency_key: str = Field(min_length=1, max_length=128, pattern="^[A-Za-z0-9._:-]+$")


class Bucket(BaseModel):
    limit: int
    used: int
    pending: int
    remaining: int


class UsageInfo(BaseModel):
    plan: str
    requests_per_second: int
    webhook_destinations: int
    reset_at: datetime
    reads: Bucket
    checks: Bucket


class Coverage(BaseModel):
    city: str
    timezone: str
    coverage_start: date
    coverage_end: date
    attribution: str
    revision: str


class CityInfo(Coverage):
    name: str
    state: str
    ticket_checks: bool


class Cities(BaseModel):
    results: list[CityInfo]


class Health(BaseModel):
    city: str
    provider: str
    observed_at: datetime | None
    map_updated_at: datetime | None


class Status(BaseModel):
    status: str
    cities: list[Health]


class Estimate(Coverage):
    model: str
    metric: str
    key: str
    street: str
    number: int
    meters: float
    comparable_days: int
    ticketed_days: int | None
    chance: float | None
    level: str
    weekday: int
    start_hour: int
    hour_count: int


class Comparison(BaseModel):
    results: list[Estimate]


class Freshness(BaseModel):
    id: UUID
    city: str
    last_success: datetime | None
    source_updated_at: datetime | None
    stale: bool


class Car(Freshness):
    state: str
    masked_plate: str


class Summary(Freshness):
    outstanding: int
    paid: int
    tickets: int
    known_balance_cents: int
    complete: bool


class Vehicles(BaseModel):
    results: list[Car]
    next_page: int | None


class TicketInfo(BaseModel):
    id: UUID
    vehicle: UUID
    number: str
    issued_on: date | None
    issued_at: datetime | None
    description: str
    status: str
    balance_cents: int | None
    fine_cents: int | None
    updated_at: datetime


class Tickets(BaseModel):
    results: list[TicketInfo]
    coverage: list[Freshness]
    next_page: int | None


class Job(BaseModel):
    id: UUID
    vehicle: UUID
    state: Literal["queued", "running", "succeeded", "unchanged", "failed", "cancelled"]
    created: datetime
    finished: datetime | None
    poll_after_seconds: int
    last_success: datetime | None = None
    source_updated_at: datetime | None = None
    new: int | None = None
    changed: int | None = None
    changes: list[TicketInfo] | None = None
    truncated: bool | None = None
