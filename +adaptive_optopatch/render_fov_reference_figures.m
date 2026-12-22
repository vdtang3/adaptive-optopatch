function render_fov_reference_figures(package,outDir)
%RENDER_FOV_REFERENCE_FIGURES Labelled overlays and per-cell thumbnails of a reference package.
arguments
    package (1,1) struct
    outDir (1,1) string
end
img=package.reference_image;
disp8=adaptive_optopatch.reference_display_image(img);
ids=package.cell_ids; cs=package.camera_space; n=numel(ids);
isTarget=ismember(ids,package.blue_targets);
pairs=package.candidate_pairs;
inPair=ismember(ids,[pairs.pre_cell_id;pairs.post_cell_id]);

% --- IDs and soma outlines --------------------------------------------------
f=figure("Visible","off","Units","pixels","Position",[0 0 1800 700],"Color","w");
ax=axes(f,"Position",[0.01 0.06 0.98 0.88]);
imshow(disp8,"Parent",ax); hold(ax,"on");
for k=1:n
    p=cs.soma_polygons{k};
    col=[1 1 0]; if isTarget(k), col=[0.3 0.8 1]; end
    plot(ax,p([1:end 1],1),p([1:end 1],2),"-","Color",col,"LineWidth",1.2);
    lbl=extractAfter(ids(k),"cell_");
    if inPair(k), lbl=lbl+"*"; end
    text(ax,package.cells.centroid_x(k),package.cells.centroid_y(k),lbl,"Color",col, ...
        "FontSize",11,"FontWeight","bold","HorizontalAlignment","center");
end
for k=1:height(pairs)
    a=find(ids==pairs.pre_cell_id(k)); b=find(ids==pairs.post_cell_id(k));
    if isempty(a)||isempty(b), continue; end
    quiver(ax,package.cells.centroid_x(a),package.cells.centroid_y(a), ...
        package.cells.centroid_x(b)-package.cells.centroid_x(a),package.cells.centroid_y(b)-package.cells.centroid_y(a), ...
        0,"Color",[1 0.3 1],"LineWidth",1.5,"MaxHeadSize",0.3);
end
title(ax,sprintf("%s  |  %s %s, origin (x,y)=%s, %dx%d, bin %g  |  yellow = recording only, cyan = Blue target, * = candidate pair", ...
    package.fov_id,package.camera.name,package.camera.serial,mat2str(package.camera.origin_xy), ...
    package.camera.frame_size_rows_cols(2),package.camera.frame_size_rows_cols(1),package.camera.bin), ...
    "Interpreter","none","FontSize",10);
exportgraphics(f,fullfile(outDir,"overlay_ids.png"),"Resolution",110); close(f);

% --- Orange union and Blue footprints ----------------------------------------
f=figure("Visible","off","Units","pixels","Position",[0 0 1800 700],"Color","w");
ax=axes(f,"Position",[0.01 0.06 0.98 0.88]);
imshow(disp8,"Parent",ax); hold(ax,"on");
draw_mask_outline(ax,cs.orange_combined_archived,[1 0.55 0],1.5);
bm=cs.blue_masks_archived;
for k=1:size(bm,3), draw_mask_outline(ax,bm(:,:,k),[0.2 0.6 1],1); end
for k=1:n
    p=cs.soma_polygons{k};
    plot(ax,p([1:end 1],1),p([1:end 1],2),"-","Color",[1 1 0],"LineWidth",0.8);
end
title(ax,sprintf("Orange union (+%d px, orange) and Blue footprints (%+d px, blue), archived camera-space masks", ...
    package.settings.orange_expansion_pixels,package.settings.blue_mask_adjustment_pixels),"FontSize",10);
exportgraphics(f,fullfile(outDir,"overlay_masks.png"),"Resolution",110); close(f);

% --- Thumbnails ----------------------------------------------------------------
cols=6; rows=ceil(n/cols); half=30;
f=figure("Visible","off","Units","pixels","Position",[0 0 cols*220 rows*230],"Color","w");
tl=tiledlayout(f,rows,cols,"TileSpacing","compact","Padding","compact");
for k=1:n
    ax=nexttile(tl);
    cx=round(package.cells.centroid_x(k)); cy=round(package.cells.centroid_y(k));
    r=max(1,cy-half):min(size(img,1),cy+half); c=max(1,cx-half):min(size(img,2),cx+half);
    imshow(disp8(r,c),"Parent",ax); hold(ax,"on");
    p=cs.soma_polygons{k};
    plot(ax,p([1:end 1],1)-c(1)+1,p([1:end 1],2)-r(1)+1,"y-","LineWidth",1);
    flags="R"; if package.cells.stimulation_enabled(k), flags=flags+"S"; end
    if isTarget(k), flags=flags+" target"; end
    title(ax,ids(k)+" ["+flags+"]","Interpreter","none","FontSize",9);
end
exportgraphics(f,fullfile(outDir,"cell_thumbnails.png"),"Resolution",100); close(f);
end

function draw_mask_outline(ax,mask,col,w)
B=bwboundaries(mask,"noholes");
for i=1:numel(B)
    plot(ax,B{i}(:,2),B{i}(:,1),"-","Color",col,"LineWidth",w);
end
end
