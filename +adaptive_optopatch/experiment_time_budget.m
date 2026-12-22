function b=experiment_time_budget(blockStimulusS,options)
%EXPERIMENT_TIME_BUDGET Recorded time of a multi-block experiment vs the recording budget.
%   b = EXPERIMENT_TIME_BUDGET(blockStimulusS) with blockStimulusS the
%   schedule end of each block (pre-delay through the last offset). Each
%   block is one continuous recording: + one startup dark + post-delay.
%   DarkStartS defaults to the nominal 2.000 s; on the Spinning Upright the
%   physical value comes from the rig settings (slightly more samples).
arguments
    blockStimulusS (:,1) double
    options.DarkStartS (1,1) double = 2.0
    options.PostDelayS (1,1) double = 0.5
    options.BudgetS (1,1) double = 600
    options.InterBlockGapS (1,1) double = 0   % not recorded; wall clock only
end
perBlock=blockStimulusS+options.DarkStartS+options.PostDelayS;
total=sum(perBlock);
b=struct("blocks",numel(perBlock),"recorded_per_block_s",perBlock,"recorded_total_s",total, ...
    "budget_s",options.BudgetS,"remaining_for_spontaneous_s",options.BudgetS-total, ...
    "fits",total<=options.BudgetS,"wall_clock_s",total+options.InterBlockGapS*max(numel(perBlock)-1,0), ...
    "dark_start_s",options.DarkStartS);
b.blocks_that_fit=find(cumsum(perBlock)<=options.BudgetS,1,"last");
if isempty(b.blocks_that_fit), b.blocks_that_fit=0; end
end
