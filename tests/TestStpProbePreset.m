classdef TestStpProbePreset < matlab.unittest.TestCase
    %TESTSTPPROBEPRESET STP preset: 5x20 ms @ 20 Hz + 470 ms probe, 550 ms trials, round robin.

    methods (Test)
        function presetTimingAndCounts(testCase)
            d=adaptive_optopatch.generate_stp_probe_protocol();
            testCase.verifyNumElements(d.acquisitions,5);
            [fov,targets,gui]=fixture3();
            r=adaptive_optopatch.resolve_protocol(d,fov,targets,gui);
            testCase.verifyNumElements(r,5);
            e=r{1}.events;
            testCase.verifyEqual(height(e),210*6,"70 cycles x 3 targets x (5 + probe)");
            trains=unique(e.train_id);
            testCase.verifyNumElements(trains,210);
            t1=e(e.train_id==1,:);
            testCase.verifyEqual(t1.onset_s-t1.onset_s(1),[0;0.05;0.10;0.15;0.20;0.47],"AbsTol",1e-12);
            testCase.verifyEqual(t1.duration_s,repmat(0.02,6,1));
            testCase.verifyEqual(numel(unique(t1.target_cell_id)),1,"Probe is the same cell.");
            starts=e.onset_s(e.pulse_in_train==1);
            testCase.verifyEqual(diff(starts),repmat(0.55,209,1),"AbsTol",1e-9);
            order=e.target_cell_id(e.pulse_in_train==1);
            testCase.verifyEqual(order(1:6),["cell_001";"cell_002";"cell_003";"cell_001";"cell_002";"cell_003"]);
            for c=["cell_001","cell_002","cell_003"]
                testCase.verifyEqual(nnz(order==c),70);
                v=unique(e.command_voltage_v(e.target_cell_id==c));
                testCase.verifyNumElements(v,1,"Probe at induction intensity.");
            end
            % Gap after the probe before the next trial.
            testCase.verifyEqual(min(starts(2:end)-(starts(1:end-1)+0.49)),0.06,"AbsTol",1e-9);
        end

        function executesOnTheMasterModeDmdSequence(testCase)
            d=adaptive_optopatch.generate_stp_probe_protocol("Blocks",1,"Cycles",3);
            [fov,targets,gui]=fixture3();
            r=adaptive_optopatch.resolve_protocol(d,fov,targets,gui);
            plan=adaptive_optopatch.build_dmd_sequence_plan(r{1},targets,"HoldPatternUntilTrigger",true);
            testCase.verifyEqual(plan.unique_mask_count,3);
            testCase.verifyEqual(plan.event_count,3*3*6);
            % Each pulse shows its own cell's mask.
            for k=1:plan.event_count
                id=r{1}.events.target_cell_id(k);
                testCase.verifyEqual(plan.target_cell_id(k),id);
            end
        end

        function startupDarkShiftsOnce(testCase)
            d=adaptive_optopatch.generate_stp_probe_protocol("Blocks",1,"Cycles",2);
            [fov,targets,gui]=fixture3();
            r=adaptive_optopatch.resolve_protocol(d,fov,targets,gui);
            p=r{1}; first=p.events.onset_s(1);
            timing=adaptive_optopatch.startup_dark_timing( ...
                adaptive_optopatch.spinning_upright_1p_profile(), ...
                struct("rate",100000,"total_time",1,"clock_source","","trigger_source","Dev1/PFI12","completion_trigger","None","daq_master",true));
            testCase.assertTrue(timing.ready);
            s1=adaptive_optopatch.apply_startup_dark_schedule(p,timing);
            s2=adaptive_optopatch.apply_startup_dark_schedule(s1,timing);
            testCase.verifyEqual(s2.events.onset_s(1),s1.events.onset_s(1),"Reapplying must not shift twice.");
            testCase.verifyGreaterThan(s1.events.onset_s(1),first);
        end

        function explicitTargetOrderIsKeptAndEnforced(testCase)
            d=adaptive_optopatch.generate_stp_probe_protocol("Blocks",1,"Cycles",2, ...
                "TargetOrder",["cell_003" "cell_001" "cell_002"]);
            f=string(tempname)+".mat"; testCase.addTeardown(@()delete(f));
            adaptive_optopatch.save_protocol(f,d); d=adaptive_optopatch.load_protocol(f);
            [fov,targets,gui]=fixture3();
            r=adaptive_optopatch.resolve_protocol(d,fov,targets,gui);
            e=r{1}.events; order=e.target_cell_id(e.pulse_in_train==1);
            testCase.verifyEqual(order,["cell_003";"cell_001";"cell_002";"cell_003";"cell_001";"cell_002"]);
            for k=1:height(e)
                testCase.verifyEqual(string(targets.targets(e.target_index(k)).cell_id),e.target_cell_id(k));
            end
            fov.cells(3).stimulation_enabled=false;
            testCase.verifyError(@()adaptive_optopatch.resolve_protocol(d,fov,targets,gui), ...
                "adaptive_optopatch:StpTargetOrderMismatch");
        end

        function recordAndStimAreIndependentPerCellId(testCase)
            folder=string(tempname); mkdir(folder); testCase.addTeardown(@()rmdir(folder,"s"));
            snap=struct; snap.img=uint16(rand(64,96)*1000); snap.name="Orca Fusion"; snap.bin=1; %#ok<STRNU>
            snap.ref2d=imref2d([64 96]); snap.timestamp=datetime("now"); snap.tform=struct("name","DMD_Blue","tform",affine2d());
            f=fullfile(folder,"120000x_cam-OrcaFusion.mat"); save(f,"snap");
            c=adaptive_optopatch.AdaptiveOptopatchController("LuminosApp",simulatedLuminosApp());
            testCase.addTeardown(@()delete(c));
            c.loadSnapshot(f);
            for k=1:4, c.addSomaPolygon([10+20*(k-1) 20;18+20*(k-1) 20;18+20*(k-1) 28;10+20*(k-1) 28]); end
            t=adaptive_optopatch.select_cells(c,"Record",["cell_001" "cell_002" "cell_004"],"Stim",["cell_003" "cell_001"]);
            testCase.verifyEqual(t.record',[true true false true]);
            testCase.verifyEqual(t.stim',[true false true false]);
            t=adaptive_optopatch.select_cells(c,"Record","all");
            testCase.verifyEqual(t.record',true(1,4));
            testCase.verifyEqual(t.stim',[true false true false],"An omitted flag is unchanged.");
            testCase.verifyError(@()adaptive_optopatch.select_cells(c,"Stim","cell_009"),"adaptive_optopatch:UnknownCellId");
        end

        function probeOverlappingNextTrialIsRefused(testCase)
            testCase.verifyError(@()adaptive_optopatch.generate_stp_probe_protocol("TrialIntervalS",0.49), ...
                "adaptive_optopatch:InvalidStpProbe");
        end
    end
end

function [fov,targets,gui]=fixture3()
image=zeros(30,40); masks=false(30,40,3);
masks(3:7,3:7,1)=true; masks(12:16,20:24,2)=true; masks(22:26,30:34,3)=true;
polygons={[3 3;7 3;7 7;3 7],[20 12;24 12;24 16;20 16],[30 22;34 22;34 26;30 26]};
metadata=struct("rig_name","test","voltage_camera",struct("name","Camera 1","bin",1));
reference=adaptive_optopatch.create_reference_model(image,masks,metadata, ...
    "FovId","stp_probe_test","CellIds",["cell_001";"cell_002";"cell_003"],"RoiPolygons",polygons);
fov=adaptive_optopatch.create_fov_state(reference,polygons);
for c=["cell_001","cell_002","cell_003"]
    fov=adaptive_optopatch.update_cell_calibration(fov,c,"CommandVoltageV",1.5,"PulseDurationMs",20);
end
targets=adaptive_optopatch.build_target_bundle(reference, ...
    "SpiralRadiusUm",2,"ParkingClearancePixels",1,"BlueMaskAdjustmentPixels",0);
gui=struct("command_voltage_v",1,"pulse_duration_s",0.020,"blue_mask_adjustment_pixels",0, ...
    "orange_expansion_pixels",2,"spiral_radius_um",2,"spiral_density_points_per_volt",10);
end
