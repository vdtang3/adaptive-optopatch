function fig=render_wpr_preview(assignment,inputs,options)
%RENDER_WPR_PREVIEW A/B membership, A, B and A∪B masks, and cross-illumination.
%   fig = RENDER_WPR_PREVIEW(assignment,inputs)              % on screen
%   RENDER_WPR_PREVIEW(...,File="wpr.png")                   % also saved
%   Red = A members, cyan = B members, grey = recording-only, dotted =
%   excluded. Panels: members on the snap; A union; B union; A∪B ping mask;
%   per-cell coverage by each union. Camera-space masks (before mirror
%   quantisation).
arguments
    assignment (1,1) struct
    inputs (1,1) struct
    options.File (1,1) string = ""
    options.Visible (1,1) logical = true
end
s=adaptive_optopatch.wpr_score_assignment(inputs,assignment.group);
img=adaptive_optopatch.reference_display_image(inputs.reference_image);
g=assignment.group; ids=inputs.cell_ids;
fig=figure("Visible",options.Visible,"Color","w","Position",[40 40 1500 900], ...
    "Name","WPR assignment "+inputs.fov_id);
tl=tiledlayout(fig,3,2,"TileSpacing","compact","Padding","compact");
ax=nexttile(tl,[1 2]); show(ax,img); hold(ax,"on");
for k=1:numel(ids)
    B=bwboundaries(inputs.soma_masks(:,:,k),"noholes"); if isempty(B), continue; end
    col=[0.6 0.6 0.6]; ls="-";
    if g(k)=="A", col=[1 0.2 0.2]; elseif g(k)=="B", col=[0.2 0.9 1]; end
    if assignment.excluded(k), ls=":"; end
    plot(ax,B{1}(:,2),B{1}(:,1),ls,"Color",col,"LineWidth",1.5);
    lab=extractAfter(ids(k),"cell_")+string(g(k));
    if inputs.recording_only(k), lab=lab+"(R)"; end
    text(ax,inputs.centroids_xy(k,1),inputs.centroids_xy(k,2),lab,"Color",col,"FontWeight","bold","HorizontalAlignment","center");
end
title(ax,sprintf("A %d (red), B %d (cyan); spill A mean %.2f worst %.2f | B mean %.2f worst %.2f | intermixing %.2f | spikes A %s B %s%s", ...
    s.n_A,s.n_B,s.A_spill_mean,s.A_spill_worst,s.B_spill_mean,s.B_spill_worst,s.intermixing, ...
    num2str(s.expected_spikes_A),num2str(s.expected_spikes_B),flag(s)),"FontSize",9);
panel(nexttile(tl),img,s.union_A,[1 0.2 0.2],"A union ("+nnz(s.union_A)+" px)");
panel(nexttile(tl),img,s.union_B,[0.2 0.9 1],"B union ("+nnz(s.union_B)+" px)");
panel(nexttile(tl),img,s.union_A|s.union_B,[1 1 0.3],"Ping mask A∪B ("+nnz(s.union_A|s.union_B)+" px; A∩B "+s.union_overlap_pixels+" px)");
ax=nexttile(tl);
pc=s.per_cell; x=1:height(pc);
bar(ax,x,[pc.coverage_by_A_union pc.coverage_by_B_union],"grouped");
ax.XTick=x; ax.XTickLabel=extractAfter(pc.cell_id,"cell_")+pc.group; ax.XTickLabelRotation=90;
legend(ax,["covered by A union","covered by B union"],"Location","northoutside","Orientation","horizontal");
ylabel(ax,"soma fraction"); ylim(ax,[0 1]);
if strlength(options.File)>0, exportgraphics(fig,options.File,"Resolution",110); end
end

function show(ax,img)
imshow(img,"Parent",ax);
end

function panel(ax,img,mask,col,ttl)
rgb=repmat(double(img)/255,1,1,3);
for c=1:3, ch=rgb(:,:,c); ch(mask)=0.55*ch(mask)+0.45*col(c); rgb(:,:,c)=ch; end
imshow(rgb,"Parent",ax); title(ax,ttl,"FontSize",9);
end

function t=flag(s)
t="";
if s.poor_separation, t=sprintf("  | REVIEW: worst spill > %.2f",s.poor_separation_threshold); end
if ~isempty(s.missing_calibration), t=t+"  | no calibration: "+numel(s.missing_calibration)+" cells"; end
end
