function inputs=wpr_inputs(source,options)
%WPR_INPUTS Cells, soma masks and adjusted Blue footprints for A/B assignment.
%   inputs = WPR_INPUTS(controller)      today's FOV in the AO controller
%   inputs = WPR_INPUTS(fovStruct)       struct with fov_id, cell_ids,
%            soma_masks, recording_enabled, stimulation_enabled,
%            blue_mask_adjustment_pixels, reference_image (tests, offline)
%
%   Eligible = Stim-enabled cells (the approved somata). Recording-only
%   cells are carried for display and cross-illumination only. Blue
%   footprints are each soma adjusted by blue_mask_adjustment_pixels with
%   apply_blue_mask_adjustment, i.e. the camera-space masks AO sends
%   to the DMD (before mirror quantisation).
%
%   Calibration (optional) is a table with cell_id, recruitment_probability
%   and mean_spikes_per_pulse (failures included), matched by cell ID.
%   geometry_hash identifies the somata, footprint setting and eligibility
%   an assignment was made for; any change makes a saved assignment stale.
arguments
    source
    options.Calibration table = table()
    options.MaxCells (1,1) double {mustBePositive,mustBeInteger} = 20
end
if isa(source,"adaptive_optopatch.AdaptiveOptopatchController")
    ctl=source; s=ctl.cellDecisionState();
    f=struct("fov_id",string(s.fov_id),"cell_ids",ctl.FovGeometry.cell_ids, ...
        "soma_masks",ctl.somaMasks(), ...
        "recording_enabled",reshape([s.cells.recording_enabled],[],1), ...
        "stimulation_enabled",reshape([s.cells.stimulation_enabled],[],1), ...
        "blue_mask_adjustment_pixels",double(ctl.PlanParameters.blue_mask_adjustment_pixels), ...
        "reference_image",ctl.ReferenceImage);
    assert(isequal(string({s.cells.cell_id})',f.cell_ids),"cell state and geometry disagree");
else
    f=source;
end
ids=reshape(string(f.cell_ids),[],1); n=numel(ids);
soma=logical(f.soma_masks);
blue=false(size(soma));
for k=1:n
    blue(:,:,k)=adaptive_optopatch.apply_blue_mask_adjustment(soma(:,:,k), ...
        f.blue_mask_adjustment_pixels,"Context","WPR "+ids(k));
end
c=zeros(n,2);
for k=1:n
    [yy,xx]=find(soma(:,:,k)); c(k,:)=[mean(xx) mean(yy)];
end
eligible=logical(f.stimulation_enabled(:));
capped=strings(0,1);
if nnz(eligible)>options.MaxCells
    e=find(eligible); capped=ids(e(options.MaxCells+1:end));
    eligible(e(options.MaxCells+1:end))=false;
end
inputs=struct("fov_id",string(f.fov_id),"cell_ids",ids,"soma_masks",soma,"blue_masks",blue, ...
    "centroids_xy",c,"eligible",eligible,"recording_only",logical(f.recording_enabled(:))&~logical(f.stimulation_enabled(:)), ...
    "capped_out",capped, ...
    "blue_mask_adjustment_pixels",double(f.blue_mask_adjustment_pixels), ...
    "calibration",options.Calibration,"reference_image",f.reference_image);
inputs.geometry_hash=geometry_hash(inputs);
end

function h=geometry_hash(inputs)
md=java.security.MessageDigest.getInstance("SHA-256");
md.update(uint8(inputs.soma_masks(:)));
md.update(unicode2native(char(strjoin(inputs.cell_ids,"|")+"#"+inputs.blue_mask_adjustment_pixels+"#"+ ...
    strjoin(string(double(inputs.eligible')),"")),"UTF-8"));
d=typecast(md.digest(),"uint8");
h=string(lower(reshape(dec2hex(d,2)',1,[])));
end
