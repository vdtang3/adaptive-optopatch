function selection=select_cells(controller,options)
%SELECT_CELLS Set Record and Stim for today's FOV in one change, by cell ID.
%   adaptive_optopatch.select_cells(ctl, Stim=["cell_012" "cell_031" "cell_007"])
%   adaptive_optopatch.select_cells(ctl, Record="all", Stim=[...])
%   adaptive_optopatch.select_cells(ctl, Record=["cell_001" ...], Stim=[...])
%
%   Record and Stim are independent: a cell can be either, both or
%   neither. Listed cells are enabled and every other cell is disabled for
%   that flag; "all" enables every cell, and an omitted flag is left
%   unchanged. IDs are the AO IDs on today's FOV, i.e. cell_<label> after a
%   Cell Segmentation (Cellpose-SAM) import. Unknown IDs change nothing.
%   Applied as one batch (setCellEligibilityBatch), equivalent to ticking
%   the checkboxes in the AO tab.
arguments
    controller
    options.Record string = strings(0,1)
    options.Stim string = strings(0,1)
end
ids=controller.FovGeometry.cell_ids;
if isempty(ids), error("adaptive_optopatch:NoCells","Today's FOV has no cells yet."); end
want=struct();
for name=["Record","Stim"]
    v=reshape(options.(name),[],1);
    if isempty(v), continue; end
    if isscalar(v) && lower(v)=="all", v=ids; end
    if isscalar(v) && lower(v)=="none", v=strings(0,1); end
    unknown=setdiff(v,ids);
    if ~isempty(unknown)
        error("adaptive_optopatch:UnknownCellId","Not on today's FOV: %s",strjoin(unknown,", "));
    end
    want.(name)=ismember(ids,v);
end
if isempty(fieldnames(want)), error("adaptive_optopatch:NothingSelected","Give Record and/or Stim."); end
edits=struct("cell_id",num2cell(ids));
for k=1:numel(ids)
    if isfield(want,"Record"), edits(k).RecordingEnabled=want.Record(k); end
    if isfield(want,"Stim"), edits(k).StimulationEnabled=want.Stim(k); end
end
controller.setCellEligibilityBatch(edits);
s=controller.cellDecisionState();
selection=table(string({s.cells.cell_id})',[s.cells.recording_enabled]',[s.cells.stimulation_enabled]', ...
    'VariableNames',["cell_id","record","stim"]);
end
