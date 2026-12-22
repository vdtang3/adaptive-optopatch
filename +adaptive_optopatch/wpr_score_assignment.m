function score=wpr_score_assignment(inputs,group,options)
%WPR_SCORE_ASSIGNMENT Exact cross-illumination and balance of one A/B split.
%   score = WPR_SCORE_ASSIGNMENT(inputs,group) with inputs from
%   wpr_inputs (cell_ids, soma_masks, blue_masks, centroids_xy, calibration)
%   and group a string per cell: "A", "B" or "" (not a member).
%
%   SPILLOVER uses the exact UNION of the other population's Blue
%   footprints, so a soma pixel lit by two masks counts once:
%     spill(i in A) = |soma_i AND union(Blue_B)| / |soma_i|   (and B by A)
%   Reported per cell, as mean and worst per direction. Every cell (members,
%   recording-only, excluded) also gets its coverage by union A and union B.
%
%   EXPECTED SPIKES per population = sum of mean_spikes_per_pulse
%   (failures included) when EVERY member has a measurement; otherwise NaN
%   with the missing IDs listed. Missing is never zero.
%
%   INTERMIXING = mean over members of the fraction of their k nearest
%   member neighbours that belong to the other population (1 = fully
%   interleaved, 0 = spatially segregated).
%
%   objective (lower better) = w(1)*mean spill + w(2)*worst spill +
%   w(3)*spike imbalance (skipped if NaN) + w(4)*(1-intermixing). All
%   components are returned so nothing is hidden in the total.
arguments
    inputs (1,1) struct
    group (:,1) string
    options.Weights (1,4) double = [1 0.5 0.5 0.25]
    options.NeighbourCount (1,1) double = 3
    options.PoorSeparationThreshold (1,1) double = 0.20
end
ids=inputs.cell_ids; n=numel(ids);
assert(numel(group)==n,"one group label per cell");
inA=group=="A"; inB=group=="B";
if any(inA&inB), error("adaptive_optopatch:WprOverlappingMembership","A and B must be disjoint."); end
sz=size(inputs.soma_masks,[1 2]);
uA=any(inputs.blue_masks(:,:,inA),3); if ~any(inA), uA=false(sz); end
uB=any(inputs.blue_masks(:,:,inB),3); if ~any(inB), uB=false(sz); end
somaPx=squeeze(sum(inputs.soma_masks,[1 2])); somaPx=somaPx(:);
covA=zeros(n,1); covB=zeros(n,1);
for k=1:n
    s=inputs.soma_masks(:,:,k);
    covA(k)=nnz(s&uA)/max(somaPx(k),1);
    covB(k)=nnz(s&uB)/max(somaPx(k),1);
end
spillA=covB(inA); spillB=covA(inB);   % A somata lit by B, B somata lit by A
stat=@(v) [mean([v;NaN],"omitmissing"),max([v;-Inf])];
sa=stat(spillA); sb=stat(spillB);
meanSpill=mean([spillA;spillB],"omitmissing"); worstSpill=max([spillA;spillB;0]);

[spA,missA]=expected_spikes(inputs,inA); [spB,missB]=expected_spikes(inputs,inB);
imbalance=abs(spA-spB)/max(spA+spB,eps);

mix=NaN; members=find(inA|inB);
if numel(members)>1
    c=inputs.centroids_xy(members,:); g=inA(members);
    D=sqrt((c(:,1)-c(:,1)').^2+(c(:,2)-c(:,2)').^2); D(1:numel(members)+1:end)=Inf;
    k=min(options.NeighbourCount,numel(members)-1); f=zeros(numel(members),1);
    for i=1:numel(members)
        [~,o]=sort(D(i,:)); f(i)=mean(g(o(1:k))~=g(i));
    end
    mix=mean(f);
end
w=options.Weights;
objective=w(1)*meanSpill+w(2)*worstSpill+w(4)*(1-mix);
if isfinite(imbalance), objective=objective+w(3)*imbalance; end

perCell=table(ids,group,covA,covB,'VariableNames',["cell_id","group","coverage_by_A_union","coverage_by_B_union"]);
perCell.spillover=NaN(n,1); perCell.spillover(inA)=covB(inA); perCell.spillover(inB)=covA(inB);
score=struct("n_A",nnz(inA),"n_B",nnz(inB), ...
    "A_spill_mean",sa(1),"A_spill_worst",max(sa(2),0),"B_spill_mean",sb(1),"B_spill_worst",max(sb(2),0), ...
    "mean_spill",meanSpill,"worst_spill",worstSpill, ...
    "expected_spikes_A",spA,"expected_spikes_B",spB,"spike_imbalance",imbalance, ...
    "missing_calibration",{[missA;missB]}, ...
    "intermixing",mix,"objective",objective,"weights",w, ...
    "union_overlap_pixels",nnz(uA&uB), ...
    "poor_separation",worstSpill>options.PoorSeparationThreshold, ...
    "poor_separation_threshold",options.PoorSeparationThreshold, ...
    "per_cell",perCell,"union_A",uA,"union_B",uB);
end

function [total,missing]=expected_spikes(inputs,members)
ids=inputs.cell_ids(members); missing=strings(0,1); total=NaN;
if isempty(ids), total=0; return; end
cal=inputs.calibration;
if isempty(cal) || height(cal)==0, missing=ids; return; end
[found,loc]=ismember(ids,string(cal.cell_id));
v=NaN(numel(ids),1); v(found)=double(cal.mean_spikes_per_pulse(loc(found)));
missing=ids(~isfinite(v));
if isempty(missing), total=sum(v); end
end
