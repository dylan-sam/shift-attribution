function mjf_horaires_gui
%MJF_HORAIRES_GUI Modifier et résoudre un projet d'horaires JSON en UTF-8.
%   L'éditeur charge le même format que l'application Python. Les tableaux
%   et le bouton d'export affichent uniquement le dernier résultat vérifié.
    root = fileparts(mfilename('fullpath'));
    window = uifigure('Name', 'Générateur d''horaires', 'Position', [160, 100, 1050, 700]);
    layout = uigridlayout(window, [4, 1]);
    layout.RowHeight = {36, '1x', 32, '1x'};

    controls = uigridlayout(layout, [1, 7]);
    controls.Padding = [0, 0, 0, 0];
    controls.ColumnWidth = {170, 115, 115, '1x', 86, 125, 110};
    examples = uidropdown(controls, 'Items', {'Clinique', 'Assistance 24 h', 'Festival (Montreux)'}, ...
        'ItemsData', {'community-clinic', 'support-rotation', 'festival'}, ...
        'ValueChangedFcn', @(~, ~) loadExample());
    uibutton(controls, 'Text', 'Ouvrir JSON', 'ButtonPushedFcn', @(~, ~) openProject());
    uibutton(controls, 'Text', 'Enregistrer JSON', 'ButtonPushedFcn', @(~, ~) saveProject());
    limitLabel = uilabel(controls, 'Text', 'Temps de calcul maximal (s)', 'HorizontalAlignment', 'right');
    limitLabel.Layout.Column = 4;
    timeLimit = uieditfield(controls, 'numeric', 'Value', 30);
    generate = uibutton(controls, 'Text', 'Générer l''horaire', 'ButtonPushedFcn', @(~, ~) runSolver());
    export = uibutton(controls, 'Text', 'Exporter CSV', 'Enable', 'off', ...
        'ButtonPushedFcn', @(~, ~) exportSchedule());

    editor = uitextarea(layout, 'FontName', 'Monospaced', 'FontSize', 12, ...
        'ValueChangedFcn', @(~, ~) projectChanged());
    status = uilabel(layout, 'Text', '');
    status.Tooltip = '';
    results = uitabgroup(layout);
    scheduleTab = uitab(results, 'Title', 'Horaire');
    workloadTab = uitab(results, 'Title', 'Jours travaillés');
    schedule = uitable(uigridlayout(scheduleTab, [1, 1]));
    workload = uitable(uigridlayout(workloadTab, [1, 1]));
    lastResult = [];
    draftChanged = false;
    activeExample = examples.Value;
    window.CloseRequestFcn = @(~, ~) closeWindow();
    loadExample();

    function loadExample()
        if ~canReplace()
            examples.Value = activeExample;
            return
        end
        file = fullfile(root, 'examples', [examples.Value, '.json']);
        if loadFile(file)
            activeExample = examples.Value;
        else
            examples.Value = activeExample;
        end
    end

    function openProject()
        if ~canReplace()
            return
        end
        [file, folder] = uigetfile('*.json', 'Ouvrir un projet UTF-8');
        if ~isequal(file, 0)
            loadFile(fullfile(folder, file));
        end
    end

    function loaded = loadFile(filename)
        loaded = false;
        try
            text = read_schedule_text(filename);
            jsondecode(text); % Keep the current draft if the new file is invalid.
        catch problem
            showError(problem);
            return
        end
        editor.Value = regexp(text, '\r\n|\n|\r', 'split').';
        clearResult();
        draftChanged = false;
        setStatus('Projet chargé. Modifiez le JSON ou générez un horaire.');
        loaded = true;
    end

    function saveProject()
        [file, folder] = uiputfile('*.json', 'Enregistrer le projet UTF-8', 'projet-horaire.json');
        if isequal(file, 0)
            return
        end
        try
            write_schedule_text(fullfile(folder, file), editorText(), false);
            draftChanged = false;
            setStatus('Projet enregistré.');
        catch problem
            showError(problem);
        end
    end

    function projectChanged()
        clearResult();
        draftChanged = true;
        setStatus('Projet modifié. Générez un horaire pour actualiser les résultats.');
    end

    function clearResult()
        lastResult = [];
        schedule.Data = table();
        workload.Data = table();
        export.Enable = 'off';
    end

    function runSolver()
        clearResult();
        generate.Enable = 'off';
        enableButton = onCleanup(@() set(generate, 'Enable', 'on')); %#ok<NASGU>
        setStatus('Recherche d''un horaire faisable…');
        drawnow limitrate nocallbacks
        try
            data = jsondecode(editorText());
            lastResult = solve_schedule(data, timeLimit.Value);
        catch problem
            showError(problem);
            return
        end
        setStatus(lastResult.message);
        if strcmp(lastResult.status, 'feasible')
            schedule.Data = lastResult.schedule;
            workload.Data = lastResult.workload;
            results.SelectedTab = scheduleTab;
            export.Enable = 'on';
        end
    end

    function exportSchedule()
        if isempty(lastResult) || ~strcmp(lastResult.status, 'feasible')
            return
        end
        [file, folder] = uiputfile('*.csv', 'Exporter l''horaire UTF-8', 'schedule.csv');
        if isequal(file, 0)
            return
        end
        try
            write_schedule_csv(fullfile(folder, file), lastResult.schedule);
            setStatus('Horaire exporté.');
        catch problem
            showError(problem);
        end
    end

    function text = editorText()
        text = char(strjoin(string(editor.Value), newline));
    end

    function setStatus(message)
        status.Text = message;
        status.Tooltip = message;
    end

    function showError(problem)
        setStatus(problem.message);
        uialert(window, problem.message, 'Erreur de planification');
    end

    function answer = canReplace()
        answer = ~draftChanged || strcmp(uiconfirm(window, ...
            'Abandonner les modifications non enregistrées ?', 'Projet modifié', ...
            'Options', {'Abandonner', 'Annuler'}, 'DefaultOption', 2, 'CancelOption', 2), 'Abandonner');
    end

    function closeWindow()
        if canReplace()
            delete(window);
        end
    end
end
