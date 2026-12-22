function report=validate_camera_vsync(outputDataPath,cameraSerial,options)
%VALIDATE_CAMERA_VSYNC Frames the camera actually took, from its archived VSYNC.
%   report=VALIDATE_CAMERA_VSYNC(outputDataPath,cameraSerial) reads the
%   camera's frame-start counter that Luminos archives in output_data.mat
%   (Device_Data: the camera's vsync terminal, sampled on every DAQ clock
%   edge) and states what was measured, beside what was requested:
%
%     edges                     VSYNC rising edges the counter saw
%     samples_per_frame_median  measured frame spacing, in DAQ samples
%     expected_samples_per_frame  the trigger period in samples when the
%                               camera is DAQ-triggered (counter ticks are
%                               camera line-sync ticks: period_ms x
%                               hsync_rate_hz / 1000); NaN when free-running
%     skipped_triggers          DAQ-triggered: triggers with no frame start
%     frame_gaps                free-running: spacings over 1.5x the median
%     status                    ok | skipped_triggers | frame_gaps |
%                               counter_unavailable | camera_not_archived
%
%   WHY SPACING AND NOT A COUNT. The counter misses its first edges (about
%   20 on the Spinning Upright) and the camera keeps recording for a while
%   after the DAQ stops, so edge count and movie length never agree and a
%   mismatch says nothing. What a skipped trigger does change is spacing:
%   at 168-192 rows the Orca Flash Orange took every other trigger, which
%   doubles every interval while the requested frame count is still
%   reached. That is the failure this exists to surface.
%
%   Read-only; never fails a completed acquisition. The runner archives the
%   report and warns.
arguments
    outputDataPath (1,1) string
    cameraSerial (1,1) string
    options.GapFactor (1,1) double {mustBeGreaterThan(options.GapFactor,1)} = 1.5
end
report=struct("schema_version","1.0.0","status","counter_unavailable", ...
    "camera_serial",cameraSerial,"counter","","trigger_mode","", ...
    "frames_requested",NaN,"edges",0,"first_edge_sample",NaN, ...
    "samples_per_frame_median",NaN,"expected_samples_per_frame",NaN, ...
    "skipped_triggers",0,"frame_gaps",0,"nominal_rate_hz",NaN, ...
    "edge_samples",zeros(0,1),"message","");
if ~ismember("Device_Data",string(who("-file",outputDataPath)))
    report.message="output_data.mat has no Device_Data.";
    return
end
saved=load(outputDataPath,"Device_Data");
devices=saved.Device_Data;
if ~iscell(devices), devices=num2cell(devices); end
camera=[];
serial=lower(erase(cameraSerial,"S/N: "));
for k=1:numel(devices)
    device=devices{k};
    if ~isstruct(device) || ~isfield(device,"vsync"), continue; end
    id="";
    if isfield(device,"cam_id"), id=lower(erase(string(device.cam_id),"S/N: ")); end
    if strip(id)==strip(serial), camera=device; break; end
end
if isempty(camera)
    report.status="camera_not_archived";
    report.message="No archived camera has serial "+cameraSerial+".";
    return
end
port=strip(string(camera.vsync),"left","/");
report.counter=port;
report.frames_requested=read_number(camera,"frames_requested");
source=upper(string(read_field(camera,"frametrigger_source","")));
isDaq=contains(source,"DAQ");
report.trigger_mode=ternary(isDaq,"daq_triggered","free_running");
for k=1:numel(devices)
    device=devices{k};
    if ~isstruct(device) || ~isfield(device,"Counter_Inputs"), continue; end
    counters=device.Counter_Inputs;
    for c=1:numel(counters)
        if ~strcmpi(strip(string(counters(c).counter),"left","/"),port), continue; end
        values=double(counters(c).data(:));
        rate=NaN;
        if isfield(device,"global_props") && isfield(device.global_props,"rate")
            rate=double(device.global_props.rate);
        end
        report.nominal_rate_hz=rate;
        edges=find(diff(values)>0)+1;
        report.edges=numel(edges);
        report.edge_samples=edges;
        if numel(edges)<3
            report.status="counter_unavailable";
            report.message=sprintf("Only %d VSYNC edges on %s.",numel(edges),port);
            return
        end
        report.first_edge_sample=edges(1);
        spacing=diff(edges);
        report.samples_per_frame_median=median(spacing);
        if isDaq
            hsync=read_number(camera,"hsync_rate");
            if ~isfinite(hsync), hsync=rate; end
            expected=round(read_number(camera,"daqtrig_period_ms")*hsync/1000);
            report.expected_samples_per_frame=expected;
            if isfinite(expected) && expected>0
                long=spacing>options.GapFactor*expected;
                report.skipped_triggers=sum(round(spacing(long)/expected)-1);
            end
            if report.skipped_triggers>0
                report.status="skipped_triggers";
                report.message=sprintf(['%s missed %d of its DAQ triggers: ' ...
                    'frames arrived every %g samples instead of every %g. ' ...
                    'Pulse frame numbers in this recording are wrong by that ' ...
                    'factor. Reduce the ROI height (rows) or the frame rate.'], ...
                    string(read_field(camera,"name","camera")), ...
                    report.skipped_triggers,report.samples_per_frame_median,expected);
            else
                report.status="ok";
            end
        else
            long=spacing>options.GapFactor*report.samples_per_frame_median;
            report.frame_gaps=nnz(long);
            if report.frame_gaps>0
                report.status="frame_gaps";
                report.message=sprintf(['%s VSYNC has %d gaps longer than ' ...
                    '%.1fx its median spacing (%g samples).'], ...
                    string(read_field(camera,"name","camera")),report.frame_gaps, ...
                    options.GapFactor,report.samples_per_frame_median);
            else
                report.status="ok";
            end
        end
        return
    end
end
report.message="No archived counter input reads "+port+".";
end

function value=read_field(s,name,default)
value=default;
if isfield(s,name) && ~isempty(s.(name)), value=s.(name); end
end
function value=read_number(s,name)
value=NaN;
if isfield(s,name) && isnumeric(s.(name)) && isscalar(s.(name))
    value=double(s.(name));
end
end
function value=ternary(condition,a,b)
if condition, value=a; else, value=b; end
end
