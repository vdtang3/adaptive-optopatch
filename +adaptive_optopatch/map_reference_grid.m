function grid=map_reference_grid(package,snapInfo)
%MAP_REFERENCE_GRID How a package's camera grid maps onto today's snapshot grid.
%   grid = MAP_REFERENCE_GRID(package,snapInfo) compares the archived
%   camera (read_fov_reference_package) with a snapshot's info (as
%   read_reference_snapshot returns it, or controller.ReferenceInfo).
%
%   Compatible grids differ at most by a crop origin. Then
%     today_xy = old_xy + grid.offset_xy,  offset_xy = (oldOrigin - newOrigin)/bin
%   exactly, with zero residual shift and rotation: identical crops map
%   every outline to its original pixel coordinates. Anything else (camera
%   name, recorded serial, binning) is reported as incompatible rather than
%   guessed at. Sensor orientation is assumed unchanged: neither Luminos nor
%   AO records a flip, and the operator's visual check is the test.
arguments
    package (1,1) struct
    snapInfo (1,1) struct
end
cam=snapInfo.metadata.voltage_camera;
newName=string(cam.name); newBin=double(cam.bin);
newOrigin=[double(cam.x_world_limits(1)) double(cam.y_world_limits(1))];
newSize=double(snapInfo.image_size(1:2));
old=package.camera;
issues=strings(0,1); notes=strings(0,1);
if newName~=old.name
    issues(end+1)="camera differs: package "+old.name+", snapshot "+newName;
end
newSerial=string(cam.serial);
if strlength(newSerial)>0 && old.serial_recorded && newSerial~=old.serial
    issues(end+1)="camera serial differs: package "+old.serial+", snapshot "+newSerial;
elseif ~old.serial_recorded || strlength(newSerial)==0
    notes(end+1)="camera serial not recorded; identity checked by name only";
end
if newBin~=double(old.bin)
    issues(end+1)=sprintf("binning differs: package %g, snapshot %g; re-snap at bin %g",old.bin,newBin,old.bin);
end
offset=(old.origin_xy-newOrigin)/max(newBin,1);
if any(offset~=round(offset))
    issues(end+1)="crop origins differ by a non-integer number of binned pixels";
end
if any(offset~=0)
    notes(end+1)=sprintf("crop origin differs: package %s, snapshot %s; outlines shifted by %s px", ...
        mat2str(old.origin_xy),mat2str(newOrigin),mat2str(offset));
end
if ~isequal(newSize,old.frame_size_rows_cols)
    notes(end+1)=sprintf("crop size differs: package %dx%d, snapshot %dx%d (rows x cols)", ...
        old.frame_size_rows_cols,newSize);
end
grid=struct("compatible",isempty(issues),"issues",issues,"notes",notes, ...
    "offset_xy",offset,"package_origin_xy",old.origin_xy,"snapshot_origin_xy",newOrigin, ...
    "package_size_rows_cols",old.frame_size_rows_cols,"snapshot_size_rows_cols",newSize, ...
    "bin",newBin,"identical",isempty(issues) && all(offset==0) && isequal(newSize,old.frame_size_rows_cols));
end
