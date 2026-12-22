function protocol=generate_population_train_check_protocol(options)
%GENERATE_POPULATION_TRAIN_CHECK_PROTOCOL WPR rig check: the induction train on ONE population.
%   protocol = adaptive_optopatch.generate_population_train_check_protocol(VoltageV=v)
%
%   The A-only / B-only recruitment check, runnable on the EXISTING
%   executable path: set Stim-enabled = exactly the members of A (or B),
%   then run this. Target policy simultaneous_stimulation_enabled_cells, so
%   the Blue pattern is the union of the Stim-enabled cells' adjusted
%   masks (build_simultaneous_blue_mask, the same union WPR uses), held
%   static, and mod488 alone makes the pulses:
%     Trains x [5 x 20 ms at 20 Hz], train onsets TrainIntervalS apart.
%   Run once with A's members Stim-enabled and once with B's; compare the
%   recruited cells. Voltage is explicit (a union has no cell calibration).
arguments
    options.VoltageV (1,1) double = NaN
    options.Trains (1,1) double {mustBePositive,mustBeInteger} = 10
    options.TrainIntervalS (1,1) double {mustBePositive} = 2.000
    options.PulsesPerTrain (1,1) double {mustBePositive,mustBeInteger} = 5
    options.FrequencyHz (1,1) double {mustBePositive} = 20
    options.PulseDurationS (1,1) double {mustBePositive} = 0.020
    options.PreDelayS (1,1) double {mustBeNonnegative} = 0.500
    options.PostDelayS (1,1) double {mustBeNonnegative} = 1.000
    options.Label (1,1) string = "population_train_check"
end
if ~isfinite(options.VoltageV) || options.VoltageV<=0 || options.VoltageV>5
    error("adaptive_optopatch:InvalidPopulationCheckVoltage", ...
        "VoltageV must be an explicit mod488 command in (0,5] V.");
end
local=(0:options.PulsesPerTrain-1)'/options.FrequencyHz;
if options.PulsesPerTrain>1 && options.PulseDurationS>=1/options.FrequencyHz
    error("adaptive_optopatch:OverlappingPulses","Pulse duration must be shorter than the pulse period.");
end
onset_s=reshape(options.PreDelayS+(0:options.Trains-1)*options.TrainIntervalS+local,[],1);
n=numel(onset_s);
events=table((1:n)',repmat(options.Label,n,1),repmat("1p_dmd",n,1),onset_s, ...
    repmat(options.PulseDurationS,n,1),false(n,1),repmat(options.VoltageV,n,1),NaN(n,1), ...
    repmat("rectangular",n,1),'VariableNames',{'pulse_id','condition_id','stimulation_source', ...
    'onset_s','duration_s','is_null','command_voltage_v','blue_mask_adjustment_pixels','command_waveform'});
acquisition=struct("acquisition_id",options.Label,"events",events,"parameters",struct, ...
    "event_order_realized",true,"target_repetitions",1, ...
    "acquisition_duration_s",onset_s(end)+options.PulseDurationS+options.PostDelayS);
protocol=struct("schema_version","4.0.0","artifact_type","experiment_definition", ...
    "protocol_id",options.Label,"protocol_type","four_pulse_ramp", ...
    "created_at",string(datetime("now","TimeZone","local")), ...
    "target_policy","simultaneous_stimulation_enabled_cells", ...
    "event_order","ordered","random_seed",0, ...
    "parameter_sources",struct("command_voltage_v",["event","acquisition","protocol"]), ...
    "parameters",struct,"acquisitions",acquisition);
protocol=adaptive_optopatch.normalize_protocol(protocol);
end
