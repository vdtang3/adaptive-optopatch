function [polygons,labels,report]=label_image_to_polygons(labelImage)
%LABEL_IMAGE_TO_POLYGONS Canonical soma polygons that reproduce a label image.
%   [polygons, labels, report] = adaptive_optopatch.label_image_to_polygons(L)
%
%   One polygon per positive label, in ascending label order, as N x 2 [x y]
%   in snapshot-intrinsic pixels (pixel centres at integers, the convention
%   of create_fov_geometry). AO stores somata as polygons and re-rasterises
%   them with poly2mask, so the polygon is traced around the PIXEL EDGES, a
%   sixth of a pixel inside them: poly2mask of it gives back exactly the
%   labelled pixels. (Tracing pixel centres, as bwboundaries does on the
%   image itself, would lose half of every edge pixel - most of a 8 px soma.)
%
%   A soma is one region. A label in several pieces keeps its largest
%   (8-connected) piece; the others are listed in report.dropped. Interior
%   holes are filled: a soma is its whole footprint.
%
%   report: labels (as polygons), dropped (struct label, pieces, pixels_dropped),
%   empty (labels with no pixels are skipped).
arguments
    labelImage {mustBeNumeric,mustBeNonnegative}
end
values=unique(labelImage(labelImage>0));
values=double(values(:));
polygons=cell(numel(values),1);
keep=true(numel(values),1);
dropped=struct("label",{},"pieces",{},"pixels_dropped",{});
for k=1:numel(values)
    mask=labelImage==values(k);
    pieces=bwconncomp(mask,8);
    if pieces.NumObjects==0
        keep(k)=false;
        continue
    end
    if pieces.NumObjects>1
        sizes=cellfun(@numel,pieces.PixelIdxList);
        [~,largest]=max(sizes);
        mask=false(size(mask));
        mask(pieces.PixelIdxList{largest})=true;
        dropped(end+1)=struct("label",values(k),"pieces",pieces.NumObjects, ...
            "pixels_dropped",sum(sizes)-sizes(largest)); %#ok<AGROW>
    end
    polygons{k}=edge_polygon(mask);
end
polygons=polygons(keep);
labels=values(keep);
report=struct("labels",labels,"dropped",dropped,"empty",values(~keep));
end

function vertices=edge_polygon(mask)
% Outer boundary of a 3x nearest-neighbour upsample: its pixel centres sit a
% sixth of an original pixel inside the original pixel edges.
up=kron(double(mask),ones(3))>0;
[rows,cols]=find(up,1);
boundary=bwtraceboundary(up,[rows cols],"N",8,Inf,"clockwise");
% Upsampled pixel (R, C) has its centre at original intrinsic (C/3 + 1/3, R/3 + 1/3).
vertices=[boundary(:,2)/3+1/3, boundary(:,1)/3+1/3];
vertices=drop_collinear(vertices(1:end-1,:));
end

function vertices=drop_collinear(vertices)
% A staircase boundary has a vertex per upsampled pixel; keep the corners.
n=size(vertices,1);
if n<4, return; end
previous=vertices([end 1:end-1],:);
next=vertices([2:end 1],:);
cross_product=(vertices(:,1)-previous(:,1)).*(next(:,2)-vertices(:,2)) - ...
    (vertices(:,2)-previous(:,2)).*(next(:,1)-vertices(:,1));
vertices=vertices(abs(cross_product)>1e-9,:);
end
