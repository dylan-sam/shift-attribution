% JAZZ_TIMETABLE Run the historical Montreux-inspired scheduling example.
% This script preserves the original workspace outputs, with the same
% shift-type by festival-day grid. The last day only has the daytime shift.
projectPath = fullfile(fileparts(mfilename('fullpath')), 'examples', 'festival.json');
festivalProject = jsondecode(read_schedule_text(projectPath));
festivalResult = solve_schedule(festivalProject);

if ~strcmp(festivalResult.status, 'feasible')
    error('ShiftPlanner:NoFestivalSchedule', '%s', festivalResult.message);
end

nb_jours = festivalProject.days;
shiftTypes = unique(string({festivalProject.shifts.label}), 'stable');
nb_shifts = numel(shiftTypes);
nb_people = numel(festivalProject.people);
general_planning = repmat({''}, nb_shifts, nb_jours);
planning_person = repmat({zeros(nb_shifts, nb_jours)}, 1, nb_people);
festivalStart = datetime(festivalProject.start_date, 'InputFormat', 'yyyy-MM-dd');

for shiftIndex = 1:numel(festivalProject.shifts)
    shift = festivalProject.shifts(shiftIndex);
    typeRow = find(shiftTypes == string(shift.label), 1);
    dayColumn = days(datetime(shift.date, 'InputFormat', 'yyyy-MM-dd') - festivalStart) + 1;
    assigned = find(festivalResult.assignment(:, shiftIndex));
    general_planning{typeRow, dayColumn} = strjoin(cellstr(string(assigned)), ', ');
    for personIndex = assigned.'
        planning_person{personIndex}(typeRow, dayColumn) = 1;
    end
end

% For a flat UTF-8 export, run:
% write_schedule_csv('schedule.csv', festivalResult.schedule)
