function ids=event_cell_ids(protocol,rows)
%EVENT_CELL_IDS The cells each selected event illuminates, population masks expanded.
%   ids = EVENT_CELL_IDS(protocol,rows) returns a column of cell IDs (with
%   repeats) for protocol.events(rows,:): the event's own target_cell_id,
%   or, for a population-mask event (mask_group, WPR), every member of
%   that population (protocol.mask_groups).
arguments
    protocol (1,1) struct
    rows = true(height(protocol.events),1)
end
e=protocol.events(rows,:);
if ~has_mask_groups(protocol)
    ids=string(e.target_cell_id); return
end
ids=strings(0,1);
for k=1:height(e)
    g=string(e.mask_group(k));
    if strlength(g)==0
        ids(end+1,1)=string(e.target_cell_id(k)); %#ok<AGROW>
    else
        m=protocol.mask_groups(string({protocol.mask_groups.name})==g);
        if isempty(m)
            error("adaptive_optopatch:UnknownMaskGroup","Event names unknown population mask '%s'.",g);
        end
        ids=[ids;reshape(string(m.cell_ids),[],1)]; %#ok<AGROW>
    end
end
end

function tf=has_mask_groups(protocol)
tf=isfield(protocol,"mask_groups") && ~isempty(protocol.mask_groups) && ...
    ismember("mask_group",string(protocol.events.Properties.VariableNames));
end
