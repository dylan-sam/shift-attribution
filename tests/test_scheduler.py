"""Regression tests for the shared Python integer program."""

import csv
import io
import itertools
import json
import random
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from scheduler import parse_project, solve, solve_json


def project(shifts, people, rules=None, days=3):
    return {"start_date": "2026-05-01", "days": days, "shifts": shifts, "people": people,
            "rules": rules or {}}


def shift(day, label, start="09:00", end="17:00", required=1):
    return {"id": f"{day}-{label}", "label": label, "date": f"2026-05-{day:02d}",
            "start_time": start, "end_time": end, "required": required}


def person(name, **settings):
    return {"name": name, **settings}


def answer(data):
    return solve(parse_project(data), time_limit=5)


class SchedulerTests(unittest.TestCase):
    def test_examples_staff_every_shift(self):
        folder = Path(__file__).resolve().parents[1] / "examples"
        for path in sorted(folder.glob("*.json")):
            with self.subTest(example=path.name):
                data = json.loads(path.read_text(encoding="utf-8"))
                result = answer(data)
                self.assertEqual(result["status"], "feasible", result["message"])
                self.assertEqual(len(result["schedule"]), len(data["shifts"]))
                self.assertTrue(all(row["assigned"] == row["required"] for row in result["schedule"]))

    def test_groups_use_headcount_for_coverage_and_one_day_for_workload(self):
        data = project([shift(1, "Équipe", required=2), shift(2, "Café", required=2)],
                       [person("Zoë & André", size=2, min_days=2, max_days=2)])
        result = answer(data)
        self.assertEqual(result["status"], "feasible")
        self.assertEqual(result["workload"], [{"name": "Zoë & André", "size": 2, "days": 2}])
        self.assertEqual(result["schedule"][0]["people"], ["Zoë & André (×2)"])
        data["shifts"][1]["required"] = 1
        self.assertEqual(answer(data)["status"], "infeasible")

    def test_closed_shift_and_zero_workload(self):
        data = project([shift(1, "Closed", required=0)], [person("Lou", max_days=0)])
        result = answer(data)
        self.assertEqual(result["status"], "feasible")
        self.assertEqual(result["schedule"][0]["assigned"], 0)
        self.assertEqual(result["workload"][0]["days"], 0)
        data["rules"]["max_consecutive_days_off"] = 2
        self.assertEqual(answer(data)["status"], "infeasible")
        self.assertEqual(answer(project([], []))["status"], "feasible")

    def test_unavailable_person_does_not_count_toward_coverage(self):
        night = shift(2, "Night")
        result = answer(project([night], [person("Ana", unavailable=[night["id"]])]))
        self.assertEqual(result["status"], "infeasible")
        self.assertIn("0 eligible", result["message"])

    def test_overnight_overlap_and_exact_rest_boundary(self):
        data = project([shift(1, "Nuit", "22:00", "06:00"), shift(2, "Morning", "05:59", "09:00")],
                       [person("Lou")])
        self.assertEqual(answer(data)["status"], "infeasible")
        data["shifts"][1]["start_time"] = "08:00"
        data["rules"]["min_rest_minutes"] = 121
        self.assertEqual(answer(data)["status"], "infeasible")
        data["rules"]["min_rest_minutes"] = 120
        result = answer(data)
        self.assertEqual(result["status"], "feasible")
        self.assertEqual(result["schedule"][0]["end_date"], "2026-05-02")

    def test_one_per_start_day_and_next_day_label_transition(self):
        shifts = [shift(1, "Morning"), shift(1, "Evening", "18:00", "22:00")]
        data = project(shifts, [person("Lou")],
                       {"forbidden_transitions": [{"from": "Morning", "to": "Evening"}]})
        self.assertEqual(answer(data)["status"], "infeasible")
        shifts[1]["date"] = "2026-05-02"
        self.assertEqual(answer(data)["status"], "infeasible")
        shifts[1]["date"] = "2026-05-03"
        self.assertEqual(answer(data)["status"], "feasible")

    def test_consecutive_rules_include_empty_calendar_days_and_period_edges(self):
        data = project([shift(1, "Day"), shift(3, "Day")], [person("Lou")],
                       {"max_consecutive_days_off": 1, "max_consecutive_work_days": 1}, days=4)
        self.assertEqual(answer(data)["status"], "feasible")
        data["days"] = 5
        self.assertEqual(answer(data)["status"], "infeasible")
        data["days"] = 4
        data["shifts"].append(shift(2, "Day"))
        self.assertEqual(answer(data)["status"], "infeasible")

    def test_validation_errors_are_returned_before_solving(self):
        valid_shift = shift(1, "Jour")
        for bad, expected in [
            (project([valid_shift, valid_shift], []), "Duplicate shift ID"),
            (project([valid_shift], [person("Ana", unavailable=["absent"])]), "unknown shift ID"),
            (project([valid_shift], [person("Ana", min_days=2, max_days=1)]), "exceeds"),
            (project([valid_shift], [person("Ana", size=True)]), "whole number"),
            (project([shift(4, "Jour")], []), "outside"),
            (project([shift(1, "Jour", "08:00", "08:00")], []), "different start"),
            (project([valid_shift], [], {"max_consecutive_days_off": -1}), "whole number"),
        ]:
            with self.subTest(expected=expected):
                result = json.loads(solve_json(json.dumps({"project": bad})))
                self.assertEqual(result["status"], "invalid")
                self.assertIn(expected, result["message"])

    def test_limit_and_invalid_incumbent_are_distinct_from_infeasibility(self):
        data = project([shift(1, "Day")], [person("Léo")])
        with patch("scipy.optimize.milp", return_value=SimpleNamespace(status=1, x=None)):
            self.assertEqual(answer(data)["status"], "limit")
        for vector, expected in [([1], "feasible"), ([0], "error"), ([0.9], "error")]:
            with self.subTest(vector=vector):
                with patch("scipy.optimize.milp", return_value=SimpleNamespace(status=1, x=vector)):
                    self.assertEqual(answer(data)["status"], expected)

    def test_csv_keeps_accents_and_escapes_spreadsheet_formulas(self):
        data = project([shift(1, '=Café, "A"')], [person("+Rémi")])
        result = answer(data)
        row = list(csv.DictReader(io.StringIO(result["csv"])))[0]
        self.assertEqual(row["Shift"], '\'=Café, "A"')
        self.assertEqual(row["People / groups"], "'+Rémi")
        self.assertEqual(result["schedule"][0]["people"], ["+Rémi"])

    def test_small_random_projects_agree_with_exhaustive_search(self):
        randomizer = random.Random(37)
        for iteration in range(100):
            shifts = [shift(day, label, start, end, randomizer.randrange(3))
                      for day in range(1, 4)
                      for label, start, end in [("Day", "08:00", "16:00"), ("Night", "22:00", "06:00")]
                      if randomizer.random() < 0.7]
            people = [person(name, size=randomizer.randrange(1, 3), min_days=minimum, max_days=maximum,
                             unavailable=[item["id"] for item in shifts if randomizer.random() < 0.2])
                      for name in ("Ana", "Léo")
                      for maximum in [randomizer.randrange(1, 4)]
                      for minimum in [randomizer.randrange(0, maximum + 1)]]
            rules = {"min_rest_minutes": randomizer.choice([0, 120, 600]),
                     "max_consecutive_work_days": randomizer.choice([None, 1, 2]),
                     "max_consecutive_days_off": randomizer.choice([None, 1, 2]),
                     "forbidden_transitions": [{"from": "Night", "to": "Day"}]
                     if randomizer.random() < 0.5 else []}
            parsed = parse_project(project(shifts, people, rules))
            with self.subTest(iteration=iteration):
                expected = "feasible" if brute_force(parsed) else "infeasible"
                self.assertEqual(solve(parsed)["status"], expected)


def brute_force(data):
    """Enumerate subsets, then directly check each resulting person's timeline."""
    subsets = [tuple(index for index, selected in enumerate(bits) if selected)
               for bits in itertools.product((False, True), repeat=len(data.people))]
    choices = [[subset for subset in subsets
                if sum(data.people[index].size for index in subset) == item.required
                and all(item.id not in data.people[index].unavailable for index in subset)]
               for item in data.shifts]
    for assignments in itertools.product(*choices):
        if all(check_timeline(data, member, [item for item, subset in zip(data.shifts, assignments) if index in subset])
               for index, member in enumerate(data.people)):
            return True
    return False


def check_timeline(data, member, shifts):
    workdays = {item.day for item in shifts}
    if not member.min_days <= len(shifts) <= member.max_days or len(shifts) != len(workdays):
        return False
    worked = [day in workdays for day in range(data.days)]
    for working, length in itertools.groupby(worked):
        limit = data.max_consecutive_work_days if working else data.max_consecutive_days_off
        if limit is not None and len(list(length)) > limit:
            return False
    ordered = sorted(shifts, key=lambda item: item.start_minute)
    for earlier, later in itertools.combinations(ordered, 2):
        if later.start_minute - earlier.end_minute < data.min_rest_minutes:
            return False
        if later.day == earlier.day + 1 and (earlier.label, later.label) in data.transitions:
            return False
    return True


if __name__ == "__main__":
    unittest.main()
