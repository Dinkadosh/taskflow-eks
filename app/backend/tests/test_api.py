def test_health_endpoints(client):
    assert client.get("/healthz").json() == {"status": "ok"}
    assert client.get("/readyz").status_code == 200


def test_task_lifecycle(client):
    created = client.post("/api/tasks", json={"title": "Learn Helm"})
    assert created.status_code == 201
    task_id = created.json()["id"]

    assert [t["title"] for t in client.get("/api/tasks").json()] == ["Learn Helm"]

    updated = client.patch(f"/api/tasks/{task_id}", json={"done": True})
    assert updated.json()["done"] is True

    assert client.delete(f"/api/tasks/{task_id}").status_code == 204
    assert client.get("/api/tasks").json() == []


def test_validation_and_not_found(client):
    assert client.post("/api/tasks", json={"title": ""}).status_code == 422
    assert client.patch("/api/tasks/999", json={"done": True}).status_code == 404


def test_metrics_exposed(client):
    client.get("/api/tasks")
    body = client.get("/metrics").text
    assert "http_requests_total" in body
    assert "http_requests_inprogress" in body
    assert 'handler="/healthz"' not in body  # probes are not counted as traffic


def test_latency_buckets_below_100ms(client):
    # Without small buckets, Grafana's latency percentiles are invented, not measured
    client.get("/api/tasks")
    assert 'handler="/api/tasks",le="0.025"' in client.get("/metrics").text
