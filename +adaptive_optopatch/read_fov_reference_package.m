function package=read_fov_reference_package(pathOrFolder)
%READ_FOV_REFERENCE_PACKAGE Open a package written by export_fov_reference_package.
%   Accepts the package folder or its reference_package.mat. The file is
%   saved with plain char/cellstr/struct so it opens outside MATLAB; this
%   restores strings and tables and checks the internal consistency the
%   rig tools rely on (IDs unique, every camera-space array on one grid).
arguments
    pathOrFolder (1,1) string
end
file=pathOrFolder;
if isfolder(file), file=fullfile(file,"reference_package.mat"); end
if ~isfile(file)
    error("adaptive_optopatch:MissingReferencePackage","No reference package at %s",pathOrFolder);
end
package=load(file,"package").package;
if ~startsWith(string(package.schema_version),"ao_fov_reference_package/1.")
    error("adaptive_optopatch:UnknownReferencePackage","Unsupported package schema %s",string(package.schema_version));
end
package.package_folder=string(fileparts(file));
package.schema_version=string(package.schema_version);
package.fov_id=string(package.fov_id); package.rig_name=string(package.rig_name);
package.cell_ids=reshape(string(package.cell_ids),[],1);
package.blue_targets=reshape(string(package.blue_targets),[],1);
for f=["name","serial","orientation"], package.camera.(f)=string(package.camera.(f)); end
package.camera.origin_xy=double(package.camera.origin_xy(:)');
package.camera.frame_size_rows_cols=double(package.camera.frame_size_rows_cols(:)');
package.cells=as_table(package.cells);
package.candidate_pairs=as_table(package.candidate_pairs);
if isempty(package.candidate_pairs) || width(package.candidate_pairs)==0
    package.candidate_pairs=table(strings(0,1),strings(0,1),strings(0,1), ...
        'VariableNames',["pre_cell_id","post_cell_id","source"]);
end
for v=string(package.candidate_pairs.Properties.VariableNames)
    if iscell(package.candidate_pairs.(v)) || ischar(package.candidate_pairs.(v))
        package.candidate_pairs.(v)=string(package.candidate_pairs.(v));
    end
end
package.cells.cell_id=string(package.cells.cell_id);
cs=package.camera_space;
cs.blue_mask_cell_ids=reshape(string(cs.blue_mask_cell_ids),[],1);
if ~iscell(cs.soma_polygons), cs.soma_polygons=num2cell(cs.soma_polygons,[1 2]); end
cs.soma_polygons=reshape(cs.soma_polygons,[],1);
package.camera_space=cs;

n=numel(package.cell_ids); sz=package.camera.frame_size_rows_cols;
assert(numel(unique(package.cell_ids))==n,"adaptive_optopatch:DuplicateCellIds","package cell IDs are not unique");
assert(isequal(package.cells.cell_id,package.cell_ids),"package cell table and IDs differ");
assert(isequal(size(package.reference_image),sz),"reference image is not on the camera grid");
assert(isequal(size(cs.soma_masks,[1 2]),sz) && size(cs.soma_masks,3)==n,"soma masks off grid");
assert(numel(cs.soma_polygons)==n,"polygon count differs from cell count");
assert(isequal(size(cs.orange_combined_archived),sz),"Orange union off grid");
assert(size(cs.blue_masks_archived,3)==numel(cs.blue_mask_cell_ids),"Blue masks and IDs differ");
assert(all(ismember(package.candidate_pairs.pre_cell_id,package.cell_ids)) && ...
    all(ismember(package.candidate_pairs.post_cell_id,package.cell_ids)),"candidate pair names an unknown cell");
end

function t=as_table(v)
if istable(v), t=v; return; end
if isempty(v), t=table(); return; end
names=fieldnames(v); t=table();
for k=1:numel(names)
    col=v.(names{k});
    if iscell(col) && all(cellfun(@(c) ischar(c)||isstring(c),col)), col=string(col); end
    t.(names{k})=reshape(col,[],1);
end
end
