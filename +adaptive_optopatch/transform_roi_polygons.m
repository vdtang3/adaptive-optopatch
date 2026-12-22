function [polygons,status,T]=transform_roi_polygons(sourcePolygons,imageSize,options)
%TRANSFORM_ROI_POLYGONS Move a set of soma polygons together onto another grid.
%   [polygons,status,T] = TRANSFORM_ROI_POLYGONS(sourcePolygons,imageSize, ...
%       GridOffsetXy=[gx gy], ShiftXy=[dx dy], RotationDeg=theta)
%
%   Always computed from the SOURCE geometry, so repeated previews never
%   accumulate drift. Polygon vertices are transformed exactly (no
%   rasterisation). Coordinates: x = column, y = row of the target image,
%   pixel centres at integers (poly2mask convention).
%
%   CONVENTIONS
%     1. grid offset (exact, from map_reference_grid): p1 = p + GridOffsetXy
%     2. rotation about Center (default: centre of the target image,
%        ((cols+1)/2, (rows+1)/2)); positive RotationDeg turns the set
%        COUNTER-CLOCKWISE AS DISPLAYED (image y points down):
%          x' = cx + (x-cx)cos(t) + (y-cy)sin(t)
%          y' = cy - (x-cx)sin(t) + (y-cy)cos(t)
%     3. translation: +ShiftXy(1) moves right, +ShiftXy(2) moves down.
%   T is the 3x3 matrix with [x';y';1] = T*[x;y;1] (source -> target).
%
%   status has one row per source polygon: inside_fraction (area inside
%   the target frame), clipped (0 < inside < 1), off_frame (inside == 0).
%   Clipped polygons are cut to the frame; off-frame polygons come back
%   empty and must be dropped or reviewed, never silently kept.
arguments
    sourcePolygons cell
    imageSize (1,2) double
    options.GridOffsetXy (1,2) double = [0 0]
    options.ShiftXy (1,2) double = [0 0]
    options.RotationDeg (1,1) double = 0
    options.Center (1,2) double = [NaN NaN]
end
c=options.Center;
if any(~isfinite(c)), c=[(imageSize(2)+1)/2 (imageSize(1)+1)/2]; end
t=deg2rad(options.RotationDeg);
G=[1 0 options.GridOffsetXy(1);0 1 options.GridOffsetXy(2);0 0 1];
R=[cos(t) sin(t) 0;-sin(t) cos(t) 0;0 0 1];
C=[1 0 c(1);0 1 c(2);0 0 1];
S=[1 0 options.ShiftXy(1);0 1 options.ShiftXy(2);0 0 1];
T=S*C*R/C*G;
n=numel(sourcePolygons);
polygons=cell(n,1);
inside=zeros(n,1);
frame=polyshape([0.5 imageSize(2)+0.5 imageSize(2)+0.5 0.5],[0.5 0.5 imageSize(1)+0.5 imageSize(1)+0.5]);
for k=1:n
    p=double(sourcePolygons{k});
    if isempty(p), polygons{k}=zeros(0,2); continue; end
    q=(T*[p';ones(1,size(p,1))])';
    q=q(:,1:2);
    allIn=all(q(:,1)>=0.5 & q(:,1)<=imageSize(2)+0.5 & q(:,2)>=0.5 & q(:,2)<=imageSize(1)+0.5);
    if allIn
        polygons{k}=q; inside(k)=1; continue
    end
    warnState=warning("off","MATLAB:polyshape:repairedBySimplify");
    ps=polyshape(q(:,1),q(:,2),"Simplify",true);
    cut=intersect(ps,frame);
    warning(warnState);
    a=area(ps);
    inside(k)=area(cut)/max(a,eps);
    if inside(k)<=0 || cut.NumRegions==0
        polygons{k}=zeros(0,2); inside(k)=0;
    else
        v=cut.Vertices; v=v(all(isfinite(v),2),:);
        polygons{k}=v;
    end
end
status=table(inside,inside>0 & inside<1-1e-9,inside==0, ...
    'VariableNames',["inside_fraction","clipped","off_frame"]);
end
