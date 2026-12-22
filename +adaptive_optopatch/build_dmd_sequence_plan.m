function plan=build_dmd_sequence_plan(protocol,targets,options)
%BUILD_DMD_SEQUENCE_PLAN Map resolved events to unique physical DMD masks.
arguments
    protocol (1,1) struct
    targets (1,1) struct
    options.HoldPatternUntilTrigger (1,1) logical = false
    % Used only by blanket-depolarization acquisitions, whose plan is built
    % from a sample-exact state table: the live DAQ rate and the
    % DAQ-triggered voltage camera's frame period.
    options.SampleRateHz (1,1) double = NaN
    options.CameraFramePeriodS (1,1) double = NaN
end
if adaptive_optopatch.is_simultaneous_protocol(protocol)
    error("adaptive_optopatch:SimultaneousStaticPatternRequired", ...
        "Simultaneous acquisitions use one static pattern, never a DMD sequence.");
end
protocol=adaptive_optopatch.normalize_protocol(protocol); events=protocol.events;
blanket=adaptive_optopatch.blanket_depolarization_spec(protocol);
if blanket.enabled
    if options.HoldPatternUntilTrigger
        error("adaptive_optopatch:BlanketModeRequiresSlaveDmd", ...
            "Blanket depolarization advances the DMD on every DAQ edge in " + ...
            "slave mode. It is not available on a rig that holds patterns " + ...
            "with master-mode stepping.");
    end
    stateTable=adaptive_optopatch.build_blanket_state_table(protocol, ...
        options.SampleRateHz,options.CameraFramePeriodS);
    plan=adaptive_optopatch.build_blanket_dmd_sequence_plan( ...
        protocol,targets,stateTable);
    return
end
events=events(events.stimulation_source=="1p_dmd",:);
if isempty(events)
    error("adaptive_optopatch:NoOnePhotonEvents", ...
        "The acquisition contains no 1p_dmd events to map onto DMD patterns.");
end
required=["target_cell_id","target_index","dmd_pattern_index", ...
    "blue_mask_adjustment_pixels"];
if ~all(ismember(required,string(events.Properties.VariableNames)))
    error("adaptive_optopatch:UnresolvedDmdSequence", ...
        "Resolved target IDs and DMD pattern indices are required.");
end
n=height(events);
groupOf=strings(n,1);
if ismember("mask_group",string(events.Properties.VariableNames))
    groupOf=string(events.mask_group);
end
candidateMasks=false([size(targets.blank_dmd_mask),0]);
candidateKey=strings(0,1);
eventCandidate=zeros(n,1);
for k=1:n
    index=double(events.target_index(k)); adjustment=double(events.blue_mask_adjustment_pixels(k));
    if events.is_null(k)
        if index~=0, error("adaptive_optopatch:NullDmdPattern","Null pulses must use blank pattern index zero."); end
        key="blank";
    elseif strlength(groupOf(k))>0
        key="group:"+groupOf(k)+"|"+string(adjustment);
    elseif index<1 || index>size(targets.dmd_camera_masks,3) || fix(index)~=index
        error("adaptive_optopatch:DmdPatternIndexMismatch", ...
            "Pulse %s has invalid DMD pattern index %g.",string(events.pulse_id(k)),index);
    else
        if string(targets.targets(index).cell_id)~=events.target_cell_id(k)
            error("adaptive_optopatch:DmdPatternTargetMismatch", ...
                "Pulse %s target does not match its DMD pattern.",string(events.pulse_id(k)));
        end
        key=string(index)+"|"+string(adjustment);
    end
    candidate=find(candidateKey==key,1);
    if isempty(candidate)
        if events.is_null(k)
            mask=logical(targets.blank_dmd_mask);
        elseif strlength(groupOf(k))>0
            mask=population_mask(protocol,targets,groupOf(k),adjustment,events.pulse_id(k));
        else
            mask=adaptive_optopatch.apply_blue_mask_adjustment( ...
                targets.canonical_roi_masks(:,:,index),adjustment,"Context", ...
                sprintf("pulse %s, target %s",string(events.pulse_id(k)), ...
                events.target_cell_id(k)));
        end
        candidateKey(end+1,1)=key; %#ok<AGROW>
        candidateMasks(:,:,end+1)=logical(mask); %#ok<AGROW>
        candidate=numel(candidateKey);
    end
    eventCandidate(k)=candidate;
end

% Distinct target/adjustment pairs can still produce identical pixels. Slots
% are assigned from the actual final camera-space masks, not biological IDs.
uniqueMasks=false([size(targets.blank_dmd_mask),0]);
candidateSlot=zeros(numel(candidateKey),1);
for candidate=1:numel(candidateKey)
    slot=0;
    for existing=1:size(uniqueMasks,3)
        if isequal(candidateMasks(:,:,candidate),uniqueMasks(:,:,existing))
            slot=existing; break
        end
    end
    if slot==0
        uniqueMasks(:,:,end+1)=candidateMasks(:,:,candidate); %#ok<AGROW>
        slot=size(uniqueMasks,3);
    end
    candidateSlot(candidate)=slot;
end
eventSlots=candidateSlot(eventCandidate);
playlistSlots=eventSlots;
diagnostic=struct([]);
if isfield(protocol,"dmd_diagnostic")
    diagnostic=validate_dmd_diagnostic(protocol.dmd_diagnostic,events,eventSlots, ...
        size(uniqueMasks,3));
    % Program every event explicitly. A short repeating FLUT table may stop
    % at its end on a slave-triggered ALP controller rather than wrap.
    playlistSlots=eventSlots;
end
if options.HoldPatternUntilTrigger
    % ALP master stepping holds the selected picture until the next rising
    % edge. Entry 1 starts when the playlist is armed, before acquisition.
    settleS=0.001;
    activationS=double(events.onset_s(2:end))-settleS;
    previousOffsets=double(events.offset_s(1:end-1));
    if any(activationS<previousOffsets) || any(activationS<0)
        error("adaptive_optopatch:DmdSettleIntervalUnavailable", ...
            "Each target change needs at least 1 ms of dark interval before its blue pulse.");
    end
    patternActivation=[0;activationS];
    associatedPulseIds=events.pulse_id(2:end);
    associatedTargetIds=events.target_cell_id(2:end);
    initializationTrigger=NaN;
    mode="master";
else
    activationS=[0;double(events.offset_s(1:end-1))];
    patternActivation=activationS;
    associatedPulseIds=events.pulse_id;
    associatedTargetIds=events.target_cell_id;
    initializationTrigger=activationS(1);
    settleS=0;
    mode="slave";
end
plan=struct("schema_version","2.0.0","unique_camera_masks",uniqueMasks, ...
    "reference_camera",targets.reference_camera, ...
    "pattern_count",n,"event_count",n,"unique_mask_count",size(uniqueMasks,3), ...
    "pulse_id",events.pulse_id,"event_slot_indices",eventSlots, ...
    "programmed_playlist_slots",playlistSlots, ...
    "programmed_playlist_length",numel(playlistSlots), ...
    "stack_pattern_number",eventSlots, ...
    "target_cell_id",events.target_cell_id, ...
    "dmd_pattern_index",events.dmd_pattern_index, ...
    "pattern_activation_s",patternActivation, ...
    "dmd_trigger_s",activationS, ...
    "trigger_associated_pulse_id",associatedPulseIds, ...
    "trigger_target_cell_id",associatedTargetIds, ...
    "initialization_trigger_s",initializationTrigger, ...
    "advance_onset_s",double(events.offset_s(1:end-1)), ...
    "trigger_lead_s",settleS, ...
    "projection_mode",mode, ...
    "no_artificial_settle_interval",~options.HoldPatternUntilTrigger);
if ~isempty(diagnostic)
    plan.dmd_diagnostic=diagnostic;
end
end

function diagnostic=validate_dmd_diagnostic(value,events,eventSlots,uniqueCount)
required=["diagnostic_name","base_playlist_slots","base_playlist_length", ...
    "dmd_trigger_count","expected_wrapped_slots"];
if ~isstruct(value) || ~isscalar(value) || ...
        ~all(isfield(value,cellstr(required))) || ...
        ~ismember(string(value.diagnostic_name), ...
        ["dmd_flut_wrap","dmd_flut_sequence"])
    error("adaptive_optopatch:InvalidDmdDiagnostic", ...
        "The DMD diagnostic descriptor is missing or unsupported.");
end
base=double(value.base_playlist_slots(:));
expected=double(value.expected_wrapped_slots(:));
if uniqueCount~=3 || ~isequal(base,(1:3)') || ...
        double(value.base_playlist_length)~=3 || ...
        double(value.dmd_trigger_count)~=height(events) || ...
        ~isequal(expected,eventSlots) || numel(expected)~=height(events)
    error("adaptive_optopatch:InvalidDmdFlutWrapDiagnostic", ...
        ["The DMD FLUT diagnostic requires three distinct masks, base " ...
         "playlist [1 2 3], and one expected wrapped slot per event."]);
end
slotTargets=strings(3,1);
for slot=1:3
    event=find(eventSlots==slot,1);
    slotTargets(slot)=events.target_cell_id(event);
end
diagnostic=value;
diagnostic.base_playlist_slots=base;
diagnostic.expected_wrapped_slots=expected;
diagnostic.slot_target_cell_ids=slotTargets;
diagnostic.event_onset_s=double(events.onset_s(:));
diagnostic.pulse_duration_s=unique(double(events.duration_s));
diagnostic.command_voltage_v=unique(double(events.command_voltage_v));
end

function mask=population_mask(protocol,targets,name,adjustment,pulseId)
%POPULATION_MASK Union of a population's adjusted Blue footprints (WPR).
%   The same primitive and the same union as build_simultaneous_blue_mask,
%   per event: every member's canonical ROI adjusted, then OR-ed, so a
%   pixel lit by two members is lit once.
if ~isfield(protocol,"mask_groups") || isempty(protocol.mask_groups)
    error("adaptive_optopatch:UnknownMaskGroup","Pulse %s names population '%s' but the protocol has none.",string(pulseId),name);
end
g=protocol.mask_groups(string({protocol.mask_groups.name})==name);
if isempty(g)
    error("adaptive_optopatch:UnknownMaskGroup","Pulse %s names unknown population '%s'.",string(pulseId),name);
end
ids=string(g.cell_ids); idx=double(g.target_indices);
mask=false(size(targets.blank_dmd_mask));
for j=1:numel(ids)
    if idx(j)<1 || idx(j)>numel(targets.targets) || string(targets.targets(idx(j)).cell_id)~=ids(j)
        error("adaptive_optopatch:DmdPatternTargetMismatch","Population %s member %s does not match its target geometry.",name,ids(j));
    end
    mask=mask | adaptive_optopatch.apply_blue_mask_adjustment(targets.canonical_roi_masks(:,:,idx(j)), ...
        adjustment,"Context",sprintf("pulse %s, population %s, cell %s",string(pulseId),name,ids(j)));
end
end
