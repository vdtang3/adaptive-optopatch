function sched=build_wpr_schedule(assignment,inputs,options)
%BUILD_WPR_SCHEDULE Dry-run WPR blocks: event-specific A, B and A∪B masks.
%   sched = BUILD_WPR_SCHEDULE(assignment,inputs,InductionVoltageV=v,PingVoltageV=p)
%
%   Per block (one continuous recording, one AO dark start), trials every
%   TrialIntervalS in a seeded order that is balanced within the block:
%     A250 / B250 / A500 / B500 (12 each): 5 x 20 ms at 20 Hz on A or B
%       (onsets 0/50/100/150/200 ms, last offset 220 ms), then a 20 ms ping
%       on A∪B at 470 or 720 ms (250 or 500 ms after the last offset)
%     A_only / B_only (4 each): the same train, ping omitted
%   56 trials, 2.000 s apart. The ping union is FIXED (A∪B of the frozen
%   assignment) on every ping trial; Orange recording is unchanged.
%
%   Onsets are relative to the stimulus time base; AO adds its startup dark
%   once, later (apply_startup_dark_schedule). Voltages are explicit: one
%   modulator level per pulse, induction (per population allowed) and ping
%   independently.
%
%   MASK SEQUENCE CHECK. Every event is resolved to one of three camera
%   masks (A, B, AB = unions of the members' adjusted Blue footprints) and
%   checked against the Spinning Upright DMD timing: in master mode each
%   pattern is activated MaskSettleS before its pulse, which must not fall
%   inside the previous pulse; the playlist length must fit the FLUT.
%
%   EXECUTION IS NOT AVAILABLE. AO's DMD sequence (build_dmd_sequence_plan)
%   and protocol resolution give every 1p_dmd event exactly one target
%   cell (target_index -> that cell's mask and calibrated voltage). Group
%   masks per event need: a group-mask column in resolved events, its use
%   in build_dmd_sequence_plan's mask key, and group-aware accounting,
%   frame maps and voltage resolution. sched.execution_available is false
%   and sched.execution_gap says so; nothing here drives hardware.
arguments
    assignment (1,1) struct
    inputs (1,1) struct
    options.InductionVoltageV (1,:) double = NaN     % scalar, or [A B]
    options.PingVoltageV (1,1) double = NaN
    options.Blocks (1,1) double {mustBeInteger,mustBeInRange(options.Blocks,1,5)} = 5
    options.TrialsPerDelayCondition (1,1) double {mustBePositive,mustBeInteger} = 12
    options.TrialsTrainOnly (1,1) double {mustBeNonnegative,mustBeInteger} = 4
    options.DelaysS (1,:) double = [0.250 0.500]
    options.TrialIntervalS (1,1) double {mustBePositive} = 2.000
    options.PulsesPerTrain (1,1) double {mustBePositive,mustBeInteger} = 5
    options.FrequencyHz (1,1) double {mustBePositive} = 20
    options.PulseDurationS (1,1) double {mustBePositive} = 0.020
    options.PingDurationS (1,1) double {mustBePositive} = 0.020
    options.PreDelayS (1,1) double {mustBeNonnegative} = 0.500
    options.PostDelayS (1,1) double {mustBeNonnegative} = 1.000
    options.Seed (1,1) double {mustBeNonnegative,mustBeInteger} = 7001
    options.MaskSettleS (1,1) double {mustBeNonnegative} = 0.001
    options.FlutMaxEntries (1,1) double {mustBePositive,mustBeInteger} = 4096
end
if isfield(assignment,"stale") && assignment.stale
    error("adaptive_optopatch:WprStaleAssignment","The assignment is stale (%s). Review it first.", ...
        strjoin(assignment.stale_reasons,"; "));
end
if string(assignment.geometry_hash)~=inputs.geometry_hash
    error("adaptive_optopatch:WprStaleAssignment","The FOV changed since this assignment was made.");
end
g=string(assignment.group); ids=assignment.cell_ids;
if ~any(g=="A") || ~any(g=="B")
    error("adaptive_optopatch:WprEmptyPopulation","Both A and B need at least one member.");
end
vInd=options.InductionVoltageV; if isscalar(vInd), vInd=[vInd vInd]; end
check_voltage(vInd,"InductionVoltageV"); check_voltage(options.PingVoltageV,"PingVoltageV");

masks=struct("A",any(inputs.blue_masks(:,:,g=="A"),3),"B",any(inputs.blue_masks(:,:,g=="B"),3));
masks.AB=masks.A|masks.B;

local=(0:options.PulsesPerTrain-1)'/options.FrequencyHz;
lastOff=local(end)+options.PulseDurationS;
pingOn=lastOff+options.DelaysS;
if any(pingOn+options.PingDurationS>options.TrialIntervalS-options.MaskSettleS)
    error("adaptive_optopatch:WprTrialTooShort","The longest ping does not fit the trial interval.");
end
conds=strings(0,1); grp=strings(0,1); dly=zeros(0,1);
for gg=["A","B"]
    for d=options.DelaysS
        conds=[conds;repmat(gg+string(round(1000*d)),options.TrialsPerDelayCondition,1)]; %#ok<AGROW>
        grp=[grp;repmat(gg,options.TrialsPerDelayCondition,1)]; dly=[dly;repmat(d,options.TrialsPerDelayCondition,1)]; %#ok<AGROW>
    end
end
for gg=["A","B"]
    conds=[conds;repmat(gg+"_only",options.TrialsTrainOnly,1)]; grp=[grp;repmat(gg,options.TrialsTrainOnly,1)]; dly=[dly;NaN(options.TrialsTrainOnly,1)]; %#ok<AGROW>
end
nTr=numel(conds);
blocks=struct("block",{},"trials",{},"events",{},"stimulus_end_s",{});
for b=1:options.Blocks
    rs=RandStream("mt19937ar","Seed",options.Seed+b-1);
    o=randperm(rs,nTr)';
    trial_id=(1:nTr)'+(b-1)*nTr;
    trials=table(trial_id,repmat(b,nTr,1),conds(o),grp(o),dly(o),isnan(dly(o)), ...
        options.PreDelayS+(0:nTr-1)'*options.TrialIntervalS, ...
        'VariableNames',["trial_id","block","condition","induction_group","delay_s","ping_omitted","trial_onset_s"]);
    ev=cell(nTr,1);
    for t=1:nTr
        on=trials.trial_onset_s(t)+local; P=numel(on);
        role=repmat("induction",P,1); mid=repmat(trials.induction_group(t),P,1);
        du=repmat(options.PulseDurationS,P,1);
        v=repmat(vInd(1+(trials.induction_group(t)=="B")),P,1);
        if ~trials.ping_omitted(t)
            on(end+1)=trials.trial_onset_s(t)+lastOff+trials.delay_s(t); role(end+1)="ping"; %#ok<AGROW>
            mid(end+1)="AB"; du(end+1)=options.PingDurationS; v(end+1)=options.PingVoltageV; %#ok<AGROW>
        end
        k=numel(on);
        ev{t}=table(repmat(trials.trial_id(t),k,1),repmat(trials.condition(t),k,1),role,mid,on,du,on+du,v, ...
            repmat(trials.delay_s(t),k,1),repmat(trials.ping_omitted(t),k,1),(1:k)', ...
            'VariableNames',["trial_id","condition","role","mask_id","onset_s","duration_s","offset_s", ...
            "command_voltage_v","delay_s","ping_omitted","pulse_in_trial"]);
    end
    events=vertcat(ev{:}); events.event_index=(1:height(events))';
    blocks(b)=struct("block",b,"trials",trials,"events",events,"stimulus_end_s",events.offset_s(end));
end
validation=validate_sequence(blocks,masks,inputs,g,options);
budget=adaptive_optopatch.experiment_time_budget([blocks.stimulus_end_s]', ...
    "PostDelayS",options.PostDelayS);
assignment.frozen=true;
sched=struct("schema_version","1.0.0","protocol_type","wpr_ab_ping", ...
    "assignment",assignment,"membership",table(ids,g,'VariableNames',["cell_id","group"]), ...
    "masks",masks,"parameters",options,"blocks",blocks,"validation",validation, ...
    "time_budget",budget,"startup_dark_applied",false, ...
    "execution_available",false, ...
    "execution_gap","AO resolves and sequences every 1p_dmd event as ONE target cell (target_index): " + ...
        "build_dmd_sequence_plan keys masks by target_index, resolve_protocol takes voltage per cell, " + ...
        "and accounting/frame maps assume single targets. Event-specific A/B/A∪B group masks are not " + ...
        "executable until those accept a group-mask event. Dry run and mask preview only.");
end

function v=validate_sequence(blocks,masks,inputs,g,options)
issues=strings(0,1);
for b=1:numel(blocks)
    e=blocks(b).events;
    activation=e.onset_s(2:end)-options.MaskSettleS;
    bad=find(activation<e.offset_s(1:end-1)-1e-12);
    if ~isempty(bad), issues(end+1)=sprintf("block %d: %d events lack %.1f ms dark before the next mask",b,numel(bad),1e3*options.MaskSettleS); end %#ok<AGROW>
    cap=adaptive_optopatch.calculate_dmd_flut_playlist_capacity(options.FlutMaxEntries,3);
    if height(e)>cap, issues(end+1)=sprintf("block %d: %d events exceed FLUT capacity %d",b,height(e),cap); end %#ok<AGROW>
    t=blocks(b).trials;
    for k=1:height(t)
        r=e(e.trial_id==t.trial_id(k),:);
        ind=r(r.role=="induction",:); ping=r(r.role=="ping",:);
        if height(ind)~=options.PulsesPerTrain || any(ind.mask_id~=t.induction_group(k))
            issues(end+1)=sprintf("trial %d: induction masks wrong",t.trial_id(k)); %#ok<AGROW>
        end
        if t.ping_omitted(k)~=(height(ping)==0) || (height(ping)==1 && ping.mask_id~="AB")
            issues(end+1)=sprintf("trial %d: ping mask or omission wrong",t.trial_id(k)); %#ok<AGROW>
        end
    end
end
% each mask is exactly the union of its members' footprints
recomputed=struct("A",any(inputs.blue_masks(:,:,g=="A"),3),"B",any(inputs.blue_masks(:,:,g=="B"),3));
okMasks=isequal(recomputed.A,masks.A) && isequal(recomputed.B,masks.B) && isequal(masks.AB,masks.A|masks.B);
if ~okMasks, issues(end+1)="resolved masks differ from member unions"; end
v=struct("passed",isempty(issues),"issues",issues,"unique_masks",3, ...
    "events_per_block",arrayfun(@(x) height(x.events),blocks), ...
    "mask_settle_s",options.MaskSettleS,"masks_are_member_unions",okMasks);
end

function check_voltage(v,name)
if any(~isfinite(v) | v<=0 | v>5)
    error("adaptive_optopatch:WprVoltageRequired", ...
        "%s must be explicit, in (0,5] V: a population mask has no single cell calibration.",name);
end
end
