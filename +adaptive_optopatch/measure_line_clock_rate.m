function measurement=measure_line_clock_rate(experimentDirectory,cameraSerial)
%MEASURE_LINE_CLOCK_RATE Commissioning: how fast a camera line clock ran the DAQ.
%   measurement=MEASURE_LINE_CLOCK_RATE(experimentDirectory,cameraSerial)
%   estimates the physical rate of a camera line-sync clock that drove the
%   DAQ in an archived FREE-RUNNING acquisition: the camera's frame period
%   is set by its own crystal (its exposure time in free-running mode), and
%   the archived VSYNC counter gives the same frame period in DAQ samples,
%   so rate = samples_per_frame / frame_period_s.
%
%   A MEASUREMENT FOR A PERSON TO JUDGE, not a value the code adopts. It
%   assumes the free-running frame period equals the archived exposure
%   (true for this camera when exposure exceeds readout), and it is one
%   acquisition. Record an upper bound with margin, and this result as its
%   evidence, in config/rig_settings.local.json
%   (sample_clock_maximum_rate_hz, sample_clock_evidence). Confirming it with
%   an independent reference (photodiode against a known pulse, or the
%   camera's line interval read in HCImage) is the commissioning step.
arguments
    experimentDirectory (1,1) string
    cameraSerial (1,1) string = "002312"
end
outputData=fullfile(experimentDirectory,"output_data.mat");
vsync=adaptive_optopatch.validate_camera_vsync(outputData,cameraSerial);
measurement=struct("experiment_directory",experimentDirectory, ...
    "camera_serial",cameraSerial,"vsync_status",vsync.status, ...
    "trigger_mode",vsync.trigger_mode, ...
    "samples_per_frame_median",vsync.samples_per_frame_median, ...
    "frame_period_s",NaN,"line_clock_rate_hz",NaN,"usable",false,"note","");
if vsync.trigger_mode~="free_running" || vsync.status~="ok"
    measurement.note="Needs a free-running acquisition with a clean VSYNC " + ...
        "record; this one is "+vsync.trigger_mode+" / "+vsync.status+".";
    return
end
saved=load(outputData,"Device_Data");
devices=saved.Device_Data;
if ~iscell(devices), devices=num2cell(devices); end
for k=1:numel(devices)
    device=devices{k};
    if isstruct(device) && isfield(device,"cam_id") && ...
            contains(string(device.cam_id),cameraSerial)
        measurement.frame_period_s=double(device.exposuretime);
    end
end
measurement.line_clock_rate_hz=vsync.samples_per_frame_median/measurement.frame_period_s;
measurement.usable=isfinite(measurement.line_clock_rate_hz);
measurement.note=sprintf(['%g samples per frame over a %.6g ms free-running ' ...
    'frame: %.1f Hz. Exposure is taken as the frame period.'], ...
    vsync.samples_per_frame_median,1000*measurement.frame_period_s, ...
    measurement.line_clock_rate_hz);
end
