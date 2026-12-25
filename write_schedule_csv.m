function write_schedule_csv(filename, schedule)
%WRITE_SCHEDULE_CSV Export the feasible result.schedule table as UTF-8 CSV.
%   Quote user text and prefix text Excel would interpret as a formula.
    lines = cell(height(schedule) + 1, 1);
    lines{1} = 'Date,Start,End date,End,Shift,Shift ID,Required,Assigned,People / groups';
    for row = 1:height(schedule)
        values = {quoted(schedule.Date(row)), quoted(schedule.Start(row)), ...
            quoted(schedule.EndDate(row)), quoted(schedule.End(row)), quoted(schedule.Shift(row)), ...
            quoted(schedule.ShiftID(row)), sprintf('%d', schedule.Required(row)), ...
            sprintf('%d', schedule.Assigned(row)), quoted(schedule.People(row))};
        lines{row + 1} = strjoin(values, ',');
    end
    lineEnd = sprintf('\r\n');
    write_schedule_text(filename, [strjoin(lines, lineEnd), lineEnd], true);
end

function value = quoted(value)
    value = char(value);
    trimmed = strtrim(value);
    if ~isempty(trimmed) && any(trimmed(1) == '=+-@')
        value = ['''', value];
    end
    value = ['"', strrep(value, '"', '""'), '"'];
end
