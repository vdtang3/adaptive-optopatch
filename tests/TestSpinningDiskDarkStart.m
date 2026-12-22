classdef TestSpinningDiskDarkStart < matlab.unittest.TestCase
%TESTSPINNINGDISKDARKSTART 607 nm is dark through the Spinning Upright start.
%   The rig's DAQ outputs are clocked by the Orange camera's line sync, so a
%   physical 2.000 s of darkness is a number of samples that depends on a
%   verified bound on that clock. These tests pin the arithmetic, the one
%   schedule every consumer reads, the mod607 samples Luminos would play,
%   the order of imperative writes around arming, and cleanup.
%
%   Every rate passed to useRigSettings here is a TEST value, not a
%   measurement of the rig.

    methods (TestMethodSetup)
        function isolateFromRigSettings(testCase)
            % No test may read a real config/rig_settings.local.json.
            AoFixtures.useRigSettings(testCase,struct);
        end
    end

    methods (Test)
        % ---- the arithmetic ------------------------------------------------
        function internalTimebaseNeedsNoBound(testCase)
            startup=adaptive_optopatch.startup_dark_timing( ...
                adaptive_optopatch.spinning_upright_1p_profile(),props(100000,""));
            testCase.verifyTrue(startup.ready);
            testCase.verifyEqual(startup.clock_kind,"daq_internal_timebase");
            testCase.verifyEqual(startup.dark_samples,200000);
            testCase.verifyEqual(startup.minimum_physical_dark_s,2);
        end

        function cameraClockWithoutVerifiedBoundIsNotReady(testCase)
            startup=adaptive_optopatch.startup_dark_timing( ...
                adaptive_optopatch.spinning_upright_1p_profile(),props(100000,"/Dev1/PFI0"));
            testCase.verifyFalse(startup.ready);
            testCase.verifyTrue(isnan(startup.dark_samples));
            testCase.verifyTrue(contains(strjoin(startup.issues), ...
                "sample_clock_maximum_rate_hz"));
        end

        function cameraClockUsesVerifiedUpperBoundRoundedUp(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(102623.5));
            profile=adaptive_optopatch.spinning_upright_1p_profile();
            for nominal=[100000 200000]
                startup=adaptive_optopatch.startup_dark_timing(profile, ...
                    props(nominal,"/Dev1/PFI0"));
                testCase.verifyTrue(startup.ready);
                testCase.verifyEqual(startup.clock_kind,"camera_line_clock");
                % 2 s x 102623.5 Hz = 205247 samples, whatever the protocol's
                % nominal rate calls them.
                testCase.verifyEqual(startup.dark_samples,205247);
                testCase.verifyEqual(startup.dark_nominal_s,205247/nominal);
                testCase.verifyGreaterThanOrEqual(startup.minimum_physical_dark_s,2);
            end
        end

        function unknownClockOrMissingRateIsNotReady(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            profile=adaptive_optopatch.spinning_upright_1p_profile();
            other=adaptive_optopatch.startup_dark_timing(profile,props(100000,"Dev1/PFI3"));
            testCase.verifyFalse(other.ready);
            testCase.verifyTrue(contains(strjoin(other.issues),"Dev1/PFI3"));
            none=adaptive_optopatch.startup_dark_timing(profile,struct([]));
            testCase.verifyFalse(none.ready);
            testCase.verifyTrue(contains(strjoin(none.issues),"Waveforms"));
        end

        function virtualUprightHasNoDarkStart(testCase)
            startup=adaptive_optopatch.startup_dark_timing( ...
                adaptive_optopatch.virtual_upright_1p_profile(),props(200000,"Dev1/PFI0"));
            testCase.verifyFalse(startup.required);
            protocol=resolved_protocol();
            testCase.verifyEqual(adaptive_optopatch.apply_startup_dark_schedule( ...
                protocol,startup),protocol);
        end

        % ---- one schedule --------------------------------------------------
        function scheduleShiftsWholeSamplesAndVerifiesOnReapply(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(102800));
            profile=adaptive_optopatch.spinning_upright_1p_profile();
            startup=adaptive_optopatch.startup_dark_timing(profile,props(100000,"Dev1/PFI0"));
            protocol=resolved_protocol();
            shifted=adaptive_optopatch.apply_startup_dark_schedule(protocol,startup);
            testCase.verifyEqual(round(shifted.events.onset_s*1e5)- ...
                round(protocol.events.onset_s*1e5),repmat(205600,height(protocol.events),1));
            testCase.verifyEqual(shifted.acquisition_duration_s, ...
                protocol.acquisition_duration_s+2.056,"AbsTol",1e-12);
            % The protocol's own lit pre-stimulus time is kept, not added to.
            testCase.verifyEqual(shifted.startup_dark.prestimulus_lit_nominal_s, ...
                min(protocol.events.onset_s));
            testCase.verifyEqual(shifted.events.offset_s-shifted.events.onset_s, ...
                protocol.events.offset_s-protocol.events.onset_s,"AbsTol",1e-12);
            % Reapplying verifies rather than shifting twice.
            testCase.verifyEqual(adaptive_optopatch.apply_startup_dark_schedule( ...
                shifted,startup),shifted);
            changed=adaptive_optopatch.startup_dark_timing(profile,props(200000,"Dev1/PFI0"));
            testCase.verifyError(@()adaptive_optopatch.apply_startup_dark_schedule( ...
                shifted,changed),"adaptive_optopatch:StartupTimingChanged");
            unready=adaptive_optopatch.startup_dark_timing(profile,props(100000,"Dev1/PFI3"));
            testCase.verifyError(@()adaptive_optopatch.apply_startup_dark_schedule( ...
                protocol,unready),"adaptive_optopatch:StartupTimingUnverified");
        end

        % ---- what mod607 plays ---------------------------------------------
        function mod607IsZeroThroughDarkStartThenLitThenZero(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(102800));
            profile=AoFixtures.spinningUprightProfile();
            manifest=adaptive_optopatch.spinning_upright_stimulation_manifest();
            for nominal=[100000 200000]
                globalProps=props(nominal,"/Dev1/PFI0");
                startup=adaptive_optopatch.startup_dark_timing(profile,globalProps);
                shifted=adaptive_optopatch.apply_startup_dark_schedule( ...
                    resolved_protocol(),startup);
                ambient=AoFixtures.emptyWaveformConfig();
                ambient.ao=AoFixtures.constantOutput("live 607","mod607",0.3);
                [configured,wfm,summary]=adaptive_optopatch.build_luminos_mixed_waveform_config( ...
                    globalProps,ambient,shifted,"OnePhotonProfile",profile, ...
                    "Manifest",manifest);
                compiled=compile_wfm_data_to_samples(configured,wfm.ao, ...
                    "AliasList",manifest.alias_list);
                orange=compiled(string({compiled.port})=="Dev1/ao1");
                testCase.verifyNumElements(orange,1);
                testCase.verifyEqual(orange.record_count,1, ...
                    "One mod607 record: the operator's constant is displaced.");
                samples=orange.samples;
                dark=startup.dark_samples;
                testCase.verifyEqual(max(abs(samples(1:dark))),0, ...
                    "Every dark-start sample is exactly 0 V.");
                testCase.verifyEqual(unique(samples(dark+1:end-1)), ...
                    AoFixtures.orangeRecordingVoltage());
                testCase.verifyEqual(samples(end),0,"Dark again on the last sample.");
                testCase.verifyGreaterThanOrEqual(dark/102800,2);
                testCase.verifyEqual(summary.orange_recording_illumination.waveform, ...
                    "dark_start_then_constant");
                % mod488 cannot light before the dark start ends either.
                blue=compiled(string({compiled.port})=="Dev1/ao0");
                testCase.verifyEqual(max(abs(blue.samples(1:dark))),0);
            end
        end

        function refusesPatternedOperatorIlluminationOnMod607(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(102800));
            profile=AoFixtures.spinningUprightProfile();
            globalProps=props(100000,"Dev1/PFI0");
            shifted=adaptive_optopatch.apply_startup_dark_schedule(resolved_protocol(), ...
                adaptive_optopatch.startup_dark_timing(profile,globalProps));
            ambient=AoFixtures.emptyWaveformConfig();
            ambient.ao=struct("name","delayed 607","port","Dev1/ao1", ...
                "wavefile","awfm_pulses_single","params",{{1,1,0.5}}, ...
                "operation","Multiplication","concatTime",[]);
            testCase.verifyError(@()adaptive_optopatch.build_luminos_mixed_waveform_config( ...
                globalProps,ambient,shifted,"OnePhotonProfile",profile, ...
                "Manifest",adaptive_optopatch.spinning_upright_stimulation_manifest()), ...
                "adaptive_optopatch:ConflictingRecordingIllumination");
        end

        % ---- timing the rig can or cannot establish ------------------------
        function triggerRoutingAndRowLimitAreActionable(testCase)
            profile=adaptive_optopatch.spinning_upright_1p_profile();
            hardware=timing_hardware("Dev1/PFI12","DAQ",160);
            issues=adaptive_optopatch.rig_timing_issues(profile,hardware);
            testCase.verifyTrue(any(contains(issues,"NI -200022")));
            hardware=timing_hardware("Dev1/PFI1","DAQ",160);
            testCase.verifyEmpty(adaptive_optopatch.rig_timing_issues(profile,hardware));
            hardware=timing_hardware("Dev1/PFI1","DAQ",192);
            issues=adaptive_optopatch.rig_timing_issues(profile,hardware);
            testCase.verifyTrue(any(contains(issues,"provisional limit of 160")));
            % A free-running camera takes no triggers, at any height.
            hardware=timing_hardware("Dev1/PFI12","Off",200);
            testCase.verifyEmpty(adaptive_optopatch.rig_timing_issues(profile,hardware));
            % A measured limit replaces the provisional one.
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings( ...
                NaN,"verified_maximum_camera_rows",200,"camera_rows_evidence","test"));
            verified=adaptive_optopatch.spinning_upright_1p_profile();
            hardware=timing_hardware("Dev1/PFI1","DAQ",192);
            testCase.verifyEmpty(adaptive_optopatch.rig_timing_issues(verified,hardware));
        end

        % ---- measured frames -----------------------------------------------
        function vsyncReportsSkippedTriggersAndGaps(testCase)
            folder=string(tempname); mkdir(folder);
            testCase.addTeardown(@()AoFixtures.removeFolder(folder));
            path=fullfile(folder,"output_data.mat");
            % DAQ-triggered every 100 samples (1 ms at 100 kHz line sync),
            % but frames start every 200: every other trigger skipped.
            save_vsync(path,"DAQ",50,200,1000);
            report=adaptive_optopatch.validate_camera_vsync(path,"002312");
            testCase.verifyEqual(report.status,"skipped_triggers");
            testCase.verifyEqual(report.expected_samples_per_frame,100);
            testCase.verifyEqual(report.samples_per_frame_median,200);
            testCase.verifyGreaterThan(report.skipped_triggers,900);
            save_vsync(path,"DAQ",50,100,1000);
            testCase.verifyEqual(adaptive_optopatch.validate_camera_vsync(path,"002312").status,"ok");
            % Free-running at 103 samples, with one dropped frame start.
            edges=save_vsync(path,"Off",50,103,1000,500);
            report=adaptive_optopatch.validate_camera_vsync(path,"002312");
            testCase.verifyEqual(report.status,"frame_gaps");
            testCase.verifyEqual(report.frame_gaps,1);
            testCase.verifyEqual(report.edges,numel(edges));
        end

        % ---- the run itself ------------------------------------------------
        function runDarkensLiveViewBeforeShutterAndLeavesItDark(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            [app,manifest,targets,outputRoot]=simulated_run(testCase);
            [log,listeners]=watch_orange(app); %#ok<ASGLU>
            run=adaptive_optopatch.run_mixed_manifest(manifest,targets,app, ...
                "ConfirmLiveOutput",true, ...
                "OnePhotonProfile",AoFixtures.spinningUprightProfile());
            testCase.verifyEqual(run.trials.acquisition_status,"completed");
            events=log.entries;
            firstOpen=find(events=="shutter607=1",1);
            testCase.verifyNotEmpty(firstOpen,"shutter607 is opened for the run.");
            testCase.verifyTrue(any(events(1:firstOpen-1)=="mod607=0"), ...
                "mod607 is driven to 0 V before shutter607 opens.");
            testCase.verifyFalse(any(startsWith(events(1:firstOpen-1),"mod607=") & ...
                events(1:firstOpen-1)~="mod607=0"));
            orange=app.getDevice("NI_DAQ_Modulator","name","mod607","displayWarning",false);
            shutter=app.getDevice("NI_DAQ_Shutter","name","shutter607","displayWarning",false);
            testCase.verifyEqual(orange.level,0,"Left dark, not back at the 0.25 V live view.");
            testCase.verifyFalse(logical(shutter.State));
            executed=run.trials.executed_pulse_schedule{1};
            record=load(fullfile(run.trials.experiment_directory,"output_data.mat"), ...
                "adaptive_optopatch_record").adaptive_optopatch_record;
            summary=record.waveform_summary.orange_recording_illumination;
            testCase.verifyEqual(summary.dark_samples,executed.startup_dark.dark_samples);
            testCase.verifyGreaterThanOrEqual(summary.minimum_physical_dark_s,2);
            % Requested, predicted and (where archived) measured timing.
            map=record.expected_frame_map;
            testCase.verifyEqual(map.requested_onset_s+executed.startup_dark.lit_onset_nominal_s, ...
                map.onset_s,"AbsTol",1e-12);
            testCase.verifyGreaterThanOrEqual(min(map.predicted_minimum_physical_onset_s),2);
            testCase.verifyTrue(isfield(record,"camera_vsync"));
            testCase.verifyTrue(isfolder(outputRoot));
        end

        function failedAcquisitionLeavesOrangeDarkAndClosed(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            [app,manifest,targets]=simulated_run(testCase);
            app.FailOnAcquisitionNumber=1;
            testCase.verifyError(@()adaptive_optopatch.run_mixed_manifest(manifest, ...
                targets,app,"ConfirmLiveOutput",true, ...
                "OnePhotonProfile",AoFixtures.spinningUprightProfile()), ...
                "adaptive_optopatch:SimulatedAcquisitionFailure");
            orange=app.getDevice("NI_DAQ_Modulator","name","mod607","displayWarning",false);
            shutter=app.getDevice("NI_DAQ_Shutter","name","shutter607","displayWarning",false);
            testCase.verifyEqual(orange.level,0);
            testCase.verifyFalse(logical(shutter.State));
        end

        function runRefusesUnverifiedClockBeforeDrivingAnything(testCase)
            [app,manifest,targets]=simulated_run(testCase);
            [log,listeners]=watch_orange(app); %#ok<ASGLU>
            testCase.verifyError(@()adaptive_optopatch.run_mixed_manifest(manifest, ...
                targets,app,"ConfirmLiveOutput",true, ...
                "OnePhotonProfile",AoFixtures.spinningUprightProfile()), ...
                "adaptive_optopatch:RigTimingNotEstablished");
            testCase.verifyFalse(any(log.entries=="shutter607=1"));
        end

        function runRefusesBlueOnlyDmdCalibration(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            [app,manifest,targets]=simulated_run(testCase,"Orca Flash Blue");
            testCase.verifyError(@()adaptive_optopatch.run_mixed_manifest(manifest, ...
                targets,app,"ConfirmLiveOutput",true, ...
                "OnePhotonProfile",AoFixtures.spinningUprightProfile()), ...
                "adaptive_optopatch:MissingDmdCameraCalibration");
        end

        % ---- the controller ------------------------------------------------
        function planPreviewAndPreflightShareTheDarkStart(testCase)
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            controller=sd_controller(testCase);
            controller.setProtocol(adaptive_optopatch.generate_screen_protocol( ...
                "PulseCount",2,"PulseDurationMs",5,"PreDelayMs",100, ...
                "PostDelayMs",100,"ModulatorVoltage",1));
            plan=controller.buildPlan();
            testCase.verifyTrue(plan.startup_dark.ready);
            first=plan.manifest.trials.pulse_schedule{1};
            testCase.verifyEqual(first.startup_dark.dark_samples,206000);
            testCase.verifyEqual(plan.manifest.trials.acquisition_duration_s(1), ...
                first.acquisition_duration_s);
            testCase.verifyTrue(isfield(plan.resolved_protocols{1},"startup_dark"));
            % The preview draws the same schedule the runner will execute.
            preview=controller.waveformPreview();
            testCase.verifyTrue(preview.available);
            testCase.verifyEqual(preview.duration_s,first.acquisition_duration_s);
            testCase.verifyEqual(preview.events(1).onset_s,first.events.onset_s(1));
            testCase.verifyTrue(contains(strjoin(string(preview.message)),"dark start"));
            report=controller.preflightPlan(plan);
            testCase.verifyTrue(report.passed);
        end

        function preflightRefusesUnverifiedClockAndNoPrestimulusImaging(testCase)
            controller=sd_controller(testCase);
            controller.setProtocol(adaptive_optopatch.generate_screen_protocol( ...
                "PulseCount",2,"PulseDurationMs",5,"PreDelayMs",100, ...
                "PostDelayMs",100,"ModulatorVoltage",1));
            plan=controller.buildPlan();
            testCase.verifyFalse(plan.startup_dark.ready);
            testCase.verifyError(@()controller.preflightPlan(plan), ...
                "adaptive_optopatch:UnifiedPlanValidationFailed");
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            controller.setProtocol(adaptive_optopatch.generate_screen_protocol( ...
                "PulseCount",2,"PulseDurationMs",5,"PreDelayMs",0, ...
                "PostDelayMs",100,"ModulatorVoltage",1));
            plan=controller.buildPlan();
            try
                controller.preflightPlan(plan);
                testCase.verifyFail("A protocol that stimulates at time zero must be refused.");
            catch exception
                testCase.verifyTrue(contains(exception.message,"no lit imaging"),exception.message);
            end
        end

        function segmentationImportsOntoASpinningUprightPlan(testCase)
            % Snap -> stored labels -> AO somata -> a plan that passes
            % preflight on the SD, with the snap's pixels checked by hash.
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            [controller,folder]=sd_controller(testCase,"Somata",false);
            [x,y]=meshgrid(1:160,1:128);
            labels=zeros(128,160);
            labels((x-38).^2+(y-40).^2<=64)=3;
            labels((x-104).^2+(y-56).^2<=49)=7;
            write_sd_segmentation(folder,labels);
            adaptive_optopatch.apply_controller_action(controller,"import_segmentation", ...
                struct(),controller.Revision);
            testCase.verifyEqual(controller.FovGeometry.cell_ids,["cell_003";"cell_007"]);
            masks=controller.somaMasks();
            testCase.verifyEqual(masks(:,:,1),labels==3);
            controller.setProtocol(adaptive_optopatch.generate_screen_protocol( ...
                "PulseCount",2,"PulseDurationMs",5,"PreDelayMs",100, ...
                "PostDelayMs",100,"ModulatorVoltage",1));
            report=controller.preflightPlan(controller.buildPlan());
            testCase.verifyTrue(report.passed);
        end

        function segmentationForOtherPixelsOrSizeIsRefused(testCase)
            [controller,folder]=sd_controller(testCase,"Somata",false);
            write_sd_segmentation(folder,zeros(128,160),repmat('0',1,64));
            testCase.verifyError(@()controller.importSegmentation(),?MException);
            write_sd_segmentation(folder,zeros(64,80));
            testCase.verifyError(@()controller.importSegmentation(),?MException);
        end

        function aCameraRebinnedAfterPlanningIsRefusedAtPreflight(testCase)
            % The reference is frozen at the snap's binning; a camera that
            % no longer matches it would put the masks on the wrong pixels.
            AoFixtures.useRigSettings(testCase,AoFixtures.spinningUprightSettings(103000));
            [controller,~,app]=sd_controller(testCase);
            controller.setProtocol(adaptive_optopatch.generate_screen_protocol( ...
                "PulseCount",2,"PulseDurationMs",5,"PreDelayMs",100, ...
                "PostDelayMs",100,"ModulatorVoltage",1));
            plan=controller.buildPlan();
            cameras=app.getDevice("Camera");
            cameras(1).bin=2;
            testCase.verifyError(@()controller.preflightPlan(plan), ...
                "adaptive_optopatch:CameraGeometryChangedSinceFreeze");
        end

        function newSpinningUprightPlansStartInOnePhoton(testCase)
            sd=adaptive_optopatch.AdaptiveOptopatchController("LuminosApp", ...
                adaptive_optopatch.testing.make_simulated_luminos("RigName","Spinning_Upright"));
            testCase.addTeardown(@()delete(sd));
            testCase.verifyEqual(string(sd.PlanParameters.stimulation_mode),"1p_dmd");
            vu=adaptive_optopatch.AdaptiveOptopatchController("LuminosApp", ...
                adaptive_optopatch.testing.make_simulated_luminos());
            testCase.addTeardown(@()delete(vu));
            testCase.verifyEqual(string(vu.PlanParameters.stimulation_mode),"2p_spiral");
        end
    end
end

function value=props(rate,clock)
value=struct("rate",rate,"total_time",1,"clock_source",clock, ...
    "trigger_source","Dev1/PFI12","completion_trigger","None","daq_master",true);
end

function protocol=resolved_protocol()
definition=adaptive_optopatch.generate_screen_protocol( ...
    "PulseCount",2,"PulseDurationMs",5,"PreDelayMs",100, ...
    "PostDelayMs",100,"ModulatorVoltage",1);
protocol=AoFixtures.resolvedProtocol(definition,"1p_dmd");
end

function hardware=timing_hardware(trigger,cameraTrigger,rows)
hardware=struct;
hardware.daq=struct("global_props",props(100000,""));
hardware.daq.global_props.trigger_source=trigger;
hardware.voltage_camera=struct("name","Orca Flash Orange", ...
    "frametrigger_source",cameraTrigger,"trigger","Dev1/Ctr0", ...
    "ROI",[448 1024 924 rows],"bin",1);
end


function edges=save_vsync(path,trigger,first,spacing,count,dropAt)
if nargin<6, dropAt=[]; end
edges=first+spacing*(0:count-1)';
if ~isempty(dropAt), edges(dropAt)=[]; end
n=edges(end)+spacing;
values=zeros(n,1);
for k=1:numel(edges), values(edges(k):end)=k; end
camera=struct("name","Orca Flash Orange","cam_id","S/N: 002312", ...
    "vsync","Dev1/Ctr3","frametrigger_source",trigger, ...
    "daqtrig_period_ms",1,"hsync_rate",100000,"frames_requested",count, ...
    "exposuretime",0.001);
daq=struct("global_props",struct("rate",100000), ...
    "Counter_Inputs",struct("counter","Dev1/Ctr3","data",values));
Device_Data={daq,camera}; %#ok<NASGU>
save(path,"Device_Data");
end

function [app,manifest,targets,outputRoot]=simulated_run(testCase,calibrationCamera)
if nargin<2, calibrationCamera=""; end
outputRoot=string(tempname);
testCase.addTeardown(@()AoFixtures.removeFolder(outputRoot));
app=adaptive_optopatch.testing.make_simulated_luminos( ...
    "RigName","Spinning_Upright","SimulationOutputRoot",outputRoot, ...
    "CameraRoi",[0 9 0 8],"CameraTriggerSource","Off", ...
    "CalibrationCamera",calibrationCamera,"OrangeLiveLevelV",0.25);
protocol=resolved_protocol();
target=struct("cell_id","cell_001","qc_pass",true, ...
    "stimulation_enabled",true,"recording_enabled",true);
camera=AoFixtures.frameCameraGeometry([8 9]);
camera.name="Orca Flash Orange";
targets=struct("targets",target,"dmd_camera_masks",true(8,9,1), ...
    "canonical_roi_masks",true(8,9,1),"blank_dmd_mask",false(8,9), ...
    "reference_camera",camera, ...
    "parameters",struct("blue_mask_adjustment_pixels",0));
trials=table(1,"1p_dmd","cell_001",false,1,{protocol}, ...
    protocol.acquisition_duration_s,"sd_dark","planned","", ...
    'VariableNames',{'trial_id','stimulation_mode','target_cell_id', ...
    'is_null','target_index','pulse_schedule','acquisition_duration_s', ...
    'output_tag','acquisition_status','experiment_directory'});
manifest=struct("trials",trials);
end

function [log,listeners]=watch_orange(app)
log=OrangeWriteLog();
orange=app.getDevice("NI_DAQ_Modulator","name","mod607","displayWarning",false);
shutter=app.getDevice("NI_DAQ_Shutter","name","shutter607","displayWarning",false);
listeners=[ ...
    addlistener(orange,"level","PostSet",@(~,~)log.add("mod607="+string(orange.level))), ...
    addlistener(shutter,"State","PostSet",@(~,~)log.add("shutter607="+string(double(shutter.State))))];
end

function [controller,folder,app]=sd_controller(testCase,options)
arguments
    testCase
    options.Somata (1,1) logical = true
    options.SnapBin (1,1) double = 1
end
rows=128; columns=160;
[x,y]=meshgrid(1:columns,1:rows);
image=120+8*randn(RandStream("mt19937ar","Seed",20261222),rows,columns);
centres=[38 40; 104 56]; polygons=cell(2,1);
for k=1:2
    image=image+900*exp(-((x-centres(k,1)).^2+(y-centres(k,2)).^2)/(2*4.5^2));
    angles=(0:7)'*pi/4;
    polygons{k}=[centres(k,1)+11*cos(angles),centres(k,2)+11*sin(angles)];
end
folder=string(tempname); mkdir(folder);
testCase.addTeardown(@()AoFixtures.removeFolder(folder));
snap=struct; %#ok<NASGU>
snap.img=uint16(image);
snap.name="Orca Flash Orange";
snap.bin=options.SnapBin;
snap.ref2d=imref2d([rows columns],[974 974+columns],[984 984+rows]);
snap.timestamp=datetime("now");
snap.tform=struct("name","DMD_Blue","tform",affine2d());
save(fullfile(folder,"120000sd_cam-OrcaFlashOrange.mat"),"snap");
app=adaptive_optopatch.testing.make_simulated_luminos("RigName","Spinning_Upright", ...
    "CameraRoi",[974 columns 984 rows],"CameraTriggerSource","Off");
controller=adaptive_optopatch.AdaptiveOptopatchController("LuminosApp",app);
testCase.addTeardown(@()delete(controller));
controller.setPlanParameter("orange_recording_voltage_v",AoFixtures.orangeRecordingVoltage());
controller.SnapshotRoot=folder;
controller.loadSnapshotChoice("120000sd_cam-OrcaFlashOrange");
if options.Somata, controller.setSomaPolygons(polygons); end
end

function write_sd_segmentation(folder,labels,hash)
snap=load(fullfile(folder,"120000sd_cam-OrcaFlashOrange.mat")).snap;
if nargin<3, hash=adaptive_optopatch.cell_segmentation_image_hash(snap.img); end
segmentation=struct("schema_version","1.0.0","kind","luminos_cell_segmentation", ...
    "snap",struct("stem","120000sd_cam-OrcaFlashOrange","image_sha256",string(hash), ...
    "image_size",size(snap.img)),"coordinate_space","snap_pixels", ...
    "label_image",uint16(labels),"next_label",max(labels(:))+1, ...
    "metadata",struct("created_at","2026-12-22T10:00:00", ...
    "modified_at","2026-12-22T10:05:00","methods","cellpose", ...
    "automatic",struct(),"notes","")); %#ok<NASGU>
save(fullfile(folder,"120000sd_cam-OrcaFlashOrange_segmentation.mat"),"segmentation");
end
