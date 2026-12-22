function [events,trials,metadata]=generate_wpr_block_events(spec,blockIndex)
%GENERATE_WPR_BLOCK_EVENTS One WPR block: trials and their pulses, by population mask.
%   [events,trials] = GENERATE_WPR_BLOCK_EVENTS(spec,blockIndex) with spec
%   the normalized wpr_ab_ping scheduler (acquisition_scheduler_spec).
%   Trial conditions, balanced within the block and shuffled with
%   random_seed (+ blockIndex - 1 is already folded into spec.random_seed by
%   the definition, one seed per block):
%     A<d>, B<d> for each delay d (trials_per_delay_condition each):
%        train on A or B, then ping on AB at last offset + d
%     A_only, B_only (trials_train_only each): train only, ping omitted
%   Each event names its mask in mask_group ("A", "B" or "AB") and has an
%   explicit command voltage (induction_voltage_v(1|2) or ping_voltage_v).
arguments
    spec (1,1) struct
    blockIndex (1,1) double = 1
end
local=(0:spec.pulses_per_train-1)'/spec.frequency_hz;
lastOff=local(end)+spec.pulse_duration_s;
delays=reshape(double(spec.delays_s),1,[]);
if any(lastOff+delays+spec.ping_duration_s>spec.trial_interval_s-0.001+1e-12)
    error("adaptive_optopatch:WprTrialTooShort","The longest ping does not end 1 ms before the next trial.");
end
conds=strings(0,1); grp=strings(0,1); dly=zeros(0,1);
for g=["A","B"]
    for d=delays
        n=spec.trials_per_delay_condition;
        conds=[conds;repmat(g+string(round(1000*d)),n,1)]; grp=[grp;repmat(g,n,1)]; dly=[dly;repmat(d,n,1)]; %#ok<AGROW>
    end
end
for g=["A","B"]
    n=spec.trials_train_only;
    conds=[conds;repmat(g+"_only",n,1)]; grp=[grp;repmat(g,n,1)]; dly=[dly;NaN(n,1)]; %#ok<AGROW>
end
nTr=numel(conds);
rs=RandStream("mt19937ar","Seed",double(spec.random_seed));
o=randperm(rs,nTr)';
trials=table((1:nTr)',repmat(blockIndex,nTr,1),conds(o),grp(o),dly(o),isnan(dly(o)), ...
    spec.pre_delay_s+(0:nTr-1)'*spec.trial_interval_s, ...
    'VariableNames',["trial_id","block","condition","induction_group","delay_s","ping_omitted","trial_onset_s"]);
vA=spec.induction_voltage_v(1); vB=spec.induction_voltage_v(end);
ev=cell(nTr,1);
for t=1:nTr
    on=trials.trial_onset_s(t)+local; P=numel(on);
    role=repmat("induction",P,1); grpT=repmat(trials.induction_group(t),P,1);
    du=repmat(spec.pulse_duration_s,P,1);
    v=repmat(vA,P,1); if trials.induction_group(t)=="B", v(:)=vB; end
    if ~trials.ping_omitted(t)
        on(end+1)=trials.trial_onset_s(t)+lastOff+trials.delay_s(t); %#ok<AGROW>
        role(end+1)="ping"; grpT(end+1)="AB"; du(end+1)=spec.ping_duration_s; v(end+1)=spec.ping_voltage_v; %#ok<AGROW>
    end
    k=numel(on);
    ev{t}=table(repmat(trials.trial_id(t),k,1),repmat(trials.condition(t),k,1),role,grpT,on,du,v, ...
        repmat(trials.delay_s(t),k,1),repmat(trials.ping_omitted(t),k,1),(1:k)', ...
        'VariableNames',["trial_id","wpr_condition","role","mask_group","onset_s","duration_s", ...
        "command_voltage_v","delay_s","ping_omitted","pulse_in_trial"]);
end
events=vertcat(ev{:});
n=height(events);
events.event_index=(1:n)'; events.pulse_id=(1:n)';
events.pulse_duration_s=events.duration_s; events.offset_s=events.onset_s+events.duration_s;
events.stimulation_source=repmat("1p_dmd",n,1);
events.target_cell_id="group_"+events.mask_group;
events.is_null=false(n,1);
events.blue_mask_adjustment_pixels=NaN(n,1);
metadata=struct("trial_count",nTr,"event_count",n,"schedule_end_s",events.offset_s(end), ...
    "trial_interval_s",spec.trial_interval_s,"delays_s",delays,"random_seed",double(spec.random_seed), ...
    "conditions",unique(conds,"stable"));
end
