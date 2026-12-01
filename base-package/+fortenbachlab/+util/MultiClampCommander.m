classdef MultiClampCommander < handle
    % MULTICLAMPCOMMANDER  Read-only access to MultiClamp 700B Commander
    % settings that the amplifier telegraph does not carry: Rs compensation
    % (enable, correction %, prediction %, bandwidth), whole-cell dials and
    % their enable switch, Cp fast/slow, pipette offset, holding, leak
    % subtraction, oscillation killer, and in I-Clamp bridge balance and
    % neutralization.
    %
    %   mcc = fortenbachlab.util.MultiClampCommander(channel)
    %   mcc = fortenbachlab.util.MultiClampCommander(channel, serial, timeoutMs, dllPath)
    %   s   = mcc.read();                    % s.ok, s.error, s.raw (API values)
    %   p   = mcc.epochParameters(s, 'Amp1'); % {name, value; ...} in standard units
    %   txt = fortenbachlab.util.MultiClampCommander.compare(s0, s1)
    %
    % Talks to Commander through FortenbachLab.MultiClampCommander.dll (next to
    % this file): a .NET wrapper, built from MultiClampCommanderReader.cs, of
    % the vendor's AxMultiClampMsg API. Only Get functions are called, so
    % nothing here changes an amplifier setting. Commander must be running.

    properties (SetAccess = private)
        description = ''   % e.g. '700B serial 00123456 channel 1'
        available = ''     % every channel Commander reported
        channel = 1
        reader = []
    end

    properties (Constant)
        ASSEMBLY = 'FortenbachLab.MultiClampCommander.dll'
        % settings compared between preparing and completing an epoch, with
        % the tolerance below which a difference is read as unchanged
        WATCH = {'mode', 0; 'rsCompEnable', 0; 'rsCompCorrection', 0.05; ...
                 'rsCompPrediction', 0.05; 'rsCompBandwidth', 1; ...
                 'wholeCellCompEnable', 0; 'wholeCellCompCap', 1e-14; ...
                 'wholeCellCompResist', 1e4; 'fastCompCap', 1e-14; ...
                 'slowCompCap', 1e-14; 'holdingEnable', 0; 'holding', 1e-5; ...
                 'pipetteOffset', 1e-4; 'leakSubEnable', 0; ...
                 'bridgeBalEnable', 0; 'bridgeBalResist', 1e4}
    end

    methods
        function obj = MultiClampCommander(channel, serial, timeoutMs, dllPath)
            if nargin < 1 || isempty(channel), channel = 1; end
            if nargin < 2 || isempty(serial), serial = ''; end
            if nargin < 3 || isempty(timeoutMs), timeoutMs = 1000; end
            if nargin < 4 || isempty(dllPath), dllPath = ''; end
            here = fileparts(mfilename('fullpath'));
            NET.addAssembly(fullfile(here, obj.ASSEMBLY));
            obj.channel = channel;
            obj.reader = FortenbachLab.MultiClampCommanderReader( ...
                uint32(channel), serial, uint32(timeoutMs), dllPath);
            obj.description = char(obj.reader.Description);
            obj.available = char(obj.reader.Available);
        end

        function s = read(obj)
            % Current settings. s.raw holds the API's values (SI; percent for
            % Rs correction/prediction; 0/1 for switches). A value that could
            % not be read is absent and s.error says why.
            s = struct('ok', false, 'error', '', 'raw', struct(), 'time', now);
            ok = obj.reader.Read();
            names = obj.reader.Names;
            vals = double(obj.reader.Values);
            for i = 1:names.Length
                if ~isnan(vals(i))
                    s.raw.(char(names(i))) = vals(i);
                end
            end
            s.ok = logical(ok);
            s.error = char(obj.reader.Error);
        end

        function p = epochParameters(obj, s, prefix)
            % {name, value} pairs for epoch.addParameter, in the units used by
            % the existing telegraph parameters (pF, MOhm, mV, Hz, us, %).
            p = fortenbachlab.util.MultiClampCommander.toParameters(s, prefix, obj.description);
        end

        function delete(obj)
            try
                if ~isempty(obj.reader), obj.reader.Dispose(); end
            catch
            end
        end
    end

    methods (Static)
        function p = toParameters(s, prefix, description)
            % The conversion behind epochParameters: a read (s) -> {name,
            % value} pairs in pF, MOhm, mV, pA, Hz, us and %.
            r = s.raw;
            p = {[prefix '_mccAmplifier'], description};
            if s.ok
                p(end+1, :) = {[prefix '_mccStatus'], 'ok'};
            else
                p(end+1, :) = {[prefix '_mccStatus'], ...
                    fortenbachlab.util.MultiClampCommander.clip(s.error)};
            end
            modes = {'VClamp', 'IClamp', 'I0'};
            if isfield(r, 'mode') && r.mode >= 0 && r.mode <= 2
                p(end+1, :) = {[prefix '_mccMode'], modes{r.mode + 1}};
            end
            % {API name, parameter suffix, scale, kind}
            map = {
                'rsCompEnable',         '_rsCompEnable',              1,    'bool'
                'rsCompCorrection',     '_rsCompCorrection_pct',      1,    'num'
                'rsCompPrediction',     '_rsCompPrediction_pct',      1,    'num'
                'rsCompBandwidth',      '_rsCompBandwidth_Hz',        1,    'num'
                'wholeCellCompEnable',  '_wholeCellCompEnable',       1,    'bool'
                'wholeCellCompCap',     '_wholeCellCompCap_pF',       1e12, 'num'
                'wholeCellCompResist',  '_wholeCellCompResist_MOhm',  1e-6, 'num'
                'fastCompCap',          '_fastCompCap_pF',            1e12, 'num'
                'fastCompTau',          '_fastCompTau_us',            1e6,  'num'
                'slowCompCap',          '_slowCompCap_pF',            1e12, 'num'
                'slowCompTau',          '_slowCompTau_us',            1e6,  'num'
                'slowCompTauX20Enable', '_slowCompTauX20Enable',      1,    'bool'
                'pipetteOffset',        '_pipetteOffset_mV',          1e3,  'num'
                'holdingEnable',        '_mccHoldingEnable',          1,    'bool'
                'leakSubEnable',        '_leakSubEnable',             1,    'bool'
                'leakSubResist',        '_leakSubResist_MOhm',        1e-6, 'num'
                'oscKillerEnable',      '_oscKillerEnable',           1,    'bool'
                'bridgeBalEnable',      '_bridgeBalEnable',           1,    'bool'
                'bridgeBalResist',      '_bridgeBalResist_MOhm',      1e-6, 'num'
                'neutralizationEnable', '_neutralizationEnable',      1,    'bool'
                'neutralizationCap',    '_neutralizationCap_pF',      1e12, 'num'};
            for i = 1:size(map, 1)
                if isfield(r, map{i, 1})
                    v = r.(map{i, 1}) * map{i, 3};
                    if strcmp(map{i, 4}, 'bool'), v = logical(v); end
                    p(end+1, :) = {[prefix map{i, 2}], v}; %#ok<AGROW>
                end
            end
            % holding: volts in V-Clamp, amps in I-Clamp
            if isfield(r, 'holding') && isfield(r, 'mode')
                if r.mode == 0
                    p(end+1, :) = {[prefix '_mccHolding_mV'], r.holding * 1e3};
                elseif r.mode == 1
                    p(end+1, :) = {[prefix '_mccHolding_pA'], r.holding * 1e12};
                end
            end
        end

        function txt = compare(s0, s1)
            % Settings that differ between two reads, as 'name a -> b; ...'
            % ('' when nothing watched changed or either read is missing).
            txt = '';
            if isempty(s0) || isempty(s1), return; end
            w = fortenbachlab.util.MultiClampCommander.WATCH;
            parts = {};
            for i = 1:size(w, 1)
                k = w{i, 1};
                a = isfield(s0.raw, k); b = isfield(s1.raw, k);
                if a && b
                    if abs(s0.raw.(k) - s1.raw.(k)) > w{i, 2}
                        parts{end+1} = sprintf('%s %g -> %g', k, s0.raw.(k), s1.raw.(k)); %#ok<AGROW>
                    end
                elseif a ~= b
                    parts{end+1} = sprintf('%s read only once', k); %#ok<AGROW>
                end
            end
            txt = strjoin(parts, '; ');
        end

        function t = clip(t)
            t = char(t);
            if numel(t) > 250, t = [t(1:247) '...']; end
        end
    end
end
