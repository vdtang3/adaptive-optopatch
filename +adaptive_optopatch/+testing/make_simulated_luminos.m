function app=make_simulated_luminos(options)
%MAKE_SIMULATED_LUMINOS Construct the local, no-hardware Luminos test double.
arguments
    options.CameraFrameRateHz (1,1) double {mustBePositive} = 1000
    % Simulated Camera 1 acquisition geometry, [left width top height] on the
    % sensor plus binning. A simulated rig has no real sensor, so this is how
    % a caller states the grid the replayed experiment was planned on.
    options.CameraRoi (1,4) double = [0 2048 0 2048]
    options.CameraBin (1,1) double {mustBePositive} = 1
    options.LaserPowerMw (1,1) double {mustBeNonnegative} = 10
    options.LaserMode (1,1) string = "ANALOG"
    options.SimulationOutputRoot (1,1) string = ""
    options.GalvoCalibration (1,1) struct = struct
    options.MissingDevice (1,1) string = ""
    options.LaserInterlockEnabled (1,1) logical = true
    options.Modulator488Port (1,1) string = "Dev1/ao2"
    % Where the live-view orange control was left before AO took the
    % terminal. Deliberately not zero and not the recording voltage, so a
    % test that checks the live level came back cannot pass by accident.
    options.OrangeLiveLevelV (1,1) double = 0.25
    % A rig where the Waveforms tab has never been opened: no global_props
    % and no wfm_data at all. The normal expected state once AO owns its
    % own acquisition timing.
    options.WaveformsNeverOpened (1,1) logical = false
    % The camera cadence the rig is found in, for tests that check AO
    % imposes its own. "Off" is Luminos\'s free-running start-trigger mode.
    options.CameraTriggerSource (1,1) string = "DAQ"
    options.ValidDaqSync (1,1) logical = true
    % Which camera the DMD calibrations are stored against. Defaults to the
    % profile's voltage camera, which is the camera an AO reference is taken
    % with; a test states a different one to build the wrong-camera case.
    options.CalibrationCamera (1,1) string = ""
    options.RigName (1,1) string {mustBeMember(options.RigName, ...
        ["Virtual_Upright","Spinning_Upright"])} = "Virtual_Upright"
end
if options.LaserPowerMw>55
    error("adaptive_optopatch:SimulatedLaserPowerOutOfRange", ...
        "LaserPowerMw must be between 0 and 55 mW.");
end
if strlength(options.SimulationOutputRoot)==0
    options.SimulationOutputRoot=fullfile(tempdir,"adaptive_optopatch_simulation");
end

profile1p=adaptive_optopatch.virtual_upright_1p_profile();
if options.RigName=="Spinning_Upright"
    profile1p=adaptive_optopatch.spinning_upright_1p_profile();
end
profile2p=adaptive_optopatch.virtual_upright_2p_profile();
if strlength(options.CalibrationCamera)==0
    options.CalibrationCamera=string(profile1p.camera.name);
end
daq=device("DAQ","Dev1");
daq.alias_list=adaptive_optopatch.stimulation_manifest_for_profile(profile1p).alias_list;
if options.WaveformsNeverOpened
    % WHAT A FRESH LUMINOS LOOKS LIKE. DAQ.global_props is an unset
    % property until load_waveform_from_json runs, and wfm_data with it -
    % so this is the state of a rig where nobody has opened the Waveforms
    % tab, which is the state AO is now supposed to run from.
    daq.global_props=struct([]);
    daq.wfm_data=[];
else
    daq.global_props=struct("rate",200000,"total_time",1, ...
        "clock_source",profile1p.daq.default_clock, ...
        "trigger_source",profile1p.daq.default_trigger, ...
        "completion_trigger","None","daq_master",true);
    daq.wfm_data=struct("ao",base_outputs(),"do",[],"ai",[],"di",[], ...
        "ctri",[],"ao_camera_triggered",[],"do_camera_triggered",[]);
    if options.RigName=="Spinning_Upright"
        daq.wfm_data.ao=daq.wfm_data.ao(1);
    end
end
daq.default_trigger=profile1p.daq.default_trigger;
daq.clock_bridge=profile1p.daq.clock_bridge;
daq.clock_master_device="Dev1";
daq.master_clock_task_index=1;
if ~options.ValidDaqSync
    daq.clock_bridge=strings(1,0);
    daq.global_props.daq_master=false;
end

camera=device("Camera",profile1p.camera.name);
camera.cam_id="S/N: "+profile1p.camera.serial;
camera.ROI=options.CameraRoi;
camera.bin=options.CameraBin;
camera.frametrigger_source=options.CameraTriggerSource;
camera.daqtrig_period_ms=1000/options.CameraFrameRateHz;
camera.maximum_frame_rate_hz=max(options.CameraFrameRateHz/0.85, ...
    options.CameraFrameRateHz+1);

dmd=device("DMD",profile1p.dmd.name);
dmd.refimage=camera_reference(options.CameraRoi,options.CameraBin);
dmd.trigger_channel=profile1p.dmd.trigger_port;
orangeDmd=device("DMD",profile1p.orange_dmd.name);
orangeDmd.refimage=camera_reference(options.CameraRoi,options.CameraBin);
% Stored against the camera pair, not just dropped into tform. A transform
% with no camera recorded is exactly the state AO now refuses, because
% nothing about it says which camera it was measured against; a simulated
% rig that skipped the pair store would be a rig AO would refuse to run on.
calibrate(dmd,options.CalibrationCamera,affinetform2d([1.01 0 2;0 1.01 3;0 0 1]));
calibrate(orangeDmd,options.CalibrationCamera,affinetform2d([1.02 0 1;0 1.02 2;0 0 1]));
laser=device("Laser_Device","488");
laser.Mode=options.LaserMode;
laser.SetPower=options.LaserPowerMw/1000;
laser.InterlockEnabled=options.LaserInterlockEnabled;
mod488=device("NI_DAQ_Modulator",profile1p.modulator.name);
mod488.port=options.Modulator488Port;
if options.RigName=="Spinning_Upright"
    mod488.port=profile1p.modulator.port;
end
shutter=device("NI_DAQ_Shutter",profile1p.shutter.name);
shutter.port=profile1p.shutter.port;
dmdTrigger=device("NI_DAQ_Shutter",profile1p.dmd.trigger_alias);
dmdTrigger.port=profile1p.dmd.trigger_port;
scanner=device("Scanning_Device",profile2p.scanner.name);
scanner.galvox_physport=profile2p.scanner.x_port;
scanner.galvoy_physport=profile2p.scanner.y_port;
scanner.sample_rate=profile2p.scanner.sample_rate_hz;
mod2p=device("NI_DAQ_Modulator",profile2p.modulator.name);
mod2p.port=profile2p.modulator.port;
% The 594 nm recording path, on a rig profile that declares it. AO drives
% both for the length of an acquisition, so a simulated rig without them is
% a rig AO now refuses - which is the point: the resolver should fail on a
% rig that genuinely lacks the hardware it is about to command.
orangeDevices=adaptive_optopatch.testing.SimulatedLuminosDevice.empty(1,0);
if isfield(profile1p,"orange_modulator")
    orangeModulator=device("NI_DAQ_Modulator",profile1p.orange_modulator.name);
    orangeModulator.port=profile1p.orange_modulator.port;
    orangeModulator.level=options.OrangeLiveLevelV;
    orangeDevices(end+1)=orangeModulator;
end
if isfield(profile1p,"orange_shutter")
    orangeShutter=device("NI_DAQ_Shutter",profile1p.orange_shutter.name);
    orangeShutter.port=profile1p.orange_shutter.port;
    orangeShutter.State=profile1p.orange_shutter.closed_state;
    orangeDevices(end+1)=orangeShutter;
end

if isempty(fieldnames(options.GalvoCalibration))
    calibration=synthetic_calibration(profile2p);
else
    calibration=options.GalvoCalibration;
end
scanner.tform=calibration.calibration.tform;
devices=[daq camera dmd orangeDmd laser mod488 shutter dmdTrigger scanner mod2p orangeDevices];
if options.RigName=="Spinning_Upright"
    blueCamera=device("Camera","Orca Flash Blue");
    blueCamera.cam_id="S/N: 001339";
    blueCamera.ROI=options.CameraRoi;
    blueCamera.bin=options.CameraBin;
    blueCamera.frametrigger_source="DAQ";
    blueCamera.daqtrig_period_ms=1000/options.CameraFrameRateHz;
    devices=[daq camera blueCamera dmd orangeDmd mod488 shutter dmdTrigger orangeDevices];
end
if strlength(options.MissingDevice)>0
    keep=arrayfun(@(d)d.name~=options.MissingDevice && ...
        d.DeviceType~=options.MissingDevice,devices);
    devices=devices(keep);
end
app=adaptive_optopatch.testing.SimulatedLuminosApp( ...
    devices,calibration,options.SimulationOutputRoot,options.RigName);

    function value=device(type,name)
        value=adaptive_optopatch.testing.SimulatedLuminosDevice(type,name);
    end

    function calibrate(patterningDevice,cameraName,transform)
        patterningDevice.set_calibration_entry(cameraName,transform, ...
            struct("mode","simulated","bin",options.CameraBin, ...
            "roi",options.CameraRoi));
        patterningDevice.use_calibration_camera(cameraName);
    end
end

function reference=camera_reference(roi,bin)
imageSize=[roi(4) roi(2)]/bin;
reference=struct("img",zeros(imageSize,"uint16"),"bin",bin, ...
    "ref2d",struct("ImageSize",imageSize, ...
    "XWorldLimits",[roi(1) roi(1)+roi(2)], ...
    "YWorldLimits",[roi(3) roi(3)+roi(4)]));
end

function records=base_outputs()
template=struct("name","","port","","wavefile","awfm_constant", ...
    "params",{{0}},"operation","Multiplication","concatTime",[]);
records=repmat(template,1,3);
records(1).name="mod488"; records(1).port="mod488";
records(2).name="Adaptive2P_X"; records(2).port="Dev2/ao0";
records(3).name="2P mod"; records(3).port="2P mod";
end

function artifact=synthetic_calibration(profile)
[x,y]=meshgrid([-5 0 5],[-5 0 5]);
volts=[x(:) y(:)];
tform=affinetform2d([200 0 1024;0 200 1024;0 0 1]);
[pixelX,pixelY]=transformPointsForward(tform,volts(:,1),volts(:,2));
calibration=struct("schema_version","SIMULATED", ...
    "passed",true,"transform_direction","galvo_volts_to_camera_pixels", ...
    "tform",tform,"galvo_volts",volts, ...
    "camera_pixels",[pixelX pixelY],"rmse_pixels",0, ...
    "held_out_rmse_pixels",0,"simulation",true);
artifact=struct("schema_version","SIMULATED", ...
    "calibration_id","SIMULATED_VU_CALIBRATION", ...
    "created_at",string(datetime("now","TimeZone","local")), ...
    "rig_name","Virtual_Upright","camera_serial","001125", ...
    "camera_name","Orca Fusion","scanner_name",profile.scanner.name, ...
    "scanner_x_port",profile.scanner.x_port, ...
    "scanner_y_port",profile.scanner.y_port, ...
    "pockels_port",profile.modulator.port, ...
    "source_experiment_directory","SIMULATION", ...
    "simulation",true,"calibration",calibration);
end
