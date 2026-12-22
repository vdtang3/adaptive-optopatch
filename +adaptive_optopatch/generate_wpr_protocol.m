function protocol=generate_wpr_protocol(assignment,options)
%GENERATE_WPR_PROTOCOL Executable WPR definition from a frozen A/B assignment.
%   protocol = adaptive_optopatch.generate_wpr_protocol(a, InductionVoltageV=2, PingVoltageV=1.2)
%   protocol = adaptive_optopatch.generate_wpr_protocol(struct("A",idsA,"B",idsB), ...)
%
%   Per block (one acquisition, one AO dark start): 56 trials 2.000 s apart,
%   balanced and seeded within the block - 12 each of A250/B250/A500/B500
%   (5 x 20 ms at 20 Hz on A or B, then a 20 ms ping on the FIXED union
%   A∪B at 470 or 720 ms) and 4 each of A_only/B_only (ping omitted).
%
%   Membership is frozen here by cell ID. At Update plan the Stim-enabled
%   cells must be exactly A∪B; each pulse's DMD pattern is the union of
%   its population's adjusted Blue footprints (build_dmd_sequence_plan,
%   mask_group). Voltages are explicit: a population has no single cell
%   calibration. InductionVoltageV may be [A B]. Orange recording is the
%   normal Record-enabled union, unchanged across conditions.
arguments
    assignment (1,1) struct
    options.InductionVoltageV (1,:) double = NaN
    options.PingVoltageV (1,1) double = NaN
    options.Blocks (1,1) double {mustBeInteger,mustBeInRange(options.Blocks,1,5)} = 5
    options.TrialsPerDelayCondition (1,1) double {mustBeNonnegative,mustBeInteger} = 12
    options.TrialsTrainOnly (1,1) double {mustBeNonnegative,mustBeInteger} = 4
    options.DelaysS (1,:) double {mustBePositive} = [0.250 0.500]
    options.TrialIntervalS (1,1) double {mustBePositive} = 2.000
    options.PulsesPerTrain (1,1) double {mustBePositive,mustBeInteger} = 5
    options.FrequencyHz (1,1) double {mustBePositive} = 20
    options.PulseDurationS (1,1) double {mustBePositive} = 0.020
    options.PingDurationS (1,1) double {mustBePositive} = 0.020
    options.PreDelayS (1,1) double {mustBeNonnegative} = 0.500
    options.PostDelayS (1,1) double {mustBeNonnegative} = 1.000
    options.BaseRandomSeed (1,1) double {mustBeNonnegative,mustBeInteger} = 7001
    options.FlutMaxEntries (1,1) double {mustBePositive,mustBeInteger} = 4096
end
if isfield(assignment,"group") && isfield(assignment,"cell_ids")
    if isfield(assignment,"stale") && assignment.stale
        error("adaptive_optopatch:WprStaleAssignment","Review the stale assignment first.");
    end
    idsA=assignment.cell_ids(string(assignment.group)=="A");
    idsB=assignment.cell_ids(string(assignment.group)=="B");
    provenance=struct("fov_id",string(assignment.fov_id),"geometry_hash",string(assignment.geometry_hash), ...
        "assignment_seed",double(assignment.seed),"mode",string(assignment.mode), ...
        "blue_mask_adjustment_pixels",double(assignment.blue_mask_adjustment_pixels), ...
        "calibration_present",logical(assignment.calibration_provenance.present));
else
    idsA=string(assignment.A); idsB=string(assignment.B);
    provenance=struct("fov_id","","geometry_hash","","assignment_seed",NaN,"mode","explicit", ...
        "blue_mask_adjustment_pixels",NaN,"calibration_present",false);
end
idsA=reshape(idsA,1,[]); idsB=reshape(idsB,1,[]);
if isempty(idsA) || isempty(idsB), error("adaptive_optopatch:WprEmptyPopulation","A and B both need members."); end
if ~isempty(intersect(idsA,idsB)), error("adaptive_optopatch:WprOverlappingMembership","A and B must be disjoint."); end
vInd=options.InductionVoltageV; if isscalar(vInd), vInd=[vInd vInd]; end
if numel(vInd)~=2 || any(~isfinite([vInd options.PingVoltageV]) | [vInd options.PingVoltageV]<=0 | [vInd options.PingVoltageV]>5)
    error("adaptive_optopatch:WprVoltageRequired","InductionVoltageV ([A B] or one value) and PingVoltageV must be explicit, in (0,5] V.");
end
acq=cell(options.Blocks,1);
for b=1:options.Blocks
    id=sprintf("wpr_block_%02d",b);
    scheduler=struct("type","wpr_ab_ping","group_a_cell_ids",{idsA},"group_b_cell_ids",{idsB}, ...
        "induction_voltage_v",vInd,"ping_voltage_v",options.PingVoltageV, ...
        "trials_per_delay_condition",options.TrialsPerDelayCondition, ...
        "trials_train_only",options.TrialsTrainOnly,"delays_s",options.DelaysS, ...
        "trial_interval_s",options.TrialIntervalS,"pulses_per_train",options.PulsesPerTrain, ...
        "frequency_hz",options.FrequencyHz,"pulse_duration_s",options.PulseDurationS, ...
        "ping_duration_s",options.PingDurationS,"pre_delay_s",options.PreDelayS, ...
        "random_seed",options.BaseRandomSeed+b-1,"flut_max_entries",options.FlutMaxEntries, ...
        "chunk_index",b,"chunk_count",options.Blocks,"assignment_provenance",provenance);
    spec=adaptive_optopatch.acquisition_scheduler_spec(struct("scheduler",scheduler));
    adaptive_optopatch.generate_wpr_block_events(spec,b);   % timing checked now
    events=table(1,string(id),"1p_dmd",NaN,options.PulseDurationS,false,NaN,NaN, ...
        'VariableNames',{'pulse_id','condition_id','stimulation_source','onset_s', ...
        'duration_s','is_null','command_voltage_v','blue_mask_adjustment_pixels'});
    acq{b}=struct("acquisition_id",string(id),"events",events,"parameters",struct, ...
        "event_order_realized",true,"target_repetitions",1, ...
        "post_delay_s",options.PostDelayS,"scheduler",scheduler);
end
protocol=struct("schema_version","4.0.0","artifact_type","experiment_definition", ...
    "protocol_id","wpr_ab_ping_"+options.BaseRandomSeed,"protocol_type","wpr_ab_ping", ...
    "created_at",string(datetime("now","TimeZone","local")), ...
    "target_policy","multi_target_continuous","event_order","randomized", ...
    "random_seed",options.BaseRandomSeed, ...
    "parameter_sources",struct("command_voltage_v",["event","acquisition","protocol"]), ...
    "parameters",struct,"acquisitions",vertcat(acq{:}));
protocol=adaptive_optopatch.normalize_protocol(protocol);
end
