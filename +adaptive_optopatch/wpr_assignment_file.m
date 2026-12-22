function out=wpr_assignment_file(action,path,varargin)
%WPR_ASSIGNMENT_FILE Save or reload an A/B assignment by FOV and stable cell ID.
%   wpr_assignment_file("save",path,assignment)
%   [a] = wpr_assignment_file("load",path,inputs)
%
%   Loading matches cells by ID, never by row: the current FOV may list
%   cells in another order. It refuses another FOV, reports IDs that no
%   longer exist, and marks the assignment STALE (a.stale, a.stale_reasons)
%   when the somata, Blue footprint setting or eligibility changed since it
%   was saved; the score is then recomputed on today's geometry, and a stale
%   assignment must be reviewed before it is frozen into a protocol.
arguments
    action (1,1) string {mustBeMember(action,["save","load"])}
    path (1,1) string
end
arguments (Repeating)
    varargin
end
switch action
    case "save"
        wpr_assignment=varargin{1}; %#ok<NASGU>
        folder=fileparts(path); if strlength(folder)>0 && ~isfolder(folder), mkdir(folder); end
        save(path,"wpr_assignment","-v7");
        out=path;
    case "load"
        inputs=varargin{1};
        saved=load(path,"wpr_assignment").wpr_assignment;
        if string(saved.fov_id)~=inputs.fov_id
            error("adaptive_optopatch:WprWrongFov","Assignment is for FOV %s, not %s.",saved.fov_id,inputs.fov_id);
        end
        ids=inputs.cell_ids; n=numel(ids);
        group=repmat("",n,1); excluded=false(n,1); locked=false(n,1);
        [found,loc]=ismember(string(saved.cell_ids),ids);
        group(loc(found))=string(saved.group(found));
        excluded(loc(found))=saved.excluded(found);
        locked(loc(found))=saved.locked(found);
        reasons=strings(0,1);
        if any(~found), reasons(end+1)="cells no longer present: "+strjoin(string(saved.cell_ids(~found)),", "); end
        if string(saved.geometry_hash)~=inputs.geometry_hash
            reasons(end+1)="somata, Blue footprint setting or eligibility changed since saving";
        end
        a=adaptive_optopatch.wpr_assign_populations(inputs,"Mode","manual","Group",group, ...
            "Excluded",ids(excluded),"Locked",ids(locked & group~=""),"Seed",saved.seed);
        a.mode=string(saved.mode); a.created_at=string(saved.created_at);
        a.stale=~isempty(reasons); a.stale_reasons=reasons;
        a.frozen=logical(saved.frozen) && ~a.stale;
        out=a;
end
end
