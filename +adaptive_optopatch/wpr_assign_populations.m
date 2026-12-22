function a=wpr_assign_populations(inputs,options)
%WPR_ASSIGN_POPULATIONS Split eligible cells into disjoint populations A and B.
%   a = WPR_ASSIGN_POPULATIONS(inputs)                    % auto, balanced
%   a = WPR_ASSIGN_POPULATIONS(inputs,Mode="random",Seed=7)
%   a = WPR_ASSIGN_POPULATIONS(inputs,Mode="manual",Group=g)  % as given
%   a = WPR_ASSIGN_POPULATIONS(inputs,Mode="auto",Group=g,Locked=["cell_003"])
%
%   inputs from wpr_inputs. Members are the eligible (Stim-enabled), not
%   excluded cells; there is no third population. auto and random give
%   |nA-nB| <= 1. Locked cells keep the group given in Group (manual
%   toggles survive auto-balance). manual takes Group as is and only
%   scores it, so a split can be used at once without calibration data.
%
%   AUTO SEARCH. Candidate splits are enumerated when few, otherwise drawn
%   with the seed; each is ranked by a pairwise APPROXIMATION of the
%   spillover (sum of each soma's coverage by individual Blue masks of the
%   other population, capped at 1). The Finalists best are then scored
%   EXACTLY with unions (wpr_score_assignment) and the best exact objective
%   wins. The shortlist is returned so the choice can be inspected.
%   Poor separation is flagged for review; dilation is never changed here.
arguments
    inputs (1,1) struct
    options.Mode (1,1) string {mustBeMember(options.Mode,["auto","random","manual"])} = "auto"
    options.Group string = strings(0,1)
    options.Locked string = strings(0,1)
    options.Excluded string = strings(0,1)
    options.Seed (1,1) double {mustBeNonnegative,mustBeInteger} = 1
    options.Samples (1,1) double {mustBePositive,mustBeInteger} = 20000
    options.Finalists (1,1) double {mustBePositive,mustBeInteger} = 40
end
ids=inputs.cell_ids; n=numel(ids);
unknown=setdiff([options.Locked(:);options.Excluded(:)],ids);
if ~isempty(unknown), error("adaptive_optopatch:UnknownCellId","Unknown cell: %s",strjoin(unknown,", ")); end
excluded=ismember(ids,options.Excluded);
pool=inputs.eligible & ~excluded;
group=repmat("",n,1);
if ~isempty(options.Group)
    g=reshape(string(options.Group),[],1);
    assert(numel(g)==n,"Group needs one label per cell");
    if any(~ismember(g,["A","B",""])), error("adaptive_optopatch:WprInvalidGroup","Groups are A, B or empty."); end
    group=g;
end
group(~pool)="";
locked=ismember(ids,options.Locked) & pool;
if options.Mode~="manual" && any(locked & group=="")
    error("adaptive_optopatch:WprLockedWithoutGroup","Locked cells need an A or B group.");
end
shortlist=table();
switch options.Mode
    case "manual"
        % as given
    case "random"
        group=random_split(pool,locked,group,RandStream("mt19937ar","Seed",options.Seed));
    case "auto"
        [group,shortlist]=search(inputs,pool,locked,group,options);
end
score=adaptive_optopatch.wpr_score_assignment(inputs,group);
a=struct("schema_version","1.0.0","fov_id",inputs.fov_id,"geometry_hash",inputs.geometry_hash, ...
    "cell_ids",ids,"group",group,"excluded",excluded,"locked",locked, ...
    "recording_only",inputs.recording_only,"eligible",inputs.eligible, ...
    "mode",options.Mode,"seed",options.Seed, ...
    "balanced",abs(nnz(group=="A")-nnz(group=="B"))<=1, ...
    "blue_mask_adjustment_pixels",inputs.blue_mask_adjustment_pixels, ...
    "calibration_provenance",calibration_provenance(inputs.calibration), ...
    "score",rmfield(score,["union_A","union_B"]),"shortlist",shortlist, ...
    "frozen",false,"created_at",string(datetime("now"),"yyyy-MM-dd'T'HH:mm:ss"));
end

function group=random_split(pool,locked,group,rs)
free=find(pool & ~locked);
nA0=nnz(group=="A" & locked); nB0=nnz(group=="B" & locked);
N=nnz(pool); targetA=target_a(N,nA0,nB0,numel(free),rs);
free=free(randperm(rs,numel(free)));
group(free)="B"; group(free(1:targetA))="A";
end

function k=target_a(N,nA0,nB0,nFree,rs) %#ok<INUSL>
opts=0:nFree; opts=opts(abs((nA0+opts)-(nB0+nFree-opts))<=1);
if isempty(opts)
    error("adaptive_optopatch:WprCannotBalance", ...
        "The locked cells (%d A, %d B) cannot be balanced with %d free cells.",nA0,nB0,nFree);
end
k=opts(randi(rs,numel(opts)));
end

function [best,shortlist]=search(inputs,pool,locked,group,options)
rs=RandStream("mt19937ar","Seed",options.Seed);
free=find(pool & ~locked);
nA0=nnz(group=="A" & locked); nB0=nnz(group=="B" & locked); N=nnz(pool);
sizes=unique([floor(N/2) ceil(N/2)]-nA0);
sizes=sizes(sizes>=0 & sizes<=numel(free));
sizes=sizes(arrayfun(@(k) abs((nA0+k)-(nB0+numel(free)-k))<=1,sizes));
if isempty(sizes), error("adaptive_optopatch:WprCannotBalance","Locked cells cannot be balanced."); end
% pairwise coverage: cov(i,j) = |soma_i & blue_j| / |soma_i|
n=numel(inputs.cell_ids);
S=reshape(inputs.soma_masks,[],n); B=reshape(inputs.blue_masks,[],n);
cov=double(S')*double(B)./max(sum(S,1)',1); cov(1:n+1:end)=0;
cands=false(0,numel(free));
for k=sizes
    total=nchoosek(numel(free),k);
    if total<=options.Samples
        combos=nchoosek(1:numel(free),k); m=false(size(combos,1),numel(free));
        for r=1:size(combos,1), m(r,combos(r,:))=true; end
    else
        m=false(ceil(options.Samples/numel(sizes)),numel(free));
        for r=1:size(m,1), m(r,randperm(rs,numel(free),k))=true; end
        m=unique(m,"rows","stable");
    end
    cands=[cands;m]; %#ok<AGROW>
end
approx=zeros(size(cands,1),1);
baseA=locked & group=="A"; baseB=locked & group=="B";
members=pool;
for r=1:size(cands,1)
    isA=baseA; isA(free(cands(r,:)))=true; isB=baseB; isB(free(~cands(r,:)))=true;
    sA=min(1,sum(cov(isA,isB),2)); sB=min(1,sum(cov(isB,isA),2));
    v=[sA;sB]; approx(r)=mean(v)+0.5*max(v);
end
[~,o]=sort(approx); o=o(1:min(options.Finalists,numel(o)));
objective=zeros(numel(o),1); groups=cell(numel(o),1);
for i=1:numel(o)
    g=repmat("",n,1); g(baseA)="A"; g(baseB)="B";
    g(free(cands(o(i),:)))="A"; g(free(~cands(o(i),:)))="B"; g(~members)="";
    s=adaptive_optopatch.wpr_score_assignment(inputs,g);
    objective(i)=s.objective; groups{i}=g;
end
[~,b]=min(objective); best=groups{b};
shortlist=table((1:numel(o))',approx(o),objective, ...
    'VariableNames',["finalist","approximate_spill","exact_objective"]);
end

function p=calibration_provenance(cal)
if isempty(cal) || height(cal)==0
    p=struct("present",false,"cells",strings(0,1),"source","");
else
    src=""; if ismember("source",cal.Properties.VariableNames), src=strjoin(unique(string(cal.source)),"; "); end
    p=struct("present",true,"cells",string(cal.cell_id),"source",src);
end
end
