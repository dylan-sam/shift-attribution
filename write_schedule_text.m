function write_schedule_text(filename, text, addBOM)
%WRITE_SCHEDULE_TEXT Save UTF-8 text without truncating the destination on a
%   partial write. An optional BOM makes exported CSV readable in Excel.
    folder = fileparts(filename);
    if isempty(folder)
        folder = pwd;
    end
    temporary = tempname(folder);
    cleanup = onCleanup(@() removeTemporary(temporary)); %#ok<NASGU>
    [file, message] = fopen(temporary, 'wb');
    if file < 0
        error('ShiftPlanner:WriteFailed', 'Could not create the output file: %s', message);
    end
    closeFile = onCleanup(@() closeIfOpen(file));
    bytes = uint8(unicode2native(char(text), 'UTF-8'));
    if addBOM
        bytes = [uint8([239, 187, 191]), bytes];
    end
    written = fwrite(file, bytes, 'uint8');
    closed = fclose(file);
    clear closeFile
    if written ~= numel(bytes) || closed ~= 0
        error('ShiftPlanner:WriteFailed', 'Could not finish writing the output file.');
    end
    [moved, message] = movefile(temporary, filename, 'f');
    if ~moved
        error('ShiftPlanner:WriteFailed', 'Could not save the output file: %s', message);
    end
end

function closeIfOpen(file)
    if ~isempty(fopen(file))
        fclose(file);
    end
end

function removeTemporary(filename)
    if isfile(filename)
        delete(filename);
    end
end
