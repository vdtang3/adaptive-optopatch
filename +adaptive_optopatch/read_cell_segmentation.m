function segmentation=read_cell_segmentation(sidecarPath,snapImage)
%READ_CELL_SEGMENTATION A Luminos Cell Segmentation file, checked against its snap.
%   seg = adaptive_optopatch.read_cell_segmentation(path, snap.img)
%
%   The Cell Segmentation tab saves <stem>_segmentation.mat beside a snap:
%   a label image in the snap's own pixels (0 background, k > 0 cell k) and
%   the SHA-256 of the snap image it was drawn on. This is AO's own reader
%   (copied, not shared, like read_reference_snap in hadamard-stim): AO
%   depends on the file format, not on Luminos code.
%
%   REFUSED, with what to do about it:
%     - not a segmentation, or a schema other than 1.x;
%     - a label image of another size than the snap;
%     - an image hash that is not this snap's - masks drawn on other pixels
%       (a replaced snap, or another snap under a reused name) must never be
%       targeted.
%
%   snapImage must be the snap's img AS SAVED (class included):
%   info.metadata.voltage_camera.raw_archive.img, not the single copy.
arguments
    sidecarPath (1,1) string
    snapImage {mustBeNumeric}
end
if ~isfile(sidecarPath)
    error("adaptive_optopatch:NoSegmentation", ...
        "No segmentation file at %s. Save one from the Cell Segmentation tab.",sidecarPath);
end
contents=load(sidecarPath,"segmentation");
if ~isfield(contents,"segmentation")
    error("adaptive_optopatch:InvalidSegmentation", ...
        "%s holds no variable 'segmentation'.",sidecarPath);
end
segmentation=contents.segmentation;
required=["schema_version","kind","snap","label_image","next_label","metadata"];
missing=required(~isfield(segmentation,required));
if ~isempty(missing) || string(segmentation.kind)~="luminos_cell_segmentation"
    error("adaptive_optopatch:InvalidSegmentation", ...
        "%s is not a Luminos cell segmentation.",sidecarPath);
end
version=split(string(segmentation.schema_version),".");
if version(1)~="1"
    error("adaptive_optopatch:UnsupportedSegmentation", ...
        "Segmentation schema %s is not supported (this reads 1.x); update Adaptive Optopatch.", ...
        string(segmentation.schema_version));
end
labels=segmentation.label_image;
if ~ismatrix(labels) || ~isequal(size(labels),size(snapImage))
    error("adaptive_optopatch:SegmentationSizeMismatch", ...
        "The segmentation is %s pixels but the snapshot is %s; it belongs to another image.", ...
        mat2str(size(labels)),mat2str(size(snapImage)));
end
expected=adaptive_optopatch.cell_segmentation_image_hash(snapImage);
if string(segmentation.snap.image_sha256)~=expected
    error("adaptive_optopatch:SegmentationWrongSnapshot", ...
        ["This segmentation was drawn on other pixels than the loaded snapshot " + ...
        "(a replaced snap, or another snap of the same name). Open the snapshot " + ...
        "in the Cell Segmentation tab and save its segmentation again."]);
end
end
