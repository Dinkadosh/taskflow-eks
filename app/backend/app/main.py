"""TaskFlow API - a small task list service.

The application is intentionally simple: the project is about the
infrastructure around it. What matters for DevOps is here:
  /healthz  - liveness: "is the process alive?"
  /readyz   - readiness: "can I serve traffic?" (checks the database)
  /metrics  - Prometheus metrics (request count, latency histogram)
"""
import logging
import time
from contextlib import asynccontextmanager

from fastapi import Depends, FastAPI, HTTPException, Response
from prometheus_fastapi_instrumentator import Instrumentator
from pydantic import BaseModel, ConfigDict, Field
from sqlalchemy import select, text
from sqlalchemy.exc import OperationalError
from sqlalchemy.orm import Session

from .db import Base, Task, engine, get_session

log = logging.getLogger("uvicorn.error")


def wait_for_db_and_create_tables(attempts: int = 10, delay: float = 3.0) -> None:
    """The DB may start after the app (common in Kubernetes), so retry."""
    for attempt in range(1, attempts + 1):
        try:
            Base.metadata.create_all(engine)
            return
        except OperationalError:
            log.warning("Database not ready (attempt %d/%d)", attempt, attempts)
            time.sleep(delay)
    raise RuntimeError("Database is not reachable")


@asynccontextmanager
async def lifespan(_app: FastAPI):
    wait_for_db_and_create_tables()
    yield


app = FastAPI(title="TaskFlow API", lifespan=lifespan)
# Exposes http_requests_total, http_request_duration_seconds (histogram) and
# http_requests_inprogress (requests being handled right now).
Instrumentator(
    should_instrument_requests_inprogress=True,
    excluded_handlers=["/metrics", "/healthz", "/readyz"],  # don't count probes/scrapes as traffic
).instrument(
    app,
    # The default buckets start at 100 ms, but this API answers in ~20 ms: every request
    # fell in the first bucket and Grafana showed a made-up p50 of exactly 50 ms.
    latency_lowr_buckets=(0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5),
).expose(app, include_in_schema=False)


class TaskCreate(BaseModel):
    title: str = Field(min_length=1, max_length=200)


class TaskUpdate(BaseModel):
    done: bool


class TaskOut(BaseModel):
    model_config = ConfigDict(from_attributes=True)
    id: int
    title: str
    done: bool


@app.get("/healthz")
def healthz():
    return {"status": "ok"}


@app.get("/readyz")
def readyz(response: Response, session: Session = Depends(get_session)):
    try:
        session.execute(text("SELECT 1"))
        return {"status": "ready"}
    except OperationalError:
        response.status_code = 503
        return {"status": "database unavailable"}


@app.get("/api/tasks", response_model=list[TaskOut])
def list_tasks(session: Session = Depends(get_session)):
    return session.scalars(select(Task).order_by(Task.id)).all()


@app.post("/api/tasks", response_model=TaskOut, status_code=201)
def create_task(body: TaskCreate, session: Session = Depends(get_session)):
    task = Task(title=body.title)
    session.add(task)
    session.commit()
    return task


@app.patch("/api/tasks/{task_id}", response_model=TaskOut)
def update_task(task_id: int, body: TaskUpdate, session: Session = Depends(get_session)):
    task = session.get(Task, task_id)
    if task is None:
        raise HTTPException(status_code=404, detail="Task not found")
    task.done = body.done
    session.commit()
    return task


@app.delete("/api/tasks/{task_id}", status_code=204)
def delete_task(task_id: int, session: Session = Depends(get_session)):
    task = session.get(Task, task_id)
    if task is None:
        raise HTTPException(status_code=404, detail="Task not found")
    session.delete(task)
    session.commit()
