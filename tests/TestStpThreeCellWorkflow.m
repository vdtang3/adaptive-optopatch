classdef TestStpThreeCellWorkflow < matlab.unittest.TestCase
    %TESTSTPTHREECELLWORKFLOW Operator path for the three-cell STP preset on the SD.
    %   Snap -> Cellpose-style segmentation import (7 cells, non-historical
    %   labels) -> Stim on three nonconsecutive cells, Record on all ->
    %   per-cell Blue voltages -> load ONE saved protocol from the chooser ->
    %   Repeats 1 -> Update plan (apply_plan_draft, the tab's button) ->
    %   frozen artifacts reopened from disk. Then a target swap, zero
    %   targets and a missing voltage. Simulated Spinning Upright, offline.

    properties
        Controller
        Folder
        ProtocolFolder
    end

    methods (TestMethodSetup)
        function session(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            [testCase.Controller,testCase.Folder]=sd_controller(testCase);
            write_sd_segmentation(testCase.Folder,labels7());
            act(testCase.Controller,"import_segmentation",struct());
            testCase.ProtocolFolder=fullfile(testCase.Folder,"protocols");
            mkdir(testCase.ProtocolFolder);
            adaptive_optopatch.save_protocol(fullfile(testCase.ProtocolFolder, ...
                "STP_20Hz_5pulse_250ms_probe.mat"),adaptive_optopatch.generate_stp_probe_protocol());
            testCase.Controller.ProtocolRoot=testCase.ProtocolFolder;
        end
    end

    methods (Test)
        function savedPresetIsTheRequestedDesign(testCase)
            p=adaptive_optopatch.load_protocol(fullfile(testCase.ProtocolFolder,"STP_20Hz_5pulse_250ms_probe.mat"));
            testCase.verifyEqual(p.protocol_type,"stp_probe_round_robin");
            testCase.verifyNumElements(p.acquisitions,5);
            s=p.acquisitions(1).scheduler;
            testCase.verifyEqual([s.cycles s.pulses_per_train s.frequency_hz s.pulse_duration_s ...
                s.probe_onset_s s.probe_duration_s s.trial_interval_s],[70 5 20 0.02 0.47 0.02 0.55],"AbsTol",1e-12);
            testCase.verifyEmpty(s.target_order,"The reusable file names no cell.");
            c=testCase.Controller.protocolChoices();
            k=find([c.choice_id]=="STP_20Hz_5pulse_250ms_probe");
            testCase.verifyNotEmpty(k); testCase.verifyTrue(c(k).loadable);
        end

        function selectionThenProtocolThenUpdatePlan(testCase)
            c=testCase.Controller; trio=["cell_011";"cell_023";"cell_031"];
            select(c,trio,[1.1 2.2 3.3]);
            act(c,"load_protocol_choice",struct("choice_id","STP_20Hz_5pulse_250ms_probe"));
            s=c.cellDecisionState();
            testCase.verifyEqual(string({s.cells([s.cells.stimulation_enabled]).cell_id})',trio, ...
                "Loading the protocol keeps the Stim selection.");
            testCase.verifyTrue(all([s.cells.recording_enabled]));
            testCase.verifyEqual(c.PlanParameters.stimulation_mode,"1p_dmd");
            act(c,"apply_plan_draft",struct("plan_parameters",struct("repeat_batch_count",1)));
            testCase.verifyEqual(c.planStatus(),"ready");
            [resolved,targets,manifest]=reopen(c.ActiveRunFolder);

            % --- order, counts, timing -------------------------------------
            testCase.verifyNumElements(resolved,5);
            all_=[];
            for b=1:5
                e=resolved{b}.events; all_=[all_;e]; %#ok<AGROW>
                testCase.verifyEqual(height(e),1260);
                first=e(e.pulse_in_train==1,:);
                testCase.verifyEqual(height(first),210);
                testCase.verifyEqual(first.target_cell_id(1:6),[trio;trio]);
                testCase.verifyEqual(diff(first.onset_s),repmat(0.55,209,1),"AbsTol",1e-9);
                for t=reshape(unique(e.train_id),1,[])
                    r=e(e.train_id==t,:);
                    if t>3, break; end
                    testCase.verifyEqual(r.onset_s-r.onset_s(1),[0;0.05;0.10;0.15;0.20;0.47],"AbsTol",1e-9);
                    testCase.verifyEqual(r.onset_s(6)-r.offset_s(5),0.25,"AbsTol",1e-9);
                    testCase.verifyNumElements(unique(r.target_cell_id),1);
                    testCase.verifyNumElements(unique(r.command_voltage_v),1);
                end
                same=first(first.target_cell_id==trio(1),:);
                testCase.verifyEqual(unique(round(diff(same.onset_s),9)),1.65);
                testCase.verifyEqual(resolved{b}.startup_dark.dark_samples, ...
                    resolved{1}.startup_dark.dark_samples);
            end
            testCase.verifyEqual(height(all_),6300);
            for k=1:3
                testCase.verifyEqual(nnz(all_.target_cell_id==trio(k)),2100);
                testCase.verifyEqual(nnz(all_.target_cell_id==trio(k) & all_.pulse_in_train==6),350);
                testCase.verifyEqual(unique(all_.command_voltage_v(all_.target_cell_id==trio(k))),k*1.1,"AbsTol",1e-12);
            end
            testCase.verifyEqual(height(manifest.trials),5);
            d=cellfun(@(r) r.acquisition_duration_s,resolved);
            fprintf("SUMMARY first six: %s\n",strjoin(resolved{1}.events.target_cell_id(resolved{1}.events.pulse_in_train==1 & resolved{1}.events.train_id<=6)',", "));
            fprintf("SUMMARY dark samples %d (%.4f nominal s); first pulse %.4f s (relative %.1f s pre-delay); last offset %.4f s; acquisition %.4f s per block; total %.2f s\n", ...
                resolved{1}.startup_dark.dark_samples,resolved{1}.startup_dark.lit_onset_nominal_s,resolved{1}.events.onset_s(1), ...
                0.5,resolved{1}.events.offset_s(end),d(1),sum(d));

            % --- Blue and Orange masks, DMD sequence per event -------------
            ids=string({targets.targets.cell_id})';
            for b=[1 5]
                plan=adaptive_optopatch.build_dmd_sequence_plan(resolved{b},targets, ...
                    "HoldPatternUntilTrigger",true);
                testCase.verifyEqual(plan.unique_mask_count,3);
                for k=1:plan.event_count
                    want=adaptive_optopatch.apply_blue_mask_adjustment( ...
                        targets.canonical_roi_masks(:,:,ids==resolved{b}.events.target_cell_id(k)), ...
                        double(resolved{b}.events.blue_mask_adjustment_pixels(k)));
                    if ~isequal(plan.unique_camera_masks(:,:,plan.event_slot_indices(k)),want)
                        testCase.verifyFail(sprintf("block %d pulse %d shows the wrong mask",b,k)); break
                    end
                end
            end
            recording=ids([targets.targets.recording_enabled]);
            testCase.verifyEqual(sort(recording),sort(c.FovGeometry.cell_ids));
            orangeUnion=any(targets.orange_camera_masks,3);
            testCase.verifyEqual(logical(targets.orange_combined_mask),orangeUnion);

            % --- preview and frozen events agree ---------------------------
            pv=c.waveformPreview();
            testCase.verifyTrue(isfield(pv,"events") && ~isempty(pv.events));
            pv1=[pv.events.onset_s]';
            testCase.verifyEqual(pv1(1:6),resolved{1}.events.onset_s(1:6),"AbsTol",1e-9);
        end

        function swappingATargetMakesThePlanStaleAndUpdates(testCase)
            c=testCase.Controller;
            select(c,["cell_011";"cell_023";"cell_031"],[1.1 2.2 3.3]);
            act(c,"load_protocol_choice",struct("choice_id","STP_20Hz_5pulse_250ms_probe"));
            act(c,"apply_plan_draft",struct("plan_parameters",struct("repeat_batch_count",1)));
            first=c.ActiveRunFolder;
            act(c,"apply_plan_draft",struct("cells",{{struct("cell_id","cell_023","stimulation_enabled",false), ...
                struct("cell_id","cell_017","stimulation_enabled",true,"selected_blue_voltage_v",1.7)}}));
            testCase.verifyNotEqual(c.ActiveRunFolder,first);
            [resolved,~]=reopen(c.ActiveRunFolder);
            e=resolved{1}.events;
            testCase.verifyEqual(e.target_cell_id(e.pulse_in_train==1 & e.train_id<=3), ...
                ["cell_011";"cell_017";"cell_031"]);
            testCase.verifyFalse(any(e.target_cell_id=="cell_023"));
            % stale after an edit, before Update plan
            act(c,"set_cell_eligibility",struct("cell_id","cell_004","stimulation_enabled",true));
            testCase.verifyEqual(c.planStatus(),"update_required");
        end

        function zeroTargetsOrMissingVoltageAreActionable(testCase)
            c=testCase.Controller;
            select(c,strings(0,1),[]);
            act(c,"load_protocol_choice",struct("choice_id","STP_20Hz_5pulse_250ms_probe"));
            r1=act(c,"update_plan",struct());
            testCase.verifyFalse(logical(r1.ok));
            testCase.verifySubstring(r1.message,"Enable Stim on at least one cell");
            for id=["cell_011","cell_023"], act(c,"set_cell_eligibility",struct("cell_id",id,"stimulation_enabled",true)); end
            act(c,"set_cell_blue_voltage",struct("cell_id","cell_011","voltage_v",1.1));
            r2=act(c,"update_plan",struct());
            testCase.verifyFalse(logical(r2.ok));
            testCase.verifySubstring(r2.message,"cell_023");
            fprintf("missing-voltage message: %s\n",r2.message);
            % Record-only cells have no Blue voltage at all here; that never blocks
            act(c,"set_cell_blue_voltage",struct("cell_id","cell_023","voltage_v",2.3));
            act(c,"update_plan",struct());
            testCase.verifyEqual(c.planStatus(),"ready");
        end
    end
end

function L=labels7()
% Seven cells, labels unlike the historical 8/19/22, well separated.
L=zeros(128,160); [x,y]=meshgrid(1:160,1:128);
lab=[4 11 12 17 23 30 31]; cx=[20 45 70 95 120 145 30]; cy=[30 30 30 30 30 30 95];
for k=1:7, L((x-cx(k)).^2+(y-cy(k)).^2<=36)=lab(k); end
L((x-90).^2+(y-95).^2<=36)=0;
end

function select(c,trio,volts)
% The tab's own path: one eligibility action per checkbox, one voltage edit per cell.
ids=c.FovGeometry.cell_ids;
for id=reshape(ids,1,[])
    act(c,"set_cell_eligibility",struct("cell_id",id,"recording_enabled",true, ...
        "stimulation_enabled",any(trio==id)));
end
for k=1:numel(trio)
    act(c,"set_cell_blue_voltage",struct("cell_id",trio(k),"voltage_v",volts(k)));
end
end

function r=act(c,action,payload)
% The tab's bridge. A refused action is an error unless the caller asked
% for the response to inspect it.
r=adaptive_optopatch.apply_controller_action(c,action,payload,c.Revision);
if nargout==0 && ~r.ok
    error("test:ActionRefused","%s refused: %s",action,r.message);
end
end


function [resolved,targets,manifest]=reopen(folder)
m=load(fullfile(folder,"trial_manifest.mat")).manifest;
manifest=m;
resolved=m.trials.pulse_schedule;
targets=load(fullfile(folder,"pattern_bundle.mat")).targets;
end

function [controller,folder]=sd_controller(testCase)
rows=128; columns=160;
image=120+8*randn(RandStream("mt19937ar","Seed",20261222),rows,columns);
folder=string(tempname); mkdir(folder);
testCase.addTeardown(@()AoFixtures.removeFolder(folder));
snap=struct; %#ok<NASGU>
snap.img=uint16(image); snap.name="Orca Flash Orange"; snap.bin=1;
snap.ref2d=imref2d([rows columns],[974 974+columns],[984 984+rows]);
snap.timestamp=datetime("now");
snap.tform=struct("name","DMD_Blue","tform",affine2d());
save(fullfile(folder,"120000sd_cam-OrcaFlashOrange.mat"),"snap");
app=adaptive_optopatch.testing.make_simulated_luminos("RigName","Spinning_Upright", ...
    "CameraRoi",[974 columns 984 rows],"CameraTriggerSource","Off");
controller=adaptive_optopatch.AdaptiveOptopatchController("LuminosApp",app,"RunRoot",fullfile(folder,"runs"));
testCase.addTeardown(@()delete(controller));
controller.setPlanParameter("orange_recording_voltage_v",AoFixtures.orangeRecordingVoltage());
controller.SnapshotRoot=folder;
controller.loadSnapshotChoice("120000sd_cam-OrcaFlashOrange");
end

function write_sd_segmentation(folder,labels)
snap=load(fullfile(folder,"120000sd_cam-OrcaFlashOrange.mat")).snap;
hash=adaptive_optopatch.cell_segmentation_image_hash(snap.img);
segmentation=struct("schema_version","1.0.0","kind","luminos_cell_segmentation", ...
    "snap",struct("stem","120000sd_cam-OrcaFlashOrange","image_sha256",string(hash), ...
    "image_size",size(snap.img)),"coordinate_space","snap_pixels", ...
    "label_image",uint16(labels),"next_label",max(labels(:))+1, ...
    "metadata",struct("created_at","2026-12-22T10:00:00","modified_at","2026-12-22T10:05:00", ...
    "methods","cellpose","automatic",struct(),"notes","")); %#ok<NASGU>
save(fullfile(folder,"120000sd_cam-OrcaFlashOrange_segmentation.mat"),"segmentation");
end
