function [events,metadata]=generate_stp_probe_round_robin_schedule(targetCellIds,spec,commandVoltageV,options)
%GENERATE_STP_PROBE_ROUND_ROBIN_SCHEDULE STP induction train + same-cell probe, round robin.
%   One TRIAL per target per cycle, trials at a fixed onset interval,
%   targets visited in a fixed cyclic order (FOV order) every cycle:
%
%     induction  pulses_per_train pulses of pulse_duration_s at frequency_hz,
%                onsets 0, 1/f, 2/f, ... after the trial onset
%     probe      one probe_duration_s pulse on the SAME cell at the SAME
%                command voltage, probe_onset_s after the trial onset
%
%   Default (the agreed preset): 5 x 20 ms at 20 Hz (0/50/100/150/200 ms,
%   last offset 220 ms), probe at 470 ms (250 ms after the last offset),
%   550 ms trial onset interval, 70 cycles -> 210 trains for 3 targets.
%   Onsets are relative to the acquisition's stimulus time base; AO's
%   startup dark is added later, once, by apply_startup_dark_schedule.
%   Every event addresses one cell, so the normal single-target DMD
%   sequence executes it.
arguments
    targetCellIds (:,1) string
    spec (1,1) struct
    commandVoltageV double = NaN
    options.ConditionId (1,1) string = "stp_probe"
end
if isfield(spec,"target_order") && ~isempty(spec.target_order)
    order=reshape(string(spec.target_order),[],1);
    if ~isequal(sort(order),sort(targetCellIds))
        error("adaptive_optopatch:StpTargetOrderMismatch", ...
            "This STP protocol targets %s, in that order, but the Stim-enabled cells are %s. " + ...
            "Stim-enable exactly those cells.",strjoin(order," -> "),strjoin(targetCellIds,", "));
    end
    targetCellIds=order;
end
nT=numel(targetCellIds);
if nT==0, error("adaptive_optopatch:NoStpTargets","Select at least one Stim-enabled cell."); end
f=double(spec.frequency_hz); P=double(spec.pulses_per_train); d=double(spec.pulse_duration_s);
probeOn=double(spec.probe_onset_s); probeDur=double(spec.probe_duration_s);
interval=double(spec.trial_interval_s); cycles=double(spec.cycles);
local=[(0:P-1)'/f;probeOn]; dur=[repmat(d,P,1);probeDur];
lastInductionOffset=(P-1)/f+d;
if probeOn<lastInductionOffset+0.001-1e-12
    error("adaptive_optopatch:InvalidStpProbe","The probe must start at least 1 ms after the last induction pulse ends.");
end
if probeOn+probeDur>interval-0.001+1e-12
    error("adaptive_optopatch:InvalidStpProbe", ...
        "Trial interval %.3f s leaves no 1 ms dark gap after the probe (ends %.3f s).",interval,probeOn+probeDur);
end
voltage=double(commandVoltageV);
if isscalar(voltage), voltage=repmat(voltage,nT,1); end
nTrials=cycles*nT; E=numel(local);
trialTarget=repmat((1:nT)',cycles,1);
trialOnset=double(spec.pre_delay_s)+(0:nTrials-1)'*interval;
event_index=(1:nTrials*E)'; pulse_id=event_index;
ti=repelem((1:nTrials)',E);
onset_s=reshape((trialOnset'+local),[],1);
duration_s=repmat(dur,nTrials,1);
pulse_duration_s=duration_s; offset_s=onset_s+duration_s;
condition_id=repmat(options.ConditionId,numel(onset_s),1);
stimulation_source=repmat("1p_dmd",numel(onset_s),1);
target_cell_id=targetCellIds(trialTarget(ti));
is_null=false(numel(onset_s),1);
command_voltage_v=voltage(trialTarget(ti));
blue_mask_adjustment_pixels=NaN(numel(onset_s),1);
train_id=ti; pulse_in_train=repmat((1:E)',nTrials,1);
repeat_index=repelem(ceil((1:nTrials)'/nT),E);
frequency_hz=repmat(f,numel(onset_s),1);
events=table(event_index,pulse_id,condition_id,stimulation_source,target_cell_id, ...
    onset_s,pulse_duration_s,duration_s,offset_s,is_null,command_voltage_v, ...
    blue_mask_adjustment_pixels,train_id,pulse_in_train,repeat_index,frequency_hz);
metadata=struct("pulses_per_train",P,"frequency_hz",f,"pulse_duration_s",d, ...
    "probe_onset_s",probeOn,"probe_duration_s",probeDur, ...
    "probe_delay_after_last_offset_s",probeOn-lastInductionOffset, ...
    "trial_interval_s",interval,"cycles",cycles,"target_count",nT, ...
    "total_train_count",nTrials,"total_event_count",height(events), ...
    "trains_per_cell",cycles,"pulses_per_cell",cycles*E, ...
    "pre_delay_s",double(spec.pre_delay_s),"schedule_end_s",offset_s(end), ...
    "target_order",targetCellIds,"random_seed",double(spec.random_seed));
end
