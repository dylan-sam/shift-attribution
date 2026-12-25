const get = (id) => document.getElementById(id);
const tabs = ["shifts", "people", "schedule"];
const mode = document.body.dataset.solver;
const exampleNames = new Set(["community-clinic", "support-rotation", "festival"]);

let project = newProject();
let revision = 0;
let modified = false;
let solveInProgress = false;
let worker;
let result;
let availabilityPerson;

function newProject() {
  const now = new Date();
  const localDate = new Date(now.getTime() - now.getTimezoneOffset() * 60000).toISOString().slice(0, 10);
  return {
    title: "Untitled schedule", start_date: localDate, days: 7, people: [], shifts: [],
    rules: { min_rest_minutes: 0, max_consecutive_work_days: null, max_consecutive_days_off: null,
      forbidden_transitions: [] },
  };
}

function status(message = "", kind = "") {
  get("status").textContent = message;
  get("status").dataset.kind = kind;
  get("status").hidden = !message;
}

function showSolveProgress(percent, estimated = false) {
  const progress = get("solve-progress");
  progress.hidden = percent === undefined;
  if (progress.hidden) return;
  const text = (estimated ? "Estimated " : "") + percent + "%";
  progress.textContent = text;
  progress.setAttribute("aria-valuenow", String(percent));
  progress.setAttribute("aria-valuetext", text);
}

function edit() {
  revision += 1;
  modified = true;
  if (result) renderResult();
  if (!solveInProgress) {
    status();
    showSolveProgress();
  }
}

function updateHeading() {
  get("project-heading").textContent = project.title.trim() || "Untitled schedule";
  const date = project.start_date;
  const tomorrow = new Date(date + "T00:00:00Z");
  if (date && Number.isSafeInteger(project.days) && project.days > 0 && Number.isFinite(tomorrow.valueOf())) {
    tomorrow.setUTCDate(tomorrow.getUTCDate() + project.days - 1);
    if (Number.isFinite(tomorrow.valueOf()) && tomorrow.getUTCFullYear() <= 9999) {
      const end = tomorrow.toISOString().slice(0, 10);
      get("date-range").textContent = date === end ? date : date + " to " + end;
      return;
    }
  }
  get("date-range").textContent = "";
}

function activateTab(name, focus = false) {
  for (const id of tabs) {
    const tab = get(id + "-tab");
    const active = id === name;
    tab.setAttribute("aria-selected", String(active));
    tab.tabIndex = active ? 0 : -1;
    get(id + "-panel").hidden = !active;
    if (active && focus) tab.focus();
  }
}

function element(tag, text, className) {
  const node = document.createElement(tag);
  if (text !== undefined) node.textContent = text;
  if (className) node.className = className;
  return node;
}

function numberValue(input) {
  return input.value === "" ? null : input.valueAsNumber;
}

function inputField(type, value, label, onInput, settings = {}) {
  const input = element("input");
  input.type = type;
  input.value = value ?? "";
  input.setAttribute("aria-label", label);
  Object.assign(input, settings);
  input.addEventListener("input", () => {
    onInput(type === "number" ? numberValue(input) : input.value);
    edit();
  });
  return input;
}

function button(label, className, onClick, accessibleLabel) {
  const control = element("button", label, className);
  control.type = "button";
  if (accessibleLabel) control.setAttribute("aria-label", accessibleLabel);
  control.addEventListener("click", onClick);
  return control;
}

function cell(row, content, className) {
  const td = element("td", undefined, className);
  td.append(content);
  row.append(td);
  return td;
}

function refreshShiftLabels() {
  const labels = [...new Set(project.shifts.map((shift) => shift.label).filter(Boolean))];
  get("shift-labels").replaceChildren(...labels.map((label) => {
    const option = element("option");
    option.value = label;
    return option;
  }));
}

function renderShifts() {
  const rows = project.shifts.map((shift, index) => {
    const row = element("tr");
    const prefix = "Shift " + (index + 1) + " ";
    const label = inputField("text", shift.label, prefix + "label", (value) => {
      shift.label = value;
      refreshShiftLabels();
    }, {title: "ID: " + shift.id});
    cell(row, label, "label-cell");
    cell(row, inputField("date", shift.date, prefix + "date", (value) => { shift.date = value; }), "date-cell");
    cell(row, inputField("time", shift.start_time, prefix + "start time", (value) => { shift.start_time = value; }), "time-cell");
    cell(row, inputField("time", shift.end_time, prefix + "end time", (value) => { shift.end_time = value; }), "time-cell");
    cell(row, inputField("number", shift.required, prefix + "staff required",
      (value) => { shift.required = value; }, {min: "0", step: "1"}), "number-cell");
    cell(row, button("×", "icon-button", () => {
      project.shifts.splice(index, 1);
      for (const person of project.people) {
        person.unavailable = person.unavailable.filter((id) => id.trim() !== shift.id.trim());
      }
      edit();
      renderShifts();
      renderPeople();
      get("add-shift").focus();
    }, "Remove shift " + (index + 1)), "action-cell");
    return row;
  });
  get("shifts").replaceChildren(...rows);
  get("shift-count").textContent = project.shifts.length;
  get("no-shifts").hidden = rows.length > 0;
  get("shift-table").hidden = rows.length === 0;
  refreshShiftLabels();
}

function renderPeople() {
  const rows = project.people.map((person, index) => {
    const row = element("tr");
    const prefix = "Person or group " + (index + 1) + " ";
    cell(row, inputField("text", person.name, prefix + "name", (value) => { person.name = value; }), "label-cell");
    cell(row, inputField("number", person.size, prefix + "size", (value) => { person.size = value; },
      {min: "1", step: "1"}), "number-cell");
    cell(row, inputField("number", person.min_days, prefix + "minimum days", (value) => { person.min_days = value; },
      {min: "0", step: "1"}), "number-cell");
    cell(row, inputField("number", person.max_days, prefix + "maximum days", (value) => { person.max_days = value; },
      {min: "0", step: "1", placeholder: "None"}), "number-cell");
    const blocked = person.unavailable.length;
    const availability = button(blocked ? blocked + " unavailable" : "Available for all", "availability-button",
      () => editAvailability(person), prefix + "availability");
    cell(row, availability, "action-cell");
    cell(row, button("×", "icon-button", () => {
      project.people.splice(index, 1);
      edit();
      renderPeople();
      get("add-person").focus();
    }, "Remove person or group " + (index + 1)), "action-cell");
    return row;
  });
  get("people").replaceChildren(...rows);
  get("people-count").textContent = project.people.length;
  get("no-people").hidden = rows.length > 0;
  get("people-table").hidden = rows.length === 0;
}

function renderTransitions() {
  const rows = project.rules.forbidden_transitions.map((pair, index) => {
    const row = element("div", undefined, "transition");
    row.append(
      inputField("text", pair.from, "Transition " + (index + 1) + " from",
        (value) => { pair.from = value; }, {placeholder: "From"}),
      inputField("text", pair.to, "Transition " + (index + 1) + " to",
        (value) => { pair.to = value; }, {placeholder: "To"}),
      button("×", "icon-button", () => {
        project.rules.forbidden_transitions.splice(index, 1);
        edit();
        renderTransitions();
        get("add-transition").focus();
      }, "Remove transition " + (index + 1)),
    );
    for (const input of row.querySelectorAll("input")) input.setAttribute("list", "shift-labels");
    return row;
  });
  get("transitions").replaceChildren(...rows);
}

function editAvailability(person) {
  availabilityPerson = person;
  const dialog = get("availability-dialog");
  dialog.returnValue = "";
  get("availability-heading").textContent = person.name.trim() || "Shift availability";
  const unavailable = new Set(person.unavailable.map((id) => id.trim()));
  const known = new Set(project.shifts.map((shift) => shift.id.trim()));
  const choices = project.shifts.map((shift) => {
    const label = [shift.date, shift.start_time, shift.label || shift.id].filter(Boolean).join(" · ");
    return [shift.id.trim(), label];
  });
  // Keep unknown IDs visible on imported drafts so they can be corrected.
  for (const id of unavailable) {
    if (!known.has(id)) choices.push([id, "Unknown shift: " + id]);
  }
  get("availability-options").replaceChildren(...choices.map(([id, label]) => {
    const row = element("label");
    const checkbox = element("input");
    checkbox.type = "checkbox";
    checkbox.value = id;
    checkbox.checked = unavailable.has(id);
    row.append(checkbox, element("span", label));
    return row;
  }));
  if (!choices.length) get("availability-options").append(element("p", "Add shifts to set availability.", "hint"));
  dialog.showModal();
}

get("availability-dialog").addEventListener("close", ({ target }) => {
  if (target.returnValue === "save" && availabilityPerson) {
    const selected = Array.from(get("availability-options").querySelectorAll("input:checked"), (item) => item.value);
    const row = project.people.indexOf(availabilityPerson);
    availabilityPerson.unavailable = [...new Set(selected)];
    edit();
    renderPeople();
    get("people").querySelectorAll(".availability-button")[row]?.focus();
  }
  availabilityPerson = undefined;
});

function renderProject() {
  get("title").value = project.title;
  get("start-date").value = project.start_date;
  get("days").value = project.days ?? "";
  get("rest").value = project.rules.min_rest_minutes ?? "";
  get("max-work").value = project.rules.max_consecutive_work_days ?? "";
  get("max-off").value = project.rules.max_consecutive_days_off ?? "";
  updateHeading();
  renderShifts();
  renderPeople();
  renderTransitions();
}

function renderResult(next, emptyMessage = "Generate a schedule to see assignments here.") {
  result = next;
  const hasSchedule = next?.status === "feasible";
  get("schedule-content").hidden = !hasSchedule;
  get("no-schedule").hidden = !!hasSchedule && next.schedule.length > 0;
  get("no-schedule").textContent = hasSchedule ? "This plan has no shifts." : emptyMessage;
  get("save-csv").disabled = !hasSchedule;
  get("schedule-summary").textContent = "";
  if (!hasSchedule) {
    get("schedule-rows").replaceChildren();
    get("workload-rows").replaceChildren();
    return;
  }
  const assigned = next.schedule.reduce((sum, shift) => sum + shift.assigned, 0);
  get("schedule-summary").textContent = next.schedule.length + " shifts · " + assigned + " staffed positions";
  get("schedule-rows").replaceChildren(...next.schedule.map((shift) => {
    const row = element("tr");
    cell(row, shift.date);
    const time = cell(row, shift.start + "–" + shift.end);
    if (shift.end_date !== shift.date) {
      const overnight = element("span", "+1 day", "overnight");
      overnight.title = "Ends " + shift.end_date;
      time.append(overnight);
    }
    cell(row, shift.label);
    cell(row, shift.assigned + " / " + shift.required);
    cell(row, shift.people.join(", ") || "—");
    return row;
  }));
  get("workload-rows").replaceChildren(...next.workload.map((person) => {
    const row = element("tr");
    cell(row, person.name);
    cell(row, String(person.size));
    cell(row, String(person.days));
    return row;
  }));
}

// Only check the shape needed to render the editor. The Python model checks
// all dates, field names, bounds and references before building any equations.
function importProject(raw) {
  const check = (condition, path) => {
    if (!condition) throw new Error("Invalid project field: " + path + ".");
  };
  const object = (value) => value !== null && typeof value === "object" && !Array.isArray(value);
  const text = (value) => typeof value === "string";
  const numeric = (value) => value === null || (typeof value === "number" && Number.isFinite(value));
  check(object(raw), "project");
  check(raw.title === undefined || text(raw.title), "title");
  check(text(raw.start_date), "start_date");
  check(numeric(raw.days), "days");
  check(Array.isArray(raw.shifts), "shifts");
  check(Array.isArray(raw.people), "people");
  const rules = raw.rules === undefined ? {} : raw.rules;
  check(object(rules), "rules");
  const prepared = { ...raw, title: raw.title ?? "Untitled schedule",
    rules: { ...newProject().rules, ...rules } };
  for (const key of ["min_rest_minutes", "max_consecutive_work_days", "max_consecutive_days_off"]) {
    check(numeric(prepared.rules[key]), "rules." + key);
  }
  check(Array.isArray(prepared.rules.forbidden_transitions), "rules.forbidden_transitions");
  prepared.rules.forbidden_transitions.forEach((pair, index) => {
    check(object(pair) && text(pair.from) && text(pair.to), "transition " + (index + 1));
  });
  raw.shifts.forEach((shift, index) => {
    check(object(shift) && ["id", "label", "date", "start_time", "end_time"].every((key) => text(shift[key])) &&
      numeric(shift.required), "shift " + (index + 1));
  });
  prepared.people = raw.people.map((person, index) => {
    check(object(person), "person " + (index + 1));
    const item = {size: 1, min_days: 0, max_days: null, unavailable: [], ...person};
    check(text(item.name) && numeric(item.size) && numeric(item.min_days) && numeric(item.max_days) &&
      Array.isArray(item.unavailable) && item.unavailable.every(text), "person " + (index + 1));
    return item;
  });
  return prepared;
}

function replaceProject(next) {
  project = next;
  revision += 1;
  modified = false;
  status();
  if (!solveInProgress) showSolveProgress();
  renderResult();
  renderProject();
  activateTab("shifts");
}

function canReplace() {
  return !modified || window.confirm("Replace this project and discard unsaved edits?");
}

async function loadExample(name) {
  if (!exampleNames.has(name) || !canReplace()) return;
  const requestedRevision = revision;
  try {
    const response = await fetch("./examples/" + name + ".json");
    if (!response.ok) throw new Error("The example file could not be loaded.");
    const next = importProject(await response.json());
    if (requestedRevision === revision) replaceProject(next);
  } catch (error) {
    status(error.message, "error");
  }
}

function download(content, filename, mime) {
  const url = URL.createObjectURL(new Blob([content], { type: mime }));
  const link = element("a");
  link.href = url;
  link.download = filename;
  document.body.append(link);
  link.click();
  link.remove();
  // Give browsers time to start reading the blob before releasing it.
  setTimeout(() => URL.revokeObjectURL(url), 30000);
}

async function requestSolve(request) {
  if (mode === "local") {
    const response = await fetch("./api/solve", {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(request),
    });
    return response.json();
  }
  // Maintain one outstanding request and reuse the loaded Python environment.
  worker ??= new Worker("./worker.js");
  return new Promise((resolve, reject) => {
    const fail = (message) => {
      worker.terminate();
      worker = undefined;
      reject(new Error(message));
    };
    worker.onmessage = ({ data }) => {
      if (data.error) fail(data.error);
      else resolve(data.result);
    };
    worker.onerror = () => fail("The browser could not start the solver. Reload or use the local launcher.");
    worker.onmessageerror = () => fail("The browser could not read the solver response.");
    worker.postMessage(request);
  });
}

async function solveProject() {
  if (solveInProgress) return;
  const seconds = numberValue(get("time-limit"));
  if (!(seconds > 0)) {
    get("advanced-rules").open = true;
    get("time-limit").focus();
    get("time-limit").reportValidity();
    status("Enter a positive solver time limit.", "invalid");
    showSolveProgress();
    return;
  }
  const submittedRevision = revision;
  solveInProgress = true;
  get("solve").disabled = true;
  get("solve").textContent = "Generating…";
  status(mode === "local" ? "Looking for a feasible schedule…" : "Starting the browser solver and looking for a schedule…");
  renderResult(undefined, "Looking for a feasible schedule…");
  activateTab("schedule");

  // SciPy's MILP call provides no completion percentage. Estimate five
  // points for each twentieth of the selected time limit. Keep the counter
  // below 100 until the solver returns a result for this project.
  let percent = 0;
  let completed = false;
  showSolveProgress(percent, true);
  const stepMs = Math.max(100, Math.min(seconds * 50, 2 ** 31 - 1));
  const progressTimer = window.setInterval(() => {
    percent += 5;
    showSolveProgress(percent, true);
    if (percent === 95) window.clearInterval(progressTimer);
  }, stepMs);

  try {
    const response = await requestSolve({ project, time_limit: seconds });
    if (submittedRevision !== revision) {
      renderResult();
      status("The project changed during the solve. Generate again to use your edits.");
      return;
    }
    renderResult(response, response.message);
    status(response.message, response.status);
    completed = ["feasible", "infeasible", "limit"].includes(response.status);
  } catch (error) {
    renderResult();
    status(error.message || "Could not generate a schedule.", "error");
  } finally {
    window.clearInterval(progressTimer);
    showSolveProgress(completed ? 100 : undefined);
    solveInProgress = false;
    get("solve").disabled = false;
    get("solve").textContent = "Generate schedule";
  }
}

for (const [id, field, target] of [
  ["title", "title", "project"], ["start-date", "start_date", "project"], ["days", "days", "project"],
  ["rest", "min_rest_minutes", "rules"], ["max-work", "max_consecutive_work_days", "rules"],
  ["max-off", "max_consecutive_days_off", "rules"],
]) {
  get(id).addEventListener("input", ({ target: input }) => {
    const record = target === "project" ? project : project.rules;
    record[field] = input.type === "number" ? numberValue(input) : input.value;
    edit();
    updateHeading();
  });
}

for (const [index, name] of tabs.entries()) {
  const tab = get(name + "-tab");
  tab.addEventListener("click", () => activateTab(name));
  tab.addEventListener("keydown", (event) => {
    const positions = {
      ArrowLeft: (index + tabs.length - 1) % tabs.length,
      ArrowRight: (index + 1) % tabs.length, Home: 0, End: tabs.length - 1,
    };
    if (!Object.hasOwn(positions, event.key)) return;
    event.preventDefault();
    activateTab(tabs[positions[event.key]], true);
  });
}

get("add-shift").addEventListener("click", () => {
  const ids = new Set(project.shifts.map((shift) => shift.id));
  let count = project.shifts.length + 1;
  while (ids.has("shift-" + count)) count += 1;
  project.shifts.push({ id: "shift-" + count, label: "", date: project.start_date,
    start_time: "09:00", end_time: "17:00", required: 1 });
  edit();
  renderShifts();
  get("shifts").lastElementChild.querySelector("input").focus();
});
get("add-person").addEventListener("click", () => {
  project.people.push({ name: "", size: 1, min_days: 0, max_days: null, unavailable: [] });
  edit();
  renderPeople();
  get("people").lastElementChild.querySelector("input").focus();
});
get("add-transition").addEventListener("click", () => {
  project.rules.forbidden_transitions.push({ from: "", to: "" });
  edit();
  renderTransitions();
  get("transitions").lastElementChild.querySelector("input").focus();
});

get("new-project").addEventListener("click", () => { if (canReplace()) replaceProject(newProject()); });
get("open-project").addEventListener("click", () => { if (canReplace()) get("project-file").click(); });
get("project-file").addEventListener("change", async ({ target }) => {
  const file = target.files[0];
  target.value = "";
  if (!file) return;
  const requestedRevision = revision;
  try {
    const text = new TextDecoder("utf-8", { fatal: true }).decode(await file.arrayBuffer());
    const next = importProject(JSON.parse(text));
    if (requestedRevision === revision) replaceProject(next);
  } catch (error) {
    status("Could not open the project. Use UTF-8 JSON. " + error.message, "invalid");
  }
});
get("save-project").addEventListener("click", () => {
  download(JSON.stringify(project, null, 2) + "\n", "shift-project.json", "application/json;charset=utf-8");
  modified = false;
});
get("save-csv").addEventListener("click", () => {
  if (result?.status === "feasible") download("\uFEFF" + result.csv, "schedule.csv", "text/csv;charset=utf-8");
});
get("load-example").addEventListener("click", () => loadExample(get("example").value));
get("solve").addEventListener("click", solveProject);
window.addEventListener("beforeunload", (event) => {
  if (!modified) return;
  event.preventDefault();
  event.returnValue = "";
});

get("solver-mode").textContent = mode === "local" ? "Local Python solver" : "Browser solver · no project uploads";
renderProject();
loadExample("community-clinic");
