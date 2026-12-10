classdef ProtocolLauncher < symphonyui.ui.Module
    % Protocol Launcher: a saved, editable list of favorite protocols.
    %
    %   Click a protocol name to select it in the main window (no run).
    %   Click the red record button next to it to select it and record
    %   immediately with its last-used parameters (this session's cached
    %   values, the same ones the main Protocol dropdown restores).
    %
    %   "Edit list" lets you add, remove and reorder protocols. The list is
    %   saved with setpref('fortenbachlab', 'ProtocolLauncherList').
    %
    %   The bottom panel holds the Holding Potential controls (device
    %   background table and amp presets) from HoldingPotentialModule.
    %
    %   Requires SymphonyApp to call setAppApi() on the module (added in
    %   SymphonyApp.launchModule / preloadModules).

    properties (Constant, Access = private)
        PREF_GROUP = 'fortenbachlab'
        PREF_KEY = 'ProtocolLauncherList'
    end

    properties (Access = private)
        appApi              % struct of function handles from SymphonyApp
        protocolIds cell = {}   % saved list (class names), in display order
        isRunning logical = false

        % Protocol list UI
        editToggle
        statusLabel
        rowsGrid
        rowNameButtons cell = {}
        rowRecordButtons cell = {}
        editPanel
        editListBox
        addDropDown

        % Holding potential UI (from HoldingPotentialModule)
        devices = {}
        deviceListeners = {}
        deviceTable
        customField
        ampStatusLabel
    end

    methods

        function setAppApi(obj, api)
            obj.appApi = api;
        end

        function createUi(obj, figureHandle)
            figureHandle.Name = 'Protocol Launcher';
            figureHandle.Position(3:4) = [400 600];

            mainGrid = uigridlayout(figureHandle, [3 1], ...
                'RowHeight', {28, '1x', 250}, 'Padding', [6 6 6 6], 'RowSpacing', 6);

            % --- Header ---
            header = uigridlayout(mainGrid, [1 3], ...
                'ColumnWidth', {'fit', '1x', 80}, 'Padding', [0 0 0 0]);
            header.Layout.Row = 1;
            uilabel(header, 'Text', 'Protocols', 'FontWeight', 'bold');
            obj.statusLabel = uilabel(header, 'Text', '', ...
                'FontColor', [0.4 0.4 0.4], 'HorizontalAlignment', 'right');
            obj.editToggle = uibutton(header, 'state', 'Text', 'Edit list', ...
                'ValueChangedFcn', @(~,~)obj.onEditToggled());

            % --- Protocol rows (normal mode) ---
            obj.rowsGrid = uigridlayout(mainGrid, [1 2], ...
                'ColumnWidth', {'1x', 40}, 'RowHeight', {28}, ...
                'Padding', [2 2 2 2], 'RowSpacing', 4, 'ColumnSpacing', 4, ...
                'Scrollable', 'on');
            obj.rowsGrid.Layout.Row = 2;

            % --- Editor (edit mode), same grid cell, hidden by default ---
            obj.editPanel = uipanel(mainGrid, 'BorderType', 'none', 'Visible', 'off');
            obj.editPanel.Layout.Row = 2;
            eg = uigridlayout(obj.editPanel, [2 2], ...
                'RowHeight', {'1x', 28}, 'ColumnWidth', {'1x', 80}, 'Padding', [0 0 0 0]);
            obj.editListBox = uilistbox(eg, 'Items', {}, 'Multiselect', 'off');
            obj.editListBox.Layout.Row = 1;
            obj.editListBox.Layout.Column = 1;
            bg = uigridlayout(eg, [4 1], 'RowHeight', {28, 28, 28, '1x'}, 'Padding', [0 0 0 0]);
            bg.Layout.Row = 1;
            bg.Layout.Column = 2;
            uibutton(bg, 'Text', 'Move up', 'ButtonPushedFcn', @(~,~)obj.onMove(-1));
            uibutton(bg, 'Text', 'Move down', 'ButtonPushedFcn', @(~,~)obj.onMove(1));
            uibutton(bg, 'Text', 'Remove', 'ButtonPushedFcn', @(~,~)obj.onRemove());
            obj.addDropDown = uidropdown(eg, 'Items', {'(no protocols found)'});
            obj.addDropDown.Layout.Row = 2;
            obj.addDropDown.Layout.Column = 1;
            addBtn = uibutton(eg, 'Text', 'Add', 'ButtonPushedFcn', @(~,~)obj.onAdd());
            addBtn.Layout.Row = 2;
            addBtn.Layout.Column = 2;

            % --- Holding potential (bottom) ---
            hp = uipanel(mainGrid, 'Title', 'Holding Potential');
            hp.Layout.Row = 3;
            hg = uigridlayout(hp, [3 1], 'RowHeight', {'1x', 30, 30}, ...
                'Padding', [6 4 6 4], 'RowSpacing', 6);

            obj.deviceTable = uitable(hg, ...
                'ColumnName', {'Device', 'Background', 'Units'}, ...
                'ColumnEditable', [false true false], ...
                'ColumnWidth', {'1x', 80, 60}, ...
                'CellEditCallback', @(src, evt)obj.onCellEdit(src, evt));
            obj.deviceTable.Layout.Row = 1;

            pg1 = uigridlayout(hg, [1 4], 'ColumnWidth', {'fit', 'fit', 'fit', '1x'}, ...
                'Padding', [0 0 0 0], 'ColumnSpacing', 6);
            pg1.Layout.Row = 2;
            uibutton(pg1, 'Text', '-60 mV', 'ButtonPushedFcn', @(~,~)obj.applyAmpPreset(-60));
            uibutton(pg1, 'Text', '-40 mV', 'ButtonPushedFcn', @(~,~)obj.applyAmpPreset(-40));
            uibutton(pg1, 'Text', '0 mV', 'ButtonPushedFcn', @(~,~)obj.applyAmpPreset(0));
            obj.ampStatusLabel = uilabel(pg1, 'Text', '', ...
                'HorizontalAlignment', 'right', 'FontColor', [0.3 0.3 0.3]);

            pg2 = uigridlayout(hg, [1 3], 'ColumnWidth', {'fit', '1x', 'fit'}, ...
                'Padding', [0 0 0 0], 'ColumnSpacing', 6);
            pg2.Layout.Row = 3;
            uilabel(pg2, 'Text', 'Custom (mV):');
            obj.customField = uieditfield(pg2, 'numeric', 'Value', 0);
            uibutton(pg2, 'Text', 'Set', ...
                'ButtonPushedFcn', @(~,~)obj.applyAmpPreset(obj.customField.Value));
        end

    end

    methods (Access = protected)

        function willGo(obj)
            obj.protocolIds = obj.loadList();
            obj.rebuildRows();

            obj.devices = obj.getOutputDevices();
            obj.populateTable();
            obj.updateAmpStatus();
        end

        function bind(obj)
            bind@symphonyui.ui.Module(obj);
            obj.bindDevices();
            if ~isempty(obj.configurationService)
                obj.addListener(obj.configurationService, 'InitializedRig', ...
                    @obj.onServiceInitializedRig);
            end
        end

    end

    methods (Access = private)

        % ================= Protocol list =================

        function ids = loadList(obj)
            ids = {};
            try
                if ispref(obj.PREF_GROUP, obj.PREF_KEY)
                    ids = getpref(obj.PREF_GROUP, obj.PREF_KEY);
                end
            catch
            end
            if ischar(ids) || isstring(ids)
                ids = cellstr(ids);
            end
            if ~iscell(ids)
                ids = {};
            end
            ids = ids(:)';
        end

        function saveList(obj)
            setpref(obj.PREF_GROUP, obj.PREF_KEY, obj.protocolIds);
        end

        function protocols = availableProtocols(obj)
            protocols = struct('id', {}, 'displayName', {});
            if isempty(obj.appApi)
                return;
            end
            try
                protocols = obj.appApi.listProtocols();
            catch
                return;
            end
            if ~isempty(protocols)
                [~, order] = sort(lower({protocols.displayName}));
                protocols = protocols(order);
            end
        end

        function name = displayNameFor(~, id, protocols)
            name = '';
            if ~isempty(protocols)
                idx = find(strcmp({protocols.id}, id), 1);
                if ~isempty(idx)
                    name = protocols(idx).displayName;
                end
            end
            if isempty(name)
                % Fall back to the short class name
                parts = strsplit(id, '.');
                name = [parts{end} ' (not found)'];
            end
        end

        function rebuildRows(obj)
            delete(obj.rowsGrid.Children);
            obj.rowNameButtons = {};
            obj.rowRecordButtons = {};

            if isempty(obj.appApi)
                obj.statusLabel.Text = 'Not connected to SymphonyApp';
            end

            n = numel(obj.protocolIds);
            if n == 0
                obj.rowsGrid.RowHeight = {28};
                lbl = uilabel(obj.rowsGrid, 'Text', 'No protocols yet. Click "Edit list" to add some.', ...
                    'FontColor', [0.4 0.4 0.4]);
                lbl.Layout.Row = 1;
                lbl.Layout.Column = [1 2];
                return;
            end

            protocols = obj.availableProtocols();
            obj.rowsGrid.RowHeight = repmat({28}, 1, n);
            for i = 1:n
                id = obj.protocolIds{i};
                nb = uibutton(obj.rowsGrid, ...
                    'Text', obj.displayNameFor(id, protocols), ...
                    'HorizontalAlignment', 'left', ...
                    'Tooltip', ['Select ' id ' (does not run)'], ...
                    'ButtonPushedFcn', @(~,~)obj.onOpen(id));
                nb.Layout.Row = i;
                nb.Layout.Column = 1;
                rb = uibutton(obj.rowsGrid, ...
                    'Text', char(9679), 'FontSize', 16, 'FontColor', [0.85 0 0], ...
                    'Tooltip', 'Record with last-used settings', ...
                    'ButtonPushedFcn', @(~,~)obj.onRecord(id));
                rb.Layout.Row = i;
                rb.Layout.Column = 2;
                obj.rowNameButtons{i} = nb;
                obj.rowRecordButtons{i} = rb;
            end
            obj.updateHighlight();
        end

        function updateHighlight(obj)
            current = '';
            if ~isempty(obj.appApi)
                try current = obj.appApi.currentProtocolId(); catch, end
            end
            enable = matlab.lang.OnOffSwitchState(~obj.isRunning);
            for i = 1:numel(obj.rowNameButtons)
                nb = obj.rowNameButtons{i};
                rb = obj.rowRecordButtons{i};
                if ~isvalid(nb), continue; end
                if strcmp(obj.protocolIds{i}, current)
                    nb.FontWeight = 'bold';
                    nb.BackgroundColor = [0.85 0.92 1.0];
                else
                    nb.FontWeight = 'normal';
                    nb.BackgroundColor = [0.96 0.96 0.96];
                end
                nb.Enable = enable;
                rb.Enable = enable;
            end
            if obj.isRunning
                obj.statusLabel.Text = 'Recording...';
            elseif ~isempty(obj.appApi)
                obj.statusLabel.Text = '';
            end
        end

        function tf = checkReady(obj)
            tf = false;
            if isempty(obj.appApi)
                uialert(obj.getFigureHandle(), ...
                    'This module is not connected to SymphonyApp. Reopen it from the Modules menu.', ...
                    'Protocol Launcher');
                return;
            end
            if obj.isRunning || obj.appApi.isAcquiring()
                uialert(obj.getFigureHandle(), 'Acquisition already in progress.', 'Protocol Launcher');
                return;
            end
            tf = true;
        end

        function onOpen(obj, id)
            if ~obj.checkReady(), return; end
            try
                ok = obj.appApi.selectProtocol(id);
            catch x
                ok = false;
                uialert(obj.getFigureHandle(), x.message, 'Protocol Launcher');
            end
            if ~ok
                uialert(obj.getFigureHandle(), ...
                    sprintf('Could not select %s. Is it on the search path?', id), 'Protocol Launcher');
            end
            obj.updateHighlight();
        end

        function onRecord(obj, id)
            if ~obj.checkReady(), return; end
            try
                ok = obj.appApi.selectProtocol(id);
            catch x
                ok = false;
                uialert(obj.getFigureHandle(), x.message, 'Protocol Launcher');
            end
            if ~ok
                uialert(obj.getFigureHandle(), ...
                    sprintf('Could not select %s. Is it on the search path?', id), 'Protocol Launcher');
                obj.updateHighlight();
                return;
            end
            [canRecord, msg] = obj.appApi.canRecord();
            if ~canRecord
                uialert(obj.getFigureHandle(), msg, 'Cannot Record');
                obj.updateHighlight();
                return;
            end

            obj.isRunning = true;
            obj.updateHighlight();
            drawnow;
            cleanup = onCleanup(@()obj.afterRun()); %#ok<NASGU>
            obj.appApi.record();   % same path as the main Record button
        end

        function afterRun(obj)
            if ~isvalid(obj), return; end
            obj.isRunning = false;
            try obj.updateHighlight(); catch, end
        end

        % ---- Edit mode ----

        function onEditToggled(obj)
            editing = obj.editToggle.Value;
            if editing
                obj.refreshEditor();
                obj.rowsGrid.Visible = 'off';
                obj.editPanel.Visible = 'on';
                obj.editToggle.Text = 'Done';
            else
                obj.editPanel.Visible = 'off';
                obj.rowsGrid.Visible = 'on';
                obj.editToggle.Text = 'Edit list';
                obj.rebuildRows();
            end
        end

        function refreshEditor(obj, selectedIdx)
            protocols = obj.availableProtocols();
            names = cellfun(@(id)obj.displayNameFor(id, protocols), obj.protocolIds, ...
                'UniformOutput', false);
            set(obj.editListBox, 'Items', names, 'ItemsData', 1:numel(names));
            if nargin >= 2 && ~isempty(selectedIdx) && selectedIdx >= 1 && selectedIdx <= numel(names)
                obj.editListBox.Value = selectedIdx;
            elseif ~isempty(names)
                obj.editListBox.Value = 1;
            end

            if isempty(protocols)
                set(obj.addDropDown, 'Items', {'(no protocols found)'}, 'ItemsData', {''});
            else
                set(obj.addDropDown, 'Items', {protocols.displayName}, 'ItemsData', {protocols.id});
            end
        end

        function idx = selectedEditIndex(obj)
            idx = [];
            if ~isempty(obj.protocolIds) && ~isempty(obj.editListBox.Value)
                idx = obj.editListBox.Value;
            end
        end

        function onAdd(obj)
            id = obj.addDropDown.Value;
            if isempty(id)
                return;
            end
            if any(strcmp(obj.protocolIds, id))
                obj.refreshEditor(find(strcmp(obj.protocolIds, id), 1));
                return;
            end
            obj.protocolIds{end + 1} = id;
            obj.saveList();
            obj.refreshEditor(numel(obj.protocolIds));
        end

        function onRemove(obj)
            idx = obj.selectedEditIndex();
            if isempty(idx), return; end
            obj.protocolIds(idx) = [];
            obj.saveList();
            obj.refreshEditor(min(idx, numel(obj.protocolIds)));
        end

        function onMove(obj, delta)
            idx = obj.selectedEditIndex();
            if isempty(idx), return; end
            j = idx + delta;
            if j < 1 || j > numel(obj.protocolIds), return; end
            obj.protocolIds([idx j]) = obj.protocolIds([j idx]);
            obj.saveList();
            obj.refreshEditor(j);
        end

        % ================= Holding potential =================
        % Logic copied from HoldingPotentialModule.

        function d = getOutputDevices(obj)
            d = {};
            if ~isempty(obj.configurationService)
                try d = obj.configurationService.getOutputDevices(); catch, end
            end
        end

        function bindDevices(obj)
            obj.deviceListeners = {};
            for i = 1:numel(obj.devices)
                obj.deviceListeners{end + 1} = obj.addListener( ...
                    obj.devices{i}, 'background', 'PostSet', @obj.onDeviceSetBackground);
            end
        end

        function unbindDevices(obj)
            while ~isempty(obj.deviceListeners)
                obj.removeListener(obj.deviceListeners{1});
                obj.deviceListeners(1) = [];
            end
        end

        function populateTable(obj)
            n = numel(obj.devices);
            if n == 0
                obj.deviceTable.Data = {};
                return;
            end
            data = cell(n, 3);
            for i = 1:n
                d = obj.devices{i};
                data{i, 1} = d.name;
                data{i, 2} = d.background.quantity;
                data{i, 3} = d.background.displayUnits;
            end
            obj.deviceTable.Data = data;
        end

        function onCellEdit(obj, ~, evt)
            row = evt.Indices(1);
            col = evt.Indices(2);
            if col ~= 2
                return;
            end
            newVal = evt.NewData;
            if ischar(newVal) || isstring(newVal)
                newVal = str2double(newVal);
            end
            if isnan(newVal)
                obj.populateTable();
                return;
            end
            obj.setDeviceBackground(obj.devices{row}, newVal, 'Background Error');
        end

        function dev = findAmpDevice(obj)
            dev = [];
            for i = 1:numel(obj.devices)
                if contains(obj.devices{i}.name, 'Amp', 'IgnoreCase', true)
                    dev = obj.devices{i};
                    return;
                end
            end
        end

        function applyAmpPreset(obj, mV)
            dev = obj.findAmpDevice();
            if isempty(dev)
                uialert(obj.getFigureHandle(), 'No amplifier device found.', 'Preset Error');
                return;
            end
            obj.setDeviceBackground(dev, mV, 'Preset Error');
        end

        function setDeviceBackground(obj, device, value, errTitle)
            oldBackground = device.background;
            device.background = symphonyui.core.Measurement(value, device.background.displayUnits);
            try
                device.applyBackground();
            catch x
                device.background = oldBackground;
                obj.populateTable();
                uialert(obj.getFigureHandle(), x.message, errTitle);
                return;
            end
            if ismethod(device, 'availableModes')
                for i = 1:numel(device.availableModes)
                    mode = device.availableModes{i};
                    b = device.getBackgroundForMode(mode);
                    device.setBackgroundForMode(mode, ...
                        symphonyui.core.Measurement(value, b.displayUnits));
                end
            end
            obj.populateTable();
            obj.updateAmpStatus();
        end

        function updateAmpStatus(obj)
            dev = obj.findAmpDevice();
            if isempty(dev)
                obj.ampStatusLabel.Text = '(no amp found)';
                return;
            end
            obj.ampStatusLabel.Text = sprintf('%s: %g %s', dev.name, ...
                dev.background.quantity, dev.background.displayUnits);
        end

        function onServiceInitializedRig(obj, ~, ~)
            obj.unbindDevices();
            obj.devices = obj.getOutputDevices();
            obj.populateTable();
            obj.updateAmpStatus();
            obj.bindDevices();
        end

        function onDeviceSetBackground(obj, ~, ~)
            obj.populateTable();
            obj.updateAmpStatus();
        end

    end

end
