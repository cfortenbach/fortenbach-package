classdef CfPatchIvCurveHz < fortenbachlab.protocols.FortenbachLabProtocol
    % Fixed-frequency variant of CfPatchIvCurve: each epoch is one step cycle
    % of length 1000/stepFrequency ms (preTime + stimTime + tailTime), with
    % preTime and stimTime entered and tailTime computed. Epochs abut with a
    % zero-length interval so step onsets are exactly one period apart. If
    % preTime + stimTime exceeds the period the protocol refuses to run (and
    % the preview fails) with an error stating the maximum allowed.
    %
    % Presents families of rectangular pulse stimuli to a specified amplifier and records responses from the same
    % amplifier to generate an IV curve. Each family consists of a set of pulse stimuli with signal value starting at
    % firstPulseSignal. With each subsequent pulse in the family, the signal value is incremented by incrementPerPulse.
    % The family is complete when this sequence has been executed pulsesInFamily times.
    %
    % Optionally, a continuous background light can be presented on an LED
    % for the entire duration of the run.  When lightOn is false (default),
    % no LED stimulus is delivered. When lightOn is true, the LED is held
    % at lightMean for every epoch (including inter-pulse intervals) and
    % the filter wheel is set to the selected NDF.
    %
    % For example, with values firstPulseSignal = 100, incrementPerPulse = 10, and pulsesInFamily = 5, the sequence of
    % pulse stimuli signal values would be: 100 then 110 then 120 then 130 then 140.

    properties
        amp                             % Output amplifier
        stepFrequency = 1               % Step frequency (Hz); period = 1000/stepFrequency ms
        preTime = 100                   % Pulse leading duration (ms)
        stimTime = 500                  % Pulse duration (ms)
        firstPulseSignal = -80          % First pulse signal value (mV or pA depending on amp mode)
        incrementPerPulse = 10          % Increment value per each pulse (mV or pA depending on amp mode)
        pulsesInFamily = uint16(15)     % Number of pulses in family (-80 to +60 mV in 10 mV steps)
        numberOfAverages = uint16(5)    % Number of families
        lightOn = false                 % Turn on continuous background light during run
        randomizeLight = false          % Randomize light ON/OFF across epochs (matched count per voltage step)
        led                             % Output LED (used when lightOn is true)
        lightMean = 0                   % Background amplitude: LED DC voltage (V [0-10])
        ndf = 0.0                       % ND filter setting (applied to filter wheel when lightOn is true)
        amp2PulseSignal = -60           % Pulse signal value for secondary amp (mV or pA depending on amp2 mode)
    end

    properties (Dependent, SetAccess = private)
        tailTime                        % Pulse trailing duration (ms) = period - preTime - stimTime (auto)
        amp2                            % Secondary amplifier
    end

    properties (Dependent)
        backgroundIntensity            % Background intensity (photons/cm2/s). Accepts scientific notation, e.g. '1.5e15'.
    end

    properties (Hidden)
        ampType
        ledType
        ndfType = symphonyui.core.PropertyType('denserealdouble', 'scalar', {0, 0.5, 1.0, 2.0, 3.0, 4.0})
        ivFigure
        lightSequence                   % numberOfAverages x pulsesInFamily logical: light on for (repeat, pulse)
    end

    methods

        function tf = usesCellHealthLeadInEpoch(~)
            % Run starts with one lead-in epoch (test pulse + 250 ms
            % recovery); the periodic step epochs follow back-to-back.
            tf = true;
        end

        % ---- Timing --------------------------------------------------------

        function p = periodMs(obj)
            p = 1000 / obj.stepFrequency;
        end

        function t = get.tailTime(obj)
            t = obj.periodMs() - obj.preTime - obj.stimTime;
        end

        function set.stepFrequency(obj, f)
            if ~isscalar(f) || ~isfinite(f) || f <= 0
                warning('CfPatchIvCurveHz:badFrequency', 'stepFrequency must be a positive finite scalar (Hz); ignoring %g.', f);
                return;
            end
            obj.stepFrequency = double(f);
            obj.warnIfTimingInvalid();
        end

        function set.preTime(obj, t)
            obj.preTime = double(t);
            obj.warnIfTimingInvalid();
        end

        function set.stimTime(obj, t)
            obj.stimTime = double(t);
            obj.warnIfTimingInvalid();
        end

        function [ok, msg] = timingIsValid(obj)
            % Valid when the tail is at least one sample long.
            minTailMs = 1e3 / obj.sampleRate;
            ok = obj.tailTime >= minTailMs;
            if ok
                msg = '';
            else
                msg = sprintf(['preTime (%g ms) + stimTime (%g ms) = %g ms exceeds the %g Hz step period of %g ms ' ...
                    '(tailTime would be %g ms). Reduce preTime/stimTime to at most %g ms total, or lower stepFrequency to at most %.4g Hz.'], ...
                    obj.preTime, obj.stimTime, obj.preTime + obj.stimTime, obj.stepFrequency, obj.periodMs(), ...
                    obj.tailTime, obj.periodMs() - minTailMs, 1000 / (obj.preTime + obj.stimTime + minTailMs));
            end
        end

        function validateTiming(obj)
            [ok, msg] = obj.timingIsValid();
            if ~ok
                error('CfPatchIvCurveHz:timingInvalid', '%s', msg);
            end
        end

        function warnIfTimingInvalid(obj)
            if isempty(obj.stepFrequency) || isempty(obj.preTime) || isempty(obj.stimTime)
                return;
            end
            [ok, msg] = obj.timingIsValid();
            if ~ok
                warning('CfPatchIvCurveHz:timingInvalid', '%s', msg);
            end
        end

        function [prePts, stimPts, tailPts] = epochPoints(obj)
            % Sample counts; the total is forced to exactly one period so
            % rounding of the three parts cannot change the step rate.
            obj.validateTiming();
            timeToPts = @(t)(round(t / 1e3 * obj.sampleRate));
            totalPts = timeToPts(obj.periodMs());
            prePts   = timeToPts(obj.preTime);
            stimPts  = timeToPts(obj.stimTime);
            tailPts  = totalPts - prePts - stimPts;
        end

        function didSetRig(obj)
            didSetRig@fortenbachlab.protocols.FortenbachLabProtocol(obj);

            [obj.amp, obj.ampType] = obj.createDeviceNamesProperty('Amp');
            [obj.led, obj.ledType] = obj.createDeviceNamesProperty('LED');
        end

        function d = getPropertyDescriptor(obj, name)
            d = getPropertyDescriptor@fortenbachlab.protocols.FortenbachLabProtocol(obj, name);

            if strncmp(name, 'amp2', 4) && numel(obj.rig.getDeviceNames('Amp')) < 2
                d.isHidden = true;
            end

            % Hide light-related fields when lightOn is false.
            if ~obj.lightOn && (strcmp(name, 'led') || strcmp(name, 'lightMean') ...
                    || strcmp(name, 'ndf') || strcmp(name, 'backgroundIntensity') ...
                    || strcmp(name, 'randomizeLight'))
                d.isHidden = true;
            end

            % Constrain NDF to valid filter wheel values.
            if strcmp(name, 'ndf')
                d.type = symphonyui.core.PropertyType('denserealdouble', 'scalar', ...
                    {0, 0.5, 1.0, 2.0, 3.0, 4.0});
            end

            % Treat backgroundIntensity as an editable string so scientific
            % notation input (e.g. "1.5e15") is accepted and displayed.
            if strcmp(name, 'backgroundIntensity')
                d.type = symphonyui.core.PropertyType('char', 'row');
            end

            % Categories and display names.
            switch name
                case 'stepFrequency'
                    d.category = 'Stimulus';
                    d.displayName = sprintf('Step Frequency (Hz, period %.4g ms)', obj.periodMs());
                case 'preTime'
                    d.category = 'Stimulus';
                    d.displayName = 'Pre Time (ms)';
                case 'stimTime'
                    d.category = 'Stimulus';
                    d.displayName = 'Stim Time (ms)';
                case 'tailTime'
                    d.category = 'Stimulus';
                    d.displayName = 'Tail Time (ms, auto)';
                case 'firstPulseSignal'
                    d.category = 'Stimulus';
                    d.displayName = 'First Pulse Signal (mV)';
                case 'incrementPerPulse'
                    d.category = 'Stimulus';
                    d.displayName = 'Increment Per Pulse (mV)';
                case 'pulsesInFamily'
                    d.category = 'Stimulus';
                    d.displayName = 'Pulses In Family';
                case 'lightMean'
                    d.category = 'Light';
                    d.displayName = 'Background Voltage (V)';
                case {'led', 'ndf', 'lightOn', 'backgroundIntensity'}
                    d.category = 'Light';
                case 'randomizeLight'
                    d.category = 'Light';
                    d.displayName = 'Randomize Light (matched ON/OFF)';
                case {'amp', 'amp2', 'mode', 'alternateMode'}
                    d.category = 'Amplifier';
                case 'numberOfAverages'
                    d.category = 'Acquisition';
                    d.displayName = 'Number of Averages';
            end
        end

        function p = getPreview(obj, panel)
            p = symphonyui.builtin.previews.StimuliPreview(panel, @()createPreviewStimuli(obj));
            function s = createPreviewStimuli(obj)
                s = cell(1, obj.pulsesInFamily);
                for i = 1:numel(s)
                    s{i} = obj.createAmpStimulus(i);
                end
            end
        end

        function prepareRun(obj)
            obj.validateTiming();   % refuse to run with an impossible timing

            prepareRun@fortenbachlab.protocols.FortenbachLabProtocol(obj);

            if numel(obj.rig.getDeviceNames('Amp')) < 2
                obj.showFigure('symphonyui.builtin.figures.ResponseFigure', obj.rig.getDevice(obj.amp));
                obj.showFigure('symphonyui.builtin.figures.MeanResponseFigure', obj.rig.getDevice(obj.amp), ...
                    'groupBy', obj.meanGroupBy());
                obj.showFigure('symphonyui.builtin.figures.ResponseStatisticsFigure', obj.rig.getDevice(obj.amp), {@mean, @var}, ...
                    'baselineRegion', [0 obj.preTime], ...
                    'measurementRegion', [obj.preTime obj.preTime+obj.stimTime]);
            else
                obj.showFigure('fortenbachlab.figures.DualResponseFigure', obj.rig.getDevice(obj.amp), obj.rig.getDevice(obj.amp2));
                obj.showFigure('fortenbachlab.figures.DualMeanResponseFigure', obj.rig.getDevice(obj.amp), obj.rig.getDevice(obj.amp2), ...
                    'groupBy1', obj.meanGroupBy(), ...
                    'groupBy2', obj.meanGroupBy());
                obj.showFigure('fortenbachlab.figures.DualResponseStatisticsFigure', obj.rig.getDevice(obj.amp), {@mean, @var}, obj.rig.getDevice(obj.amp2), {@mean, @var}, ...
                    'baselineRegion1', [0 obj.preTime], ...
                    'measurementRegion1', [obj.preTime obj.preTime+obj.stimTime], ...
                    'baselineRegion2', [0 obj.preTime], ...
                    'measurementRegion2', [obj.preTime obj.preTime+obj.stimTime]);
            end

            if obj.cellHealthEnabled()
                obj.showFigure('fortenbachlab.figures.CellHealthFigure', obj.rig.getDevice(obj.amp));
            else
                obj.warnCellHealthDisabled();
            end

            % IV curve figure (mean +/- SE, updated after each epoch).
            obj.ivFigure = obj.showFigure('symphonyui.builtin.figures.CustomFigure', @obj.updateIvFigure);
            f = obj.ivFigure.getFigureHandle();
            set(f, 'Name', 'IV Curve');
            delete(findall(f, 'Type', 'axes'));  % Remove axes from prior run
            obj.ivFigure.userData.ax = axes('Parent', f);
            xlabel(obj.ivFigure.userData.ax, 'Membrane Potential (mV)');
            ylabel(obj.ivFigure.userData.ax, 'Current (pA)');
            title(obj.ivFigure.userData.ax, 'IV Curve');
            hold(obj.ivFigure.userData.ax, 'on');
            grid(obj.ivFigure.userData.ax, 'on');
            % Storage: map from pulseSignal -> array of steady-state currents,
            % one map per light state so randomized runs give two IV curves.
            obj.ivFigure.userData.ivData = containers.Map('KeyType', 'double', 'ValueType', 'any');       % light OFF (or all, when not randomized)
            obj.ivFigure.userData.ivDataLight = containers.Map('KeyType', 'double', 'ValueType', 'any');  % light ON (randomized runs only)

            % Build the matched, randomized light sequence.
            obj.lightSequence = [];
            if obj.lightOn && obj.randomizeLight
                nAvg = double(obj.numberOfAverages);
                nPulse = double(obj.pulsesInFamily);
                if mod(nAvg, 2) ~= 0
                    warning('CfPatchIvCurveHz:oddAverages', ...
                        ['randomizeLight: numberOfAverages (%d) is odd, so ON/OFF counts cannot be ' ...
                         'matched exactly; each voltage step gets %d ON and %d OFF epochs.'], ...
                        nAvg, floor(nAvg/2), ceil(nAvg/2));
                end
                nOn = floor(nAvg / 2);
                seq = false(nAvg, nPulse);
                for p = 1:nPulse
                    order = randperm(nAvg);
                    seq(order(1:nOn), p) = true;   % independent shuffle per voltage step
                end
                obj.lightSequence = seq;
            end

            % If light is enabled, set the filter wheel and turn on the LED.
            if obj.lightOn
                % Move filter wheel to selected NDF with settle time.
                try
                    fws = obj.rig.getDevices('FilterWheel');
                    if ~isempty(fws)
                        currentNDF = fws{1}.getConfigurationSetting('NDF');
                        fws{1}.setNDF(obj.ndf);
                        if ~isequal(currentNDF, obj.ndf)
                            pause(4);
                        end
                    end
                catch e
                    warning('CfPatchIvCurveHz:setNDFFailed', ...
                        'Failed to set filter wheel to NDF %g: %s', obj.ndf, e.message);
                end

                if obj.randomizeLight
                    % Light is delivered per-epoch as a stimulus; keep the
                    % LED background (inter-epoch level) at 0.
                    obj.setLedBackground(obj.led, 0);
                else
                    % Ramp up the LED background.
                    obj.setLedBackground(obj.led, obj.lightMean);
                end
            end
        end

        function g = meanGroupBy(obj)
            % Group mean-response traces by light state too when randomizing.
            if obj.lightOn && obj.randomizeLight
                g = {'pulseSignal', 'lightOn', 'isCellHealthLeadIn'};
            else
                g = {'pulseSignal', 'isCellHealthLeadIn'};
            end
        end

        function tf = epochLightOn(obj, epochNum)
            % Light state for the given 1-based epoch index.
            if ~obj.lightOn
                tf = false;
            elseif ~obj.randomizeLight || isempty(obj.lightSequence)
                tf = true;
            else
                nPulse = double(obj.pulsesInFamily);
                pulseNum = mod(epochNum - 1, nPulse) + 1;
                rep = floor((epochNum - 1) / nPulse) + 1;
                if rep > size(obj.lightSequence, 1)
                    tf = false;   % beyond the planned run (should not occur)
                else
                    tf = obj.lightSequence(rep, pulseNum);
                end
            end
        end

        function [stim, pulseSignal] = createAmpStimulus(obj, pulseNum)
            pulseSignal = obj.incrementPerPulse * (double(pulseNum) - 1) + obj.firstPulseSignal;

            device = obj.rig.getDevice(obj.amp);
            bg = device.background.quantity;
            units = device.background.displayUnits;

            [prePts, stimPts, tailPts] = obj.epochPoints();

            data = ones(1, prePts + stimPts + tailPts) * bg;
            data(prePts+1 : prePts+stimPts) = pulseSignal;

            % Embed cell-health test pulse in pre-time (if enabled and not
            % already delivered by the separate lead-in epoch).
            if obj.cellHealthEnabled() && ~obj.usesCellHealthLeadInEpoch()
                data = obj.embedTestPulse(data, obj.amp);
            end

            stim = obj.createStimulusFromArray(data, units);
        end

        function stim = createAmp2Stimulus(obj)
            device = obj.rig.getDevice(obj.amp2);
            units = device.background.displayUnits;

            [prePts, stimPts, tailPts] = obj.epochPoints();

            data = ones(1, prePts + stimPts + tailPts) * device.background.quantity;
            data(prePts+1 : prePts+stimPts) = obj.amp2PulseSignal;

            stim = obj.createStimulusFromArray(data, units);
        end

        function stim = createLedStimulus(obj)
            % Continuous DC stimulus at lightMean for the full epoch
            % (sample-exact length, same as the amp stimulus).
            [prePts, stimPts, tailPts] = obj.epochPoints();
            data = ones(1, prePts + stimPts + tailPts) * obj.lightMean;
            units = obj.rig.getDevice(obj.led).background.displayUnits;
            stim = obj.createStimulusFromArray(data, units);
        end

        function prepareEpoch(obj, epoch)
            prepareEpoch@fortenbachlab.protocols.FortenbachLabProtocol(obj, epoch);

            if obj.numEpochsPrepared <= obj.leadInEpochCount()
                extra = {};
                if numel(obj.rig.getDeviceNames('Amp')) >= 2
                    extra = {obj.amp2};
                end
                obj.prepareCellHealthLeadInEpoch(epoch, obj.amp, extra);
                return;
            end
            epoch.addParameter('isCellHealthLeadIn', false);
            stepEpochNum = obj.numEpochsPrepared - obj.leadInEpochCount();  % 1-based step index

            pulseNum = mod(stepEpochNum - 1, obj.pulsesInFamily) + 1;
            [stim, pulseSignal] = obj.createAmpStimulus(pulseNum);

            epoch.addParameter('pulseSignal', pulseSignal);
            epoch.addParameter('stepFrequency_Hz', obj.stepFrequency);
            epoch.addParameter('stepPeriod_ms', obj.periodMs());
            epoch.addParameter('tailTime', obj.tailTime);
            epoch.addStimulus(obj.rig.getDevice(obj.amp), stim);
            epoch.addResponse(obj.rig.getDevice(obj.amp));

            % Add continuous light stimulus if enabled (per-epoch when randomized).
            if obj.epochLightOn(stepEpochNum)
                epoch.addStimulus(obj.rig.getDevice(obj.led), obj.createLedStimulus());
                epoch.addParameter('lightOn', true);
                epoch.addParameter('lightMean', obj.lightMean);
                epoch.addParameter('ndf', obj.ndf);
                epoch.addParameter('photonFluxBackground', obj.getPhotonFlux(obj.lightMean, obj.ndf));
            else
                epoch.addParameter('lightOn', false);
            end
            epoch.addParameter('randomizeLight', logical(obj.lightOn && obj.randomizeLight));

            if numel(obj.rig.getDeviceNames('Amp')) >= 2
                epoch.addStimulus(obj.rig.getDevice(obj.amp2), obj.createAmp2Stimulus());
                epoch.addResponse(obj.rig.getDevice(obj.amp2));
            end
        end

        function completeEpoch(obj, epoch)
            completeEpoch@fortenbachlab.protocols.FortenbachLabProtocol(obj, epoch);

            if obj.cellHealthEnabled() && (~obj.usesCellHealthLeadInEpoch() || obj.isLeadInEpoch(epoch))
                try
                    testAmp = obj.testPulseAmplitude(obj.amp);
                    metrics = obj.computeCellHealthMetrics(epoch, obj.amp, testAmp, 5, 20);
                    obj.saveCellHealthMetrics(epoch, metrics);
                catch
                end
            end
        end

        function prepareInterval(obj, interval)
            prepareInterval@fortenbachlab.protocols.FortenbachLabProtocol(obj, interval);

            % Zero-length interval: epochs abut, so the step period is exact.
            device = obj.rig.getDevice(obj.amp);
            interval.addDirectCurrentStimulus(device, device.background, 0, obj.sampleRate);
            if obj.lightOn
                ledDevice = obj.rig.getDevice(obj.led);
                interval.addDirectCurrentStimulus(ledDevice, ledDevice.background, 0, obj.sampleRate);
            end
        end

        function completeRun(obj)
            completeRun@fortenbachlab.protocols.FortenbachLabProtocol(obj);

            % Turn off the LED when the run ends.
            if obj.lightOn
                try
                    ledDevice = obj.rig.getDevice(obj.led);
                    units = ledDevice.background.displayUnits;
                    % Set background to 0 so Symphony knows the new idle level.
                    ledDevice.background = symphonyui.core.Measurement(0, units);
                    % Apply immediately by writing the background to the
                    % device output stream so the DAC actually goes to 0.
                    ledDevice.applyBackground();
                catch e
                    warning('CfPatchIvCurveHz:LedOffFailed', ...
                        'Failed to turn off LED: %s', e.message);
                end
            end
        end

        function tf = shouldContinuePreparingEpochs(obj)
            tf = obj.numEpochsPrepared < obj.numberOfAverages * obj.pulsesInFamily + obj.leadInEpochCount();
        end

        function tf = shouldContinueRun(obj)
            tf = obj.numEpochsCompleted < obj.numberOfAverages * obj.pulsesInFamily + obj.leadInEpochCount();
        end

        function updateIvFigure(obj, figureHandler, epoch)
            % Called after each epoch. Accumulates steady-state current
            % measurements for each voltage step and plots mean +/- SE.
            if obj.isLeadInEpoch(epoch)
                return;  % cell health lead-in epoch has no voltage step
            end
            try
                pulseSignal = epoch.parameters('pulseSignal');
                responseData = epoch.getResponse(obj.rig.getDevice(obj.amp));
                [quantities, ~] = responseData.getData();
                try
                    [fullQ, ~] = responseData.getFullData();
                    if ~isempty(fullQ), quantities = fullQ; end
                catch
                end

                sr = obj.sampleRate;
                prePts  = round(obj.preTime  / 1e3 * sr);
                stimPts = round(obj.stimTime / 1e3 * sr);

                % Absolute steady-state current (second half of stimulus
                % window).  Values are in base SI (Amps).
                ssStart     = prePts + round(stimPts * 0.5);
                ssEnd       = prePts + stimPts;
                steadyState = mean(quantities(ssStart:ssEnd));

                % Accumulate into the map for this epoch's light state (raw base-SI values).
                randomized = obj.lightOn && obj.randomizeLight;
                epochLight = false;
                if randomized && epoch.parameters.isKey('lightOn')
                    epochLight = logical(epoch.parameters('lightOn'));
                end
                if epochLight
                    ivData = figureHandler.userData.ivDataLight;
                else
                    ivData = figureHandler.userData.ivData;
                end
                if ivData.isKey(pulseSignal)
                    ivData(pulseSignal) = [ivData(pulseSignal), steadyState];
                else
                    ivData(pulseSignal) = steadyState;
                end

                % Rebuild the IV plot: one series per light state. Both
                % series share a single display scale (pA).
                ax = figureHandler.userData.ax;
                cla(ax);
                currentUnits = 'pA';
                scaleFactor = 1e12;
                series = {figureHandler.userData.ivData, [0 0.4470 0.7410], 'Light OFF'; ...
                          figureHandler.userData.ivDataLight, [0.8500 0.3250 0.0980], 'Light ON'};
                if ~randomized
                    series(2, :) = [];
                    if obj.lightOn
                        series{1, 3} = 'Light ON';
                    end
                end
                for si = 1:size(series, 1)
                    m = series{si, 1};
                    if m.Count == 0, continue; end
                    voltages = sort(cell2mat(m.keys));
                    means = zeros(size(voltages));
                    ses   = zeros(size(voltages));
                    for i = 1:numel(voltages)
                        vals = m(voltages(i));
                        means(i) = mean(vals);
                        if numel(vals) > 1
                            ses(i) = std(vals) / sqrt(numel(vals));
                        end
                    end
                    errorbar(ax, voltages, means * scaleFactor, ses * scaleFactor, 'o-', ...
                        'Color', series{si, 2}, ...
                        'MarkerFaceColor', series{si, 2}, ...
                        'MarkerSize', 6, ...
                        'LineWidth', 1.5, ...
                        'CapSize', 8, ...
                        'DisplayName', series{si, 3});
                end
                if randomized
                    legend(ax, 'show', 'Location', 'northwest');
                end
                xlabel(ax, 'Membrane Potential (mV)');
                ylabel(ax, ['Current (' currentUnits ')']);
                title(ax, 'IV Curve');
                grid(ax, 'on');

                % Draw a light reference line at y=0.
                xlims = get(ax, 'XLim');
                line(ax, xlims, [0 0], 'Color', [0.5 0.5 0.5], 'LineStyle', '--', 'HandleVisibility', 'off');
            catch
                % Silently skip if data isn't available yet.
            end
        end

        function a = get.amp2(obj)
            amps = obj.rig.getDeviceNames('Amp');
            if numel(amps) < 2
                a = '(None)';
            else
                i = find(~ismember(amps, obj.amp), 1);
                a = amps{i};
            end
        end

        function s = get.backgroundIntensity(obj)
            if ~obj.lightOn
                s = 'light off';
                return;
            end
            if obj.lightMean == 0
                s = '0';
                return;
            end
            try
                f = obj.getPhotonFlux(obj.lightMean, obj.ndf);
                if isempty(f) || ~isfinite(f) || f == 0
                    s = '0';
                else
                    exponent = floor(log10(abs(f)));
                    mantissa = f / 10^exponent;
                    s = sprintf('%.2fe%+03d', mantissa, exponent);
                end
            catch
                s = 'N/A';
            end
        end

        function set.backgroundIntensity(obj, val)
            if isnumeric(val)
                targetFlux = double(val);
            elseif ischar(val) || isstring(val)
                str = strtrim(char(val));
                tok = regexp(str, '^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?', 'match', 'once');
                if isempty(tok), return; end
                targetFlux = str2double(tok);
            else
                return;
            end
            if isempty(targetFlux) || ~isfinite(targetFlux) || targetFlux < 0, return; end
            obj.ensureCalibrationLoaded();
            if isempty(obj.ledCalibration)
                warning('CfPatchIvCurveHz:NoCalibration', ...
                    'LED calibration not loaded; cannot set backgroundIntensity.');
                return;
            end
            vMean = obj.ledCalibration.fluxToVoltage(targetFlux, obj.ndf, obj.objective);
            if isnan(vMean), vMean = 10; end
            if vMean < 0, vMean = 0; end
            obj.lightMean = vMean;
        end

    end

    methods (Static, Access = private)
        function [scaledData, scaledUnits] = siAutoScale(data, units)
            scaledData = data;
            scaledUnits = units;
            if isempty(data), return; end
            peak = max(abs(data(:)));
            if peak == 0 || ~isfinite(peak), return; end
            if isempty(units), units = ''; end
            siPrefixes = {'p','n',char(181),'u','m','k','M','G','T'};
            baseUnit = units;
            if numel(units) >= 2 && any(strcmp(units(1), siPrefixes))
                baseUnit = units(2:end);
            end
            if peak >= 0.1 && peak < 1e4
                scaledData = data; scaledUnits = baseUnit; return;
            end
            ex = floor(log10(peak));
            if ex <= -10
                scaledData = data * 1e12; scaledUnits = ['p' baseUnit];
            elseif ex <= -7
                scaledData = data * 1e9;  scaledUnits = ['n' baseUnit];
            elseif ex <= -4
                scaledData = data * 1e6;  scaledUnits = [char(181) baseUnit];
            elseif ex <= -1
                scaledData = data * 1e3;  scaledUnits = ['m' baseUnit];
            end
        end
    end

end
