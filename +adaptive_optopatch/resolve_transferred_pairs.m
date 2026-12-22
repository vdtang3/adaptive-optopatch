function pairs=resolve_transferred_pairs(pairs,idMap)
%RESOLVE_TRANSFERRED_PAIRS Status of each candidate pre->post pair after a transfer.
%   pairs is a table (pre_cell_id, post_cell_id, ...) or a struct array
%   with those fields; idMap is transferRoisFromPackage's ID map. Adds
%   current_pre_cell_id, current_post_cell_id and status:
%     resolved            both cells present on today's FOV
%     pre_missing / post_missing / both_missing
%   and shared_presynaptic (the same pre appears in several pairs, so a
%   single Blue target would drive more than one pair). Pairs are never
%   inferred: a pair that is not resolved stays visibly unresolved.
if istable(pairs), pairs=table2struct(pairs); end
if isempty(pairs)
    pairs=struct("pre_cell_id",{},"post_cell_id",{},"current_pre_cell_id",{}, ...
        "current_post_cell_id",{},"status",{},"shared_presynaptic",{});
    return
end
src=string({idMap.source_cell_id}); cur=string({idMap.current_cell_id});
pres=string({pairs.pre_cell_id});
for k=1:numel(pairs)
    a=cur(src==string(pairs(k).pre_cell_id)); b=cur(src==string(pairs(k).post_cell_id));
    if isempty(a), a=""; end
    if isempty(b), b=""; end
    pairs(k).current_pre_cell_id=a; pairs(k).current_post_cell_id=b;
    if strlength(a)>0 && strlength(b)>0, s="resolved";
    elseif strlength(a)==0 && strlength(b)==0, s="both_missing";
    elseif strlength(a)==0, s="pre_missing";
    else, s="post_missing";
    end
    pairs(k).status=s;
    pairs(k).shared_presynaptic=nnz(pres==string(pairs(k).pre_cell_id))>1;
end
end
