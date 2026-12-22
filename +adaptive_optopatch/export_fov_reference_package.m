function package=export_fov_reference_package(acquisitionDir,outDir,options)
%EXPORT_FOV_REFERENCE_PACKAGE Freeze one archived AO field of view for revisiting.
%   package = EXPORT_FOV_REFERENCE_PACKAGE(acquisitionDir,outDir) reads an
%   archived Adaptive Optopatch acquisition, resolves the frozen run it
%   names (adaptive_optopatch_record.reference_model_path, never the nearest
%   timestamp), and writes a self-contained, read-only reference package:
%
%     reference_package.mat   struct "package" (v7): image, camera geometry,
%                             canonical somata (polygons + masks), stable IDs,
%                             Record/Stim flags, archived Orange/Blue camera
%                             masks, settings, QC and provenance
%     fov_state.mat           the frozen FOV, loadable by AO loadFov
%     source_snapshot.mat/.tiff  copies of the native Luminos snap, if found
%     overlay_*.png, cell_thumbnails.png, cells.csv, candidate_pairs.csv,
%     README.md
%
%   COORDINATES. Everything named camera_* is in the reference image's own
%   pixel grid (x = column, y = row, pixel centres at integers, MATLAB
%   poly2mask convention), which is the sensor crop described by
%   package.camera. Anything in DMD mirror space is under package.dmd_space
%   and is provenance only: it must never be replayed on a later day.
%
%   Nothing at the source is modified. outDir must not exist yet.
arguments
    acquisitionDir (1,1) string
    outDir (1,1) string
    options.RunDirectory (1,1) string = ""     % override when the record path cannot be mapped
    options.BlueReconstruction (1,1) string = ""   % optional reconstruct_blue_masks output
    options.CandidatePairs table = table(strings(0,1),strings(0,1),strings(0,1), ...
        'VariableNames',["pre_cell_id","post_cell_id","source"])
    options.MicronsPerPixelVerified (1,1) logical = false
end
if isfolder(outDir)
    error("adaptive_optopatch:PackageExists","Refusing to write into existing %s",outDir);
end
record=load(fullfile(acquisitionDir,"output_data.mat"),"adaptive_optopatch_record").adaptive_optopatch_record;

% ---- 1. Resolve the frozen run from the record, not by timestamp -------------
recordPath=string(record.reference_model_path);
[runDir,runName]=resolve_run_directory(acquisitionDir,recordPath,options.RunDirectory);
fov=load(fullfile(runDir,"fov_state.mat")).fov_state;
bundle=load(fullfile(runDir,"pattern_bundle.mat")).targets;
protocol=load(fullfile(runDir,"pulse_protocol.mat")).protocol;
manifest=load(fullfile(runDir,"trial_manifest.mat")).manifest;
reference=fov.reference;
cellIds=string({fov.cells.cell_id})';
assert(isequal(string({bundle.targets.cell_id})',cellIds),"pattern bundle and FOV cell IDs differ");
assert(string(bundle.fov_id)==string(fov.fov_id),"pattern bundle names a different FOV");
assert(contains(recordPath,runName),"record names a different frozen run");

% ---- 2. Native snapshot ------------------------------------------------------
snapWindows=string(reference.source_snapshot);
[~,snapStem]=fileparts(strrep(snapWindows,"\","/"));
snapLocal=fullfile(fileparts(runDir),snapStem+".mat");
image=double(reference.reference_image);
snapshot=struct("windows_path",snapWindows,"local_path","","found",false, ...
    "matches_frozen_reference",false,"max_abs_difference",NaN);
if isfile(snapLocal)
    adaptive_optopatch.ensure_snapshot_class_available(snapLocal);
    s=load(snapLocal,"snap").snap;
    native=double(s.img);
    snapshot.local_path=string(snapLocal); snapshot.found=true;
    if isequal(size(native),size(image))
        snapshot.max_abs_difference=max(abs(native(:)-image(:)));
        snapshot.matches_frozen_reference=snapshot.max_abs_difference==0;
    end
end

% ---- 3. Camera geometry -------------------------------------------------------
cam=reference.voltage_camera; geom=record.camera_geometry;
serial=string(cam.serial);
if strlength(serial)==0, serial=find_serial(reference.luminos_settings_snapshot); end
camera=struct("name",string(cam.name),"serial",serial, ...
    "serial_recorded",strlength(serial)>0, ...
    "roi_xywh",double(cam.ROI(:)'),"origin_xy",double(geom.origin_xy(:)'), ...
    "frame_size_rows_cols",double(geom.frame_size(:)'),"bin",double(cam.bin), ...
    "orientation","image row r, column c = sensor (x,y) = origin_xy + [c r] - 1 (times bin); no flip or rotation recorded by Luminos or AO", ...
    "orientation_verified",false, ...
    "microns_per_pixel",double(fov.microns_per_pixel), ...
    "microns_per_pixel_verified",options.MicronsPerPixelVerified, ...
    "acquisition_frame_size_rows_cols",double(geom.frame_size(:)'), ...
    "acquisition_matches_reference",isequal(double(geom.frame_size),double(geom.reference_frame_size)) && ...
        isequal(double(geom.origin_xy),double(geom.reference_origin_xy)) && double(geom.bin)==double(geom.reference_bin));
assert(isequal(camera.frame_size_rows_cols,size(image)),"camera geometry and reference image disagree");

% ---- 4. Cells, masks, settings ------------------------------------------------
n=numel(cellIds); sz=size(image);
polys=reshape(fov.canonical_roi_polygons,[],1);
roiMasks=logical(fov.canonical_roi_masks);
polyMasks=false(size(roiMasks)); polyIou=zeros(n,1);
for k=1:n
    p=polys{k};
    polyMasks(:,:,k)=poly2mask(p(:,1),p(:,2),sz(1),sz(2));
    polyIou(k)=nnz(polyMasks(:,:,k)&roiMasks(:,:,k))/max(1,nnz(polyMasks(:,:,k)|roiMasks(:,:,k)));
end
rec=[fov.cells.recording_enabled]'; stim=[fov.cells.stimulation_enabled]';
events=protocol.events(protocol.events.stimulation_source=="1p_dmd" & ~protocol.events.is_null,:);
targets=unique(events.target_cell_id,"stable");
targets=cellIds(ismember(cellIds,targets));   % in FOV order
orangeExp=unique(double([fov.orange_expansion_pixels;protocol.parameters.orange_expansion_pixels]));
assert(isscalar(orangeExp),"FOV and protocol disagree on the Orange expansion");
blueAdj=unique(double(events.blue_mask_adjustment_pixels));
assert(isscalar(blueAdj),"Blue adjustment varies across events; export per event is not implemented");
cellsT=table(cellIds,rec,stim,ismember(cellIds,targets),zeros(n,1),zeros(n,1),zeros(n,1),NaN(n,1),zeros(n,1),polyIou, ...
    'VariableNames',["cell_id","recording_enabled","stimulation_enabled","blue_target_in_run", ...
    "centroid_x","centroid_y","roi_pixels","blue_voltage_v_reference_only","pulses_in_run","polygon_mask_iou"]);
for k=1:n
    [yy,xx]=find(roiMasks(:,:,k));
    cellsT.centroid_x(k)=mean(xx); cellsT.centroid_y(k)=mean(yy); cellsT.roi_pixels(k)=numel(xx);
    v=unique(events.command_voltage_v(events.target_cell_id==cellIds(k)));
    if isscalar(v), cellsT.blue_voltage_v_reference_only(k)=v; end
    cellsT.pulses_in_run(k)=nnz(events.target_cell_id==cellIds(k));
end

% Rebuild footprints once from canonical ROIs + recorded settings; compare.
orangeRebuilt=false(size(roiMasks)); blueRebuilt=false(size(roiMasks));
for k=1:n
    orangeRebuilt(:,:,k)=imdilate(roiMasks(:,:,k),strel("disk",orangeExp,0));
    blueRebuilt(:,:,k)=adaptive_optopatch.apply_blue_mask_adjustment(roiMasks(:,:,k),blueAdj);
end
orangeCombinedRebuilt=any(orangeRebuilt(:,:,rec),3);
qc=struct();
qc.orange_expansion_pixels=orangeExp; qc.blue_mask_adjustment_pixels=blueAdj;
qc.orange_per_cell_identical=arrayfun(@(k) isequal(orangeRebuilt(:,:,k),logical(bundle.orange_camera_masks(:,:,k))),(1:n)');
qc.orange_combined_identical=isequal(orangeCombinedRebuilt,logical(bundle.orange_combined_mask));
qc.orange_combined_mismatch_pixels=nnz(xor(orangeCombinedRebuilt,logical(bundle.orange_combined_mask)));
qc.blue_per_cell_identical=arrayfun(@(k) isequal(blueRebuilt(:,:,k),logical(bundle.blue_camera_masks(:,:,k))),(1:n)');
qc.archived_bundle_blue_adjustment=double(bundle.parameters.blue_mask_adjustment_pixels);
qc.archived_bundle_orange_expansion=double(bundle.parameters.orange_expansion_pixels);
qc.polygon_mask_iou_min=min(polyIou);
qc.snapshot=snapshot;

package=struct();
package.schema_version="ao_fov_reference_package/1.0.0";
package.created_at=string(datetime("now","TimeZone","local","Format","yyyy-MM-dd'T'HH:mm:ssXXX"));
package.fov_id=string(fov.fov_id);
package.rig_name=string(reference.rig_name);
package.camera=camera;
package.reference_image=image;              % camera space, native counts
package.reference_image_class=class(reference.reference_image);
package.cell_ids=cellIds;
package.cells=cellsT;
package.camera_space=struct( ...
    "coordinate_convention","x = column, y = row, pixel centres at integers (poly2mask)", ...
    "soma_polygons",{polys}, ...
    "soma_masks",roiMasks, ...
    "orange_masks_archived",logical(bundle.orange_camera_masks), ...
    "orange_combined_archived",logical(bundle.orange_combined_mask), ...
    "blue_masks_archived",logical(bundle.blue_camera_masks(:,:,ismember(cellIds,targets))), ...
    "blue_mask_cell_ids",targets);
package.blue_targets=targets;
package.settings=struct("orange_expansion_pixels",orangeExp, ...
    "blue_mask_adjustment_pixels",blueAdj, ...
    "pulse_duration_s",unique(double(events.duration_s)), ...
    "blue_voltages_reference_only",cellsT(ismember(cellIds,targets),["cell_id","blue_voltage_v_reference_only"]), ...
    "protocol_parameters",protocol.parameters, ...
    "protocol_type",string(protocol.protocol_type), ...
    "pulses",height(events));
package.dmd_space=struct("note","provenance only; never replay on another day", ...
    "dmd_calibration",record.dmd_calibration, ...
    "blue_reconstruction","");
if strlength(options.BlueReconstruction)>0 && isfile(options.BlueReconstruction)
    br=load(options.BlueReconstruction);
    package.dmd_space.blue_reconstruction=string(options.BlueReconstruction);
    package.dmd_space.blue_dmd_masks=logical(br.dmd_masks);
    package.dmd_space.blue_dmd_mask_cell_ids=string(br.cell_id);
    package.camera_space.blue_masks_dmd_projected=logical(br.projected_masks);
    package.camera_space.blue_masks_dmd_projected_cell_ids=string(br.cell_id);
end
package.candidate_pairs=options.CandidatePairs;
package.qc=qc;
package.provenance=struct("acquisition_directory",string(acquisitionDir), ...
    "run_directory",string(runDir),"record_reference_model_path",recordPath, ...
    "link","adaptive_optopatch_record.reference_model_path names this run directory", ...
    "trial_manifest_fov_id",string(manifest.fov_id), ...
    "software",manifest.software, ...
    "exported_by","adaptive_optopatch.export_fov_reference_package", ...
    "source_sha256",source_hashes([fullfile(runDir,["fov_state.mat","pattern_bundle.mat","pulse_protocol.mat","trial_manifest.mat","reference_model.mat"]),snapLocal]));

% ---- 5. Write -----------------------------------------------------------------
mkdir(outDir);
package=portable(package); % strings/tables -> char/cellstr/struct, readable outside MATLAB
save(fullfile(outDir,"reference_package.mat"),"package","-v7");
package=adaptive_optopatch.read_fov_reference_package(outDir);
copyfile(fullfile(runDir,"fov_state.mat"),fullfile(outDir,"fov_state.mat"));
if snapshot.found
    copyfile(snapLocal,fullfile(outDir,"source_snapshot.mat"));
    tif=strrep(snapLocal,".mat",".tiff");
    if isfile(tif), copyfile(tif,fullfile(outDir,"source_snapshot.tiff")); end
end
writetable(cellsT,fullfile(outDir,"cells.csv"));
pairs=options.CandidatePairs;
if ~ismember("confirmed_for_rig",pairs.Properties.VariableNames)
    pairs.confirmed_for_rig=false(height(pairs),1);
end
writetable(pairs,fullfile(outDir,"candidate_pairs.csv"));
adaptive_optopatch.render_fov_reference_figures(package,outDir);
write_readme(package,outDir);
end

function [runDir,runName]=resolve_run_directory(acquisitionDir,recordPath,override)
if strlength(override)>0
    runDir=override;
else
    rel=strrep(recordPath,"\","/");
    parts=split(rel,"/");
    i=find(parts=="Snaps",1,"last");
    assert(~isempty(i) && numel(parts)>i+1,"record path %s does not name a Snaps run folder",recordPath);
    runDir=fullfile(fileparts(acquisitionDir),"Snaps",parts(i+1));
end
[~,runName]=fileparts(runDir);
assert(isfolder(runDir),"frozen run folder %s not found",runDir);
end

function serial=find_serial(settings)
serial="";
try
    txt=jsonencode(settings);
    tok=regexp(txt,'"(?:[Ss]erial[A-Za-z_]*)":"([^"]+)"','tokens','once');
    if ~isempty(tok), serial=string(tok{1}); end
catch
end
end

function h=source_hashes(files)
files=string(files); h=struct("file",{},"sha256",{});
for f=files(:)'
    if ~isfile(f), continue; end
    fid=fopen(f,"r"); bytes=fread(fid,Inf,"*uint8"); fclose(fid);
    md=java.security.MessageDigest.getInstance("SHA-256");
    d=typecast(md.digest(bytes),"uint8");
    h(end+1)=struct("file",f,"sha256",string(lower(reshape(dec2hex(d,2)',1,[])))); %#ok<AGROW>
end
end

function write_readme(package,outDir)
c=package.camera; q=package.qc;
L=strings(0,1);
L(end+1)="# AO field-of-view reference package: "+package.fov_id;
L(end+1)="";
L(end+1)="Read-only reference of an archived Adaptive Optopatch FOV, for finding the same field again.";
L(end+1)="Do not edit files in this folder. Today's FOV is saved separately by AO.";
L(end+1)="";
L(end+1)="- Source acquisition: `"+package.provenance.acquisition_directory+"`";
L(end+1)="- Frozen run (from the record's reference_model_path): `"+package.provenance.run_directory+"`";
L(end+1)="- Camera: "+c.name+", serial "+ternary(c.serial_recorded,c.serial,"NOT RECORDED")+ ...
    ", crop origin (x,y) = "+mat2str(c.origin_xy)+", "+c.frame_size_rows_cols(1)+" rows × "+c.frame_size_rows_cols(2)+" columns, bin "+c.bin;
L(end+1)="- Orientation: "+c.orientation+" (verified: "+string(c.orientation_verified)+")";
L(end+1)="- Pixel scale: "+c.microns_per_pixel+" µm/px, verified: "+string(c.microns_per_pixel_verified)+ ...
    ternary(c.microns_per_pixel_verified,""," (AO default, not measured on this rig: do not use for distances)");
L(end+1)="- Cells: "+numel(package.cell_ids)+"; recording-enabled "+nnz(package.cells.recording_enabled)+ ...
    "; Blue targets in the run: "+strjoin(package.blue_targets,", ");
L(end+1)="- Orange: canonical soma + "+package.settings.orange_expansion_pixels+" px disk dilation; Blue: soma "+ ...
    sprintf("%+d",package.settings.blue_mask_adjustment_pixels)+" px (apply_blue_mask_adjustment).";
L(end+1)="- Rebuilt from canonical ROIs with those settings: Orange per cell identical "+nnz(q.orange_per_cell_identical)+"/"+numel(q.orange_per_cell_identical)+ ...
    ", Orange union identical "+string(q.orange_combined_identical)+", Blue per cell identical "+nnz(q.blue_per_cell_identical)+"/"+numel(q.blue_per_cell_identical)+".";
L(end+1)="- Native snapshot found: "+string(q.snapshot.found)+"; identical to frozen reference: "+string(q.snapshot.matches_frozen_reference);
L(end+1)="- Polygon vs canonical mask IoU (min over cells): "+sprintf("%.3f",q.polygon_mask_iou_min);
L(end+1)="";
L(end+1)="## Files";
L(end+1)="- `reference_package.mat`: `package` struct. `camera_space` = reference image pixels; `dmd_space` = provenance only, never replay.";
L(end+1)="- `fov_state.mat`: the frozen AO FOV (open with AO Load FOV to see the old reference with its ROIs).";
L(end+1)="- `source_snapshot.mat/.tiff`: the native Luminos snap.";
L(end+1)="- `overlay_ids.png`, `overlay_masks.png`, `cell_thumbnails.png`: labelled views.";
L(end+1)="- `cells.csv`; `candidate_pairs.csv` (editable: pre_cell_id, post_cell_id, source, confirmed_for_rig).";
L(end+1)="";
L(end+1)="## Candidate pairs";
if height(package.candidate_pairs)==0
    L(end+1)="None resolved. Fill candidate_pairs.csv by cell ID.";
else
    for k=1:height(package.candidate_pairs)
        L(end+1)="- "+package.candidate_pairs.pre_cell_id(k)+" → "+package.candidate_pairs.post_cell_id(k)+": "+package.candidate_pairs.source(k); %#ok<AGROW>
    end
end
writelines(L,fullfile(outDir,"README.md"));
end

function v=portable(v)
if isstring(v)
    if isscalar(v), v=char(v); else, v=cellstr(v); end
elseif istable(v)
    v=portable(table2struct(v,"ToScalar",true));
elseif isstruct(v)
    for i=1:numel(v)
        for f=string(fieldnames(v))'
            v(i).(f)=portable(v(i).(f));
        end
    end
elseif iscell(v)
    v=cellfun(@portable,v,"UniformOutput",false);
elseif isa(v,"affinetform2d")||isa(v,"projtform2d")||isa(v,"rigidtform2d")||isa(v,"simtform2d")
    v=double(v.A);
elseif isobject(v) && ~islogical(v) && ~isnumeric(v)
    v=char(class(v));
end
end

function v=ternary(c,a,b)
if c, v=a; else, v=b; end
end
