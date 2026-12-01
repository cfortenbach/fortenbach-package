function testMultiClampCommander(channel)
% TESTMULTICLAMPCOMMANDER  Check the read-only MultiClamp Commander connection
% on the rig, without Symphony. Open MultiClamp Commander first, then:
%
%   testMultiClampCommander        % amplifier channel 1 (Amp1)
%   testMultiClampCommander(2)
%
% Prints every setting that will be saved with each epoch, times 20 reads,
% and checks that a change between two reads is detected. Nothing on the
% amplifier is changed (only Get functions are called).

if nargin < 1, channel = 1; end
fprintf('Connecting to MultiClamp Commander, channel %d ...\n', channel);
try
    mcc = fortenbachlab.util.MultiClampCommander(channel);
catch ex
    msg = ex.message;
    if isa(ex, 'NET.NetException')
        msg = char(ex.ExceptionObject.GetBaseException().Message);
    end
    fprintf(2, 'Could not connect: %s\n', msg);
    return;
end
fprintf('Connected: %s\nCommander reports:\n%s\n\n', mcc.description, mcc.available);

s = mcc.read();
if s.ok
    fprintf('Read OK.\n');
else
    fprintf(2, 'Read incomplete: %s\n', s.error);
end
p = mcc.epochParameters(s, 'Amp1');
fprintf('\nParameters that will be added to each epoch:\n');
for i = 1:size(p, 1)
    v = p{i, 2};
    if ischar(v), fprintf('  %-32s %s\n', p{i, 1}, v);
    elseif islogical(v), fprintf('  %-32s %d\n', p{i, 1}, v);
    else, fprintf('  %-32s %g\n', p{i, 1}, v); end
end

n = 20; t0 = tic;
for k = 1:n, mcc.read(); end
fprintf('\n%d reads: %.1f ms per read (prepareEpoch and completeEpoch each make one).\n', ...
    n, toc(t0) / n * 1e3);

% change detection, on a copy of the read
s2 = s;
if isfield(s2.raw, 'rsCompCorrection')
    s2.raw.rsCompCorrection = s2.raw.rsCompCorrection + 10;
    txt = fortenbachlab.util.MultiClampCommander.compare(s, s2);
    assert(contains(txt, 'rsCompCorrection'), 'change not detected');
    fprintf('Change detection OK: "%s"\n', txt);
end
assert(isempty(fortenbachlab.util.MultiClampCommander.compare(s, s)), 'false change');
fprintf('No-change check OK.\n');
end
