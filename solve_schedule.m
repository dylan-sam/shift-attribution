function result = solve_schedule(project, timeLimit)
%SOLVE_SCHEDULE Assign people/groups to shifts using a sparse binary MILP.
%   RESULT = SOLVE_SCHEDULE(PROJECT, TIMELIMIT) accepts a decoded JSON
%   structure or a path to a UTF-8 project file. TIMELIMIT is in seconds.
%   See README.md for the shared MATLAB/Python/browser project format.
%
%   RESULT.status is feasible, infeasible, limit or error. A feasible
%   result includes a schedule table, a workload table, and a sparse
%   people-by-shifts assignment matrix in input order. Correctable input
%   errors use the identifier ShiftPlanner:InvalidInput.
    if nargin < 2
        timeLimit = 30;
    end
    if ~isnumeric(timeLimit) || ~isscalar(timeLimit) || ~isreal(timeLimit) || ...
            ~isfinite(timeLimit) || timeLimit <= 0 || timeLimit >= flintmax
        invalid('The solver time limit must be a positive number of seconds.');
    end
    if ischar(project) || (isstring(project) && isscalar(project))
        project = jsondecode(read_schedule_text(project));
    end
    [horizon, staff, shifts, rules] = parseProject(project);
    nPeople = numel(staff);
    nShifts = numel(shifts);
    shiftDays = [shifts.day].';
    required = [shifts.required].';
    staffSizes = [staff.size].';
    totalDemand = sum(required);
    if totalDemand < sum(staffSizes .* [staff.minDays].') || ...
            totalDemand > sum(staffSizes .* [staff.maxDays].')
        result = outcome('infeasible', 'Total staffing demand is outside the combined worked-day limits.');
        return
    end

    % Construct variables only for eligible pairs, in person-major order.
    % Each active shift is one binary choice. A group has a higher
    % coefficient in coverage only, never in work-day or rest constraints.
    shiftChoices = cell(nPeople, 1);
    peopleChoices = cell(nPeople, 1);
    variableChoices = cell(nPeople, 1);
    variableCount = 0;
    identifiers = string({shifts.id}).';
    for person = 1:nPeople
        member = staff(person);
        indices = zeros(0, 1);
        if member.maxDays > 0
            indices = find(required >= member.size & ~ismember(identifiers, member.unavailable));
        end
        shiftChoices{person} = indices;
        peopleChoices{person} = repmat(person, numel(indices), 1);
        variableChoices{person} = variableCount + (1:numel(indices)).';
        variableCount = variableCount + numel(indices);
    end
    variablePerson = reshape(vertcat(peopleChoices{:}), [], 1);
    variableShift = reshape(vertcat(shiftChoices{:}), [], 1);
    % Sort indices once so coverage rows can read each shift's candidates
    % without scanning all variables for each individual shift.
    [sortedShifts, variableOrder] = sort(variableShift);
    coverageCounts = zeros(nShifts, 1);
    if variableCount > 0
        coverageCounts = accumarray(sortedShifts, ones(size(sortedShifts)), [nShifts, 1]);
    end
    coverageEnds = cumsum(coverageCounts);

    columns = cell(0, 1);
    weights = cell(0, 1);
    lower = zeros(0, 1);
    upper = zeros(0, 1);
    for shift = find(required > 0).'
        last = coverageEnds(shift);
        candidates = variableOrder(last - coverageCounts(shift) + 1:last);
        headcounts = staffSizes(variablePerson(candidates));
        if sum(headcounts) < required(shift)
            result = outcome('infeasible', sprintf('%s %s (%s) needs %d people but has at most %d eligible.', ...
                shifts(shift).date, shifts(shift).label, shifts(shift).id, required(shift), sum(headcounts)));
            return
        end
        addRow(candidates, required(shift), required(shift), headcounts);
    end

    conflictPairs = zeros(0, 2);
    if variableCount > 0
        conflictPairs = shiftConflicts(shifts, rules);
    end
    for person = 1:nPeople
        member = staff(person);
        indices = shiftChoices{person};
        variables = variableChoices{person};
        [workdays, ~, dayIndex] = unique(shiftDays(indices));
        dayCount = numel(workdays);
        if dayCount < member.minDays
            result = outcome('infeasible', sprintf('%s can work on only %d eligible days.', member.name, dayCount));
            return
        end
        if member.minDays > 0 || member.maxDays < dayCount
            addRow(variables, member.minDays, member.maxDays);
        end

        daily = cell(dayCount, 1);
        if dayCount > 0
            daily = accumarray(dayIndex, variables, [dayCount, 1], @(items) {items});
        end
        for candidateDay = 1:dayCount
            if numel(daily{candidateDay}) > 1
                addRow(daily{candidateDay}, -Inf, 1);
            end
        end

        % Only a fully eligible window of L+1 consecutive days can violate
        % the work limit L. A tighter total limit already enforces the rule.
        limit = rules.maxWork;
        if limit < member.maxDays
            for first = 1:dayCount - limit
                last = first + limit;
                if workdays(last) - workdays(first) == limit
                    addRow(vertcat(daily{first:last}), -Inf, limit);
                end
            end
        end

        limit = rules.maxOff;
        if limit < horizon
            boundaries = [0; workdays; horizon + 1];
            if any(diff(boundaries) - 1 > limit)
                result = outcome('infeasible', sprintf('%s has no eligible shift in a required work window.', member.name));
                return
            end
            % For windows with the same first eligible day, the earliest
            % window has the fewest choices and implies all the later ones.
            last = 0;
            for first = 1:dayCount
                windowEnd = boundaries(first) + 1 + limit;
                if windowEnd > horizon
                    break
                end
                while last < dayCount && workdays(last + 1) <= windowEnd
                    last = last + 1;
                end
                addRow(vertcat(daily{first:last}), 1, Inf);
            end
        end

        byShift = zeros(nShifts, 1);
        byShift(indices) = variables;
        pairVariables = byShift(conflictPairs);
        if ~isempty(pairVariables)
            for pair = find(all(pairVariables > 0, 2)).'
                addRow(pairVariables(pair, :).', -Inf, 1);
            end
        end
    end

    if variableCount == 0
        result = buildSchedule(staff, shifts, sparse(nPeople, nShifts), false);
        return
    end
    if isempty(which('intlinprog'))
        result = outcome('error', 'MATLAB Optimization Toolbox is required to solve this project.');
        return
    end

    % Build one sparse matrix from nonzero triplets, then separate bounded
    % rows into the equalities and one-sided inequalities intlinprog accepts.
    rowLengths = cellfun(@numel, columns);
    rowIndices = repelem((1:numel(lower)).', rowLengths);
    matrix = sparse(rowIndices, vertcat(columns{:}), vertcat(weights{:}), numel(lower), variableCount);
    equalities = lower == upper;
    upperOnly = ~equalities & isfinite(upper);
    lowerOnly = ~equalities & isfinite(lower);
    options = optimoptions('intlinprog', 'Display', 'off', 'MaxTime', timeLimit);
    [selected, ~, flag, details] = intlinprog(zeros(variableCount, 1), 1:variableCount, ...
        [matrix(upperOnly, :); -matrix(lowerOnly, :)], [upper(upperOnly); -lower(lowerOnly)], ...
        matrix(equalities, :), upper(equalities), zeros(variableCount, 1), ones(variableCount, 1), options);

    if flag == -2
        result = outcome('infeasible', 'No schedule satisfies all the selected rules.');
    elseif isempty(selected) && ismember(flag, [-1, 0])
        result = outcome('limit', 'The solver stopped before it could find or rule out a schedule.');
    elseif isempty(selected) || ~ismember(flag, [1, 2, 3])
        result = outcome('error', sprintf('The solver stopped unexpectedly (exit flag %d). %s', flag, details.message));
    else
        % Verify rounded integrality and every row before showing or exporting
        % the incumbent. This also validates a prematurity/tolerance exit.
        rounded = round(selected);
        totals = matrix * rounded;
        if any(~isfinite(selected) | abs(selected - rounded) > 1e-5 | rounded < 0 | rounded > 1) ...
                || any(totals < lower | totals > upper)
            result = outcome('error', 'The solver returned an assignment that violates a scheduling rule.');
            return
        end
        assigned = find(rounded);
        assignment = sparse(variablePerson(assigned), variableShift(assigned), ...
            ones(size(assigned)), nPeople, nShifts);
        result = buildSchedule(staff, shifts, assignment, flag ~= 1);
    end

    function addRow(indices, lb, ub, coefficients)
        % Numbered by append order. Use cells to avoid repeatedly resizing
        % a large numeric or sparse matrix inside modeling loops.
        if nargin < 4
            coefficients = ones(size(indices));
        end
        columns{end + 1, 1} = indices(:);
        weights{end + 1, 1} = coefficients(:);
        lower(end + 1, 1) = lb;
        upper(end + 1, 1) = ub;
    end
end

function pairs = shiftConflicts(shifts, rules)
% Find cross-date timing conflicts using shifts sorted by their true start.
% The first shift's end may be on the following day. An exact rest boundary
% (including a zero-minute gap when rest is disabled) is allowed.
    active = find([shifts.required] > 0);
    [~, order] = sort([shifts(active).startMinute]);
    active = reshape(active(order), 1, []);
    day = [shifts.day];
    startMinute = [shifts.startMinute];
    endMinute = [shifts.endMinute];
    label = string({shifts.label});
    chunks = cell(numel(active), 1);
    for position = 1:numel(active)
        earlier = active(position);
        laterPosition = position + 1;
        while laterPosition <= numel(active) && ...
                startMinute(active(laterPosition)) - endMinute(earlier) < rules.rest
            laterPosition = laterPosition + 1;
        end
        later = active(position + 1:laterPosition - 1);
        later = later(day(later) ~= day(earlier));
        chunks{position} = [repmat(earlier, numel(later), 1), later(:)];
    end

    % Index active shifts by start day for label transitions. Only adjacent
    % calendar dates count, including when several shifts use the same label.
    if ~isempty(active) && ~isempty(rules.transitions)
        [activeDays, ~, group] = unique(day(active));
        byDate = accumarray(group(:), active(:), [numel(activeDays), 1], @(items) {items});
        for index = 1:numel(activeDays) - 1
            if activeDays(index + 1) ~= activeDays(index) + 1
                continue
            end
            today = byDate{index};
            nextDay = byDate{index + 1};
            for transition = 1:size(rules.transitions, 1)
                first = today(label(today) == rules.transitions(transition, 1));
                second = nextDay(label(nextDay) == rules.transitions(transition, 2));
                [left, right] = ndgrid(first, second);
                chunks{end + 1, 1} = [left(:), right(:)]; %#ok<AGROW>
            end
        end
    end
    pairs = unique(vertcat(zeros(0, 2), chunks{:}), 'rows');
end

function result = buildSchedule(staff, shifts, assignment, limited)
    names = reshape(string({staff.name}), [], 1);
    sizes = reshape([staff.size], [], 1);
    displayNames = names;
    groups = sizes > 1;
    displayNames(groups) = names(groups) + " (×" + string(sizes(groups)) + ")";
    result = outcome('feasible', 'All staffing requirements and scheduling rules are satisfied.');
    if limited
        result.message = 'A feasible schedule was verified before the solver stopped.';
    end
    result.assignment = assignment;
    result.workload = table(names, sizes, full(sum(assignment, 2)), ...
        'VariableNames', {'Name', 'Size', 'WorkedDays'});

    [~, order] = sort([shifts.startMinute]);
    count = numel(order);
    people = strings(count, 1);
    for row = 1:count
        assigned = find(assignment(:, order(row)));
        if ~isempty(assigned)
            people(row) = strjoin(displayNames(assigned), ', ');
        end
    end
    sorted = shifts(order);
    assigned = full(assignment.' * sizes);
    result.schedule = table(reshape(string({sorted.date}), [], 1), ...
        reshape(string({sorted.startText}), [], 1), reshape(string({sorted.endDate}), [], 1), ...
        reshape(string({sorted.endText}), [], 1), reshape(string({sorted.label}), [], 1), ...
        reshape(string({sorted.id}), [], 1), reshape([sorted.required], [], 1), ...
        assigned(order(:)), people, 'VariableNames', ...
        {'Date', 'Start', 'EndDate', 'End', 'Shift', 'ShiftID', 'Required', 'Assigned', 'People'});
end

function [horizon, staff, shifts, rules] = parseProject(data)
    checkObject(data, 'Project', {'title', 'start_date', 'days', 'people', 'shifts', 'rules'});
    if isfield(data, 'title')
        readText(data.title, 'title');
    end
    firstDate = readDate(field(data, 'start_date', []), 'start_date');
    horizon = whole(field(data, 'days', []), 'days', 1);
    lastDate = datetime(9999, 12, 31);
    if horizon - 1 > days(lastDate - firstDate)
        invalid('The planning period ends after 9999-12-31.');
    end

    rawShifts = records(field(data, 'shifts', NaN), 'shifts');
    shifts = repmat(struct('id', '', 'label', '', 'date', '', 'startText', '', 'endText', '', ...
        'endDate', '', 'day', 0, 'startMinute', 0, 'endMinute', 0, 'required', 0), numel(rawShifts), 1);
    for index = 1:numel(rawShifts)
        entry = rawShifts{index};
        path = sprintf('shifts[%d]', index);
        checkObject(entry, path, {'id', 'label', 'date', 'start_time', 'end_time', 'required'});
        id = readText(field(entry, 'id', []), [path, '.id']);
        label = readText(field(entry, 'label', []), [path, '.label']);
        startDate = readDate(field(entry, 'date', []), [path, '.date']);
        day = days(startDate - firstDate) + 1;
        if day < 1 || day > horizon
            invalid('%s.date falls outside the planning period.', path);
        end
        start = readClock(field(entry, 'start_time', []), [path, '.start_time']);
        finish = readClock(field(entry, 'end_time', []), [path, '.end_time']);
        if start == finish
            invalid('%s must have different start and end times.', path);
        end
        endDate = entry.date;
        if finish < start
            finish = finish + 1440;
            if startDate == lastDate
                endDate = 'Next day';
            else
                endDate = char(startDate + days(1), 'yyyy-MM-dd');
            end
        end
        shifts(index) = struct('id', id, 'label', label, 'date', entry.date, ...
            'startText', entry.start_time, 'endText', entry.end_time, 'endDate', endDate, 'day', day, ...
            'startMinute', (day - 1) * 1440 + start, 'endMinute', (day - 1) * 1440 + finish, ...
            'required', whole(field(entry, 'required', []), [path, '.required'], 0));
    end
    identifiers = string({shifts.id});
    if numel(unique(identifiers)) ~= numel(identifiers)
        invalid('Shift IDs must be unique.');
    end

    rawPeople = records(field(data, 'people', NaN), 'people');
    staff = repmat(struct('name', '', 'size', 1, 'minDays', 0, 'maxDays', horizon, ...
        'unavailable', strings(0, 1)), numel(rawPeople), 1);
    for index = 1:numel(rawPeople)
        entry = rawPeople{index};
        path = sprintf('people[%d]', index);
        checkObject(entry, path, {'name', 'size', 'min_days', 'max_days', 'unavailable'});
        name = readText(field(entry, 'name', []), [path, '.name']);
        minimum = whole(field(entry, 'min_days', 0), [path, '.min_days'], 0);
        maximum = min(horizon, optionalWhole(field(entry, 'max_days', []), [path, '.max_days']));
        if minimum > maximum
            invalid('%s.min_days exceeds the maximum or the planning period.', path);
        end
        unavailable = field(entry, 'unavailable', {});
        if isempty(unavailable) && ~ischar(unavailable) && ~isstruct(unavailable)
            unavailable = {};
        elseif isstring(unavailable)
            unavailable = cellstr(unavailable);
        end
        if ~iscell(unavailable)
            invalid('%s.unavailable must be an array of shift IDs.', path);
        end
        blocked = strings(numel(unavailable), 1);
        for entryIndex = 1:numel(unavailable)
            blocked(entryIndex) = readText(unavailable{entryIndex}, [path, '.unavailable']);
        end
        if any(~ismember(blocked, identifiers))
            unknown = blocked(find(~ismember(blocked, identifiers), 1));
            invalid('%s.unavailable refers to unknown shift ID: %s.', path, char(unknown));
        end
        staff(index) = struct('name', name, 'size', whole(field(entry, 'size', 1), [path, '.size'], 1), ...
            'minDays', minimum, 'maxDays', maximum, 'unavailable', blocked);
    end
    if numel(unique(string({staff.name}))) ~= numel(staff)
        invalid('Person and group names must be unique.');
    end

    rawRules = field(data, 'rules', struct());
    checkObject(rawRules, 'rules', {'min_rest_minutes', 'max_consecutive_work_days', ...
        'max_consecutive_days_off', 'forbidden_transitions'});
    rawPairs = records(field(rawRules, 'forbidden_transitions', {}), 'rules.forbidden_transitions');
    pairs = strings(numel(rawPairs), 2);
    for index = 1:numel(rawPairs)
        pair = rawPairs{index};
        path = sprintf('rules.forbidden_transitions[%d]', index);
        checkObject(pair, path, {'from', 'to'});
        pairs(index, 1) = readText(field(pair, 'from', []), [path, '.from']);
        pairs(index, 2) = readText(field(pair, 'to', []), [path, '.to']);
    end
    rules = struct('rest', whole(field(rawRules, 'min_rest_minutes', 0), 'rules.min_rest_minutes', 0), ...
        'maxWork', optionalWhole(field(rawRules, 'max_consecutive_work_days', []), 'rules.max_consecutive_work_days'), ...
        'maxOff', optionalWhole(field(rawRules, 'max_consecutive_days_off', []), 'rules.max_consecutive_days_off'), ...
        'transitions', unique(pairs, 'rows'));
end

function list = records(value, path)
% jsondecode uses struct arrays for homogeneous objects and cell arrays
% otherwise. Normalizing here lets optional fields vary between records.
    if iscell(value)
        list = value(:);
    elseif isstruct(value)
        list = arrayfun(@(entry) entry, value(:), 'UniformOutput', false);
    elseif isequal(value, [])
        list = cell(0, 1);
    else
        invalid('%s must be an array of objects.', path);
    end
end

function checkObject(value, path, fields)
    if ~isstruct(value) || ~isscalar(value)
        invalid('%s must be an object.', path);
    end
    unknown = setdiff(fieldnames(value), fields);
    if ~isempty(unknown)
        invalid('%s has an unknown field: %s.', path, unknown{1});
    end
end

function value = field(data, name, fallback)
    value = fallback;
    if isfield(data, name)
        value = data.(name);
    end
end

function value = readText(value, path)
    if isstring(value) && isscalar(value) && ~ismissing(value)
        value = char(value);
    end
    if ~ischar(value) || size(value, 1) ~= 1 || isempty(strtrim(value)) || any(double(value) < 32)
        invalid('%s must be nonempty text without control characters.', path);
    end
    value = strtrim(value);
end

function value = whole(value, path, minimum)
    if ~isnumeric(value) || ~isreal(value) || ~isscalar(value) || ~isfinite(value) || ...
            value ~= fix(value) || value < minimum || value >= flintmax
        invalid('%s must be a whole number of at least %d.', path, minimum);
    end
    value = double(value);
end

function value = optionalWhole(value, path)
    if isequal(value, [])
        value = Inf;
    else
        value = whole(value, path, 0);
    end
end

function value = readDate(value, path)
    text = readText(value, path);
    if isempty(regexp(text, '^[0-9]{4}-[0-9]{2}-[0-9]{2}$', 'once')) || ...
            ~strcmp(value, text) || strcmp(text(1:4), '0000')
        invalid('%s must be a valid date (YYYY-MM-DD).', path);
    end
    try
        value = datetime(text, 'InputFormat', 'yyyy-MM-dd');
    catch
        invalid('%s must be a valid date (YYYY-MM-DD).', path);
    end
    if isnat(value) || ~strcmp(char(value, 'yyyy-MM-dd'), text)
        invalid('%s must be a valid date (YYYY-MM-DD).', path);
    end
end

function minutes = readClock(value, path)
    text = readText(value, path);
    if isempty(regexp(text, '^([01][0-9]|2[0-3]):[0-5][0-9]$', 'once')) || ~strcmp(value, text)
        invalid('%s must use 24-hour HH:MM format.', path);
    end
    minutes = 60 * str2double(text(1:2)) + str2double(text(4:5));
end

function result = outcome(status, message)
    result = struct('status', status, 'message', message);
end

function invalid(message, varargin)
    error('ShiftPlanner:InvalidInput', message, varargin{:});
end
