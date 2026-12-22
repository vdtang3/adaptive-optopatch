function fig=align_previous_rois(controllerOrApp,packagePath,options)
%ALIGN_PREVIOUS_ROIS Put an archived FOV's somata on today's snap by hand.
%   fig = adaptive_optopatch.align_previous_rois(ctl, packageFolder)
%   fig = adaptive_optopatch.align_previous_rois(app, packageFolder)   % Rig_Control_App
%
%   Manual path, no registration, no Cellpose, no stage movement:
%     1. Look at the old reference (view "Old reference") and align XYZ by eye.
%     2. Snap Orca Flash Orange in Luminos at the acquisition crop, then
%        "Load newest snap" (or pass SnapshotPath). Today's snap becomes
%        the AO reference.
%     3. The old outlines appear at their mapped pixel positions with zero
%        residual shift/rotation. Adjust X/Y (px) and rotation (deg) if
%        needed; every preview is computed from the original geometry.
%        Rotation is about the image centre, + = counter-clockwise on screen;
%        +X moves right, +Y moves down.
%     4. "Apply to AO" creates today's FOV with the old cell IDs and Record
%        flags (transferRoisFromPackage). Then edit single somata in the
%        Adaptive Optopatch tab, and Save FOV there.
%   Refreshing the snap after Apply clears the transferred cells: review
%   and Apply again.
arguments
    controllerOrApp
    packagePath (1,1) string
    options.SnapshotPath (1,1) string = ""
    options.StimulationCellIds string = strings(1,0)   % preselected Blue targets
end
ctl=controllerOrApp;
if ~isa(ctl,"adaptive_optopatch.AdaptiveOptopatchController")
    ctl=controllerOrApp.getAdaptiveOptopatchController();
end
pkg=adaptive_optopatch.read_fov_reference_package(packagePath);
if strlength(options.SnapshotPath)>0, ctl.loadSnapshot(options.SnapshotPath); end

S=struct("shift",[0 0],"rot",0,"applied",false);
ids=pkg.cell_ids; n=numel(ids);
oldDisp=adaptive_optopatch.reference_display_image(pkg.reference_image);

fig=uifigure("Name","Revisit "+pkg.fov_id,"Position",[60 60 1500 760]);
gl=uigridlayout(fig,[1 2],"ColumnWidth",{"1x",330});
ax=uiaxes(gl); ax.XTick=[]; ax.YTick=[]; axis(ax,"image"); ax.YDir="reverse";
side=uigridlayout(gl,[22 2],"RowHeight",repmat({"fit"},1,22),"ColumnWidth",{"1x","1x"});
pkgLabel=uilabel(side,"Text","Package: "+pkg.fov_id,"WordWrap","on"); pkgLabel.Layout.Column=[1 2];
geomLabel=uilabel(side,"Text","","WordWrap","on","FontColor",[0.6 0 0]); geomLabel.Layout.Column=[1 2];
uilabel(side,"Text","View");
viewDd=uidropdown(side,"Items",["Today + old ROIs","Old reference","Side by side","Blend (old magenta / today green)"], ...
    "ValueChangedFcn",@(~,~) redraw());
showIds=uicheckbox(side,"Text","Cell IDs","Value",true,"ValueChangedFcn",@(~,~) redraw());
showOut=uicheckbox(side,"Text","Soma outlines","Value",true,"ValueChangedFcn",@(~,~) redraw());
showPairs=uicheckbox(side,"Text","Candidate pairs","Value",true,"ValueChangedFcn",@(~,~) redraw());
showOrange=uicheckbox(side,"Text","Old Orange union","Value",false,"ValueChangedFcn",@(~,~) redraw());
uilabel(side,"Text","Shift X (px, + right)");
sx=uispinner(side,"Step",0.5,"Value",0,"ValueChangedFcn",@(~,~) changed());
uilabel(side,"Text","Shift Y (px, + down)");
sy=uispinner(side,"Step",0.5,"Value",0,"ValueChangedFcn",@(~,~) changed());
uilabel(side,"Text","Rotation (deg, + CCW)");
sr=uispinner(side,"Step",0.1,"Value",0,"Limits",[-30 30],"ValueChangedFcn",@(~,~) changed());
uibutton(side,"Text","Reset to zero","ButtonPushedFcn",@(~,~) resetT());
uibutton(side,"Text","Load newest snap","ButtonPushedFcn",@(~,~) newestSnap());
uilabel(side,"Text","Exclude (missing) cells");
uilabel(side,"Text","Blue targets (Stim)");
excl=uilistbox(side,"Items",ids,"Multiselect","on","Value",{},"ValueChangedFcn",@(~,~) redraw());
stim=uilistbox(side,"Items",ids,"Multiselect","on","Value",cellstr(intersect(ids,options.StimulationCellIds,"stable")));
excl.Layout.Row=[13 17]; stim.Layout.Row=[13 17];
statusLabel=uilabel(side,"Text","","WordWrap","on"); statusLabel.Layout.Column=[1 2];
applyBtn=uibutton(side,"Text","Apply to AO (create today's FOV)","FontWeight","bold", ...
    "ButtonPushedFcn",@(~,~) applyT()); applyBtn.Layout.Column=[1 2];
redraw();

    function changed()
        S.shift=[sx.Value sy.Value]; S.rot=sr.Value;
        if S.applied
            statusLabel.Text="Transform changed after Apply: Apply again to replace today's cells.";
        end
        redraw();
    end
    function resetT()
        sx.Value=0; sy.Value=0; sr.Value=0; changed();
    end
    function newestSnap()
        if S.applied && ~strcmp(uiconfirm(fig,"Loading a new snap clears the transferred cells. Continue?", ...
                "Refresh snap","Options",["Load","Cancel"]),"Load"), return; end
        choices=ctl.snapshotChoices();
        choices=choices([choices.loadable]);
        if isempty(choices), uialert(fig,"No loadable Orca Flash Orange snap found.","No snap"); return; end
        t=arrayfun(@(c) dir(c.path).datenum,choices);
        [~,i]=max(t);
        ctl.loadSnapshot(choices(i).path);
        S.applied=false;
        statusLabel.Text="Loaded "+choices(i).path+". Review the placement, then Apply.";
        redraw();
    end
    function applyT()
        try
            report=ctl.transferRoisFromPackage(pkg,"ShiftXy",S.shift,"RotationDeg",S.rot, ...
                "ExcludeCellIds",string(excl.Value),"StimulationCellIds",string(stim.Value), ...
                "ReplaceExistingCells",true);
            S.applied=true;
            st=string({report.id_map.state});
            pr=report.candidate_pairs; unresolved=0;
            if ~isempty(pr), unresolved=nnz(string({pr.status})~="resolved"); end
            statusLabel.Text=sprintf("Applied: %d transferred (%d clipped), %d off-frame, %d excluded; %d unresolved pair(s). Edit single somata in the AO tab, then Save FOV.", ...
                nnz(startsWith(st,"transferred")),nnz(st=="transferred_clipped"),nnz(st=="off_frame"),nnz(st=="excluded_by_operator"),unresolved);
        catch err
            uialert(fig,err.message,"Not applied");
        end
    end
    function redraw()
        cla(ax); hold(ax,"on");
        haveToday=~isempty(ctl.ReferenceImage);
        if haveToday
            grid=adaptive_optopatch.map_reference_grid(pkg,ctl.ReferenceInfo);
            msg=strjoin([grid.issues;grid.notes],"; ");
            if grid.identical, msg="Grid identical to the package: zero offset."; end
            geomLabel.Text=msg; geomLabel.FontColor=[0.6 0 0]*~grid.compatible;
            today=adaptive_optopatch.reference_display_image(ctl.ReferenceImage);
            sz=size(today); off=grid.offset_xy;
        else
            geomLabel.Text="No snap loaded: showing the old reference. Snap in Luminos, then Load newest snap.";
            today=[]; sz=size(oldDisp); off=[0 0];
        end
        [poly,st,T]=adaptive_optopatch.transform_roi_polygons(pkg.camera_space.soma_polygons,sz, ...
            "GridOffsetXy",off,"ShiftXy",S.shift,"RotationDeg",S.rot);
        xo=0; drawOld=false;
        switch viewDd.Value
            case "Old reference"
                image(ax,repmat(oldDisp,1,1,3)); sz=size(oldDisp);
                [poly,st]=adaptive_optopatch.transform_roi_polygons(pkg.camera_space.soma_polygons,sz);
            case "Side by side"
                image(ax,repmat(oldDisp,1,1,3)); drawOld=true;
                if haveToday, image(ax,"XData",[1 sz(2)]+size(oldDisp,2)+10,"YData",[1 sz(1)],"CData",repmat(today,1,1,3)); end
                xo=size(oldDisp,2)+10;
            case "Blend (old magenta / today green)"
                warped=imwarp(oldDisp,affinetform2d(T),"linear","OutputView",imref2d(sz));
                g=zeros(sz,"uint8"); if haveToday, g=today; end
                image(ax,cat(3,warped,g,warped));
            otherwise
                if haveToday, image(ax,repmat(today,1,1,3)); else, image(ax,repmat(oldDisp,1,1,3)); end
        end
        excluded=ismember(ids,string(excl.Value));
        for k=1:n
            if drawOld
                p0=pkg.camera_space.soma_polygons{k};
                if showOut.Value, plot(ax,p0([1:end 1],1),p0([1:end 1],2),"y-"); end
                if showIds.Value, text(ax,mean(p0(:,1)),mean(p0(:,2)),extractAfter(ids(k),"cell_"),"Color","y","FontWeight","bold","HorizontalAlignment","center"); end
            end
            p=poly{k}; if isempty(p), continue; end
            p(:,1)=p(:,1)+xo;
            col=[1 1 0]; ls="-";
            if st.clipped(k), col=[1 0.2 0.2]; ls="--"; end
            if excluded(k), col=[0.5 0.5 0.5]; ls=":"; end
            if showOut.Value, plot(ax,p([1:end 1],1),p([1:end 1],2),ls,"Color",col,"LineWidth",1.2); end
            if showIds.Value, text(ax,mean(p(:,1)),mean(p(:,2)),extractAfter(ids(k),"cell_"),"Color",col,"FontWeight","bold","HorizontalAlignment","center"); end
        end
        if showOrange.Value
            B=bwboundaries(pkg.camera_space.orange_combined_archived);
            for i=1:numel(B)
                q=(T*[B{i}(:,2)';B{i}(:,1)';ones(1,size(B{i},1))])';
                plot(ax,q(:,1)+xo,q(:,2),"-","Color",[1 0.55 0]);
            end
        end
        if showPairs.Value
            pr=pkg.candidate_pairs;
            for k=1:height(pr)
                a=find(ids==pr.pre_cell_id(k)); b=find(ids==pr.post_cell_id(k));
                if isempty(poly{a})||isempty(poly{b})||excluded(a)||excluded(b), continue; end
                ca=mean(poly{a}); cb=mean(poly{b});
                quiver(ax,ca(1)+xo,ca(2),cb(1)-ca(1),cb(2)-ca(2),0,"Color",[1 0.3 1],"LineWidth",1.5);
            end
        end
        axis(ax,"image"); ax.YDir="reverse";
        off_=ids(st.off_frame); clip=ids(st.clipped);
        title(ax,sprintf("shift (%+.1f, %+.1f) px, rotation %+.2f deg  |  clipped: %s  |  off-frame: %s", ...
            S.shift,S.rot,strjoin(clip,","),strjoin(off_,",")),"Interpreter","none");
        hold(ax,"off");
    end
end
