// All API calls go to the same origin under /api.
// Nginx forwards them to the backend, so the browser never needs the backend's address.
const API = "/api/tasks";

const list = document.getElementById("tasks");
const form = document.getElementById("new-task");
const input = document.getElementById("title");
const errorBox = document.getElementById("error");
const emptyBox = document.getElementById("empty");

async function request(url, options = {}) {
  const res = await fetch(url, {
    headers: { "Content-Type": "application/json" },
    ...options,
  });
  if (!res.ok) throw new Error(`Request failed (${res.status})`);
  return res.status === 204 ? null : res.json();
}

function showError(message) {
  errorBox.textContent = message;
  errorBox.hidden = !message;
}

function render(tasks) {
  list.replaceChildren();
  emptyBox.hidden = tasks.length > 0;

  for (const task of tasks) {
    const li = document.createElement("li");
    li.className = task.done ? "done" : "";

    const checkbox = document.createElement("input");
    checkbox.type = "checkbox";
    checkbox.checked = task.done;
    checkbox.addEventListener("change", () =>
      run(() => request(`${API}/${task.id}`, {
        method: "PATCH",
        body: JSON.stringify({ done: checkbox.checked }),
      }))
    );

    const title = document.createElement("span");
    title.textContent = task.title; // textContent, not innerHTML: no XSS

    const remove = document.createElement("button");
    remove.className = "delete";
    remove.textContent = "Delete";
    remove.addEventListener("click", () =>
      run(() => request(`${API}/${task.id}`, { method: "DELETE" }))
    );

    li.append(checkbox, title, remove);
    list.append(li);
  }
}

// Run an action, then reload the list. Errors are shown instead of failing silently.
async function run(action) {
  try {
    if (action) await action();
    render(await request(API));
    showError("");
  } catch (err) {
    showError(`Could not reach the API: ${err.message}`);
  }
}

form.addEventListener("submit", (event) => {
  event.preventDefault();
  const title = input.value.trim();
  if (!title) return;
  run(() => request(API, { method: "POST", body: JSON.stringify({ title }) }));
  input.value = "";
});

run();
