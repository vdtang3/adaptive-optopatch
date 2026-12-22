function report=compare_revisit_footprints(controller,options)
%COMPARE_REVISIT_FOOTPRINTS Today's Orange/Blue masks vs the transferred historical ones.
%   report = COMPARE_REVISIT_FOOTPRINTS(ctl)            % after transferRoisFromPackage
%   COMPARE_REVISIT_FOOTPRINTS(ctl,File="stp_masks.png")
%
%   Rebuilds, ONCE, from today's edited somata with the recorded settings
%   (Orange: soma + orange_expansion_pixels, union over Record-enabled;
%   Blue: apply_blue_mask_adjustment per Stim-enabled cell) - the same
%   camera-space masks AO plans with - and compares them with the archived
%   camera-space masks carried through the SAME global transform (nearest
%   neighbour). DMD projection uses today's calibrations at plan time; no
%   old device-space bitmap or voltage is reused here.
%
%   Reports per Blue target: Dice vs history, clipped fraction, and the
%   fraction of every candidate POSTSYNAPTIC soma it covers (unintended
%   drive of the cell that should only respond).
arguments
    controller
    options.File (1,1) string = ""
    options.Visible (1,1) logical = true
end
t=controller.RoiTransfer;
if isempty(t), error("adaptive_optopatch:NoRoiTransfer","No transferred FOV: run transferRoisFromPackage first."); end
pkg=adaptive_optopatch.read_fov_reference_package(t.package_folder);
p=controller.PlanParameters; s=controller.cellDecisionState();
ids=controller.FovGeometry.cell_ids; soma=controller.somaMasks(); sz=size(soma,[1 2]);
rec=[s.cells.recording_enabled]'; stim=[s.cells.stimulation_enabled]';
orange=false(sz); blue=false([sz numel(ids)]);
for k=1:numel(ids)
    if rec(k), orange=orange|imdilate(soma(:,:,k),strel("disk",double(p.orange_expansion_pixels),0)); end
    if stim(k), blue(:,:,k)=adaptive_optopatch.apply_blue_mask_adjustment(soma(:,:,k),double(p.blue_mask_adjustment_pixels)); end
end
tf=affinetform2d(double(t.source_to_current_matrix)); outView=imref2d(sz);
warp=@(m) imwarp(m,tf,"nearest","OutputView",outView);
histOrange=warp(pkg.camera_space.orange_combined_archived);
settingsMatch=double(p.orange_expansion_pixels)==pkg.settings.orange_expansion_pixels && ...
    double(p.blue_mask_adjustment_pixels)==pkg.settings.blue_mask_adjustment_pixels;
pairs=t.candidate_pairs; posts=strings(0,1);
if ~isempty(pairs), posts=string({pairs.current_post_cell_id}); posts=posts(strlength(posts)>0); end
rows={};
for k=find(stim)'
    b=blue(:,:,k); dice=NaN;
    hi=find(pkg.camera_space.blue_mask_cell_ids==ids(k),1);
    if ~isempty(hi)
        h=warp(pkg.camera_space.blue_masks_archived(:,:,hi)); dice=2*nnz(b&h)/max(nnz(b)+nnz(h),1);
    end
    full=adaptive_optopatch.apply_blue_mask_adjustment(padarray(soma(:,:,k),[60 60]),double(p.blue_mask_adjustment_pixels));
    clipped=1-nnz(b)/max(nnz(full),1);
    postCov=NaN; postId="";
    for q=posts
        j=find(ids==q,1); if isempty(j) || j==k, continue; end
        c=nnz(b&soma(:,:,j))/max(nnz(soma(:,:,j)),1);
        if isnan(postCov) || c>postCov, postCov=c; postId=q; end
    end
    rows(end+1,:)={ids(k),nnz(b),dice,clipped,postId,postCov}; %#ok<AGROW>
end
blueT=cell2table(rows,'VariableNames',["cell_id","blue_pixels","dice_vs_history","clipped_fraction","most_covered_post","post_soma_fraction_covered"]);
if isempty(rows), blueT=table(); end
report=struct("settings_match_package",settingsMatch, ...
    "orange_pixels",nnz(orange),"orange_dice_vs_history",2*nnz(orange&histOrange)/max(nnz(orange)+nnz(histOrange),1), ...
    "orange_clipped_history_pixels",nnz(pkg.camera_space.orange_combined_archived)-nnz(histOrange), ...
    "blue",blueT,"stim_cell_ids",ids(stim),"recording_cell_ids",ids(rec), ...
    "unresolved_pairs",unresolved(pairs),"orange_mask",orange,"blue_masks",blue(:,:,stim));
if strlength(options.File)>0 || options.Visible
    fig=figure("Visible",options.Visible,"Color","w","Position",[40 40 1500 520]);
    ax=axes(fig); img=adaptive_optopatch.reference_display_image(controller.ReferenceImage);
    imshow(img,"Parent",ax); hold(ax,"on");
    outline(ax,orange,[1 0.55 0],1.5); outline(ax,histOrange,[1 0.55 0],0.5,":");
    for k=find(stim)', outline(ax,blue(:,:,k),[0.2 0.6 1],1.2); end
    for k=1:numel(ids), outline(ax,soma(:,:,k),[1 1 0],0.7); end
    title(ax,sprintf("Today: Orange union (solid) vs history (dotted, Dice %.2f); Blue targets %s; unresolved pairs %d", ...
        report.orange_dice_vs_history,strjoin(ids(stim),","),numel(report.unresolved_pairs)),"Interpreter","none","FontSize",9);
    if strlength(options.File)>0, exportgraphics(fig,options.File,"Resolution",110); end
end
end

function u=unresolved(pairs)
u=strings(0,1);
if isempty(pairs), return; end
st=string({pairs.status});
u=string({pairs(st~="resolved").pre_cell_id})+"->"+string({pairs(st~="resolved").post_cell_id});
end

function outline(ax,mask,col,w,ls)
if nargin<5, ls="-"; end
B=bwboundaries(mask,"noholes");
for i=1:numel(B), plot(ax,B{i}(:,2),B{i}(:,1),ls,"Color",col,"LineWidth",w); end
end
