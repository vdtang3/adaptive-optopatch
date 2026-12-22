classdef TestWprAssignment < matlab.unittest.TestCase
    %TESTWPRASSIGNMENT A/B populations, exact spillover, dry-run WPR schedule.

    methods (Test)
        function evenAndOddSplitsAreBalancedAndDisjoint(testCase)
            for n=[6 7]
                in=grid_inputs(n,4);
                a=adaptive_optopatch.wpr_assign_populations(in);
                testCase.verifyLessThanOrEqual(abs(nnz(a.group=="A")-nnz(a.group=="B")),1);
                testCase.verifyEqual(nnz(a.group~=""),n);
                testCase.verifyTrue(a.balanced);
            end
        end

        function exactSpillCountsSharedPixelsOnce(testCase)
            in=grid_inputs(3,0);
            % cell 2's soma lies inside two B footprints that overlap each other
            in.blue_masks(:,:,1)=false; in.blue_masks(:,:,3)=false;
            in.blue_masks(1:40,1:60,1)=true; in.blue_masks(1:40,1:60,3)=true;
            g=["B";"A";"B"];
            s=adaptive_optopatch.wpr_score_assignment(in,g);
            soma2=in.soma_masks(:,:,2);
            testCase.verifyEqual(s.A_spill_mean,nnz(soma2&in.blue_masks(:,:,1))/nnz(soma2));
            testCase.verifyLessThanOrEqual(s.A_spill_worst,1);
        end

        function autoPrefersLowCrossIllumination(testCase)
            % Two tight clusters far apart: separating the clusters beats interleaving
            in=grid_inputs(4,0);
            in.centroids_xy=[10 10;14 10;90 10;94 10];
            in.soma_masks(:)=false; in.blue_masks(:)=false;
            for k=1:4
                c=in.centroids_xy(k,:);
                in.soma_masks(c(2)-1:c(2)+1,c(1)-1:c(1)+1,k)=true;
                in.blue_masks(max(1,c(2)-4):c(2)+4,max(1,c(1)-6):c(1)+6,k)=true;
            end
            in.geometry_hash="x";
            a=adaptive_optopatch.wpr_assign_populations(in);
            testCase.verifyEqual(a.group(1),a.group(2));
            testCase.verifyEqual(a.group(3),a.group(4));
            testCase.verifyEqual(a.score.worst_spill,0);
            testCase.verifyNotEmpty(a.shortlist);
        end

        function overlappingMasksAreFlaggedNotChanged(testCase)
            in=grid_inputs(4,0);
            in.blue_masks(:)=true;  % every footprint covers the field
            a=adaptive_optopatch.wpr_assign_populations(in);
            testCase.verifyTrue(a.score.poor_separation);
            testCase.verifyEqual(a.blue_mask_adjustment_pixels,in.blue_mask_adjustment_pixels);
            testCase.verifyEqual(nnz(a.group=="A")+nnz(a.group=="B"),4,"Membership stays disjoint.");
        end

        function missingCalibrationIsNeverZero(testCase)
            in=grid_inputs(4,2);
            in.calibration=table(["cell_001";"cell_002";"cell_003"],[0.5;0.6;0.7],[1;2;3], ...
                'VariableNames',["cell_id","recruitment_probability","mean_spikes_per_pulse"]);
            s=adaptive_optopatch.wpr_score_assignment(in,["A";"B";"A";"B"]);
            testCase.verifyEqual(s.expected_spikes_A,4);
            testCase.verifyTrue(isnan(s.expected_spikes_B));
            testCase.verifyEqual(s.missing_calibration,"cell_004");
            in.calibration.cell_id(3)="cell_004"; in.calibration=[in.calibration; {"cell_003",0.1,0.5}];
            s=adaptive_optopatch.wpr_score_assignment(in,["A";"B";"A";"B"]);
            testCase.verifyEqual([s.expected_spikes_A s.expected_spikes_B],[1.5 5]);
        end

        function seededRandomIsReproducibleAndLocksHold(testCase)
            in=grid_inputs(8,3);
            a1=adaptive_optopatch.wpr_assign_populations(in,"Mode","random","Seed",11);
            a2=adaptive_optopatch.wpr_assign_populations(in,"Mode","random","Seed",11);
            testCase.verifyEqual(a1.group,a2.group);
            g=repmat("",8,1); g(1)="A"; g(2)="A";
            a=adaptive_optopatch.wpr_assign_populations(in,"Group",g,"Locked",["cell_001","cell_002"]);
            testCase.verifyEqual(a.group(1:2),["A";"A"]);
            testCase.verifyTrue(a.balanced);
        end

        function exclusionsAndRecordingOnlyStayOut(testCase)
            in=grid_inputs(6,2);
            in.eligible(6)=false; in.recording_only(6)=true;
            a=adaptive_optopatch.wpr_assign_populations(in,"Excluded","cell_002");
            testCase.verifyEqual(a.group(2),"");
            testCase.verifyEqual(a.group(6),"");
            testCase.verifyEqual(nnz(a.group~=""),4);
        end

        function saveReloadMatchesByIdAndDetectsStale(testCase)
            folder=string(tempname); mkdir(folder); testCase.addTeardown(@()rmdir(folder,"s"));
            in=grid_inputs(6,2);
            a=adaptive_optopatch.wpr_assign_populations(in,"Seed",4);
            f=fullfile(folder,"fov_wpr.mat");
            adaptive_optopatch.wpr_assignment_file("save",f,a);
            % shuffled cell order in today's inputs
            p=[4 1 6 2 5 3];
            sh=in; sh.cell_ids=in.cell_ids(p); sh.soma_masks=in.soma_masks(:,:,p); sh.blue_masks=in.blue_masks(:,:,p);
            sh.centroids_xy=in.centroids_xy(p,:); sh.eligible=in.eligible(p); sh.recording_only=in.recording_only(p);
            sh.geometry_hash=in.geometry_hash;
            b=adaptive_optopatch.wpr_assignment_file("load",f,sh);
            for k=1:6
                testCase.verifyEqual(b.group(sh.cell_ids==in.cell_ids(k)),a.group(k));
            end
            testCase.verifyFalse(b.stale);
            sh.geometry_hash="changed";
            c=adaptive_optopatch.wpr_assignment_file("load",f,sh);
            testCase.verifyTrue(c.stale);
            testCase.verifyError(@()adaptive_optopatch.build_wpr_schedule(c,sh,"InductionVoltageV",2,"PingVoltageV",1), ...
                "adaptive_optopatch:WprStaleAssignment");
            other=sh; other.fov_id="another";
            testCase.verifyError(@()adaptive_optopatch.wpr_assignment_file("load",f,other),"adaptive_optopatch:WprWrongFov");
        end

        function geometryHashFollowsEdits(testCase)
            f=fov_struct(5);
            in1=adaptive_optopatch.wpr_inputs(f);
            f.soma_masks(1,1,1)=~f.soma_masks(1,1,1);
            in2=adaptive_optopatch.wpr_inputs(f);
            testCase.verifyNotEqual(in1.geometry_hash,in2.geometry_hash);
            f=fov_struct(5); f.stimulation_enabled(2)=false;
            testCase.verifyNotEqual(adaptive_optopatch.wpr_inputs(f).geometry_hash,in1.geometry_hash);
        end

        function wprScheduleBlocksAndMaskSequence(testCase)
            in=adaptive_optopatch.wpr_inputs(fov_struct(8));
            a=adaptive_optopatch.wpr_assign_populations(in);
            s=adaptive_optopatch.build_wpr_schedule(a,in,"InductionVoltageV",[2 2.2],"PingVoltageV",1.1);
            testCase.verifyNumElements(s.blocks,5);
            t=s.blocks(1).trials;
            testCase.verifyEqual(height(t),56);
            for c=["A250","B250","A500","B500"], testCase.verifyEqual(nnz(t.condition==c),12); end
            for c=["A_only","B_only"], testCase.verifyEqual(nnz(t.condition==c),4); end
            testCase.verifyEqual(diff(t.trial_onset_s),repmat(2,55,1),"AbsTol",1e-12);
            e=s.blocks(1).events;
            p=e(e.role=="ping",:);
            testCase.verifyEqual(height(p),48);
            testCase.verifyTrue(all(p.mask_id=="AB"));
            rel=p.onset_s-t.trial_onset_s(arrayfun(@(id) find(t.trial_id==id),p.trial_id));
            testCase.verifyEqual(sort(unique(round(rel,9))),[0.47;0.72]);
            testCase.verifyEqual(unique(p.command_voltage_v),1.1);
            testCase.verifyEqual(unique(e.command_voltage_v(e.role=="induction" & e.mask_id=="B")),2.2);
            testCase.verifyTrue(s.validation.passed,strjoin(s.validation.issues,"; "));
            testCase.verifyEqual(s.masks.AB,s.masks.A|s.masks.B);
            testCase.verifyFalse(s.execution_available);
            testCase.verifyFalse(s.startup_dark_applied);
            testCase.verifyTrue(s.assignment.frozen);
            % different seeds per block, same counts
            testCase.verifyNotEqual(s.blocks(1).trials.condition,s.blocks(2).trials.condition);
            testCase.verifyLessThan(s.time_budget.recorded_total_s,600);
        end

        function wprNeedsExplicitVoltages(testCase)
            in=adaptive_optopatch.wpr_inputs(fov_struct(4));
            a=adaptive_optopatch.wpr_assign_populations(in);
            testCase.verifyError(@()adaptive_optopatch.build_wpr_schedule(a,in,"PingVoltageV",1), ...
                "adaptive_optopatch:WprVoltageRequired");
        end

        function populationCheckResolvesToOneStaticUnion(testCase)
            d=adaptive_optopatch.generate_population_train_check_protocol("VoltageV",2,"Trains",3);
            testCase.verifyEqual(height(d.acquisitions(1).events),15);
            testCase.verifyEqual(d.target_policy,"simultaneous_stimulation_enabled_cells");
            fov=AoFixtures.fovState();
            targets=adaptive_optopatch.build_target_bundle(fov.reference, ...
                "SpiralRadiusUm",2,"ParkingClearancePixels",1,"BlueMaskAdjustmentPixels",0);
            gui=AoFixtures.guiDefaults();
            r=adaptive_optopatch.resolve_protocol(d,fov,targets,gui);
            m=adaptive_optopatch.build_simultaneous_blue_mask(r{1},targets);
            testCase.verifyTrue(any(m,"all"));
        end

        function presetTimeBudgets(testCase)
            stp=adaptive_optopatch.experiment_time_budget(repmat(0.5+209*0.55+0.49,5,1));
            testCase.verifyEqual(stp.recorded_per_block_s(1),2+0.5+209*0.55+0.49+0.5,"AbsTol",1e-9);
            testCase.verifyTrue(stp.fits);
            testCase.verifyLessThan(stp.remaining_for_spontaneous_s,15);
        end
    end
end

function in=grid_inputs(n,~)
f=fov_struct(n);
in=adaptive_optopatch.wpr_inputs(f);
end

function f=fov_struct(n)
sz=[60 200]; soma=false([sz n]);
for k=1:n
    x=10+(k-1)*floor(180/max(n,1)); y=20+10*mod(k,2);
    soma(y:y+5,x:x+5,k)=true;
end
f=struct("fov_id","wpr_test","cell_ids",compose("cell_%03d",(1:n)'),"soma_masks",soma, ...
    "recording_enabled",true(n,1),"stimulation_enabled",true(n,1), ...
    "blue_mask_adjustment_pixels",8,"reference_image",rand(sz));
end
