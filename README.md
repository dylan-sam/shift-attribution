# Shift Planner

Assign people or groups to shifts with binary integer programming. The project started as a Montreux Jazz Festival workshift scheduler, written in Matlab a few years ago, and now accepts staffing requirements, availability, and scheduling rules in a shared UTF-8 JSON format thanks to AI assistance.

[Open Shift Planner in your browser](https://dylan-sam.github.io/shift-attribution/)

## Run the Python GUI

From the project directory, use Python 3.10 or later.

```sh
python -m pip install -r requirements.txt
python scheduler_app.py
```

The launcher opens the GUI in your browser and solves locally with SciPy's mixed-integer optimizer. Once SciPy is installed, the local app works offline. Keep the terminal running while using the GUI. Use `--no-open` to print the address without opening a tab. [SciPy MILP documentation](https://docs.scipy.org/doc/scipy/reference/generated/scipy.optimize.milp.html)

1. Start a new project, load a built-in example, or open a UTF-8 JSON project.
2. Set the date range and rest rules. Enter the date, times, and required headcount for each shift.
3. Add people or groups with their minimum and maximum workdays. Use each person's availability control to select the shifts they cannot work.
4. Choose **Generate schedule**. Review the assignments and workday totals, then download the CSV or save the project as JSON.

While a schedule is being computed, the estimated percentage advances in 5-point steps against the **Solver time limit (seconds)** in **Scheduling rules → Advanced rules**. It holds at 95% until the solver returns, and a quick solve can go straight to 100%.

## Examples

| Project | What it demonstrates |
| --- | --- |
| [Community clinic](examples/community-clinic.json) | Five shifts over three days, variable staffing, individual availability, and two people assigned as a group. |
| [24-hour support rotation](examples/support-rotation.json) | A week of day, evening, and overnight coverage, a minimum rest interval, limits on consecutive days, and a forbidden next-day transition. |
| [Montreux-inspired festival](examples/festival.json) | Twenty numbered volunteers, 17 days, 65 shifts, a shortened last day, and legacy restrictions on night-to-day assignments. The dates are illustrative. |

## Publish on GitHub Pages

1. Add this project to a GitHub repository and push to its default branch.
2. In the repository, open **Settings → Pages** and choose **GitHub Actions** as the publishing source.
3. Run **Deploy Shift Planner to GitHub Pages** from the repository's **Actions** tab, using the default branch. Future pushes that change the app, solver, or examples trigger the same workflow. Open the Pages URL displayed by the deployment. [GitHub Pages workflow documentation](https://docs.github.com/en/pages/getting-started-with-github-pages/using-custom-workflows-with-github-pages)

The workflow publishes the web interface, Python solver, and synthetic examples. The hosted app downloads the pinned Pyodide runtime and SciPy from its CDN and solves in a browser worker. Projects and schedules stay in the browser. [Pyodide loading and deployment documentation](https://pyodide.org/en/0.29.3/usage/downloading-and-deploying.html)

## Run in MATLAB

Use MATLAB R2021a or later with Optimization Toolbox. From the project folder, run:

```matlab
mjf_horaires_gui
```

The French MATLAB interface can open and edit the same JSON files, solve them with `intlinprog`, and export UTF-8 CSV. For programmatic use:

```matlab
result = solve_schedule(fullfile('examples', 'support-rotation.json'), 30);
if strcmp(result.status, 'feasible')
    disp(result.schedule)
    write_schedule_csv('schedule.csv', result.schedule)
else
    disp(result.message)
end
```

Run `jazz_timetable` for the festival example and its original `general_planning` and `planning_person` workspace grids. In that grid, rows follow the original shift-type order. The older Excel workbooks use a separate format. To migrate an old plan, create a JSON project and enter the dates, shifts, headcounts, and availability from the workbook. [MATLAB intlinprog documentation](https://www.mathworks.com/help/optim/ug/intlinprog.html)

## Project format

Save projects as UTF-8 JSON. Display names and shift labels may contain accents. CSV exports include a UTF-8 BOM for Excel.

```json
{
  "title": "Week-end équipe",
  "start_date": "2026-06-06",
  "days": 2,
  "people": [
    {"name": "Élodie", "min_days": 1, "max_days": 1},
    {"name": "Noémie & André", "size": 2, "unavailable": ["sat-day"]}
  ],
  "shifts": [
    {"id": "sat-day", "label": "Accueil", "date": "2026-06-06", "start_time": "09:00", "end_time": "17:00", "required": 1},
    {"id": "sun-night", "label": "Nuit", "date": "2026-06-07", "start_time": "22:00", "end_time": "06:00", "required": 2}
  ],
  "rules": {
    "min_rest_minutes": 660,
    "max_consecutive_work_days": null,
    "max_consecutive_days_off": null,
    "forbidden_transitions": [{"from": "Nuit", "to": "Accueil"}]
  }
}
```

| Field | Meaning |
| --- | --- |
| `start_date`, `days` | First date and positive length of the planning period. Days without shifts count toward consecutive-day rules. |
| `shifts` | Each occurrence has a unique ID, label, start date, and local start and end times in 24-hour `HH:MM` format. An earlier end time means the following day. Start and end times must differ. `required: 0` closes an occurrence to assignments. |
| `people` | Each person or group has a unique name. `size` defaults to 1. A group always works together and contributes its full size to coverage. Its workday limits apply per member. |
| `min_days`, `max_days` | Minimum and maximum worked dates for a person or group. The minimum defaults to 0. An omitted or `null` maximum allows all dates in the period. |
| `unavailable` | Shift IDs that a particular person or group cannot work. Defaults to an empty list. |
| `min_rest_minutes` | Minimum time from the end of an assignment to the start of the next. Defaults to 0. Overlapping assignments are always prohibited. |
| `max_consecutive_work_days`, `max_consecutive_days_off` | Optional limits applied to full calendar windows inside the project, including its first and last dates. Omit the field or use `null` to disable it. |
| `forbidden_transitions` | Ordered pairs of case-sensitive shift labels on adjacent start dates. Defaults to an empty list. |

An overnight shift counts as one worked day on its start date. The model uses a single local clock with 24-hour days. Enter projects within a consistent clock offset when the elapsed rest time must account for daylight-saving changes. The solver checks assignments inside the supplied period.

## Solver behavior and review notes

Each eligible person–shift pair has one binary decision. Staffing is exact, and each person or group can start at most one shift on a calendar date. The solvers use a zero objective to find any feasible schedule. They eliminate unavailable pairs before solving, assemble sparse constraint matrices, and check feasibility again before showing or exporting an assignment. A solver limit can yield a verified schedule or an inconclusive result. Proven infeasibility has a separate status.

The MATLAB review corrected the original shift/day indexing mismatch, hard-coded festival headcounts in the general GUI, and group weights in individual workday bounds. The new model also checks actual shift times across midnight and distinguishes input errors, infeasibility, and solver limits. The festival example implements the original intended final-day reduction by including only the daytime shift on that date.

## Tests

```sh
python -m unittest discover -s tests -v
```

```matlab
runtests('tests/test_schedule_matlab.m')
```
