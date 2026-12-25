function tests = test_schedule_matlab
%TEST_SCHEDULE_MATLAB Regression tests for the MATLAB scheduling entry point.
    tests = functiontests(localfunctions);
end

function testShippedExamples(testCase)
    root = fileparts(fileparts(mfilename('fullpath')));
    examples = {'community-clinic.json', 'festival.json', 'support-rotation.json'};
    expectedCounts = [5, 65, 21];
    for index = 1:numel(examples)
        result = solve_schedule(fullfile(root, 'examples', examples{index}));
        verifyEqual(testCase, result.status, 'feasible', result.message);
        verifyEqual(testCase, height(result.schedule), expectedCounts(index));
        verifyEqual(testCase, result.schedule.Required, result.schedule.Assigned);
    end
end

function testOvernightRestAndGroupCoverage(testCase)
    data = jsondecode(['{"start_date":"2026-05-01","days":2,' ...
        '"rules":{"min_rest_minutes":121},' ...
        '"people":[{"name":"Zoë & André","size":2,"min_days":2,"max_days":2}],' ...
        '"shifts":[{"id":"night","label":"Nuit","date":"2026-05-01","start_time":"22:00","end_time":"06:00","required":2},' ...
        '{"id":"morning","label":"Matin","date":"2026-05-02","start_time":"08:00","end_time":"12:00","required":2}]}']);
    blocked = solve_schedule(data);
    verifyEqual(testCase, blocked.status, 'infeasible');
    data.rules.min_rest_minutes = 120;
    allowed = solve_schedule(data);
    verifyEqual(testCase, allowed.status, 'feasible', allowed.message);
    verifyEqual(testCase, allowed.schedule.EndDate(1), "2026-05-02");
    verifyEqual(testCase, allowed.workload.WorkedDays, 2);
    verifyEqual(testCase, allowed.schedule.People(1), "Zoë & André (×2)");
end

function testEmptyProjectAndStrictUTF8Export(testCase)
    data = jsondecode('{"start_date":"2026-05-01","days":1,"people":[],"shifts":[]}');
    result = solve_schedule(data);
    verifyEqual(testCase, result.status, 'feasible');
    verifyEqual(testCase, height(result.schedule), 0);

    root = fileparts(fileparts(mfilename('fullpath')));
    clinic = solve_schedule(fullfile(root, 'examples', 'community-clinic.json'));
    destination = [tempname, '.csv'];
    cleanup = onCleanup(@() deleteIfPresent(destination)); %#ok<NASGU>
    write_schedule_csv(destination, clinic.schedule);
    output = read_schedule_text(destination);
    verifyTrue(testCase, contains(output, 'Élodie'));
end

function testInvalidShiftID(testCase)
    data = jsondecode(['{"start_date":"2026-05-01","days":1,"shifts":[],' ...
        '"people":[{"name":"Camille","unavailable":["missing"]}]}']);
    verifyError(testCase, @() solve_schedule(data), 'ShiftPlanner:InvalidInput');
end

function deleteIfPresent(path)
    if isfile(path)
        delete(path);
    end
end
