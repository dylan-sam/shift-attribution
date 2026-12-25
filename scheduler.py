"""Shift scheduling as a sparse binary integer program.

The desktop launcher and the browser worker call the same JSON interface.
Only eligible person/shift pairs get variables. A group occupies several
staffing places but contributes one worked day per member.
"""

from __future__ import annotations

import csv
import io
import json
import math
import re
from bisect import bisect_right
from dataclasses import dataclass
from datetime import date, timedelta
from typing import Any


class InputError(ValueError):
    """The project or solver settings require correction."""


@dataclass(frozen=True)
class Person:
    name: str
    size: int
    min_days: int
    max_days: int
    unavailable: frozenset[str]


@dataclass(frozen=True)
class Shift:
    id: str
    label: str
    date: str
    start: str
    end: str
    required: int
    day: int
    start_minute: int
    end_minute: int


@dataclass(frozen=True)
class Project:
    days: int
    people: tuple[Person, ...]
    shifts: tuple[Shift, ...]
    min_rest_minutes: int
    max_consecutive_work_days: int | None
    max_consecutive_days_off: int | None
    transitions: frozenset[tuple[str, str]]


def _object(value: Any, path: str, fields: str) -> dict:
    if not isinstance(value, dict):
        raise InputError(f"{path} must be an object.")
    unknown = sorted(set(value) - set(fields.split()))
    if unknown:
        raise InputError(f"{path} has an unknown field: {unknown[0]}.")
    return value


def _array(value: Any, path: str) -> list:
    if not isinstance(value, list):
        raise InputError(f"{path} must be an array.")
    return value


def _text(value: Any, path: str) -> str:
    if not isinstance(value, str) or not value.strip():
        raise InputError(f"{path} must be nonempty text.")
    if any(ord(char) < 32 or 0xD800 <= ord(char) <= 0xDFFF for char in value):
        raise InputError(f"{path} contains a control character or invalid Unicode.")
    return value.strip()


def _integer(value: Any, path: str, minimum: int = 0) -> int:
    # Accept integral JSON numbers consistently with MATLAB, but reject booleans.
    if (type(value) not in (int, float) or not minimum <= value <= 2**53 - 1
            or int(value) != value):
        raise InputError(f"{path} must be a whole number of at least {minimum}.")
    return int(value)


def _optional_integer(value: Any, path: str) -> int | None:
    return None if value is None else _integer(value, path)


def _date(value: Any, path: str) -> date:
    if isinstance(value, str) and re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}", value):
        try:
            return date.fromisoformat(value)
        except ValueError:
            pass
    raise InputError(f"{path} must be a valid date (YYYY-MM-DD).")


def _clock(value: Any, path: str) -> int:
    if not isinstance(value, str) or not re.fullmatch(r"(?:[01][0-9]|2[0-3]):[0-5][0-9]", value):
        raise InputError(f"{path} must use 24-hour HH:MM format.")
    hours, minutes = map(int, value.split(":"))
    return hours * 60 + minutes


def parse_project(raw: Any) -> Project:
    """Validate the shared JSON format and convert shift times to integer minutes."""
    data = _object(raw, "Project", "title start_date days people shifts rules")
    if "title" in data:
        _text(data["title"], "title")
    start_date = _date(data.get("start_date"), "start_date")
    days = _integer(data.get("days"), "days", 1)
    if days - 1 > (date.max - start_date).days:
        raise InputError("The planning period ends after 9999-12-31.")

    shifts = []
    shift_ids: set[str] = set()
    for index, raw_shift in enumerate(_array(data.get("shifts"), "shifts"), 1):
        path = f"shifts[{index}]"
        shift = _object(raw_shift, path, "id label date start_time end_time required")
        shift_id = _text(shift.get("id"), f"{path}.id")
        if shift_id in shift_ids:
            raise InputError(f"Duplicate shift ID: {shift_id}.")
        shift_ids.add(shift_id)
        day = (_date(shift.get("date"), f"{path}.date") - start_date).days
        if not 0 <= day < days:
            raise InputError(f"{path}.date falls outside the planning period.")
        start = _clock(shift.get("start_time"), f"{path}.start_time")
        end = _clock(shift.get("end_time"), f"{path}.end_time")
        if start == end:
            raise InputError(f"{path} must have different start and end times.")
        # Overnight shifts belong to their start day. Their end can fall past the horizon.
        shifts.append(Shift(
            shift_id, _text(shift.get("label"), f"{path}.label"), shift["date"],
            shift["start_time"], shift["end_time"], _integer(shift.get("required"), f"{path}.required"),
            day, day * 1440 + start, day * 1440 + end + (1440 if end < start else 0),
        ))

    people = []
    names: set[str] = set()
    for index, raw_person in enumerate(_array(data.get("people"), "people"), 1):
        path = f"people[{index}]"
        person = _object(raw_person, path, "name size min_days max_days unavailable")
        name = _text(person.get("name"), f"{path}.name")
        if name in names:
            raise InputError(f"Duplicate person or group name: {name}.")
        names.add(name)
        minimum = _integer(person.get("min_days", 0), f"{path}.min_days")
        maximum = _optional_integer(person.get("max_days"), f"{path}.max_days")
        maximum = days if maximum is None else min(maximum, days)
        if minimum > maximum:
            raise InputError(f"{path}.min_days exceeds the maximum or the planning period.")
        unavailable = frozenset(_text(value, f"{path}.unavailable")
                                for value in _array(person.get("unavailable", []), f"{path}.unavailable"))
        unknown = unavailable - shift_ids
        if unknown:
            raise InputError(f"{path}.unavailable refers to unknown shift ID: {min(unknown)}.")
        people.append(Person(name, _integer(person.get("size", 1), f"{path}.size", 1),
                             minimum, maximum, unavailable))

    rules = _object(data.get("rules", {}), "rules",
                    "min_rest_minutes max_consecutive_work_days max_consecutive_days_off forbidden_transitions")
    transitions = set()
    for index, raw_pair in enumerate(_array(rules.get("forbidden_transitions", []),
                                           "rules.forbidden_transitions"), 1):
        path = f"rules.forbidden_transitions[{index}]"
        pair = _object(raw_pair, path, "from to")
        transitions.add((_text(pair.get("from"), f"{path}.from"), _text(pair.get("to"), f"{path}.to")))
    return Project(
        days, tuple(people), tuple(shifts),
        _integer(rules.get("min_rest_minutes", 0), "rules.min_rest_minutes"),
        _optional_integer(rules.get("max_consecutive_work_days"), "rules.max_consecutive_work_days"),
        _optional_integer(rules.get("max_consecutive_days_off"), "rules.max_consecutive_days_off"),
        frozenset(transitions),
    )


def _conflicts(project: Project) -> list[tuple[int, int]]:
    """Find cross-date rest/overlap conflicts and forbidden next-day transitions."""
    shifts = project.shifts
    active = sorted((i for i, shift in enumerate(shifts) if shift.required),
                    key=lambda i: shifts[i].start_minute)
    active_days = [shifts[i].day for i in active]
    pairs = set()
    by_day_label: dict[tuple[int, str], list[int]] = {}
    by_label: dict[str, list[int]] = {}
    for i in active:
        shift = shifts[i]
        by_day_label.setdefault((shift.day, shift.label), []).append(i)
        by_label.setdefault(shift.label, []).append(i)

    for position, first in enumerate(active):
        earlier = shifts[first]
        # Same-date pairs are already covered by the one-shift-per-day row.
        following_day = bisect_right(active_days, earlier.day, lo=position + 1)
        for next_position in range(following_day, len(active)):
            second = active[next_position]
            later = shifts[second]
            if later.start_minute - earlier.end_minute >= project.min_rest_minutes:
                break  # All subsequent shifts begin at least as late.
            pairs.add((first, second))

    for first_label, second_label in project.transitions:
        for first in by_label.get(first_label, ()):
            for second in by_day_label.get((shifts[first].day + 1, second_label), ()):
                pairs.add((first, second))
    return sorted(pairs)


class _Rows:
    """Accumulate only nonzero entries and the lower/upper bound of each row."""

    def __init__(self) -> None:
        self.rows: list[int] = []
        self.columns: list[int] = []
        self.values: list[int] = []
        self.lower: list[float] = []
        self.upper: list[float] = []

    def add(self, columns: list[int], lower: float = -math.inf, upper: float = math.inf,
            values: list[int] | None = None) -> None:
        if not columns:
            if lower <= 0 <= upper:
                return
            raise ValueError("A nontrivial constraint has no candidates.")
        self.rows.extend([len(self.lower)] * len(columns))
        self.columns.extend(columns)
        self.values.extend([1] * len(columns) if values is None else values)
        self.lower.append(lower)
        self.upper.append(upper)


def solve(project: Project, time_limit: float = 30) -> dict:
    """Find and verify a feasible schedule or report why one was unavailable."""
    if (type(time_limit) not in (int, float) or not 0 < time_limit <= 2**53 - 1):
        raise InputError("The solver time limit must be a positive number of seconds.")

    choices: list[dict[int, int]] = []
    coverage: list[list[tuple[int, int]]] = [[] for _ in project.shifts]
    variable_count = 0
    demand = sum(shift.required for shift in project.shifts)
    minimum_staff_days = sum(person.size * person.min_days for person in project.people)
    maximum_staff_days = sum(person.size * person.max_days for person in project.people)
    if not minimum_staff_days <= demand <= maximum_staff_days:
        return _status("infeasible", "Total staffing demand is outside the combined worked-day limits.")

    # A group that cannot fit, an unavailable pair, and a zero-demand shift
    # all imply x = 0. Removing them saves variables and downstream constraints.
    for person in project.people:
        by_shift = {}
        if person.max_days:
            for index, shift in enumerate(project.shifts):
                if shift.required >= person.size and shift.id not in person.unavailable:
                    by_shift[index] = variable_count
                    coverage[index].append((variable_count, person.size))
                    variable_count += 1
        choices.append(by_shift)

    rows = _Rows()
    for shift, candidates in zip(project.shifts, coverage):
        if not shift.required:
            continue
        columns = [variable for variable, _ in candidates]
        weights = [size for _, size in candidates]
        if sum(weights) < shift.required:
            return _status("infeasible", f"{shift.date} {shift.label} ({shift.id}) needs {shift.required} "
                           f"people but has at most {sum(weights)} eligible.")
        rows.add(columns, shift.required, shift.required, weights)

    conflicts = _conflicts(project) if variable_count else []
    for person, by_shift in zip(project.people, choices):
        by_day: dict[int, list[int]] = {}
        for index, variable in by_shift.items():
            by_day.setdefault(project.shifts[index].day, []).append(variable)
        if len(by_day) < person.min_days:
            return _status("infeasible", f"{person.name} can work on only {len(by_day)} eligible days.")
        if person.min_days or person.max_days < len(by_day):
            rows.add(list(by_shift.values()), person.min_days, person.max_days)
        for variables in by_day.values():
            if len(variables) > 1:
                rows.add(variables, upper=1)

        # A work-limit window of L+1 days is redundant if any day is
        # ineligible, or if the total worked-day limit is already at most L.
        workdays = sorted(by_day)
        limit = project.max_consecutive_work_days
        if limit is not None and limit < person.max_days:
            for first in range(len(workdays) - limit):
                last = first + limit
                if workdays[last] - workdays[first] == limit:
                    rows.add([var for day in workdays[first:last + 1] for var in by_day[day]], upper=limit)

        # Every full window of L+1 days must contain a worked day. For windows
        # sharing the same first eligible day, the earliest is the strongest:
        # later windows contain at least the same choices. Include horizon ends.
        limit = project.max_consecutive_days_off
        if limit is not None and limit < project.days:
            boundaries = [-1, *workdays, project.days]
            if any(right - left - 1 > limit for left, right in zip(boundaries, boundaries[1:])):
                return _status("infeasible", f"{person.name} has no eligible shift in a required work window.")
            for first, previous in enumerate(boundaries[:-2]):
                end = previous + 1 + limit
                if end >= project.days:
                    break
                last = bisect_right(workdays, end, lo=first)
                rows.add([var for day in workdays[first:last] for var in by_day[day]], lower=1)

        for first, second in conflicts:
            if first in by_shift and second in by_shift:
                rows.add([by_shift[first], by_shift[second]], upper=1)

    if variable_count == 0:
        return _schedule(project, choices, [], limited=False)

    import numpy as np
    from scipy.optimize import Bounds, LinearConstraint, milp
    from scipy.sparse import coo_matrix

    matrix = coo_matrix((rows.values, (rows.rows, rows.columns)),
                        shape=(len(rows.lower), variable_count)).tocsc()
    # This is a feasibility problem. All satisfying schedules are equally valid.
    result = milp(np.zeros(variable_count), integrality=np.ones(variable_count, dtype=np.uint8),
                  bounds=Bounds(0, 1), constraints=LinearConstraint(matrix, rows.lower, rows.upper),
                  options={"time_limit": float(time_limit)})
    if result.status == 2:
        return _status("infeasible", "No schedule satisfies all the selected rules.")
    if result.status == 1 and result.x is None:
        return _status("limit", "The solver stopped before it could find or rule out a schedule.")
    if result.status not in (0, 1) or result.x is None:
        return _status("error", f"The solver stopped unexpectedly: {result.message}")

    # Check the binary vector and exact integer row sums before publishing any assignment.
    rounded = np.rint(result.x)
    if (not np.all(np.isfinite(result.x)) or np.any(np.abs(result.x - rounded) > 1e-5)
            or np.any((rounded < 0) | (rounded > 1))):
        return _status("error", "The solver returned an invalid assignment vector.")
    selected = rounded.astype(np.int64)
    totals = matrix @ selected
    if np.any(totals < rows.lower) or np.any(totals > rows.upper):
        return _status("error", "The solver returned an assignment that violates a scheduling rule.")
    return _schedule(project, choices, selected, limited=result.status == 1)


def _status(status: str, message: str) -> dict:
    return {"status": status, "message": message}


def _schedule(project: Project, choices: list[dict[int, int]], selected: Any, limited: bool) -> dict:
    assigned: list[list[Person]] = [[] for _ in project.shifts]
    workload = []
    for person, by_shift in zip(project.people, choices):
        worked = [index for index, variable in by_shift.items() if selected[variable]]
        for index in worked:
            assigned[index].append(person)
        workload.append({"name": person.name, "size": person.size, "days": len(worked)})

    schedule = []
    output = io.StringIO(newline="")
    writer = csv.writer(output)
    writer.writerow(["Date", "Start", "End date", "End", "Shift", "Shift ID",
                     "Required", "Assigned", "People / groups"])
    for index in sorted(range(len(project.shifts)), key=lambda i: project.shifts[i].start_minute):
        shift = project.shifts[index]
        people = [p.name if p.size == 1 else f"{p.name} (×{p.size})" for p in assigned[index]]
        headcount = sum(p.size for p in assigned[index])
        end_date = date.fromisoformat(shift.date)
        # An overnight shift on the final representable date still has a time
        # and an overnight marker. Python dates cannot format the next year.
        if shift.end < shift.start:
            end_date = (end_date + timedelta(days=1)) if end_date < date.max else None
        end_text = end_date.isoformat() if end_date else "Next day"
        schedule.append({"date": shift.date, "start": shift.start, "end_date": end_text,
                         "end": shift.end, "label": shift.label, "id": shift.id,
                         "required": shift.required, "assigned": headcount, "people": people})
        writer.writerow([shift.date, shift.start, end_text, shift.end, _csv_text(shift.label),
                         _csv_text(shift.id), shift.required, headcount, _csv_text(", ".join(people))])
    message = ("A feasible schedule was verified before the solver stopped."
               if limited else "All staffing requirements and scheduling rules are satisfied.")
    return {"status": "feasible", "message": message, "schedule": schedule, "workload": workload,
            "csv": output.getvalue()}


def _csv_text(value: str) -> str:
    """Preserve display text without letting spreadsheet programs execute a formula."""
    return "'" + value if value.lstrip().startswith(("=", "+", "-", "@")) else value


def solve_json(request: str) -> str:
    """Return a JSON result for both GUI transports, including correctable errors."""
    try:
        data = _object(json.loads(request), "Request", "project time_limit")
        result = solve(parse_project(data.get("project")), data.get("time_limit", 30))
    except json.JSONDecodeError as error:
        result = _status("invalid", f"Invalid JSON on line {error.lineno}: {error.msg}.")
    except InputError as error:
        result = _status("invalid", str(error))
    except ImportError:
        result = _status("error", "SciPy could not be loaded. Check the solver installation.")
    return json.dumps(result, ensure_ascii=False)
