function report=validate_protocol(value)
%VALIDATE_PROTOCOL Validate a schema-4 definition or resolved acquisition.
arguments
    value (1,1) struct
end
issues=strings(0,1); protocol=struct([]);
try
    protocol=adaptive_optopatch.normalize_protocol(value);
    if string(protocol.artifact_type)=="experiment_definition"
        issues=[issues;validate_parameter_shapes(protocol.parameters,"protocol")];
        for k=1:numel(protocol.acquisitions)
            issues=[issues;validate_events(protocol.acquisitions(k).events,false)]; %#ok<AGROW>
            issues=[issues;validate_parameter_scopes(protocol.acquisitions(k))]; %#ok<AGROW>
            issues=[issues;validate_parameter_shapes( ...
                protocol.acquisitions(k).parameters,"acquisition")]; %#ok<AGROW>
        end
    else
        if adaptive_optopatch.is_simultaneous_protocol(protocol)
            fields=["simultaneous_target_cell_ids","simultaneous_target_indices", ...
                "simultaneous_target_stimulation_enabled"];
            if ~all(isfield(protocol,cellstr(fields))) || isempty(protocol.simultaneous_target_cell_ids)
                error("adaptive_optopatch:InvalidSimultaneousTargets","Frozen simultaneous target metadata is required.");
            end
            ids=string(protocol.simultaneous_target_cell_ids(:));
            indices=double(protocol.simultaneous_target_indices(:));
            enabled=protocol.simultaneous_target_stimulation_enabled(:);
            if numel(ids)~=numel(indices) || numel(enabled)~=numel(ids) || ~all(enabled) || ...
                    numel(unique(ids))~=numel(ids) || any(strlength(strip(ids))==0 | ids=="multiple") || ...
                    numel(unique(indices))~=numel(indices) || any(~isfinite(indices) | indices<1 | fix(indices)~=indices)
                error("adaptive_optopatch:InvalidSimultaneousTargets","Frozen simultaneous IDs, indices, and eligibility are invalid.");
            end
            events=protocol.events;
            if any(events.target_cell_id(~events.is_null)~="multiple") || any(events.target_index~=0) || ...
                    any(events.stimulation_source=="2p_spiral") || ...
                    ~isfield(protocol.parameters,"blue_mask_adjustment_pixels") || ...
                    any(events.blue_mask_adjustment_pixels(events.stimulation_source=="1p_dmd")~=protocol.parameters.blue_mask_adjustment_pixels)
                error("adaptive_optopatch:InvalidSimultaneousTargets","Simultaneous events require multiple/zero sentinel, 1P only, and one adjustment.");
            end
        end
        blanket=adaptive_optopatch.blanket_depolarization_spec(protocol);
        issues=validate_events(protocol.events,true, ...
            adaptive_optopatch.is_simultaneous_protocol(protocol), ...
            blanket.enabled && blanket.schedule=="population_target_sweep", ...
            mask_group_names(protocol));
        issues=[issues;validate_resolved_parameters(protocol.parameters,protocol.events)];
    end
catch exception
    issues=string(exception.message);
end

issues=unique(issues(strlength(issues)>0),"stable");
report=struct("schema_version","4.0.0","passed",isempty(issues), ...
    "issues",issues,"protocol",protocol);
end

function issues=validate_parameter_shapes(parameters,scope)
issues=strings(0,1);
metadata=adaptive_optopatch.protocol_parameter_metadata();
for k=1:numel(metadata)
    name=string(metadata(k).name);
    if isfield(parameters,name) && ...
            (~isnumeric(parameters.(name)) || ~isscalar(parameters.(name)))
        issues(end+1)=scope+"-level parameter "+name+ ...
            " must be a scalar. Vectors never create acquisition boundaries; "+ ...
            "define separate acquisition entries explicitly."; %#ok<AGROW>
    end
end
end

function issues=validate_events(events,resolved,simultaneous,populationTarget,maskGroupNames)
if nargin<5, maskGroupNames=strings(0,1); end
%VALIDATE_EVENTS Check one acquisition's event table.
%   POPULATIONTARGET is the blanket population-target sweep, whose epochs
%   address the union of every selected cell's mask. That target belongs to
%   the acquisition rather than to one cell, so those rows carry the
%   sentinel target "population" with index 0, exactly as the simultaneous
%   policy carries "multiple".
if nargin<3, simultaneous=false; end
if nargin<4, populationTarget=false; end
issues=strings(0,1); onset=events.onset_s; duration=events.duration_s;
if isempty(events), issues(end+1)="Every acquisition requires at least one event."; return; end
if numel(unique(events.pulse_id))~=height(events)
    issues(end+1)="Pulse IDs must be unique within an acquisition.";
end
if any(strlength(strip(events.condition_id))==0)
    issues(end+1)="Condition IDs must be nonempty.";
end
source=events.stimulation_source;
if any(~ismember(source,["1p_dmd","2p_spiral","none"]))
    issues(end+1)="Every event requires stimulation_source equal to 1p_dmd, 2p_spiral, or none.";
end
if any(events.is_null ~= (source=="none"))
    issues(end+1)="Null events must use stimulation_source none, and non-null events may not use none.";
end
if any(events.is_null & isfinite(events.command_voltage_v) & events.command_voltage_v~=0)
    issues(end+1)="Null events may not command stimulation voltage.";
end
if resolved || all(isfinite(onset))
    if any(~isfinite(onset) | onset<0), issues(end+1)="Pulse onsets must be finite and nonnegative."; end
    [sorted,index]=sort(onset); finish=sorted+duration(index);
    overlap=find(sorted(2:end)<finish(1:end-1)-1e-12,1);
    if ~isempty(overlap)
        sources=events.stimulation_source(index);
        if sources(overlap)~=sources(overlap+1) && ...
                all(ismember(sources(overlap:overlap+1),["1p_dmd","2p_spiral"]))
            issues(end+1)="A 1p_dmd interval overlaps a 2p_spiral interval; simultaneous sources are not supported.";
        else
            issues(end+1)="Protocol pulses overlap in time.";
        end
    end
end
if any(isfinite(duration) & duration<=0)
    issues(end+1)="Pulse durations must be positive when specified.";
end
if resolved
    nonNull=~events.is_null;
    if any(strlength(events.target_cell_id(nonNull))==0)
        issues(end+1)="Resolved pulses require literal target cell IDs.";
    end
    if any(~isfinite(events.command_voltage_v(nonNull)) | ...
            events.command_voltage_v(nonNull)<=0 | ...
            events.command_voltage_v(nonNull)>5)
        issues(end+1)="Resolved non-null command voltages must lie in (0,5] V.";
    end
    if any(~isfinite(duration) | duration<=0)
        issues(end+1)="Resolved pulse durations must be positive and finite.";
    end
    if populationTarget && any(events.target_cell_id(nonNull)~="population")
        issues(end+1)="Every blanket population-target epoch must name the "+ ...
            "sentinel target ""population"".";
    end
    maskGroupEvent=false(height(events),1);
    if ismember("mask_group",string(events.Properties.VariableNames))
        maskGroupEvent=strlength(string(events.mask_group))>0;
        names=maskGroupNames;
        if any(maskGroupEvent & ~ismember(string(events.mask_group),names))
            issues(end+1)="Population-mask events must name a population in mask_groups.";
        end
        if any(maskGroupEvent & events.target_index~=0)
            issues(end+1)="Population-mask events address no single cell and use target index zero.";
        end
    end
    single=nonNull & ~maskGroupEvent;
    if ~simultaneous && ~populationTarget && any(~isfinite(events.target_index(single)) | ...
            events.target_index(single)<1 | ...
            fix(events.target_index(single))~=events.target_index(single))
        issues(end+1)="Resolved non-null target indices must be positive integers.";
    end
    if any(events.target_index(events.is_null)~=0)
        issues(end+1)="Resolved null events must use target index zero.";
    end
    adjustment=events.blue_mask_adjustment_pixels(source=="1p_dmd");
    if any(~isfinite(adjustment) | fix(adjustment)~=adjustment)
        issues(end+1)="Resolved Blue DMD-mask adjustments must be finite integers.";
    end
end
end

function issues=validate_resolved_parameters(parameters,events)
issues=strings(0,1);
if ~isfield(parameters,"orange_expansion_pixels") || ...
        ~isfinite(parameters.orange_expansion_pixels) || ...
        parameters.orange_expansion_pixels<0 || ...
        fix(parameters.orange_expansion_pixels)~=parameters.orange_expansion_pixels
    issues(end+1)="Resolved Orange DMD-mask expansion must be a nonnegative integer.";
end
hasTwoPhoton=any(events.stimulation_source=="2p_spiral");
for name=["spiral_radius_um","spiral_density_points_per_volt"]
    if ~hasTwoPhoton, continue; end
    if ~isfield(parameters,name) || ~isfinite(parameters.(name)) || ...
            parameters.(name)<=0
        issues(end+1)="Resolved "+replace(name,"_"," ")+ ...
            " must be positive and finite."; %#ok<AGROW>
    end
end
end

function issues=validate_parameter_scopes(acquisition)
issues=strings(0,1);
names=string(acquisition.events.Properties.VariableNames);
for name=["orange_expansion_pixels","spiral_radius_um", ...
        "spiral_density_points_per_volt"]
    if ismember(name,names)
        values=double(acquisition.events.(name));
        if any(isfinite(values))
            issues(end+1)=scope_message(name); %#ok<AGROW>
        end
    end
end
end

function value=scope_message(name)
labels=struct("orange_expansion_pixels","Orange DMD mask expansion", ...
    "spiral_radius_um","2P spiral radius", ...
    "spiral_density_points_per_volt","2P spiral density");
value=labels.(name)+" cannot vary within one acquisition. "+ ...
    "Define separate acquisition entries explicitly.";
end

function names=mask_group_names(protocol)
names=strings(0,1);
if isfield(protocol,"mask_groups") && ~isempty(protocol.mask_groups)
    names=reshape(string({protocol.mask_groups.name}),[],1);
end
end
