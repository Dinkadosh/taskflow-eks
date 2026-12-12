"""Database connection and the Task table.

The connection details come from environment variables, so the same image
runs everywhere: locally (docker-compose), in Kubernetes (values from a
ConfigMap + a Secret synced by ExternalSecrets), and in tests (SQLite).
"""
import os
from datetime import datetime
from urllib.parse import quote_plus

from sqlalchemy import Boolean, DateTime, String, create_engine, func
from sqlalchemy.orm import DeclarativeBase, Mapped, mapped_column, sessionmaker


def database_url() -> str:
    # Tests (and anyone who wants to) can pass a full URL directly.
    url = os.getenv("DATABASE_URL")
    if url:
        return url

    user = os.getenv("DB_USER", "app")
    password = quote_plus(os.getenv("DB_PASSWORD", "app"))
    host = os.getenv("DB_HOST", "localhost")
    port = os.getenv("DB_PORT", "5432")
    name = os.getenv("DB_NAME", "tasks")
    return f"postgresql+psycopg://{user}:{password}@{host}:{port}/{name}"


URL = database_url()
connect_args = {"check_same_thread": False} if URL.startswith("sqlite") else {}

# pool_pre_ping: test each connection before using it, so a DB restart
# doesn't leave the app holding dead connections.
engine = create_engine(URL, pool_pre_ping=True, connect_args=connect_args)
SessionLocal = sessionmaker(bind=engine, expire_on_commit=False)


class Base(DeclarativeBase):
    pass


class Task(Base):
    __tablename__ = "tasks"

    id: Mapped[int] = mapped_column(primary_key=True)
    title: Mapped[str] = mapped_column(String(200))
    done: Mapped[bool] = mapped_column(Boolean, default=False)
    created_at: Mapped[datetime] = mapped_column(DateTime, server_default=func.now())


def get_session():
    """FastAPI dependency: one DB session per request, always closed."""
    with SessionLocal() as session:
        yield session
