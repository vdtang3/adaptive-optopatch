function protocol=generate_stp_probe_protocol(options)
%GENERATE_STP_PROBE_PROTOCOL STP preset: induction train + same-cell probe, round robin.
%   protocol = adaptive_optopatch.generate_stp_probe_protocol()   % agreed preset
%
%   FOV-independent schema-4 definition. Targets are the Stim-enabled cells
%   at Update plan (normally the confirmed unique presynaptic cells), in
%   FOV order. One acquisition per block, each a continuous recording with
%   one AO dark start. Per block and target cycle:
%     5 x 20 ms at 20 Hz (onsets 0/50/100/150/200 ms), probe 20 ms at
%     470 ms on the same cell at the same voltage, trials every 550 ms,
%     70 cycles (210 trains for 3 targets).
%   CommandVoltageV NaN = each cell's own selected Blue voltage.
%   Keep AO Repeats at 1; Blocks sets the number of acquisitions.
arguments
    options.Blocks (1,1) double {mustBePositive,mustBeInteger} = 5
    options.Cycles (1,1) double {mustBePositive,mustBeInteger} = 70
    options.PulsesPerTrain (1,1) double {mustBePositive,mustBeInteger} = 5
    options.FrequencyHz (1,1) double {mustBePositive} = 20
    options.PulseDurationS (1,1) double {mustBePositive} = 0.020
    options.ProbeOnsetS (1,1) double {mustBePositive} = 0.470
    options.ProbeDurationS (1,1) double {mustBePositive} = 0.020
    options.TrialIntervalS (1,1) double {mustBePositive} = 0.550
    options.PreDelayS (1,1) double {mustBeNonnegative} = 0.500
    options.PostDelayS (1,1) double {mustBeNonnegative} = 0.500
    options.CommandVoltageV (1,1) double = NaN
    options.BaseRandomSeed (1,1) double {mustBeNonnegative,mustBeInteger} = 5101
    options.FlutMaxEntries (1,1) double {mustBePositive,mustBeInteger} = 4096
    % Explicit round-robin order, e.g. ["cell_008" "cell_019" "cell_022"]. At
    % Update plan the Stim-enabled cells must be exactly these; empty = FOV order.
    options.TargetOrder string = strings(1,0)
end
if numel(unique(options.TargetOrder))~=numel(options.TargetOrder)
    error("adaptive_optopatch:InvalidStpTargetOrder","TargetOrder must not repeat a cell.");
end
if isfinite(options.CommandVoltageV) && (options.CommandVoltageV<=0 || options.CommandVoltageV>5)
    error("adaptive_optopatch:InvalidStpVoltage","CommandVoltageV must be NaN or in (0,5] V.");
end
acq=cell(options.Blocks,1);
for b=1:options.Blocks
    id=sprintf("stp_probe_block_%02d",b);
    scheduler=struct("type","stp_probe_round_robin","cycles",options.Cycles, ...
        "pulses_per_train",options.PulsesPerTrain,"frequency_hz",options.FrequencyHz, ...
        "pulse_duration_s",options.PulseDurationS,"probe_onset_s",options.ProbeOnsetS, ...
        "probe_duration_s",options.ProbeDurationS,"trial_interval_s",options.TrialIntervalS, ...
        "pre_delay_s",options.PreDelayS,"random_seed",options.BaseRandomSeed+b-1, ...
        "flut_max_entries",options.FlutMaxEntries,"chunk_index",b,"chunk_count",options.Blocks, ...
        "target_order",{reshape(options.TargetOrder,1,[])});
    % Validated now, not at Update plan: the timing does not depend on cells.
    adaptive_optopatch.generate_stp_probe_round_robin_schedule("check",rmfield(scheduler,"target_order"));
    events=table(1,string(id),"1p_dmd",NaN,options.PulseDurationS,false, ...
        options.CommandVoltageV,NaN,'VariableNames',{'pulse_id','condition_id', ...
        'stimulation_source','onset_s','duration_s','is_null','command_voltage_v', ...
        'blue_mask_adjustment_pixels'});
    acq{b}=struct("acquisition_id",string(id),"events",events,"parameters",struct, ...
        "event_order_realized",true,"target_repetitions",1, ...
        "post_delay_s",options.PostDelayS,"scheduler",scheduler);
end
protocol=struct("schema_version","4.0.0","artifact_type","experiment_definition", ...
    "protocol_id","stp_probe_round_robin_"+options.BaseRandomSeed, ...
    "protocol_type","stp_probe_round_robin", ...
    "created_at",string(datetime("now","TimeZone","local")), ...
    "target_policy","multi_target_continuous", ...
    "event_order","randomized","random_seed",options.BaseRandomSeed, ...
    "parameter_sources",struct("command_voltage_v",["event","acquisition","protocol","fov_cell"]), ...
    "parameters",struct,"acquisitions",vertcat(acq{:}));
protocol=adaptive_optopatch.normalize_protocol(protocol);
end
