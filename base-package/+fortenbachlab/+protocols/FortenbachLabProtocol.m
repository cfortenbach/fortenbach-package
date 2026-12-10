classdef (Abstract) FortenbachLabProtocol < symphonyui.core.Protocol

    properties (Constant, Hidden)
        MIN_PRETIME_CELL_HEALTH = 50  % Minimum preTime (ms) required for cell health metrics
        % Cell health lead-in, prepended before preTime in protocols that
        % opt in (usesCellHealthLeadIn): 5 ms baseline + 20 ms test pulse +
        % 250 ms recovery so the cell returns to baseline before preTime.
        CELL_HEALTH_LEADIN_BASELINE_MS = 5
        CELL_HEALTH_LEADIN_PULSE_MS = 20
        CELL_HEALTH_LEADIN_RECOVERY_MS = 250
    end

    properties (Hidden, SetAccess = private)
        meaFileName
        isMeaRig
        startedRun
    end

    properties
        objective = '60x'  % Microscope objective (appears in property grid)
    end

    properties (Hidden)
        objectiveType = symphonyui.core.PropertyType('char', 'row', {'4x', '10x', '60x'})
    end

    properties (Hidden, Transient)
        ledCalibration  % fortenbachlab.util.LEDCalibration instance (shared)
        % Read-only MultiClamp Commander connections, one per amplifier
        % (containers.Map: device name -> fortenbachlab.util.MultiClampCommander,
        % or the reason it could not connect), and the settings read when each
        % queued epoch was prepared, oldest first, for the check made when the
        % epoch completes.
        mccReaders
        mccQueue = {}
    end

    methods
        function prepareRun(obj)
            prepareRun@symphonyui.core.Protocol(obj);

            obj.startedRun = false;

            % Initialize the LED calibration object if not already loaded.
            if isempty(obj.ledCalibration)
                try
                    obj.ledCalibration = fortenbachlab.util.LEDCalibration();
                catch
                    % Calibration file not available; leave empty.
                end
            end

            % (Amplifier telegraph parameters are saved per-epoch in
            % prepareEpoch via readMultiClampParameters.)

            % Commander settings the telegraph does not carry (Rs compensation
            % %, Cp fast/slow, pipette offset, ...) are read per epoch through
            % a read-only Commander connection; open it once here.
            obj.openMultiClampCommanders();
        end
        
        function prepareEpoch(obj, epoch)
            prepareEpoch@symphonyui.core.Protocol(obj, epoch);

            % Record the cell health lead-in so offline analysis can find
            % stimulus onset (= cellHealthLeadIn_ms + preTime).
            if obj.usesCellHealthLeadIn()
                epoch.addParameter('cellHealthLeadIn_ms', obj.leadInMs());
                epoch.addParameter('stimOnset_ms', obj.stimOnsetMs());
            end

            % Save amplifier telegraph parameters as explicit epoch
            % parameters. Note: Symphony's MultiClampDevice also merges
            % these into the response/stimulus configuration automatically
            % at the .NET level, but saving them as named epoch parameters
            % makes them easier to access during analysis.
            %
            % Raw SI values are saved alongside converted values in
            % standard electrophysiology units (pF, MOhm, Hz).
            snaps = struct('prefix', {}, 's', {});
            try
                amps = obj.rig.getDeviceNames('Amp');
                for k = 1:numel(amps)
                    device = obj.rig.getDevice(amps{k});
                    prefix = amps{k};  % e.g. 'Amp1'

                    % Save holding potential (device background) set via
                    % the HoldingPotentialModule or BackgroundControl.
                    try
                        bg = device.background;
                        epoch.addParameter([prefix '_holdingPotential'], bg.quantity);
                        epoch.addParameter([prefix '_holdingPotentialUnits'], bg.displayUnits);
                    catch
                    end

                    try
                        params = obj.readMultiClampParameters(device);

                        % Save all raw telegraph values.
                        fields = fieldnames(params);
                        for j = 1:numel(fields)
                            val = params.(fields{j});
                            if isnumeric(val) && isscalar(val)
                                epoch.addParameter([prefix '_' fields{j}], val);
                            elseif ischar(val) && numel(val) < 100
                                epoch.addParameter([prefix '_' fields{j}], val);
                            end
                        end

                        % Save converted values in standard units.
                        epoch.addParameter([prefix '_membraneCapacitance_pF'], params.membraneCapacitance * 1e12);
                        epoch.addParameter([prefix '_seriesResistance_MOhm'], params.seriesResistance / 1e6);
                        epoch.addParameter([prefix '_lpfCutoff_Hz'], params.lpfCutoff);
                    catch
                    end

                    % Settings read from Commander itself (not telegraphed):
                    % Rs compensation enable/correction/prediction/bandwidth,
                    % whole-cell enable, Cp fast/slow, pipette offset, holding,
                    % leak subtraction. Never stops the epoch.
                    snaps(end+1) = obj.addCommanderParameters(epoch, prefix); %#ok<AGROW>
                end
            catch
            end
            obj.mccQueue{end+1} = snaps;

            % Save calibration and objective metadata.
            try
                epoch.addParameter('objective', obj.objective);
                if ~isempty(obj.ledCalibration)
                    f = obj.ledCalibration.getCalibrationFile();
                    if ~isempty(f)
                        [~, fname, ext] = fileparts(f);
                        epoch.addParameter('calibrationFile', [fname ext]);
                    end
                    try
                        epoch.addParameter('spotDiameter_mm', obj.ledCalibration.getSpotDiameter(obj.objective));
                    catch
                    end
                end
            catch
            end

         %   controllers = obj.rig.getDevices('Temperature Controller');
        %    if ~isempty(controllers)
         %       epoch.addResponse(controllers{1});
        %    end
            
            % This is for the MEA setup. Check if this is an MEA rig on the
            % first epoch.
            %if ~obj.startedRun
            %    obj.startedRun = true;
            %    obj.isMeaRig = false; % Default
            %    obj.meaFileName = ''; % Default
                
             %   % Check if this is an MEA rig.
             %   mea = obj.rig.getDevices('MEA');
            %    if ~isempty(mea)
            %        obj.isMeaRig = true;
                    
            %        mea = mea{1};
            %        % Try to pull the output file name from the server.
%            %         fname = mea.getFileName(30);
                    
             %       % New tests:
             %       mea.start();
             %       fname = char(mea.fileName);
                    
             %       if ~isempty(fname)
             %           obj.meaFileName = char(fname);
             %       else
             %           obj.meaFileName = '';
             %       end
                    
             %       % Persist the file name
             %       if ~isempty(fname) && ~isempty(obj.persistor)
             %           try
             %               eb = obj.persistor.currentEpochBlock;
             %               if ~isempty(eb)
             %                   eb.setProperty('dataFileName', char(fname))
             %               end
             %           catch
             %           end
            %        end
             %   end
            %end
            
            % Persist the file name to the epoch if it's an MEA rig.
            %if obj.isMeaRig
            %    try
            %        epoch.addParameter('dataFileName', obj.meaFileName);
                    
                    % Create the external trigger to the MEA DAQ.
            %        triggers = obj.rig.getDevices('ExternalTrigger');
            %        if ~isempty(triggers)
            %            epoch.addStimulus(triggers{1}, obj.createTriggerStimulus(triggers{1}));
            %        end
            %    catch ME
            %        disp(ME.message);
            %    end
            %end
        end
        
        function stim = createTriggerStimulus(obj, trigger_device)
            gen = symphonyui.builtin.stimuli.PulseGenerator();
            
            % if strcmp(trigger_device.background.displayUnits,'V') 
            %     amplitude = 5;
            %     units = 'V';
            % else
            %     amplitude = 1;
            %     units = symphonyui.core.Measurement.UNITLESS;
            % end
            
            % % Ensure that pre/stim/tail time are defined.
            % if isprop(obj, 'preTime')
            %     preT = obj.preTime;
            % else
            %     preT = 50;
            % end
            
            % if isprop(obj, 'tailTime')
            %     tailT = obj.tailTime;
            % else
            %     tailT = 50;
            % end
            
            % if isprop(obj, 'stimTime')
            %     stimT = obj.stimTime;
            % else
            %     stimT = 0;
            % end
            % total_time = max(100, preT + stimT + tailT);
            
            % gen.preTime = 0;
            % gen.stimTime = total_time - 1;
            % gen.tailTime = 1;
            % gen.amplitude = amplitude;
            % gen.mean = 0;
            % gen.sampleRate = obj.sampleRate;
            % gen.units = units; %symphonyui.core.Measurement.UNITLESS;
            
            % stim = gen.generate();
        end
        
        function setLedBackground(obj, ledDeviceName, targetMean)
            % SETLEDBACKGROUND  Safely set the LED background with ramp-up.
            %
            %   setLedBackground(obj, ledDeviceName, targetMean)
            %
            % If the LED background is currently 0 and the target is nonzero,
            % this ramps the background up in steps to avoid a sudden onset
            % transient that can saturate photoreceptors or cause artifacts.
            %
            % Call this in prepareRun() instead of directly setting
            % device.background.

            device = obj.rig.getDevice(ledDeviceName);
            units = device.background.displayUnits;
            currentMean = device.background.quantity;

            if targetMean == currentMean
                return;
            end

            % If ramping from 0 (or near 0) to a significant background,
            % step up in increments to allow adaptation.
            if currentMean < 0.01 && targetMean > 0.5
                nSteps = 5;
                stepValues = linspace(currentMean, targetMean, nSteps + 1);
                for i = 2:nSteps  % skip first (current) and last (set below)
                    device.background = symphonyui.core.Measurement(stepValues(i), units);
                    pause(0.2);  % 200 ms per step = ~1 second total ramp
                end
            end

            % Set the final target background.
            device.background = symphonyui.core.Measurement(targetMean, units);
        end

        function ndf = getCurrentNDF(obj)
            % Get the current NDF value from the filter wheel device.
            % Returns 0 if no filter wheel is present.
            ndf = 0;
            try
                devices = obj.rig.getDevices('FilterWheel');
                if ~isempty(devices)
                    ndf = devices{1}.getConfigurationSetting('NDF');
                end
            catch
            end
        end

        function params = readMultiClampParameters(~, device)
            % READMULTICLAMPPARAMETERS  Read amplifier telegraph parameters
            % from a MultiClampDevice via the .NET interop layer.
            %
            %   params = readMultiClampParameters(obj, device)
            %
            % Returns a struct with fields:
            %   operatingMode               'VClamp', 'IClamp', or 'I0'
            %   membraneCapacitance         Whole-cell capacitance (F)
            %   seriesResistance            Series resistance (Ohm)
            %   scaleFactor, scaleFactorUnits
            %   alpha                       Gain
            %   lpfCutoff                   Lowpass filter cutoff (Hz)
            %   externalCommandSensitivity
            %   externalCommandSensitivityUnits
            %
            % MultiClampDevice does NOT use getConfigurationSettingDescriptors().
            % Instead, its telegraph parameters are accessed through
            % CurrentDeviceOutputParameters.Data on the .NET cobj.
            %
            % Note: these parameters are also automatically merged into
            % each epoch's response/stimulus configuration at the .NET
            % level (key: 'MultiClampDeviceConfiguration'), so they ARE
            % saved with recordings even without this explicit read.

            params = struct();

            % Try output parameters first (primary telegraph channel).
            if device.cobj.HasDeviceOutputParameters()
                data = device.cobj.CurrentDeviceOutputParameters.Data;
            elseif device.cobj.HasDeviceInputParameters()
                data = device.cobj.CurrentDeviceInputParameters.Data;
            else
                error('fortenbachlab:noTelegraph', ...
                    'No MultiClamp telegraph parameters available. Is Commander open?');
            end

            params.operatingMode = char(data.OperatingMode.ToString());
            params.membraneCapacitance = double(data.MembraneCapacitance);
            params.seriesResistance = double(data.SeriesResistance);
            params.scaleFactor = double(data.ScaleFactor);
            params.scaleFactorUnits = char(data.ScaleFactorUnits.ToString());
            params.alpha = double(data.Alpha);
            params.lpfCutoff = double(data.LPFCutoff);
            params.externalCommandSensitivity = double(data.ExternalCommandSensitivity);
            params.externalCommandSensitivityUnits = char(data.ExternalCommandSensitivityUnits.ToString());
            params.hardwareType = char(data.HardwareType.ToString());

            % 700B-specific fields.
            try
                params.secondaryAlpha = double(data.SecondaryAlpha);
                params.secondaryLPFCutoff = double(data.SecondaryLPFCutoff);
            catch
            end
        end

        function ensureCalibrationLoaded(obj)
            % Lazy-load the LED calibration so that dependent property
            % getters (evaluated by the property grid before prepareRun)
            % can return real photon-flux values.
            if isempty(obj.ledCalibration)
                try
                    obj.ledCalibration = fortenbachlab.util.LEDCalibration();
                catch ex
                    fprintf(2, 'ensureCalibrationLoaded FAILED: %s\n', ex.message);
                end
            end
        end

        function flux = getPhotonFlux(obj, voltage, ndf)
            % Compute photon flux for a given LED voltage and NDF.
            %   flux = getPhotonFlux(obj, voltage, ndf)
            %   Returns photons/cm2/s, or NaN if calibration unavailable.
            obj.ensureCalibrationLoaded();
            if isempty(obj.ledCalibration)
                flux = NaN;
                return;
            end
            flux = obj.ledCalibration.voltageToFlux(voltage, ndf, obj.objective);
        end

        function str = getPhotonFluxString(obj, voltage, ndf)
            % Return a formatted photon flux string.
            obj.ensureCalibrationLoaded();
            if isempty(obj.ledCalibration)
                str = 'calibration not loaded';
                return;
            end
            str = obj.ledCalibration.fluxString(voltage, ndf, obj.objective);
        end

        function stim = createStimulusFromArray(obj, data, units)
            % CREATESTIMULUSFROMARRAY  Wrap a raw numeric waveform into a
            % Symphony stimulus object suitable for epoch.addStimulus().
            import Symphony.Core.*;
            params = NET.createGeneric('System.Collections.Generic.Dictionary', ...
                {'System.String', 'System.Object'});
            measurements = Measurement.FromArray(data, units);
            rate = Measurement(obj.sampleRate, 'Hz');
            output = OutputData(measurements, rate);
            cobj = RenderedStimulus(class(obj), params, output);
            stim = symphonyui.core.Stimulus(cobj);
        end

        function completeEpoch(obj, epoch)
            completeEpoch@symphonyui.core.Protocol(obj, epoch);
            % Read Commander again now the epoch is recorded: epochs are
            % prepared ahead of acquisition, so this brackets the recording.
            obj.checkCommanderAfterEpoch(epoch);
        end

        % ------------------------------------------------------------------
        %  MultiClamp Commander settings (read-only)
        % ------------------------------------------------------------------

        function openMultiClampCommanders(obj)
            % OPENMULTICLAMPCOMMANDERS  Open, once, a read-only Commander
            % connection per amplifier. A failure is kept as text, recorded
            % with every epoch as <Amp>_mccStatus, and retried next run.
            obj.mccQueue = {};
            if isempty(obj.mccReaders) || ~isa(obj.mccReaders, 'containers.Map')
                obj.mccReaders = containers.Map('KeyType', 'char', 'ValueType', 'any');
            end
            try
                amps = obj.rig.getDeviceNames('Amp');
            catch
                return;
            end
            for k = 1:numel(amps)
                name = amps{k};
                if isKey(obj.mccReaders, name) && isobject(obj.mccReaders(name))
                    continue;
                end
                try
                    obj.mccReaders(name) = fortenbachlab.util.MultiClampCommander( ...
                        obj.amplifierChannel(name));
                catch ex
                    why = ['not connected: ' fortenbachlab.util.MultiClampCommander.clip( ...
                        obj.netMessage(ex))];
                    obj.mccReaders(name) = why;
                    warning('fortenbachlab:mcc', ...
                        'Commander settings for %s will not be recorded this run (%s)', name, why);
                end
            end
        end

        function snap = addCommanderParameters(obj, epoch, prefix)
            % ADDCOMMANDERPARAMETERS  Read Commander for one amplifier and add
            % its settings as <prefix>_* epoch parameters. Returns the read
            % (for the check at completeEpoch); never throws.
            snap = struct('prefix', prefix, 's', []);
            try
                if isempty(obj.mccReaders) || ~isKey(obj.mccReaders, prefix)
                    return;
                end
                rd = obj.mccReaders(prefix);
                if ischar(rd)
                    epoch.addParameter([prefix '_mccStatus'], rd);
                    return;
                end
                t0 = tic;
                s = rd.read();
                readMs = toc(t0) * 1e3;
                p = rd.epochParameters(s, prefix);
                for i = 1:size(p, 1)
                    epoch.addParameter(p{i, 1}, p{i, 2});
                end
                epoch.addParameter([prefix '_mccRead_ms'], readMs);
                snap.s = s;
            catch ex
                try
                    epoch.addParameter([prefix '_mccStatus'], ['read failed: ' ...
                        fortenbachlab.util.MultiClampCommander.clip(obj.netMessage(ex))]);
                catch
                end
            end
        end

        function checkCommanderAfterEpoch(obj, epoch)
            % CHECKCOMMANDERAFTEREPOCH  Re-read Commander when an epoch
            % completes and record whether anything watched changed since it
            % was prepared: <prefix>_mccChanged (true/false) and, if so,
            % <prefix>_mccChange ('rsCompCorrection 60 -> 70; ...').
            try
                if isempty(obj.mccQueue)
                    return;
                end
                snaps = obj.mccQueue{1};
                obj.mccQueue(1) = [];
                for i = 1:numel(snaps)
                    prefix = snaps(i).prefix;
                    if isempty(snaps(i).s) || ~isKey(obj.mccReaders, prefix) ...
                            || ischar(obj.mccReaders(prefix))
                        continue;
                    end
                    s1 = obj.mccReaders(prefix).read();
                    txt = fortenbachlab.util.MultiClampCommander.compare(snaps(i).s, s1);
                    epoch.addParameter([prefix '_mccChanged'], ~isempty(txt));
                    if ~isempty(txt)
                        epoch.addParameter([prefix '_mccChange'], ...
                            fortenbachlab.util.MultiClampCommander.clip(txt));
                    end
                end
            catch
            end
        end

        function ch = amplifierChannel(obj, name)
            % The MultiClamp channel a Symphony amplifier device is bound to
            % (the rig files create them as MultiClampDevice('Amp1', 1)).
            ch = 1;
            try
                device = obj.rig.getDevice(name);
                ch = double(device.cobj.Channel);
            catch
                tok = regexp(name, '(\d+)$', 'tokens', 'once');
                if ~isempty(tok), ch = str2double(tok{1}); end
            end
        end

        function msg = netMessage(~, ex)
            msg = ex.message;
            try
                if isa(ex, 'NET.NetException')
                    msg = char(ex.ExceptionObject.GetBaseException().Message);
                end
            catch
            end
        end

        % ------------------------------------------------------------------
        %  Cell health test pulse helpers
        % ------------------------------------------------------------------

        function mode = detectClampMode(obj, ampName)
            % DETECTCLAMPMODE  Returns 'Vclamp' or 'Iclamp' based on the
            % amplifier background units.
            device = obj.rig.getDevice(ampName);
            units = device.background.displayUnits;
            if strcmp(units, 'mV') || strcmp(units, 'V')
                mode = 'Vclamp';
            else
                mode = 'Iclamp';
            end
        end

        function amp = testPulseAmplitude(obj, ampName)
            % TESTPULSEAMPLITUDE  Return an appropriate test pulse amplitude
            % for the current clamp mode.
            %   Vclamp: 10 mV step  (gives ~20 pA at 500 MOhm Rinput)
            %   Iclamp: -50 pA step
            mode = obj.detectClampMode(ampName);
            if strcmp(mode, 'Vclamp')
                amp = 10;   % mV
            else
                amp = -50;  % pA
            end
        end

        function metrics = computeCellHealthMetrics(obj, epoch, ampName, ~, testPulseStartMs, testPulseDurMs)
            % COMPUTECELLHEALTHMETRICS  Analyse the test pulse region of
            % the response and return Rinput and Ihold/Vhold.
            %
            %   metrics = computeCellHealthMetrics(obj, epoch, ampName, ...
            %       ~, testPulseStartMs, testPulseDurMs)
            %
            %   Returns a struct with fields:
            %     clampMode           'Vclamp' or 'Iclamp'
            %     inputResistance     Rinput in MOhm (steady-state)
            %     holdingCurrent      Ihold in pA  (Vclamp)
            %     holdingVoltage      Vhold in mV  (Iclamp)
            %
            %   Note: With amplifier transient compensation engaged,
            %   Ra and Rm cannot be separated. Rinput reflects the total
            %   input resistance (Ra + Rm).

            metrics = struct();
            mode = obj.detectClampMode(ampName);
            metrics.clampMode = mode;

            responseData = epoch.getResponse(obj.rig.getDevice(ampName));
            [quantities, ~] = responseData.getData();

            sr = obj.sampleRate;

            % Sample indices for the test pulse region.
            baseEnd   = round(testPulseStartMs / 1e3 * sr);
            pulseStart = baseEnd + 1;
            pulsePts   = round(testPulseDurMs / 1e3 * sr);
            pulseEnd   = pulseStart + pulsePts - 1;

            if baseEnd < 2 || pulseEnd > numel(quantities)
                metrics.inputResistance = NaN;
                metrics.holdingCurrent  = NaN;
                metrics.holdingVoltage  = NaN;
                return;
            end

            % Baseline before test pulse.
            % getData() returns base SI: Amps (Vclamp) or Volts (Iclamp).
            baseline = mean(quantities(1:baseEnd));

            if strcmp(mode, 'Vclamp')
                metrics.holdingCurrent = baseline * 1e12;   % A -> pA
                metrics.holdingVoltage = NaN;
            else
                metrics.holdingVoltage = baseline * 1e3;    % V -> mV
                metrics.holdingCurrent = NaN;
            end

            % Steady-state deflection (last 80% of pulse — with
            % amplifier transient compensation the response settles
            % almost immediately).
            ssStart = pulseStart + round(pulsePts * 0.2);
            ssDeflection = mean(quantities(ssStart:pulseEnd)) - baseline;

            % Test pulse amplitude from clamp mode.
            testAmp = obj.testPulseAmplitude(ampName);

            % Compute Rinput = V / I in base SI, then convert to MOhm.
            % getData() returns base SI (A or V); testAmp is in mV or pA.
            if strcmp(mode, 'Vclamp')
                % testAmp = mV, ssDeflection = A (base SI)
                if abs(ssDeflection) > 0
                    R_Ohm = (testAmp / 1000) / ssDeflection;  % mV->V / A = Ohm
                    metrics.inputResistance = abs(R_Ohm) / 1e6;  % Ohm -> MOhm
                else
                    metrics.inputResistance = NaN;
                end
            else
                % Iclamp: testAmp = pA, ssDeflection = V (base SI)
                if abs(testAmp) > 0
                    R_Ohm = ssDeflection / (testAmp * 1e-12);  % V / (pA->A) = Ohm
                    metrics.inputResistance = abs(R_Ohm) / 1e6;  % Ohm -> MOhm
                else
                    metrics.inputResistance = NaN;
                end
            end
        end

        function data = embedTestPulse(obj, data, ampName)
            % EMBEDTESTPULSE  Overlay a small test pulse at the start of an
            % amp stimulus waveform (during pre-time) for cell health
            % monitoring.
            %
            %   data = embedTestPulse(obj, data, ampName)
            %
            % The test pulse occupies samples 1..testPulseTotalPts:
            %   - 5 ms baseline (unchanged)
            %   - 20 ms test pulse step
            %
            % Total: 25 ms. Fits in any preTime >= 25 ms (min is 50 ms).
            %
            % The step amplitude is auto-detected from clamp mode:
            %   Vclamp: +10 mV above background
            %   Iclamp: -50 pA above background
            sr = obj.sampleRate;
            baselineMs  = 5;
            pulseDurMs  = 20;
            baselinePts = round(baselineMs / 1e3 * sr);
            pulsePts    = round(pulseDurMs / 1e3 * sr);

            if baselinePts + pulsePts > numel(data)
                return;  % not enough room
            end

            device = obj.rig.getDevice(ampName);
            bg = device.background.quantity;
            amp = obj.testPulseAmplitude(ampName);

            % Overlay: leave first baselinePts at whatever they are (bg),
            % set next pulsePts to bg + testPulseAmplitude.
            data(baselinePts+1 : baselinePts+pulsePts) = bg + amp;
        end

        function saveCellHealthMetrics(~, epoch, metrics)
            % SAVECELLHEALTHMETRICS  Write cell health metrics as epoch parameters.
            epoch.addParameter('clampMode', metrics.clampMode);
            epoch.addParameter('inputResistance_MOhm', metrics.inputResistance);
            if strcmp(metrics.clampMode, 'Vclamp')
                epoch.addParameter('holdingCurrent_pA', metrics.holdingCurrent);
            else
                epoch.addParameter('holdingVoltage_mV', metrics.holdingVoltage);
            end
        end

        function tf = usesCellHealthLeadIn(~)
            % USESCELLHEALTHLEADIN  Override to return true in protocols
            % that put the cell health test pulse in a dedicated lead-in
            % segment before preTime (see leadInMs / stimOnsetMs).
            tf = false;
        end

        function ms = cellHealthLeadInDurationMs(obj)
            % Total lead-in length: baseline + test pulse + recovery.
            ms = obj.CELL_HEALTH_LEADIN_BASELINE_MS + obj.CELL_HEALTH_LEADIN_PULSE_MS ...
                + obj.CELL_HEALTH_LEADIN_RECOVERY_MS;
        end

        function ms = leadInMs(obj)
            % LEADINMS  Duration (ms) of the cell health lead-in that
            % precedes preTime. 0 when the protocol does not use one.
            if obj.usesCellHealthLeadIn()
                ms = obj.cellHealthLeadInDurationMs();
            else
                ms = 0;
            end
        end

        % ---- Lead-in as a separate first epoch (fixed-period protocols) ----

        function tf = usesCellHealthLeadInEpoch(~)
            % USESCELLHEALTHLEADINEPOCH  Override to return true in
            % fixed-period protocols (e.g. *Hz) whose cycles cannot grow.
            % The run then starts with one extra epoch containing only the
            % lead-in (baseline + test pulse + recovery), and the periodic
            % epochs follow it back-to-back without a test pulse.
            tf = false;
        end

        function n = leadInEpochCount(obj)
            n = double(obj.usesCellHealthLeadInEpoch());
        end

        function prepareCellHealthLeadInEpoch(obj, epoch, ampName, extraResponseAmpNames)
            % Fill EPOCH with the lead-in only: amp held at background with
            % the test pulse at 5-25 ms, then 250 ms of recovery.
            if nargin < 4, extraResponseAmpNames = {}; end
            device = obj.rig.getDevice(ampName);
            bg = device.background.quantity;
            units = device.background.displayUnits;
            pts = round(obj.cellHealthLeadInDurationMs() / 1e3 * obj.sampleRate);
            data = ones(1, pts) * bg;
            data = obj.embedTestPulse(data, ampName);
            epoch.addStimulus(device, obj.createStimulusFromArray(data, units));
            epoch.addResponse(device);
            for i = 1:numel(extraResponseAmpNames)
                epoch.addResponse(obj.rig.getDevice(extraResponseAmpNames{i}));
            end
            epoch.addParameter('isCellHealthLeadIn', true);
            epoch.addParameter('cellHealthLeadIn_ms', obj.cellHealthLeadInDurationMs());
        end

        function tf = isLeadInEpoch(~, epoch)
            tf = false;
            try
                p = epoch.parameters;
                tf = p.isKey('isCellHealthLeadIn') && logical(p('isCellHealthLeadIn'));
            catch
            end
        end

        function ms = stimOnsetMs(obj)
            % STIMONSETMS  Time (ms from epoch start) at which preTime ends,
            % i.e. lead-in + preTime. Use this, not preTime, for all
            % epoch timing in lead-in protocols.
            ms = obj.leadInMs();
            if isprop(obj, 'preTime')
                ms = ms + obj.preTime;
            end
        end

        function tf = cellHealthEnabled(obj)
            % CELLHEALTHENABLED  Returns true if the protocol's pre-time is
            % long enough to embed a test pulse for cell health monitoring.
            % Protocols without a preTime property (e.g. spontaneous
            % recordings that embed the test pulse in the recording itself)
            % always return true.
            if obj.usesCellHealthLeadIn() || obj.usesCellHealthLeadInEpoch()
                tf = true;  % pulse lives in the lead-in, not in preTime
            elseif isprop(obj, 'preTime')
                tf = obj.preTime >= obj.MIN_PRETIME_CELL_HEALTH;
            else
                tf = true;
            end
        end

        function warnCellHealthDisabled(obj)
            % WARNCELLHEALTHDISABLED  Print a command-window warning when
            % preTime is too short for cell health metrics.
            warning('fortenbachlab:cellHealth', ...
                ['Cell health metrics DISABLED: preTime (%g ms) is below ' ...
                 'the minimum (%g ms). Increase preTime to enable Rinput tracking.'], ...
                obj.preTime, obj.MIN_PRETIME_CELL_HEALTH);
        end

        function d = getPropertyDescriptor(obj, name)
            d = getPropertyDescriptor@symphonyui.core.Protocol(obj, name);
            switch name
                case 'objective'
                    d.category = 'Light';
                    d.displayName = 'Objective';
                    d.type = symphonyui.core.PropertyType('char', 'row', {'4x', '10x', '60x'});
            end
        end

    end

end

