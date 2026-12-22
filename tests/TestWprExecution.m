classdef TestWprExecution < matlab.unittest.TestCase
    %TESTWPREXECUTION WPR as an executable AO protocol: population-mask events.

    methods (Test)
        function resolvesBlocksWithPopulationMasks(testCase)
            [fov,targets,gui]=fixture4();
            d=adaptive_optopatch.generate_wpr_protocol(struct("A",["cell_001" "cell_003"],"B",["cell_002" "cell_004"]), ...
                "InductionVoltageV",[2 2.5],"PingVoltageV",1.2);
            r=adaptive_optopatch.resolve_protocol(d,fov,targets,gui);
            testCase.verifyNumElements(r,5);
            p=r{1}; e=p.events;
            testCase.verifyEqual(height(e),56*5+48);
            testCase.verifyEqual(sort(unique(e.mask_group)),["A";"AB";"B"]);
            testCase.verifyTrue(all(e.target_index==0));
            testCase.verifyEqual(unique(e.command_voltage_v(e.role=="ping")),1.2);
            testCase.verifyEqual(unique(e.command_voltage_v(e.mask_group=="B")),2.5);
            testCase.verifyEqual(string({p.mask_groups.name}),["A","B","AB"]);
            testCase.verifyEqual(p.mask_groups(3).cell_ids,["cell_001" "cell_003" "cell_002" "cell_004"]);
            v=adaptive_optopatch.validate_protocol(p);
            testCase.verifyTrue(v.passed,strjoin(v.issues,"; "));
            t=p.scheduler_metadata.trials;
            for c=["A250","B250","A500","B500"], testCase.verifyEqual(nnz(t.condition==c),12); end
            testCase.verifyNotEqual(r{1}.scheduler_metadata.trials.condition,r{2}.scheduler_metadata.trials.condition);
            testCase.verifyEqual(adaptive_optopatch.event_cell_ids(p,find(e.mask_group=="AB",1)), ...
                ["cell_001";"cell_003";"cell_002";"cell_004"]);
        end

        function eachPulseShowsItsPopulationUnion(testCase)
            [fov,targets,gui]=fixture4(3);
            d=adaptive_optopatch.generate_wpr_protocol(struct("A",["cell_001" "cell_003"],"B",["cell_002" "cell_004"]), ...
                "InductionVoltageV",2,"PingVoltageV",1,"Blocks",1);
            p=adaptive_optopatch.resolve_protocol(d,fov,targets,gui); p=p{1};
            plan=adaptive_optopatch.build_dmd_sequence_plan(p,targets,"HoldPatternUntilTrigger",true);
            testCase.verifyEqual(plan.unique_mask_count,3);
            adj=@(i) adaptive_optopatch.apply_blue_mask_adjustment(targets.canonical_roi_masks(:,:,i),3);
            A=adj(1)|adj(3); B=adj(2)|adj(4);
            want=struct("A",A,"B",B,"AB",A|B);
            for k=1:height(p.events)
                got=plan.unique_camera_masks(:,:,plan.event_slot_indices(k));
                testCase.verifyEqual(got,want.(p.events.mask_group(k)), ...
                    sprintf("pulse %d (%s)",k,p.events.mask_group(k)));
            end
            testCase.verifyEqual(plan.event_count,height(p.events));
        end

        function membershipMustEqualStimEnabled(testCase)
            [fov,targets,gui]=fixture4();
            d=adaptive_optopatch.generate_wpr_protocol(struct("A","cell_001","B","cell_002"), ...
                "InductionVoltageV",2,"PingVoltageV",1,"Blocks",1);
            testCase.verifyError(@()adaptive_optopatch.resolve_protocol(d,fov,targets,gui), ...
                "adaptive_optopatch:WprMembershipMismatch");
        end

        function fromAssignmentAndPreflight(testCase)
            [fov,targets,gui]=fixture4();
            in=adaptive_optopatch.wpr_inputs(struct("fov_id","wpr4","cell_ids",string({fov.cells.cell_id})', ...
                "soma_masks",targets.canonical_roi_masks,"recording_enabled",true(4,1), ...
                "stimulation_enabled",true(4,1),"blue_mask_adjustment_pixels",0,"reference_image",zeros(30,60)));
            a=adaptive_optopatch.wpr_assign_populations(in);
            d=adaptive_optopatch.generate_wpr_protocol(a,"InductionVoltageV",2,"PingVoltageV",1,"Blocks",2);
            testCase.verifyEqual(d.acquisitions(1).scheduler.assignment_provenance.geometry_hash,in.geometry_hash);
            m=adaptive_optopatch.build_manifest(fov.reference,targets,d,"Mode","1p_dmd","FovState",fov,"GuiDefaults",gui);
            testCase.verifyEqual(height(m.trials),2);
            row=m.trials(1,:);
            report=adaptive_optopatch.preflight_trial(targets,row,"LiveProtocolConfirmed",true);
            testCase.verifyTrue(report.passed,strjoin(report.issues,"; "));
        end

        function runsOnSimulatedSpinningUpright(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            outputRoot=string(tempname);
            testCase.addTeardown(@()AoFixtures.removeFolder(outputRoot));
            app=adaptive_optopatch.testing.make_simulated_luminos("RigName","Spinning_Upright", ...
                "SimulationOutputRoot",outputRoot,"CameraRoi",[0 60 0 30],"CameraTriggerSource","Off");
            [fov,targets,gui]=fixture4();
            camera=AoFixtures.frameCameraGeometry([30 60]); camera.name="Orca Flash Orange";
            targets.reference_camera=camera;
            d=adaptive_optopatch.generate_wpr_protocol(struct("A",["cell_001" "cell_003"],"B",["cell_002" "cell_004"]), ...
                "InductionVoltageV",2,"PingVoltageV",1,"Blocks",1,"TrialsPerDelayCondition",1, ...
                "TrialsTrainOnly",1,"TrialIntervalS",1.0,"PreDelayS",0.1,"PostDelayS",0.1);
            p=adaptive_optopatch.resolve_protocol(d,fov,targets,gui); p=p{1};
            trials=table(1,"1p_dmd","multiple",false,NaN,{p},p.acquisition_duration_s,"wpr","planned","", ...
                'VariableNames',{'trial_id','stimulation_mode','target_cell_id','is_null','target_index', ...
                'pulse_schedule','acquisition_duration_s','output_tag','acquisition_status','experiment_directory'});
            run=adaptive_optopatch.run_mixed_manifest(struct("trials",trials),targets,app, ...
                "ConfirmLiveOutput",true,"OnePhotonProfile",AoFixtures.spinningUprightProfile());
            testCase.verifyEqual(run.trials.acquisition_status,"completed");
            ex=run.trials.executed_pulse_schedule{1};
            testCase.verifyTrue(isfield(ex,"startup_dark"));
            testCase.verifyEqual(ex.events.onset_s(1),p.events.onset_s(1)+206000/200000,"AbsTol",1e-12, ...
                "Startup dark applied once.");
            cfg=run.trials.target_configuration{1};
            testCase.verifyEqual(cfg.unique_mask_count,3);
            saved=load(fullfile(run.trials.experiment_directory,"output_data.mat"),"adaptive_optopatch_record");
            testCase.verifyEqual(string({saved.adaptive_optopatch_record.pulse_schedule.mask_groups.name}),["A","B","AB"]);
        end
    end
end

function [fov,targets,gui]=fixture4(adjust)
if nargin<1, adjust=0; end
image=zeros(30,60); masks=false(30,60,4);
masks(4:8,4:8,1)=true; masks(4:8,24:28,2)=true; masks(20:24,10:14,3)=true; masks(20:24,40:44,4)=true;
polygons={[4 4;8 4;8 8;4 8],[24 4;28 4;28 8;24 8],[10 20;14 20;14 24;10 24],[40 20;44 20;44 24;40 24]};
metadata=struct("rig_name","test","voltage_camera",struct("name","Camera 1","bin",1));
reference=adaptive_optopatch.create_reference_model(image,masks,metadata, ...
    "FovId","wpr4","CellIds",compose("cell_%03d",(1:4)'),"RoiPolygons",polygons);
fov=adaptive_optopatch.create_fov_state(reference,polygons);
targets=adaptive_optopatch.build_target_bundle(reference, ...
    "SpiralRadiusUm",2,"ParkingClearancePixels",1,"BlueMaskAdjustmentPixels",adjust);
gui=struct("command_voltage_v",1,"pulse_duration_s",0.020,"blue_mask_adjustment_pixels",adjust, ...
    "orange_expansion_pixels",2,"spiral_radius_um",2,"spiral_density_points_per_volt",10);
end
