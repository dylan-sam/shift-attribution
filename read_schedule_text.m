function text = read_schedule_text(filename)
%READ_SCHEDULE_TEXT Read strict UTF-8, with or without a leading BOM.
%   Open in binary mode so the platform's default code page is never used.
    [file, message] = fopen(filename, 'rb');
    if file < 0
        error('ShiftPlanner:ReadFailed', 'Could not open the project file: %s', message);
    end
    cleanup = onCleanup(@() fclose(file)); %#ok<NASGU>
    bytes = fread(file, Inf, '*uint8').';
    [message, code] = ferror(file);
    if code ~= 0
        error('ShiftPlanner:ReadFailed', 'Could not read the project file: %s', message);
    end
    if numel(bytes) >= 3 && isequal(bytes(1:3), uint8([239, 187, 191]))
        bytes = bytes(4:end);
    end
    text = native2unicode(bytes, 'UTF-8');
    if ~isequal(unicode2native(text, 'UTF-8'), bytes)
        error('ShiftPlanner:ReadFailed', 'Save the project as UTF-8 JSON.');
    end
end
