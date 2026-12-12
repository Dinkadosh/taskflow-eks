import os

# Must be set before the app is imported: tests use a throwaway SQLite file
# instead of PostgreSQL, so they run anywhere (laptop, CI) with no database.
os.environ["DATABASE_URL"] = "sqlite:///./test.db"

import pytest
from fastapi.testclient import TestClient

from app.db import Base, engine
from app.main import app


@pytest.fixture
def client():
    Base.metadata.drop_all(engine)
    with TestClient(app) as c:  # "with" runs the startup code (creates tables)
        yield c
